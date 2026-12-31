import XCTest

@MainActor
final class AppModelTests: XCTestCase {
    private var passkeys: FakePasskeys!
    private var store: MemoryCodesStore!
    private var push: FakePush!

    override func setUp() async throws {
        FakeCloud.reset()
        passkeys = FakePasskeys()
        store = MemoryCodesStore()
        push = FakePush()
    }

    private func newModel() -> AppModel {
        AppModel(client: FakeCloud.client(), passkeys: passkeys, codesStore: store, push: push)
    }

    private func signedIn(_ email: String = "a@example.com") async -> AppModel {
        FakeCloud.setSession()
        FakeCloud["GET /v1/me"] = Canned.me(email)
        if FakeCloud["GET /v1/approvals"] == nil { FakeCloud["GET /v1/approvals"] = Canned.approvals() }
        if FakeCloud["GET /v1/undo"] == nil { FakeCloud["GET /v1/undo"] = Canned.undo([]) }
        let model = newModel()
        await model.refreshSession()
        XCTAssertEqual(model.me?.email, email)
        return model
    }

    private func signUp(_ model: AppModel) async {
        FakeCloud["POST /v1/signup/verify"] = Canned.ceremony
        FakeCloud["POST /v1/signup/finish"] = .json(200, #"{"ok":true,"email":"a@example.com","recovery_codes":["AAAA","BBBB"]}"#)
        FakeCloud["GET /v1/me"] = Canned.me()
        FakeCloud["GET /v1/approvals"] = Canned.approvals()
        FakeCloud["GET /v1/undo"] = Canned.undo([])
        await model.signUpFinish(email: "a@example.com", code: "123456", invite: "")
    }

    // MARK: Sign-up and recovery

    func testNoCodeIsAskedForWhenIOSRefusesTheHost() async {
        passkeys.linkAnswer = .refused(namesHost: true)
        FakeCloud["POST /v1/signup/email"] = Canned.ok
        FakeCloud["POST /v1/recover/start"] = Canned.ok
        let model = newModel()

        let sent = await model.signUpSendCode(email: "a@example.com", invite: "CST")
        XCTAssertFalse(sent)
        XCTAssertTrue(model.setupProblem?.contains("cloud.test") == true)

        model.leaveSetup()
        await model.recoverSend(email: "a@example.com")
        XCTAssertNotNil(model.setupProblem)
        XCTAssertEqual(FakeCloud.requests.filter { $0.hasPrefix("POST") }, [])
    }

    func testCodesAreNotUsedUpWhenIOSRefusesTheHost() async {
        passkeys.linkAnswer = .refused(namesHost: true)
        let model = newModel()
        await model.signUpFinish(email: "a@example.com", code: "1", invite: "CST")
        await model.recoverFinish(email: "a@example.com", code: "1", recovery: "R", keep: false)
        XCTAssertEqual(FakeCloud.requests.filter { $0.hasPrefix("POST") }, [])
    }

    func testALinkedHostSendsTheCode() async {
        FakeCloud["POST /v1/signup/email"] = Canned.ok
        let model = newModel()
        let sent = await model.signUpSendCode(email: "a@example.com", invite: "")
        XCTAssertTrue(sent)
        XCTAssertNil(model.setupProblem)
    }

    func testACancelledPromptCanBeTriedAgainWithoutANewCode() async {
        passkeys.failure = CloudError.cancelled
        let model = newModel()
        await signUp(model)
        XCTAssertNil(model.me)
        passkeys.failure = nil
        await signUp(model)
        XCTAssertEqual(model.me?.email, "a@example.com")
        XCTAssertEqual(FakeCloud.requests.filter { $0 == "POST /v1/signup/verify" }.count, 1)
    }

    // MARK: Recovery codes

    func testCodesStayUntilConfirmedEvenAfterARelaunch() async {
        await signUp(newModel())
        FakeCloud.setSession()
        let relaunched = newModel()
        await relaunched.refreshSession()
        XCTAssertEqual(relaunched.codesToSave, ["AAAA", "BBBB"])

        await relaunched.confirmCodesSaved()
        XCTAssertNil(relaunched.codesToSave)
        XCTAssertNil(store.saved)
    }

    func testCodesGoWithSignOutAndOriginChange() async {
        let model = newModel()
        await signUp(model)
        XCTAssertNotNil(model.codesToSave)
        await model.logout()
        XCTAssertNil(store.saved)

        await signUp(model)
        await model.applyOrigin("https://other.test", persist: false)
        XCTAssertNil(store.saved)
        XCTAssertNil(model.me)
    }

    func testAnotherAccountNeverSeesThem() async {
        store.saved = UnsavedCodes(origin: "https://cloud.test", email: "a@example.com", codes: ["AAAA"])
        let model = await signedIn("b@example.com")
        XCTAssertNil(model.codesToSave)
        XCTAssertNil(store.saved)
    }

    func testMakeNewCodesSignsInAgainWhenTheSessionIsOld() async {
        let model = await signedIn()
        FakeCloud["POST /v1/recovery/codes"] = .json(403, #"{"error":"sign in again","sign_in_again":true}"#)
        FakeCloud["POST /v1/login/start"] = Canned.ceremony
        FakeCloud["POST /v1/login/finish"] = Canned.ok
        await model.makeNewCodes()
        XCTAssertEqual(passkeys.prompts, 1)

        FakeCloud["POST /v1/recovery/codes"] = .json(200, #"{"codes":["CCCC"]}"#)
        await model.makeNewCodes()
        XCTAssertEqual(model.codesToSave, ["CCCC"])
        XCTAssertEqual(store.saved?.codes, ["CCCC"])
    }

    // MARK: Kill switch

    func testTheKillSwitchIsUnknownWhenNothingAnswers() async {
        FakeCloud["GET /v1/approvals"] = Canned.approvals(kill: #"{"on":true,"seq":1}"#)
        let model = await signedIn()
        XCTAssertEqual(model.kill, .on)

        FakeCloud["GET /v1/approvals"] = Canned.broken
        FakeCloud["GET /v1/kill"] = Canned.broken
        await model.refreshPhone()
        XCTAssertEqual(model.kill, .unknown)
        XCTAssertNotNil(model.approvalsError)

        FakeCloud["POST /v1/kill"] = .json(200, #"{"on":true,"seq":2}"#)
        await model.killOn()
        XCTAssertTrue(FakeCloud.requests.contains("POST /v1/kill"))
    }

    func testTheKillSwitchHasASecondSource() async {
        FakeCloud["GET /v1/approvals"] = Canned.broken
        FakeCloud["GET /v1/kill"] = .json(200, #"{"on":true,"seq":1,"next_seq":2,"account":"acc","rp_id":"cloud.test","credentials":[]}"#)
        let model = await signedIn()
        XCTAssertEqual(model.kill, .on)
    }

    func testTheKillSwitchIsDoubtedAfterTheBackground() async {
        let model = await signedIn()
        XCTAssertEqual(model.kill, .off)
        model.doubtPhoneState()
        XCTAssertEqual(model.kill, .checking)
        await model.refresh()
        XCTAssertEqual(model.kill, .off)
    }

    func testTurningAgentsBackOnNeedsAPasskey() async {
        FakeCloud["GET /v1/kill"] = .json(200, #"{"on":true,"seq":1,"next_seq":2,"account":"acc","rp_id":"cloud.test","credentials":["c"]}"#)
        FakeCloud["POST /v1/kill"] = .json(200, #"{"on":false,"seq":2}"#)
        let model = await signedIn()
        passkeys.failure = CloudError.cancelled
        await model.killOff()
        XCTAssertEqual(passkeys.prompts, 1)
        XCTAssertFalse(FakeCloud.requests.contains("POST /v1/kill"))
    }

    // MARK: Session

    func testAnUnreachableCloudIsNotASignOut() async {
        FakeCloud.setSession()
        FakeCloud["GET /v1/me"] = .offline
        let model = newModel()
        XCTAssertEqual(model.sessionCheck, .checking)
        await model.refreshSession()
        guard case .failed = model.sessionCheck else { return XCTFail("\(model.sessionCheck)") }

        FakeCloud["GET /v1/me"] = Canned.me()
        FakeCloud["GET /v1/approvals"] = Canned.approvals()
        await model.refresh()
        XCTAssertEqual(model.me?.email, "a@example.com")
        XCTAssertEqual(model.sessionCheck, .none)
    }

    func testAnEndedSessionGoesToSignIn() async {
        FakeCloud.setSession()
        FakeCloud["GET /v1/me"] = .json(401, #"{"error":"sign in first"}"#)
        let model = newModel()
        await model.refreshSession()
        XCTAssertEqual(model.sessionCheck, .none)
        XCTAssertFalse(model.client.hasSession)
    }

    // MARK: Undo

    func testPicksThatLeftTheListAreDropped() async {
        FakeCloud["GET /v1/undo"] = Canned.undo(["one", "two"])
        let model = await signedIn()
        model.pickedUndo = ["dev/one", "dev/two"]
        FakeCloud["GET /v1/undo"] = Canned.undo(["two"])
        await model.refreshPhone()
        XCTAssertEqual(model.pickedUndo, ["dev/two"])
    }

    func testPuttingNothingBackIsNotASuccess() async {
        let model = await signedIn()
        await model.putBack([])
        XCTAssertTrue(model.toastIsError)
        XCTAssertEqual(passkeys.prompts, 0)
        XCTAssertFalse(FakeCloud.requests.contains("POST /v1/undo"))
    }

    func testAPartlySentRequestSaysWhichLaptopsWereAsked() async {
        FakeCloud["GET /v1/undo"] = .json(200, #"""
        {"files":[
          {"device_id":"d1","device":"Air","offer":"a","file":"a.txt","project":"","agent":"","ts":1,"state":"offered","why":"","news":false,"listed":true},
          {"device_id":"d2","device":"Pro","offer":"b","file":"b.txt","project":"","agent":"","ts":1,"state":"offered","why":"","news":false,"listed":true}
        ],"now":1,"rp_id":"cloud.test","credentials":["c"],"can_approve":true}
        """#)
        FakeCloud["POST /v1/undo"] = Canned.ok
        let model = await signedIn()
        passkeys.failAfter = 1
        passkeys.failure = CloudError.cancelled
        await model.putBack(model.undo!.files)
        XCTAssertTrue(model.toastIsError)
        XCTAssertEqual(model.toast, "Asked Air, but not Pro. The passkey prompt was cancelled.")
        XCTAssertEqual(FakeCloud.requests.filter { $0 == "POST /v1/undo" }.count, 1)
    }

    func testTheKeepDeletedListDropsTheOldest() async throws {
        UserDefaults.standard.removeObject(forKey: "costorah.undoKept")
        defer { UserDefaults.standard.removeObject(forKey: "costorah.undoKept") }
        let model = newModel()
        for i in 0..<502 {
            guard case .json(_, let body) = Canned.undo(["\(i)"]) else { return XCTFail() }
            model.keepDeleted(try JSONDecoder().decode(UndoPayload.self, from: Data(body.utf8)).files)
        }
        XCTAssertEqual(model.keptUndo.count, 500)
        XCTAssertEqual(model.keptUndo.first, "dev/2")
        XCTAssertEqual(newModel().keptUndo.last, "dev/501")
    }

    // MARK: Origin

    func testAnUnusableOriginChangesNothing() async {
        let model = await signedIn()
        let changed = await model.applyOrigin("not an address", persist: false)
        XCTAssertFalse(changed)
        XCTAssertNotNil(model.me)
        XCTAssertFalse(FakeCloud.requests.contains("POST /v1/logout"))
    }

    func testANewOriginBringsItsOwnSignUpMode() async {
        FakeCloud["GET /v1/signup/mode"] = .json(200, #"{"mode":"open"}"#)
        let model = await signedIn()
        await model.loadSignupMode()
        XCTAssertEqual(model.signupMode, "open")
        FakeCloud["GET /v1/signup/mode"] = .json(200, #"{"mode":"invite"}"#)
        await model.applyOrigin("https://other.test", persist: false)
        XCTAssertEqual(model.signupMode, "invite")
        XCTAssertNil(model.me)
        XCTAssertTrue(FakeCloud.requests.contains("POST /v1/logout"))
    }

    func testAnOriginThatDoesNotAnswerIsReportedAndRetried() async {
        FakeCloud["GET /v1/signup/mode"] = .offline
        let model = newModel()
        await model.applyOrigin("https://other.test", persist: false)
        XCTAssertNil(model.signupMode)
        XCTAssertTrue(model.originProblem?.contains("https://other.test") == true)
        FakeCloud["GET /v1/signup/mode"] = .json(200, #"{"mode":"invite"}"#)
        await model.refresh()
        XCTAssertEqual(model.signupMode, "invite")
        XCTAssertNil(model.originProblem)
    }

    // MARK: Messages

    func testOldDataIsMarkedAsOld() async {
        let model = await signedIn()
        FakeCloud["GET /v1/undo"] = .offline
        FakeCloud["GET /v1/me"] = .offline
        await model.refreshPhone()
        await model.refreshAccount()
        XCTAssertNotNil(model.undoError)
        XCTAssertNotNil(model.undoRead)
        XCTAssertNotNil(model.accountError)
        XCTAssertNotNil(model.me)
    }

    func testSignOutSaysWhenTheCloudDidNotHear() async {
        let model = await signedIn()
        FakeCloud["POST /v1/logout"] = .offline
        await model.logout()
        XCTAssertNil(model.me)
        XCTAssertFalse(model.client.hasSession)
        XCTAssertTrue(model.toast?.contains("did not answer") == true)

        FakeCloud["POST /v1/logout"] = Canned.ok
        await model.logout()
        XCTAssertEqual(model.toast, "Signed out.")
    }

    func testARefusedPasskeyIsExplained() async {
        FakeCloud["POST /v1/login/start"] = Canned.ceremony
        let model = newModel()
        passkeys.failure = CloudError.passkeyFailed("why", namesHost: true)
        await model.signIn(email: "a@example.com")
        XCTAssertTrue(model.toast?.contains("apple-app-site-association") == true)

        passkeys.failure = CloudError.passkeyFailed("Something else.", namesHost: false)
        await model.signIn(email: "a@example.com")
        XCTAssertEqual(model.toast, "iOS could not use a passkey. Something else.")
    }

    func testAcceptedCodesAreForgottenWhenThePersonLeaves() async {
        passkeys.failure = CloudError.cancelled
        let model = newModel()
        await signUp(model)
        XCTAssertTrue(model.codeAccepted)
        model.leaveSetup()
        XCTAssertFalse(model.codeAccepted)
        await signUp(model)
        XCTAssertEqual(FakeCloud.requests.filter { $0 == "POST /v1/signup/verify" }.count, 2)
    }

    // MARK: Alerts

    func testSignInAsksForAlertsInPlainLanguage() async {
        push.status = .notDetermined
        let model = await signedIn()
        XCTAssertTrue(model.explainAlerts)
        XCTAssertEqual(push.registered, 0)
    }

    func testAllowingAlertsRegistersAndPostsTheToken() async {
        push.status = .notDetermined
        push.tokenHex = "aabbcc"
        FakeCloud["POST /v1/push/device"] = Canned.ok
        let model = await signedIn()
        await model.allowAlerts()
        XCTAssertFalse(model.explainAlerts)
        XCTAssertEqual(push.askedPermission, 1)
        XCTAssertEqual(push.registered, 1)
        XCTAssertTrue(FakeCloud.requests.contains("POST /v1/push/device"))
        XCTAssertEqual(pushBody("POST /v1/push/device")?["platform"] as? String, "apns")
        XCTAssertEqual(pushBody("POST /v1/push/device")?["token"] as? String, "aabbcc")
    }

    func testAMissingPushRouteIsIgnored() async {
        push.status = .authorized
        push.tokenHex = "aabbcc"
        let model = await signedIn()
        XCTAssertEqual(model.me?.email, "a@example.com")
        XCTAssertNil(model.toast)
        XCTAssertTrue(FakeCloud.requests.contains("POST /v1/push/device"))
        XCTAssertFalse(model.toastIsError)
    }

    func testATokenThatArrivesLaterIsPosted() async {
        push.status = .authorized
        FakeCloud["POST /v1/push/device"] = Canned.ok
        let model = await signedIn()
        await model.start()
        XCTAssertFalse(FakeCloud.requests.contains("POST /v1/push/device"))
        push.arrive("deadbeef")
        // The token handler hops onto a new task.
        for _ in 0..<20 where !FakeCloud.requests.contains("POST /v1/push/device") {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(FakeCloud.requests.contains("POST /v1/push/device"))
        XCTAssertEqual(pushBody("POST /v1/push/device")?["platform"] as? String, "apns")
        XCTAssertEqual(pushBody("POST /v1/push/device")?["token"] as? String, "deadbeef")
    }

    func testSignOutUnregistersTheDevice() async {
        push.status = .authorized
        push.tokenHex = "aabbcc"
        FakeCloud["POST /v1/push/device"] = Canned.ok
        FakeCloud["DELETE /v1/push/device"] = Canned.ok
        let model = await signedIn()
        await model.logout()
        XCTAssertTrue(FakeCloud.requests.contains("DELETE /v1/push/device"))
        XCTAssertEqual(pushBody("DELETE /v1/push/device")?["token"] as? String, "aabbcc")
        XCTAssertNil(model.me)
    }

    func testOpeningANotificationShowsApprovalsAndDoesNotApprove() async {
        let model = await signedIn()
        await model.start()
        model.selectedTab = .account
        push.onOpenApprovals?()
        XCTAssertEqual(model.selectedTab, .approvals)
        XCTAssertFalse(FakeCloud.requests.contains { $0.hasPrefix("POST /v1/approvals/") })
        XCTAssertEqual(passkeys.prompts, 0)
    }

    private func pushBody(_ route: String) -> [String: Any]? {
        guard let raw = FakeCloud.body(of: route), let data = raw.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

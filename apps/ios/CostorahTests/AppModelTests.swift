import XCTest

@MainActor
final class AppModelTests: XCTestCase {
    private var passkeys: FakePasskeys!
    private var store: MemoryCodesStore!

    override func setUp() async throws {
        FakeCloud.reset()
        passkeys = FakePasskeys()
        store = MemoryCodesStore()
    }

    private func newModel() -> AppModel {
        AppModel(client: FakeCloud.client(), passkeys: passkeys, codesStore: store)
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

        model.clearSetupProblem()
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
}

import Foundation
import SwiftUI
import UserNotifications

/// Where this phone stands with a session it holds, until the cloud has said whose it is.
enum SessionCheck: Equatable {
    case none, checking
    case failed(String)
}

@MainActor
final class AppModel: ObservableObject {
    @Published var originText: String
    @Published var me: Me?
    @Published private(set) var sessionCheck: SessionCheck = .none
    @Published var approvals: ApprovalsPayload?
    /// Why the last read of the requests failed. While it is set, `approvals` is old.
    @Published private(set) var approvalsError: String?
    @Published private(set) var approvalsRead: Date?
    @Published private(set) var kill: KillSwitch = .checking
    @Published private(set) var stopping = false
    @Published var undo: UndoPayload?
    @Published private(set) var undoError: String?
    @Published private(set) var undoRead: Date?
    @Published private(set) var accountError: String?
    @Published private(set) var accountRead: Date?
    /// Nil until the cloud has said who may sign up.
    @Published private(set) var signupMode: String?
    /// Why the cloud at the current origin did not answer before sign-in.
    @Published private(set) var originProblem: String?
    @Published var toast: String?
    @Published var toastIsError = false
    @Published var busy = false
    @Published var loading = false
    @Published private var unsavedCodes: UnsavedCodes?
    @Published private(set) var recovery: RecoveryStatus?
    /// Why this phone cannot make a passkey for the cloud, found before any code is asked for.
    @Published private(set) var setupProblem: String?
    /// The cloud took the codes, and only the passkey is missing.
    @Published private(set) var codeAccepted = false
    @Published var undoSkew: Int64 = 0
    /// Oldest first, so that the limit drops the oldest.
    @Published private(set) var keptUndo: [String]
    @Published var pickedUndo: Set<String> = []
    /// Plain-language ask after sign-in, before the system notification prompt.
    @Published var explainAlerts = false
    @Published var selectedTab: MainTab = .approvals

    let passkeys: Passkeys
    let push: Pushing
    private(set) var client: CloudClient
    private let codesStore: UnsavedCodesStore
    private var pollTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    /// Goes up when the account or the origin changes, so an answer for the one before is dropped.
    private var epoch = 0
    /// Goes up with every read of the phone state, so a slow old answer cannot replace a newer one.
    private var phoneRead = 0
    private var ceremony: OpenCeremony? {
        didSet {
            codeAccepted = ceremony != nil
            endCeremonyInTime()
        }
    }
    private var ceremonyTask: Task<Void, Never>?
    private var signingIn = false
    /// Ask for notification permission once per signed-in stretch, after the plain-language alert.
    private var askedAlertsThisSession = false

    init(client: CloudClient? = nil, passkeys: Passkeys? = nil, codesStore: UnsavedCodesStore? = nil, push: Pushing? = nil) {
        let stored = CloudOrigin.allowsCustomOrigin ? CloudOrigin.stored : CloudOrigin.defaultString
        let url = (try? CloudOrigin.normalize(stored)) ?? URL(string: CloudOrigin.defaultString)!
        self.client = client ?? CloudClient(origin: url)
        self.passkeys = passkeys ?? PasskeyClient()
        self.codesStore = codesStore ?? KeychainCodesStore()
        self.push = push ?? SystemPush.shared
        originText = self.client.originString
        keptUndo = UserDefaults.standard.stringArray(forKey: "costorah.undoKept") ?? []
        unsavedCodes = self.codesStore.load()
        if self.client.hasSession { sessionCheck = .checking }
    }

    var originHost: String { client.origin.host ?? "" }

    /// The signed-in account's codes that still need saving. Never another account's.
    var codesToSave: [String]? {
        guard let me, let unsavedCodes, unsavedCodes.belongs(to: me.email, at: client.originString) else { return nil }
        return unsavedCodes.codes
    }

    func start() async {
        startPolling()
        push.onToken = { [weak self] _ in
            Task { await self?.registerPushDevice() }
        }
        push.onOpenApprovals = { [weak self] in
            self?.selectedTab = .approvals
        }
        async let mode: Void = loadSignupMode()
        await refreshSession()
        await mode
    }

    /// What was read before the app went to the background is not known to be true when it comes back.
    func doubtPhoneState() {
        phoneRead += 1
        kill = .checking
    }

    func refresh() async {
        if me != nil {
            await refreshPhone()
        } else if sessionCheck != .none {
            await refreshSession()
        } else if signupMode == nil {
            await loadSignupMode()
        }
    }

    /// False when the address cannot be used. Then nothing changes, and a signed-in person stays signed in.
    @discardableResult
    func applyOrigin(_ raw: String, persist: Bool) async -> Bool {
        let url: URL
        do {
            url = try CloudOrigin.normalize(raw)
        } catch {
            say(error.localizedDescription, error: true)
            return false
        }
        if url != client.origin {
            let old = client.originString
            if client.hasSession {
                let heard = await endSession()
                say(heard ? "Signed out of \(old)." : "Signed out of \(old) on this phone. That cloud did not answer, so it may still list this session.")
            }
            forgetAccount()
            setupProblem = nil
            originProblem = nil
            signupMode = nil
            client.setOrigin(url)
        } else if me != nil {
            say("This app already uses \(client.originString).")
        }
        originText = client.originString
        if persist { CloudOrigin.stored = originText }
        await loadSignupMode()
        return true
    }

    func loadSignupMode() async {
        let asked = client.origin
        do {
            let m: SignupMode = try await client.get("/v1/signup/mode")
            guard asked == client.origin else { return }
            signupMode = m.mode
            originProblem = nil
        } catch {
            guard asked == client.origin, !isCancellation(error) else { return }
            if CloudOrigin.allowsCustomOrigin {
                originProblem = "\(client.originString) does not answer as a Costorah cloud. Check the address and your connection. The app keeps trying. (\(error.localizedDescription))"
            } else {
                originProblem = "Costorah does not answer. Check your connection. The app keeps trying. (\(error.localizedDescription))"
            }
        }
    }

    /// Drops everything that belongs to the signed-in account.
    private func forgetAccount(keepCodes: Bool = false) {
        epoch += 1
        phoneRead += 1
        me = nil
        sessionCheck = .none
        approvals = nil
        approvalsError = nil
        approvalsRead = nil
        kill = .checking
        undo = nil
        undoError = nil
        undoRead = nil
        accountError = nil
        accountRead = nil
        pickedUndo = []
        recovery = nil
        ceremony = nil
        explainAlerts = false
        selectedTab = .approvals
        askedAlertsThisSession = false
        if !keepCodes { dropCodes() }
    }

    /// The cloud no longer accepts this phone's session. Unsaved codes stay in the Keychain for the same account.
    private func sessionEnded() {
        client.clearCookies()
        forgetAccount(keepCodes: true)
        say("Your session has ended. Sign in again.", error: true)
    }

    func refreshSession() async {
        guard !signingIn else { return }
        let asked = epoch
        let hadSession = client.hasSession
        do {
            let answer: Me = try await client.get("/v1/me")
            guard asked == epoch else { return }
            me = answer
            accountRead = Date()
            accountError = nil
            sessionCheck = .none
            if let unsavedCodes, !unsavedCodes.belongs(to: answer.email, at: client.originString) { dropCodes() }
            await refreshPhone()
            await prepareAlerts()
        } catch {
            guard asked == epoch, !isCancellation(error) else { return }
            if (error as? CloudError)?.status == 401 {
                if me != nil || hadSession { sessionEnded() } else { sessionCheck = .none }
            } else if me == nil {
                sessionCheck = client.hasSession ? .failed(error.localizedDescription) : .none
            }
        }
    }

    /// The Account tab's own read, for laptops that come online and passkeys added elsewhere.
    func refreshAccount() async {
        guard me != nil, !signingIn else { return }
        let asked = epoch
        do {
            let answer: Me = try await client.get("/v1/me")
            guard asked == epoch else { return }
            me = answer
            accountRead = Date()
            accountError = nil
        } catch {
            guard asked == epoch, !isCancellation(error) else { return }
            if (error as? CloudError)?.status == 401 { return sessionEnded() }
            accountError = error.localizedDescription
        }
        await loadRecovery()
    }

    func refreshPhone() async {
        guard me != nil, !signingIn else { return }
        phoneRead += 1
        let read = phoneRead
        do {
            let answer: ApprovalsPayload = try await client.get("/v1/approvals")
            guard read == phoneRead else { return }
            approvals = answer
            approvalsRead = Date()
            approvalsError = nil
            kill = KillSwitch(on: answer.kill?.on == true)
        } catch {
            guard read == phoneRead, !isCancellation(error) else { return }
            if (error as? CloudError)?.status == 401 { return sessionEnded() }
            approvalsError = error.localizedDescription
            let state: KillState? = try? await client.get("/v1/kill")
            guard read == phoneRead else { return }
            kill = state.map { KillSwitch(on: $0.on) } ?? .unknown
        }
        do {
            let answer: UndoPayload = try await client.get("/v1/undo")
            guard read == phoneRead else { return }
            undo = answer
            undoRead = Date()
            undoError = nil
            undoSkew = answer.now - Int64(Date().timeIntervalSince1970)
            pickedUndo.formIntersection(answer.files.filter(\.isFree).map(\.key))
        } catch {
            guard read == phoneRead, !isCancellation(error) else { return }
            if (error as? CloudError)?.status == 401 { return sessionEnded() }
            undoError = error.localizedDescription
        }
    }

    private func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    func signIn(email: String) async {
        await run {
            try await passkeyLogin(email: email)
            await refreshSession()
            if me != nil { say("Signed in.") }
        }
    }

    /// True once the code is on its way.
    func signUpSendCode(email: String, invite: String) async -> Bool {
        var sent = false
        await run {
            guard await canMakePasskey(otherwise: "No code was sent and your invite was not used. You can create the account in Safari at \(client.originString).") else { return }
            var body: [String: Any] = ["email": email]
            if !invite.trimmingCharacters(in: .whitespaces).isEmpty { body["invite"] = invite.trimmingCharacters(in: .whitespaces) }
            try await client.postOK("/v1/signup/email", json: body)
            ceremony = nil
            sent = true
            say("We sent a 6-digit code to \(email).")
        }
        return sent
    }

    func signUpFinish(email: String, code: String, invite: String) async {
        await run {
            let start = try await openCeremony(.signUp, email: email) {
                guard await canMakePasskey(otherwise: "Your code and your invite were not used. You can create the account in Safari at \(client.originString).") else { return nil }
                var body: [String: Any] = ["email": email, "code": code]
                if !invite.trimmingCharacters(in: .whitespaces).isEmpty { body["invite"] = invite.trimmingCharacters(in: .whitespaces) }
                return try await client.post("/v1/signup/verify", json: body)
            }
            guard let start else { return }
            let cred = try await passkeys.register(options: start.options.publicKey)
            ceremony = nil
            let finish: SignupFinish = try await client.post("/v1/signup/finish", json: [
                "ceremony": start.ceremony,
                "credential": cred,
                "name": "iPhone",
            ])
            epoch += 1
            keepCodes(finish.recovery_codes ?? [], email: finish.email ?? email)
            await refreshSession()
            say("Account created.")
        }
    }

    func recoverSend(email: String) async {
        await run {
            guard await canMakePasskey(otherwise: "No code was sent. You can recover the account in Safari at \(client.originString).") else { return }
            try await client.postOK("/v1/recover/start", json: ["email": email])
            ceremony = nil
            say("If this address has an account with recovery codes left, a code is on its way.")
        }
    }

    func recoverFinish(email: String, code: String, recovery: String, keep: Bool) async {
        await run {
            let start = try await openCeremony(.recovery, email: email) {
                guard await canMakePasskey(otherwise: "Your codes were not used. You can recover the account in Safari at \(client.originString).") else { return nil }
                return try await client.post("/v1/recover/verify", json: [
                    "email": email, "code": code, "recovery_code": recovery,
                ])
            }
            guard let start else { return }
            let cred = try await passkeys.register(options: start.options.publicKey)
            ceremony = nil
            let done: RecoverFinish = try await client.post("/v1/recover/finish", json: [
                "ceremony": start.ceremony,
                "credential": cred,
                "name": "iPhone",
                "keep_passkeys": keep,
            ])
            epoch += 1
            await refreshSession()
            let left = done.codes_left.map { " \($0) recovery codes are left." } ?? ""
            say("You are back in with a new passkey.\(left) Confirm it on each laptop with aineb-agent approvers.")
        }
    }

    /// Leaves sign-up or recovery, so nothing from it carries over to the next try.
    func leaveSetup() {
        setupProblem = nil
        ceremony = nil
    }

    /// The accepted codes are spent, so when the time is up the person needs a new one.
    private func endCeremonyInTime() {
        ceremonyTask?.cancel()
        guard let until = ceremony?.until else { return }
        ceremonyTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, until.timeIntervalSinceNow) * 1_000_000_000))
            while !Task.isCancelled, self?.busy == true { try? await Task.sleep(nanoseconds: 500_000_000) }
            guard !Task.isCancelled, let self else { return }
            self.ceremony = nil
            self.say("The passkey was not made in time, so your code no longer works. Ask for a new one.", error: true)
        }
    }

    /// Sign-up and recovery use up a code before the passkey is made, so they start only where iOS can finish them.
    private func canMakePasskey(otherwise consequence: String) async -> Bool {
        setupProblem = nil
        let asked = epoch
        let link = await passkeys.link(to: originHost)
        var file = AssociationFile.unreadable
        if link != .linked { file = await client.associationFile(bundleId: Bundle.main.bundleIdentifier ?? "") }
        guard asked == epoch else { return false }
        guard let problem = passkeyProblem(link: link, file: file, host: originHost) else { return true }
        setupProblem = problem + " " + consequence
        return false
    }

    /// The step after the codes were accepted. The cloud keeps it for five minutes, so a cancelled or failed passkey
    /// prompt can be tried again without a new code.
    private func openCeremony(_ kind: OpenCeremony.Kind, email: String, _ verify: () async throws -> CeremonyStart?) async throws -> CeremonyStart? {
        if let open = ceremony, open.kind == kind, open.email == email, Date() < open.until { return open.start }
        ceremony = nil
        guard let start = try await verify() else { return nil }
        ceremony = OpenCeremony(kind: kind, email: email, start: start, until: Date().addingTimeInterval(OpenCeremony.lifetime))
        return start
    }

    // MARK: - Recovery codes

    private func keepCodes(_ codes: [String], email: String) {
        guard !codes.isEmpty else { return }
        let new = UnsavedCodes(origin: client.originString, email: email, codes: codes)
        unsavedCodes = new
        codesStore.save(new)
    }

    private func dropCodes() {
        unsavedCodes = nil
        codesStore.clear()
    }

    func confirmCodesSaved() async {
        dropCodes()
        await loadRecovery()
    }

    func loadRecovery() async {
        guard me != nil else { return }
        let asked = epoch
        let answer: RecoveryStatus? = try? await client.get("/v1/recovery")
        if asked == epoch, let answer { recovery = answer }
    }

    func makeNewCodes() async {
        await run {
            guard let email = me?.email else { return }
            try await withFreshSession {
                let new: NewCodes = try await client.post("/v1/recovery/codes", json: [:] as [String: Any])
                keepCodes(new.codes, email: email)
            }
        }
    }

    func addPasskey() async {
        await run {
            try await withFreshSession {
                let start: CeremonyStart = try await client.post("/v1/passkeys/start", json: [:] as [String: Any])
                let cred: [String: Any]
                do {
                    cred = try await passkeys.register(options: start.options.publicKey)
                } catch CloudError.alreadyHasPasskey {
                    throw CloudError.message("This phone already has a passkey for this account, so there is nothing to add.")
                }
                let _: AddKeyFinish = try await client.post("/v1/passkeys/finish", json: [
                    "ceremony": start.ceremony,
                    "credential": cred,
                    "name": "iPhone",
                ])
            }
            await refreshSession()
            say("Passkey added. Confirm it on each laptop with aineb-agent approvers.")
        }
    }

    func removePasskey(_ p: PasskeyInfo) async {
        await run {
            try await withFreshSession {
                try await client.deleteOK("/v1/passkeys/\(p.cred_id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? p.cred_id)")
            }
            await refreshSession()
            say("Passkey removed.")
        }
    }

    func logout() async {
        let heard = await endSession()
        say(heard ? "Signed out." : "Signed out on this phone. The cloud did not answer, so it may still list this session.")
    }

    /// Always signs this phone out. True when the cloud ended the session too.
    private func endSession() async -> Bool {
        await unregisterPushDevice()
        var heard = true
        do {
            try await client.postOK("/v1/logout")
        } catch {
            heard = (error as? CloudError)?.status == 401
        }
        client.clearCookies()
        forgetAccount()
        return heard
    }

    /// After a signed-in session is confirmed: ask in plain language, then register.
    func prepareAlerts() async {
        guard me != nil else { return }
        switch await push.authorizationStatus() {
        case .notDetermined:
            if !askedAlertsThisSession {
                askedAlertsThisSession = true
                explainAlerts = true
            }
        case .authorized, .provisional, .ephemeral:
            push.registerForRemoteNotifications()
            await registerPushDevice()
        default:
            break
        }
    }

    func allowAlerts() async {
        explainAlerts = false
        let granted = await push.requestPermission()
        guard granted else { return }
        push.registerForRemoteNotifications()
        await registerPushDevice()
    }

    func skipAlerts() {
        explainAlerts = false
    }

    /// POST the APNs token. A cloud that does not have this route yet answers 404; the app keeps polling.
    func registerPushDevice() async {
        guard me != nil, let token = push.tokenHex, !token.isEmpty else { return }
        do {
            try await client.postOK("/v1/push/device", json: ["platform": "apns", "token": token])
        } catch {
            if (error as? CloudError)?.status == 404 { return }
        }
    }

    private func unregisterPushDevice() async {
        guard let token = push.tokenHex, !token.isEmpty else { return }
        do {
            try await client.deleteOK("/v1/push/device", json: ["token": token])
        } catch {
            // 404, offline, or an ended session: this phone still signs out.
        }
    }

    func answer(_ request: Approval, decision: String) async {
        await run {
            var body: [String: Any] = ["decision": decision]
            if decision == "approve" {
                guard let approvals else { throw CloudError.message("Approvals are not loaded yet.") }
                let ch = Challenge.approval(device: request.device_id, request: request.id, actionHash: request.action_hash, decision: "approve")
                let assertion = try await passkeys.assert(challenge: ch, rpId: approvals.rp_id, credentialIds: approvals.credentials)
                body["assertion"] = [
                    "cred_id": assertion.cred_id,
                    "authenticator_data": assertion.authenticator_data,
                    "client_data_json": assertion.client_data_json,
                    "signature": assertion.signature,
                ]
            }
            try await client.postOK("/v1/approvals/\(request.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? request.id)", json: body)
            say(decision == "approve" ? "Approved. The agent goes ahead." : "Denied. The agent was told no.")
            await refreshPhone()
        }
    }

    func keepDeleted(_ files: [UndoFile]) {
        let new = files.map(\.key).filter { !keptUndo.contains($0) }
        keptUndo = Array((keptUndo + new).suffix(500))
        UserDefaults.standard.set(keptUndo, forKey: "costorah.undoKept")
    }

    func putBack(_ files: [UndoFile]) async {
        await run {
            guard let undo else { throw CloudError.message("The undo list is not loaded yet.") }
            guard !files.isEmpty else { throw CloudError.message("Those files are no longer on the list, so nothing was asked for.") }
            let laptops = Dictionary(grouping: files, by: \.device_id).sorted { $0.value[0].device < $1.value[0].device }
            var asked: [String] = []
            for (device, group) in laptops {
                let offers = group.map(\.offer)
                let askedAt = Int64(Date().timeIntervalSince1970) + undoSkew
                let ch = Challenge.undo(device: device, askedAt: askedAt, offers: offers)
                do {
                    let assertion = try await passkeys.assert(challenge: ch, rpId: undo.rp_id, credentialIds: undo.credentials)
                    try await client.postOK("/v1/undo", json: [
                        "device_id": device,
                        "offers": offers.sorted(),
                        "asked_at": askedAt,
                        "assertion": [
                            "cred_id": assertion.cred_id,
                            "authenticator_data": assertion.authenticator_data,
                            "client_data_json": assertion.client_data_json,
                            "signature": assertion.signature,
                        ],
                    ])
                } catch where !asked.isEmpty {
                    let missed = laptops.dropFirst(asked.count).map { $0.value[0].device }.joined(separator: ", ")
                    say("Asked \(asked.joined(separator: ", ")), but not \(missed). \(error.localizedDescription)", error: true)
                    return await refreshPhone()
                }
                asked.append(group[0].device)
                for o in offers { pickedUndo.remove(device + "/" + o) }
            }
            say("Asked \(asked.joined(separator: ", ")) to put the files back.")
            await refreshPhone()
        }
    }

    /// Stopping must work whatever else is going on, so it does not wait for another request the way `run` does.
    func killOn() async {
        guard !stopping else { return }
        stopping = true
        defer { stopping = false }
        do {
            let answer: KillBrief = try await client.post("/v1/kill", json: ["on": true])
            phoneRead += 1
            kill = KillSwitch(on: answer.on)
            say("Stopping agents on all your laptops.")
            await refreshPhone()
        } catch {
            if let status = (error as? CloudError)?.status, (400..<500).contains(status) {
                say("Agents were not stopped: \(error.localizedDescription)", error: true)
            } else {
                say("The cloud did not confirm, so agents may still be running. Try again. (\(error.localizedDescription))", error: true)
            }
            await refreshPhone()
        }
    }

    func killOff() async {
        await run {
            let k: KillState = try await client.get("/v1/kill")
            let ch = Challenge.killOff(account: k.account, seq: k.next_seq)
            let assertion = try await passkeys.assert(challenge: ch, rpId: k.rp_id, credentialIds: k.credentials)
            try await client.postOK("/v1/kill", json: [
                "on": false,
                "assertion": [
                    "cred_id": assertion.cred_id,
                    "authenticator_data": assertion.authenticator_data,
                    "client_data_json": assertion.client_data_json,
                    "signature": assertion.signature,
                ],
            ])
            say("Agents may run again on all your laptops.")
            await refreshPhone()
        }
    }

    func say(_ text: String, error: Bool = false) {
        toast = text
        toastIsError = error
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: error ? 9_000_000_000 : 5_000_000_000)
            if !Task.isCancelled { toast = nil }
        }
    }

    private func passkeyLogin(email: String) async throws {
        let start: CeremonyStart = try await client.post("/v1/login/start", json: ["email": email])
        let cred = try await passkeys.authenticate(options: start.options.publicKey)
        // The new session replaces the old one, so a read still using the old one would look like a sign-out.
        epoch += 1
        phoneRead += 1
        signingIn = true
        defer { signingIn = false }
        let _: LoginFinish = try await client.post("/v1/login/finish", json: [
            "ceremony": start.ceremony,
            "credential": cred,
        ])
    }

    private func withFreshSession(_ work: () async throws -> Void) async throws {
        do {
            try await work()
        } catch let err as CloudError where err.signInAgain {
            guard let email = me?.email else { throw err }
            try await passkeyLogin(email: email)
            try await work()
        }
    }

    private func run(_ work: () async throws -> Void) async {
        busy = true
        toast = nil
        defer { busy = false }
        do {
            try await work()
        } catch CloudError.passkeyFailed(let why, let namesHost) {
            let link = namesHost ? .refused(namesHost: true) : await passkeys.link(to: originHost)
            let file = link == .linked ? .unreadable : await client.associationFile(bundleId: Bundle.main.bundleIdentifier ?? "")
            say(passkeyProblem(link: link, file: file, host: originHost) ?? CloudError.passkeyFailed(why, namesHost: false).localizedDescription, error: true)
        } catch {
            say(error.localizedDescription, error: true)
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await self?.refresh()
            }
        }
    }
}

enum MainTab: Hashable {
    case approvals, undo, stop, account
}

private struct LoginFinish: Decodable { var ok: Bool?; var email: String? }
private struct SignupFinish: Decodable { var ok: Bool?; var email: String?; var recovery_codes: [String]? }
private struct RecoverFinish: Decodable { var ok: Bool?; var codes_left: Int? }
private struct NewCodes: Decodable { var codes: [String] }

private struct OpenCeremony {
    enum Kind { case signUp, recovery }

    /// A little under the cloud's `CEREMONY_SECS`.
    static let lifetime: TimeInterval = 4.5 * 60

    var kind: Kind
    var email: String
    var start: CeremonyStart
    var until: Date
}
private struct AddKeyFinish: Decodable { var ok: Bool?; var cred_id: String? }

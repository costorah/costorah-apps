import Foundation
import SwiftUI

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
    @Published private(set) var kill: KillSwitch = .checking
    @Published private(set) var stopping = false
    @Published var undo: UndoPayload?
    @Published var signupMode: String = "open"
    @Published var toast: String?
    @Published var toastIsError = false
    @Published var busy = false
    @Published var loading = false
    @Published private var unsavedCodes: UnsavedCodes?
    @Published private(set) var recovery: RecoveryStatus?
    /// Why this phone cannot make a passkey for the cloud, found before any code is asked for.
    @Published private(set) var setupProblem: String?
    @Published var undoSkew: Int64 = 0
    @Published var keptUndo: Set<String>
    @Published var pickedUndo: Set<String> = []

    let passkeys: Passkeys
    private(set) var client: CloudClient
    private let codesStore: UnsavedCodesStore
    private var pollTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    /// Goes up when the account or the origin changes, so an answer for the one before is dropped.
    private var epoch = 0
    /// Goes up with every read of the phone state, so a slow old answer cannot replace a newer one.
    private var phoneRead = 0
    private var ceremony: OpenCeremony?
    private var signingIn = false

    init(client: CloudClient? = nil, passkeys: Passkeys? = nil, codesStore: UnsavedCodesStore? = nil) {
        let stored = CloudOrigin.stored
        let url = (try? CloudOrigin.normalize(stored)) ?? URL(string: CloudOrigin.defaultString)!
        self.client = client ?? CloudClient(origin: url)
        self.passkeys = passkeys ?? PasskeyClient()
        self.codesStore = codesStore ?? KeychainCodesStore()
        originText = self.client.originString
        if let data = UserDefaults.standard.array(forKey: "costorah.undoKept") as? [String] {
            keptUndo = Set(data)
        } else {
            keptUndo = []
        }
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
        }
    }

    func applyOrigin(_ raw: String, persist: Bool) async {
        do {
            let url = try CloudOrigin.normalize(raw)
            if url != client.origin {
                client.clearCookies()
                forgetAccount()
                setupProblem = nil
            }
            client.setOrigin(url)
            originText = client.originString
            if persist { CloudOrigin.stored = originText }
        } catch {
            say(error.localizedDescription, error: true)
        }
    }

    func loadSignupMode() async {
        do {
            let m: SignupMode = try await client.get("/v1/signup/mode")
            signupMode = m.mode
        } catch {
            signupMode = "open"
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
        kill = .checking
        undo = nil
        pickedUndo = []
        recovery = nil
        ceremony = nil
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
            sessionCheck = .none
            if let unsavedCodes, !unsavedCodes.belongs(to: answer.email, at: client.originString) { dropCodes() }
            await refreshPhone()
        } catch {
            guard asked == epoch, !isCancellation(error) else { return }
            if (error as? CloudError)?.status == 401 {
                if me != nil || hadSession { sessionEnded() } else { sessionCheck = .none }
            } else if me == nil {
                sessionCheck = client.hasSession ? .failed(error.localizedDescription) : .none
            }
        }
    }

    func refreshPhone() async {
        guard me != nil, !signingIn else { return }
        phoneRead += 1
        let read = phoneRead
        do {
            let answer: ApprovalsPayload = try await client.get("/v1/approvals")
            guard read == phoneRead else { return }
            approvals = answer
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
            undoSkew = answer.now - Int64(Date().timeIntervalSince1970)
            pickedUndo.formIntersection(answer.files.filter(\.isFree).map(\.key))
        } catch {}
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

    func clearSetupProblem() { setupProblem = nil }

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
                let cred = try await passkeys.register(options: start.options.publicKey)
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
        do { try await client.postOK("/v1/logout") } catch {}
        client.clearCookies()
        forgetAccount()
        say("Signed out.")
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
        for f in files { keptUndo.insert(f.key) }
        let trimmed = Array(keptUndo).suffix(500)
        keptUndo = Set(trimmed)
        UserDefaults.standard.set(Array(keptUndo), forKey: "costorah.undoKept")
    }

    func putBack(_ files: [UndoFile]) async {
        await run {
            guard let undo else { throw CloudError.message("The undo list is not loaded yet.") }
            guard !files.isEmpty else { throw CloudError.message("Those files are no longer on the list, so nothing was asked for.") }
            var byDevice: [String: [String]] = [:]
            for f in files { byDevice[f.device_id, default: []].append(f.offer) }
            for (device, offers) in byDevice {
                let askedAt = Int64(Date().timeIntervalSince1970) + undoSkew
                let ch = Challenge.undo(device: device, askedAt: askedAt, offers: offers)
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
                for o in offers { pickedUndo.remove(device + "/" + o) }
            }
            say("Asked the laptop to put the files back.")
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
        defer { busy = false }
        do {
            try await work()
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

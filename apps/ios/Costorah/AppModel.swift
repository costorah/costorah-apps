import Foundation
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published var originText: String
    @Published var me: Me?
    @Published var approvals: ApprovalsPayload?
    @Published var undo: UndoPayload?
    @Published var signupMode: String = "open"
    @Published var toast: String?
    @Published var toastIsError = false
    @Published var busy = false
    @Published var loading = false
    @Published var recoveryCodes: [String] = []
    @Published var undoSkew: Int64 = 0
    @Published var keptUndo: Set<String>
    @Published var pickedUndo: Set<String> = []

    let passkeys = PasskeyClient()
    private(set) var client: CloudClient
    private var pollTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    init() {
        let stored = CloudOrigin.stored
        originText = stored
        let url = (try? CloudOrigin.normalize(stored)) ?? URL(string: CloudOrigin.defaultString)!
        client = CloudClient(origin: url)
        if let data = UserDefaults.standard.array(forKey: "costorah.undoKept") as? [String] {
            keptUndo = Set(data)
        } else {
            keptUndo = []
        }
    }

    var originHost: String { client.origin.host ?? "" }

    func start() async {
        await applyOrigin(originText, persist: false)
        await refreshSession()
        await loadSignupMode()
        startPolling()
    }

    func applyOrigin(_ raw: String, persist: Bool) async {
        do {
            let url = try CloudOrigin.normalize(raw)
            if url != client.origin {
                client.clearCookies()
                me = nil
                approvals = nil
                undo = nil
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

    func refreshSession() async {
        do {
            me = try await client.get("/v1/me")
            await refreshPhone()
        } catch {
            if (error as? CloudError)?.status == 401 {
                me = nil
                approvals = nil
                undo = nil
            } else if me == nil {
                // stay signed out; origin may be unreachable
            }
        }
    }

    func refreshPhone() async {
        guard me != nil else { return }
        do {
            approvals = try await client.get("/v1/approvals")
        } catch {
            if (error as? CloudError)?.status == 401 { me = nil }
        }
        do {
            let u: UndoPayload = try await client.get("/v1/undo")
            undo = u
            undoSkew = u.now - Int64(Date().timeIntervalSince1970)
        } catch {}
    }

    func signIn(email: String) async {
        await run {
            try await passkeyLogin(email: email)
            await refreshSession()
            say("Signed in.")
        }
    }

    func signUpSendCode(email: String, invite: String) async {
        await run {
            var body: [String: Any] = ["email": email]
            if !invite.trimmingCharacters(in: .whitespaces).isEmpty { body["invite"] = invite.trimmingCharacters(in: .whitespaces) }
            try await client.postOK("/v1/signup/email", json: body)
            say("We sent a 6-digit code to \(email).")
        }
    }

    func signUpFinish(email: String, code: String, invite: String) async {
        await run {
            var body: [String: Any] = ["email": email, "code": code]
            if !invite.trimmingCharacters(in: .whitespaces).isEmpty { body["invite"] = invite.trimmingCharacters(in: .whitespaces) }
            let start: CeremonyStart = try await client.post("/v1/signup/verify", json: body)
            let cred = try await passkeys.register(options: start.options.publicKey)
            let finish: SignupFinish = try await client.post("/v1/signup/finish", json: [
                "ceremony": start.ceremony,
                "credential": cred,
                "name": "iPhone",
            ])
            recoveryCodes = finish.recovery_codes ?? []
            await refreshSession()
            say("Account created.")
        }
    }

    func recoverSend(email: String) async {
        await run {
            try await client.postOK("/v1/recover/start", json: ["email": email])
            say("If this address has an account with recovery codes left, a code is on its way.")
        }
    }

    func recoverFinish(email: String, code: String, recovery: String, keep: Bool) async {
        await run {
            let start: CeremonyStart = try await client.post("/v1/recover/verify", json: [
                "email": email, "code": code, "recovery_code": recovery,
            ])
            let cred = try await passkeys.register(options: start.options.publicKey)
            let _: RecoverFinish = try await client.post("/v1/recover/finish", json: [
                "ceremony": start.ceremony,
                "credential": cred,
                "name": "iPhone",
                "keep_passkeys": keep,
            ])
            await refreshSession()
            say("You are back in with a new passkey. Confirm it on each laptop with aineb-agent approvers.")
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
        me = nil
        approvals = nil
        undo = nil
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

    func killOn() async {
        await run {
            try await client.postOK("/v1/kill", json: ["on": true])
            say("Stopping agents on all your laptops.")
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
                await self?.refreshPhone()
            }
        }
    }
}

private struct LoginFinish: Decodable { var ok: Bool?; var email: String? }
private struct SignupFinish: Decodable { var ok: Bool?; var email: String?; var recovery_codes: [String]? }
private struct RecoverFinish: Decodable { var ok: Bool? }
private struct AddKeyFinish: Decodable { var ok: Bool?; var cred_id: String? }

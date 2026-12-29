import AuthenticationServices
import Foundation
import UIKit

@MainActor
protocol Passkeys {
    func register(options: PublicKeyInner) async throws -> [String: Any]
    func authenticate(options: PublicKeyInner) async throws -> [String: Any]
    func assert(challenge: Data, rpId: String, credentialIds: [String]) async throws -> AssertionBody
    func link(to host: String) async -> PasskeyLink
}

/// Native WebAuthn against the current cloud. iOS only completes this when the
/// relying party host publishes an apple-app-site-association file that names
/// this app, and the app is signed with the matching associated domain.
@MainActor
final class PasskeyClient: NSObject, Passkeys, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<ASAuthorization, Error>?
    private var controller: ASAuthorizationController?

    func register(options: PublicKeyInner) async throws -> [String: Any] {
        guard let challenge = B64URL.decode(options.challenge) else {
            throw CloudError.message("The server sent a passkey challenge this app could not read.")
        }
        let rpId = options.rp?.id ?? options.rpId ?? ""
        guard !rpId.isEmpty else { throw CloudError.message("The server did not name a passkey relying party.") }
        guard let userId = options.user.flatMap({ B64URL.decode($0.id) }) else {
            throw CloudError.message("The server did not send a passkey user id.")
        }
        let name = options.user?.name ?? options.user?.displayName ?? "Costorah"
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: rpId)
        let request = provider.createCredentialRegistrationRequest(challenge: challenge, name: name, userID: userId)
        request.displayName = options.user?.displayName ?? name
        request.userVerificationPreference = .required
        if #available(iOS 17.4, *), let exclude = options.excludeCredentials {
            request.excludedCredentials = exclude.compactMap { desc in
                guard let id = B64URL.decode(desc.id) else { return nil }
                return ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: id)
            }
        }
        let auth = try await prompt(request)
        guard let cred = auth.credential as? ASAuthorizationPlatformPublicKeyCredentialRegistration else {
            throw CloudError.message("The passkey registration did not return a platform credential.")
        }
        guard let attestation = cred.rawAttestationObject else {
            throw CloudError.message("The passkey did not return an attestation object.")
        }
        let credId = B64URL.encode(cred.credentialID)
        return [
            "id": credId,
            "rawId": credId,
            "type": "public-key",
            "response": [
                "attestationObject": B64URL.encode(attestation),
                "clientDataJSON": B64URL.encode(cred.rawClientDataJSON),
                "transports": ["internal"],
            ],
            "extensions": [:] as [String: Any],
        ]
    }

    /// Sign-in uses the login ceremony options (`options.publicKey` from `/v1/login/start`).
    func authenticate(options: PublicKeyInner) async throws -> [String: Any] {
        guard let challenge = B64URL.decode(options.challenge) else {
            throw CloudError.message("The server sent a passkey challenge this app could not read.")
        }
        let rpId = options.rpId ?? options.rp?.id ?? ""
        let allowed = (options.allowCredentials ?? []).map(\.id)
        let assertion = try await assert(challenge: challenge, rpId: rpId, credentialIds: allowed)
        return [
            "id": assertion.cred_id,
            "rawId": assertion.cred_id,
            "type": "public-key",
            "response": [
                "authenticatorData": assertion.authenticator_data,
                "clientDataJSON": assertion.client_data_json,
                "signature": assertion.signature,
                "userHandle": NSNull(),
            ],
            "extensions": [:] as [String: Any],
        ]
    }

    /// Approval, undo, and kill-off use the compact assertion the laptop verifies.
    func assert(challenge: Data, rpId: String, credentialIds: [String]) async throws -> AssertionBody {
        guard !rpId.isEmpty else { throw CloudError.message("The server did not name a passkey relying party.") }
        let platform = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: rpId)
        let request = platform.createCredentialAssertionRequest(challenge: challenge)
        request.userVerificationPreference = .required
        if !credentialIds.isEmpty {
            request.allowedCredentials = credentialIds.compactMap { id in
                guard let data = B64URL.decode(id) else { return nil }
                return ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: data)
            }
        }
        let auth = try await prompt(request)
        guard let cred = auth.credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion else {
            throw CloudError.message("The passkey assertion did not return a platform credential.")
        }
        return AssertionBody(
            cred_id: B64URL.encode(cred.credentialID),
            authenticator_data: B64URL.encode(cred.rawAuthenticatorData),
            client_data_json: B64URL.encode(cred.rawClientDataJSON),
            signature: B64URL.encode(cred.signature)
        )
    }

    /// Asks iOS, without showing anything, whether this app may use passkeys for `host`. The request names a passkey
    /// that does not exist: a linked host answers "no credentials", any other host is refused before that.
    ///
    /// iOS also refuses for a moment while it fetches a host's file for the first time, so a refusal counts only
    /// once it has lasted a few seconds.
    func link(to host: String) async -> PasskeyLink {
        var refusal = PasskeyLink.linked
        for pause in [0, 1, 2, 3] as [UInt64] {
            if pause > 0 { try? await Task.sleep(nanoseconds: pause * 1_000_000_000) }
            refusal = await askOnce(host)
            if refusal == .linked { return .linked }
        }
        return refusal
    }

    private func askOnce(_ host: String) async -> PasskeyLink {
        let platform = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: host)
        let request = platform.createCredentialAssertionRequest(challenge: Self.random32())
        request.allowedCredentials = [ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: Self.random32())]
        do {
            _ = try await perform(request, options: .preferImmediatelyAvailableCredentials)
            return .linked
        } catch {
            let ns = error as NSError
            guard ns.domain == ASAuthorizationError.errorDomain, ns.code == ASAuthorizationError.failed.rawValue else { return .linked }
            return .refused(namesHost: (ns.localizedFailureReason ?? "").contains(host))
        }
    }

    private static func random32() -> Data {
        Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
    }

    private func prompt(_ request: ASAuthorizationRequest) async throws -> ASAuthorization {
        do {
            return try await perform(request, options: [])
        } catch {
            let ns = error as NSError
            if ns.domain == ASAuthorizationError.errorDomain, ns.code == ASAuthorizationError.canceled.rawValue {
                throw CloudError.cancelled
            }
            throw CloudError.message(passkeyFailure(error))
        }
    }

    private func perform(_ request: ASAuthorizationRequest, options: ASAuthorizationController.RequestOptions) async throws -> ASAuthorization {
        try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            let controller = ASAuthorizationController(authorizationRequests: [request])
            controller.delegate = self
            controller.presentationContextProvider = self
            self.controller = controller
            controller.performRequests(options: options)
        }
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) {
            return window
        }
        return scenes.flatMap(\.windows).first ?? ASPresentationAnchor()
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        continuation?.resume(returning: authorization)
        continuation = nil
        self.controller = nil
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
        self.controller = nil
    }

    private func passkeyFailure(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == ASAuthorizationError.errorDomain {
            return "Passkey failed (\(ns.code)): \(error.localizedDescription). Native passkeys need associated domains and an apple-app-site-association file on the cloud host. See the iOS README."
        }
        return error.localizedDescription
    }
}

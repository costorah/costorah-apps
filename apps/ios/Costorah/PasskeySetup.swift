import Foundation

/// What iOS says when this app asks to use passkeys for a host.
enum PasskeyLink: Equatable {
    case linked
    /// iOS refuses. `namesHost`: its reason is about this host, so the link itself is missing.
    case refused(namesHost: Bool)
}

/// The host's `apple-app-site-association` file, which names the apps that may use its passkeys.
enum AssociationFile: Equatable {
    case missing
    case otherApps
    case namesThisApp
    case unreadable

    static let path = "/.well-known/apple-app-site-association"

    static func read(status: Int?, body: Data, bundleId: String) -> AssociationFile {
        guard let status else { return .unreadable }
        if status == 404 || status == 410 { return .missing }
        guard (200..<300).contains(status) else { return .unreadable }
        let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let apps = (json?["webcredentials"] as? [String: Any])?["apps"] as? [String] ?? []
        return apps.contains { $0.hasSuffix("." + bundleId) } ? .namesThisApp : .otherApps
    }
}

/// Why a passkey cannot be made here, or nil when nothing stands in the way.
///
/// iOS decides, not the file: devices read Apple's copy, which can be older or newer than the host's own. The file
/// only explains a refusal, and settles one that iOS did not put down to this host.
func passkeyProblem(link: PasskeyLink, file: AssociationFile, host: String) -> String? {
    guard case .refused(let namesHost) = link else { return nil }
    switch file {
    case .missing:
        return "\(host) is not set up for passkeys in this app yet. It does not publish the apple-app-site-association file that iOS checks."
    case .otherApps:
        return "\(host) is not set up for passkeys in this app yet. Its apple-app-site-association file does not name this app."
    case .namesThisApp, .unreadable:
        guard namesHost else { return nil }
        return "iOS has not linked this app to \(host), so it cannot make a passkey there. If \(host) was set up just now, wait a minute and try again. A cloud of your own also needs a build of this app that names it."
    }
}

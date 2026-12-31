import Foundation

enum CloudOrigin {
    static let defaultString = "https://app.costorah.com"
    static let defaultsKey = "costorah.cloudOrigin"

    /// Debug builds may keep a developer-chosen origin. Release builds always use the default cloud.
    static var allowsCustomOrigin: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    static var stored: String {
        get {
            #if DEBUG
            let v = UserDefaults.standard.string(forKey: defaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (v?.isEmpty == false) ? v! : defaultString
            #else
            defaultString
            #endif
        }
        set {
            #if DEBUG
            UserDefaults.standard.set(newValue, forKey: defaultsKey)
            #endif
        }
    }

    /// Accepts `https://host`, `https://host:port`, or `http://localhost[:port]`. Strips a trailing slash and any path.
    static func normalize(_ raw: String) throws -> URL {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix("/") { s.removeLast() }
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty else {
            throw CloudError.message("Enter a cloud origin such as https://app.costorah.com")
        }
        if scheme != "https" && !(scheme == "http" && isLocal(host)) {
            throw CloudError.message("Use https, or http only for localhost.")
        }
        var c = URLComponents()
        c.scheme = scheme
        c.host = host
        c.port = url.port
        guard let out = c.url else {
            throw CloudError.message("That origin is not a valid URL.")
        }
        return out
    }

    static func isLocal(_ host: String) -> Bool {
        host == "localhost" || host == "127.0.0.1" || host == "::1"
    }
}

enum CloudError: LocalizedError {
    case message(String)
    case http(Int, String, signInAgain: Bool)
    case cancelled
    case alreadyHasPasskey
    /// iOS did not run the passkey request. `namesHost`: its reason is about the cloud's host.
    case passkeyFailed(String, namesHost: Bool)

    var errorDescription: String? {
        switch self {
        case .message(let s): return s
        case .http(_, let s, _): return s
        case .cancelled: return "The passkey prompt was cancelled."
        case .alreadyHasPasskey: return "This phone already has a passkey for this account. Sign in with it."
        case .passkeyFailed(let why, _): return "iOS could not use a passkey. \(why)"
        }
    }

    var status: Int? {
        if case .http(let s, _, _) = self { return s }
        return nil
    }

    var signInAgain: Bool {
        if case .http(_, _, let again) = self { return again }
        return false
    }
}

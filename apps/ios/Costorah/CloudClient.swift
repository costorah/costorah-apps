import Foundation

/// Talks to the Costorah cloud with the same cookie session the web app uses.
/// Write requests send `Origin` matching the configured cloud origin: the server
/// currently requires that header on every cookie-authenticated change.
final class CloudClient: @unchecked Sendable {
    private(set) var origin: URL
    private let session: URLSession

    init(origin: URL) {
        self.origin = origin
        let cfg = URLSessionConfiguration.default
        cfg.httpCookieAcceptPolicy = .always
        cfg.httpShouldSetCookies = true
        cfg.httpCookieStorage = HTTPCookieStorage.shared
        cfg.timeoutIntervalForRequest = 30
        self.session = URLSession(configuration: cfg)
    }

    func setOrigin(_ url: URL) {
        origin = url
    }

    var originString: String {
        var c = URLComponents()
        c.scheme = origin.scheme
        c.host = origin.host
        c.port = origin.port
        return c.string ?? origin.absoluteString
    }

    func get<T: Decodable>(_ path: String) async throws -> T {
        try await send(method: "GET", path: path, body: nil)
    }

    func post<T: Decodable>(_ path: String, json: Any? = nil) async throws -> T {
        try await send(method: "POST", path: path, body: json)
    }

    func postOK(_ path: String, json: Any? = nil) async throws {
        let _: OkBody = try await send(method: "POST", path: path, body: json)
    }

    func deleteOK(_ path: String, json: Any? = nil) async throws {
        let _: OkBody = try await send(method: "DELETE", path: path, body: json)
    }

    func clearCookies() {
        guard let host = origin.host else { return }
        let store = HTTPCookieStorage.shared
        for c in store.cookies ?? [] where c.domain.contains(host) || host.contains(c.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))) {
            store.deleteCookie(c)
        }
    }

    private struct OkBody: Decodable {
        var ok: Bool?
    }

    private func send<T: Decodable>(method: String, path: String, body: Any?) async throws -> T {
        guard let url = URL(string: path, relativeTo: origin)?.absoluteURL else {
            throw CloudError.message("Bad path \(path)")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        // The cloud's CSRF check requires Origin to equal COSTORAH_CLOUD_ORIGIN on writes.
        req.setValue(originString, forHTTPHeaderField: "Origin")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
        }
        let (data, response) = try await session.data(for: req)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        if !(200..<300).contains(status) {
            let parsed = try? JSONDecoder().decode(APIErrorBody.self, from: data)
            let msg = parsed?.error ?? "HTTP \(status)"
            throw CloudError.http(status, msg, signInAgain: parsed?.sign_in_again == true)
        }
        if T.self == OkBody.self, data.isEmpty {
            return OkBody(ok: true) as! T
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            if T.self == OkBody.self {
                return OkBody(ok: true) as! T
            }
            throw CloudError.message("The server sent a reply this app could not read.")
        }
    }
}

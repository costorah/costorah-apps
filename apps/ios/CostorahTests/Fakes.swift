import Foundation
import XCTest

/// A cloud made of canned answers. Every test that uses it starts with `reset()`.
final class FakeCloud: URLProtocol {
    enum Answer {
        case json(Int, String)
        case offline
    }

    private static let lock = NSLock()
    private static var answers: [String: Answer] = [:]
    private static var log: [String] = []

    static func reset() {
        lock.withLock { answers = [:]; log = [] }
        for c in HTTPCookieStorage.shared.cookies ?? [] { HTTPCookieStorage.shared.deleteCookie(c) }
    }

    /// `route` is the method and the path, such as "GET /v1/me".
    static subscript(route: String) -> Answer? {
        get { lock.withLock { answers[route] } }
        set { lock.withLock { answers[route] = newValue } }
    }

    static var requests: [String] { lock.withLock { log } }

    static func client(_ origin: String = "https://cloud.test") -> CloudClient {
        let cfg = URLSessionConfiguration.default
        cfg.protocolClasses = [FakeCloud.self]
        return CloudClient(origin: URL(string: origin)!, configuration: cfg)
    }

    static func setSession(_ origin: String = "https://cloud.test") {
        let url = URL(string: origin)!
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "__Host-costorah=abc; Path=/; Secure; HttpOnly; Max-Age=600"], for: url)
        HTTPCookieStorage.shared.setCookies(cookies, for: url, mainDocumentURL: nil)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let route = "\(request.httpMethod ?? "GET") \(request.url!.path)"
        let answer = Self.lock.withLock { () -> Answer in
            Self.log.append(route)
            return Self.answers[route] ?? .json(404, #"{"error":"no such page"}"#)
        }
        switch answer {
        case .offline:
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
        case .json(let status, let body):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

@MainActor
final class FakePasskeys: Passkeys {
    var linkAnswer = PasskeyLink.linked
    var failure: Error?
    /// How many prompts succeed before `failure` starts.
    var failAfter = 0
    private(set) var prompts = 0

    private func prompt() throws {
        prompts += 1
        if let failure, prompts > failAfter { throw failure }
    }

    func register(options: PublicKeyInner) async throws -> [String: Any] {
        try prompt()
        return ["id": "new"]
    }

    func authenticate(options: PublicKeyInner) async throws -> [String: Any] {
        try prompt()
        return ["id": "old"]
    }

    func assert(challenge: Data, rpId: String, credentialIds: [String]) async throws -> AssertionBody {
        try prompt()
        return AssertionBody(cred_id: "c", authenticator_data: "a", client_data_json: "j", signature: "s")
    }

    func link(to host: String) async -> PasskeyLink { linkAnswer }
}

final class MemoryCodesStore: UnsavedCodesStore {
    var saved: UnsavedCodes?
    func load() -> UnsavedCodes? { saved }
    func save(_ codes: UnsavedCodes) { saved = codes }
    func clear() { saved = nil }
}

enum Canned {
    static func me(_ email: String = "a@example.com") -> FakeCloud.Answer {
        .json(200, #"{"email":"\#(email)","account":"acc","sessions":1,"rp_id":"cloud.test","passkeys":[],"devices":[]}"#)
    }

    static func approvals(kill: String = "null") -> FakeCloud.Answer {
        .json(200, #"{"pending":[],"history":[],"rp_id":"cloud.test","credentials":["c"],"can_approve":true,"kill":\#(kill)}"#)
    }

    static func undo(_ files: [String]) -> FakeCloud.Answer {
        let rows = files.map {
            #"{"device_id":"dev","device":"Mac","offer":"\#($0)","file":"\#($0).txt","project":"","agent":"","ts":1,"state":"offered","why":"","news":false,"listed":true}"#
        }
        return .json(200, #"{"files":[\#(rows.joined(separator: ","))],"now":1,"rp_id":"cloud.test","credentials":["c"],"can_approve":true}"#)
    }

    static let ceremony = FakeCloud.Answer.json(200, #"{"ceremony":"cer","options":{"publicKey":{"challenge":"AAAA"}}}"#)
    static let ok = FakeCloud.Answer.json(200, #"{"ok":true}"#)
    static let broken = FakeCloud.Answer.json(500, #"{"error":"test fault"}"#)
}

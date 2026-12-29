import Foundation

struct SignupMode: Decodable {
    var mode: String
}

struct Me: Decodable {
    var email: String
    var account: String
    var sessions: Int
    var rp_id: String
    var passkeys: [PasskeyInfo]
    var devices: [Laptop]
}

struct PasskeyInfo: Decodable, Identifiable {
    var name: String
    var created_at: Int64
    var last_used: Int64?
    var cred_id: String
    var can_approve: Bool
    var fingerprint: String?
    var id: String { cred_id }
}

struct Laptop: Decodable, Identifiable {
    var id: String
    var name: String
    var platform: String
    var created_at: Int64
    var last_seen: Int64?
    var fingerprint: String
}

struct ApprovalsPayload: Decodable {
    var pending: [Approval]
    var history: [Approval]
    var rp_id: String
    var credentials: [String]
    var can_approve: Bool
    var kill: KillBrief?
}

/// The kill switch as this app knows it. Only a fresh answer from the cloud makes it `on` or `off`.
enum KillSwitch: Equatable {
    case checking, unknown, on, off

    init(on: Bool) { self = on ? .on : .off }
}

struct RecoveryStatus: Decodable {
    var left: Int
    var total: Int
}

struct KillBrief: Decodable {
    var on: Bool
    var seq: Int64
}

struct Approval: Decodable, Identifiable {
    var id: String
    var device_id: String
    var device: String
    var tool: String
    var summary: String
    var action_hash: String
    var created_at: Int64
    var expires_at: Int64
    var status: String
    var decided_at: Int64?
}

struct UndoPayload: Decodable {
    var files: [UndoFile]
    var now: Int64
    var rp_id: String
    var credentials: [String]
    var can_approve: Bool
}

struct UndoFile: Decodable, Identifiable {
    var device_id: String
    var device: String
    var last_seen: Int64?
    var offer: String
    var file: String
    var project: String
    var agent: String
    var ts: Int64
    var state: String
    var why: String
    var news: Bool
    var listed: Bool

    var id: String { device_id + "/" + offer }
    var key: String { id }
    var isFree: Bool { listed && (state == "offered" || state == "failed") }
}

struct KillState: Decodable {
    var on: Bool
    var seq: Int64
    var next_seq: Int64
    var account: String
    var rp_id: String
    var credentials: [String]
}

struct AssertionBody: Encodable {
    var cred_id: String
    var authenticator_data: String
    var client_data_json: String
    var signature: String
}

struct APIErrorBody: Decodable {
    var error: String?
    var sign_in_again: Bool?
}

struct CeremonyStart: Decodable {
    var ceremony: String
    var options: PublicKeyOptions
}

struct PublicKeyOptions: Decodable {
    var publicKey: PublicKeyInner
}

struct PublicKeyInner: Decodable {
    var challenge: String
    var rpId: String?
    var rp: RPEntity?
    var user: UserEntity?
    var allowCredentials: [CredDesc]?
    var excludeCredentials: [CredDesc]?
    var userVerification: String?
}

struct RPEntity: Decodable {
    var id: String?
    var name: String?
}

struct UserEntity: Decodable {
    var id: String
    var name: String?
    var displayName: String?
}

struct CredDesc: Decodable {
    var type: String?
    var id: String
}

func ago(_ t: Int64) -> String {
    let s = max(0, Int(Date().timeIntervalSince1970) - Int(t))
    if s < 90 { return "\(s) s ago" }
    if s < 5400 { return "\(Int((Double(s) / 60).rounded())) min ago" }
    if s < 172_800 { return "\(Int((Double(s) / 3600).rounded())) h ago" }
    return "\(Int((Double(s) / 86400).rounded())) days ago"
}

func statusLabel(_ status: String) -> String {
    switch status {
    case "approved": return "Approved"
    case "denied": return "Denied"
    case "expired": return "Timed out"
    case "cancelled": return "Cancelled"
    default: return status
    }
}

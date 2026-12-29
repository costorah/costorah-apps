import CryptoKit
import Foundation

/// Challenges the laptop and the cloud check. Must match `aineb_core::passkey`.
enum Challenge {
    static func sha256(_ parts: [String]) -> Data {
        Data(SHA256.hash(data: Data(parts.joined(separator: "\n").utf8)))
    }

    static func approval(device: String, request: String, actionHash: String, decision: String) -> Data {
        sha256(["costorah-approval-v1", device, request, actionHash, decision])
    }

    static func undo(device: String, askedAt: Int64, offers: [String]) -> Data {
        let sorted = Array(Set(offers)).sorted()
        return sha256(["costorah-undo-v1", device, String(askedAt), sorted.joined(separator: ",")])
    }

    static func killOff(account: String, seq: Int64) -> Data {
        sha256(["costorah-kill-off-v1", account, String(seq)])
    }
}

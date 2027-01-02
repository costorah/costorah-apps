import Foundation
import Security

/// Recovery codes the person has not confirmed saving. The cloud shows them once and keeps only hashes, so losing
/// them here (the app is closed right after sign-up) would lose them for good.
struct UnsavedCodes: Codable, Equatable {
    var origin: String
    var email: String
    var codes: [String]

    func belongs(to email: String, at origin: String) -> Bool {
        self.email == email && self.origin == origin
    }
}

protocol UnsavedCodesStore {
    func load() -> UnsavedCodes?
    func save(_ codes: UnsavedCodes)
    func clear()
}

/// Kept on this device only: never in backups to another device, and never synced.
struct KeychainCodesStore: UnsavedCodesStore {
    private static let installedKey = "costorah.installed"

    /// Keychain items outlive the app, so a new install starts by dropping what an old one left.
    init(defaults: UserDefaults = .standard) {
        if !defaults.bool(forKey: Self.installedKey) {
            clear()
            defaults.set(true, forKey: Self.installedKey)
        }
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.costorah.phone.unsaved-recovery-codes",
            kSecAttrAccount as String: "codes",
        ]
    }

    func load() -> UnsavedCodes? {
        var q = query
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(UnsavedCodes.self, from: data)
    }

    func save(_ codes: UnsavedCodes) {
        guard let data = try? JSONEncoder().encode(codes) else { return }
        clear()
        var q = query
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }

    func clear() {
        SecItemDelete(query as CFDictionary)
    }
}

import Foundation
import Security

/// The waiting count the watch app writes and its complication reads (spec 2026-12-25-phone-reply-from-notification
/// § 1b). In a keychain group the two share (`CezarWatchKeychainGroup`): keychain sharing needs no App Group,
/// which a free personal team may not register. Unsigned builds have no group and keep it in their own keychain.
final class WatchCountStore {
    static let service = "com.openmercato.cezar.watch"
    private static let account = "waiting"

    private let group: String?

    init(bundle: Bundle = .main) {
        group = KeychainGroup.watch(bundle)
    }

    func read() -> Int? {
        guard let data = load(group) ?? (group != nil ? load(nil) : nil) else { return nil }
        return Self.decode(data)
    }

    func write(_ count: Int) {
        let data = Self.encode(count)
        if save(data, group) == errSecSuccess { return }
        if group != nil { _ = save(data, nil) }
    }

    static func encode(_ count: Int) -> Data { Data(String(max(0, count)).utf8) }

    static func decode(_ data: Data) -> Int? {
        Int(String(decoding: data, as: UTF8.self)).flatMap { $0 >= 0 ? $0 : nil }
    }

    private func load(_ group: String?) -> Data? {
        var query = base(group)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }

    private func save(_ data: Data, _ group: String?) -> OSStatus {
        let status = SecItemUpdate(base(group) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        var add = base(group)
        add[kSecValueData as String] = data
        // The complication reads it while the watch is locked on the wrist.
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil)
    }

    private func base(_ group: String?) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
                                    kSecAttrAccount as String: Self.account, kSecUseDataProtectionKeychain as String: true]
        if let group { query[kSecAttrAccessGroup as String] = group }
        return query
    }
}

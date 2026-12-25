import Foundation
import Security

/// Device keys by server id. A protocol so the flows can be tested without a keychain.
protocol DeviceKeyStore: AnyObject {
    /// Throws when it cannot save: pairing then ends as `internal` rather than with a crash (Java throws too).
    func put(_ id: String, _ keys: DeviceKeys) throws
    /// Nil when absent or unreadable: a lost key reads as a phone that must pair again.
    func get(_ id: String) -> DeviceKeys?
    func delete(_ id: String)
}

/// iOS Keychain, this device only, never in a backup, never synced (spec Decision 2). Kept in the
/// keychain group the app shares with its Notification Service Extension, which opens its own relay
/// link for a push (spec 2026-12-25-phone-reply-from-notification § 3). The extension runs on a locked
/// phone, so a shared key is readable after the first unlock; without the group (an unsigned build)
/// it stays the app's own and readable only while unlocked, as before.
final class KeychainDeviceKeyStore: DeviceKeyStore {
    struct SaveFailed: Error {
        let status: OSStatus
    }

    static let service = "com.openmercato.cezar.mobile.relaykey"

    private let group: String?
    private let appGroup: String?

    init(bundle: Bundle = .main) {
        group = KeychainGroup.shared(bundle)
        appGroup = KeychainGroup.app(bundle)
    }

    private func query(_ id: String, _ group: String? = nil) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
                                    kSecAttrAccount as String: id, kSecUseDataProtectionKeychain as String: true]
        if let group { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    func put(_ id: String, _ keys: DeviceKeys) throws {
        guard Self.safe(id) else { throw SaveFailed(status: errSecParam) }
        // No group: every copy, in every group this process can reach.
        SecItemDelete(query(id) as CFDictionary)
        var status = add(id, Data(keys.toBytes()), group)
        // No entitlement for the group (an unsigned build): the app's own keychain still pairs.
        if status != errSecSuccess, group != nil { status = add(id, Data(keys.toBytes()), nil) }
        guard status == errSecSuccess else { throw SaveFailed(status: status) }
    }

    func get(_ id: String) -> DeviceKeys? {
        guard Self.safe(id) else { return nil }
        if let group, let data = read(query(id, group)) { return DeviceKeys.fromBytes([UInt8](data)) }
        return read(query(id)).flatMap { DeviceKeys.fromBytes([UInt8]($0)) }
    }

    func delete(_ id: String) {
        guard Self.safe(id) else { return }
        SecItemDelete(query(id) as CFDictionary)
    }

    /// Moves keys a build before the shared group saved in the app's own group: copied first, and the
    /// old copy deleted only once the shared one is in place, so a failure never costs a pairing.
    /// Idempotent: run at each launch, it skips what is moved. Unreadable (a locked phone) waits for the next.
    func migrate(_ ids: [String]) {
        guard let group else { return }
        for id in ids where Self.safe(id) {
            if read(query(id, group)) != nil {
                if let appGroup { SecItemDelete(query(id, appGroup) as CFDictionary) }
                continue
            }
            guard let data = read(query(id)), DeviceKeys.fromBytes([UInt8](data)) != nil else { continue }
            guard add(id, data, group) == errSecSuccess else { continue }
            if let appGroup { SecItemDelete(query(id, appGroup) as CFDictionary) }
        }
    }

    private func add(_ id: String, _ data: Data, _ group: String?) -> OSStatus {
        var item = query(id, group)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = group == nil ? kSecAttrAccessibleWhenUnlockedThisDeviceOnly : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecAttrSynchronizable as String] = false
        return SecItemAdd(item as CFDictionary, nil)
    }

    private func read(_ query: [String: Any]) -> Data? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    /// Ids are UUIDs; anything else is a bug, never a key name.
    static func safe(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" }
    }
}

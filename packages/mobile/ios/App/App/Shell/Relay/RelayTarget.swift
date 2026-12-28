import Foundation

/// What pairing pinned, as a link's target. Shared by `RelayConnections` and the Notification Service
/// Extension, which opens its own link (spec 2026-12-25-phone-reply-from-notification § 3).
extension RelayLink.Target {
    /// Nil when cezar's pinned key does not decode to 32 bytes.
    static func of(_ relay: RelayFields, keys: DeviceKeys) -> RelayLink.Target? {
        guard let pinned = Bytes.fromBase64url(relay.cezarKey, length: 32) else { return nil }
        return RelayLink.Target(socketOrigin: socketOrigin(relay.origin), cezarId: relay.cezarId, deviceId: relay.deviceId,
                                cezarStatic: pinned, keys: keys)
    }

    static func socketOrigin(_ origin: String) -> String {
        origin.hasPrefix("https") ? "wss" + origin.dropFirst(5) : "ws" + origin.dropFirst(4)
    }
}

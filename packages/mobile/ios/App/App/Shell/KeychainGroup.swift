import Foundation

/// The keychain access groups named in Info.plist, each the entitlement's own value. The app and its
/// Notification Service Extension share `shared`; `app` is the app's default group, kept only to move
/// items out of it. Unsigned builds have no team prefix, so neither group can be the entitled one.
enum KeychainGroup {
    /// `CezarKeychainGroup`: `$(AppIdentifierPrefix)com.openmercato.cezar.mobile.devices`.
    static func shared(_ bundle: Bundle = .main) -> String? { read(bundle, "CezarKeychainGroup") }

    /// `CezarAppKeychainGroup`: `$(AppIdentifierPrefix)com.openmercato.cezar.mobile`, the app's only.
    static func app(_ bundle: Bundle = .main) -> String? { read(bundle, "CezarAppKeychainGroup") }

    /// `CezarWatchKeychainGroup`: `$(AppIdentifierPrefix)com.openmercato.cezar.mobile.watch`, the watch app's
    /// and its complication's (spec 2026-12-25-phone-reply-from-notification § 1b).
    static func watch(_ bundle: Bundle = .main) -> String? { read(bundle, "CezarWatchKeychainGroup") }

    static func usable(_ value: String?) -> String? {
        value.flatMap { $0.hasPrefix(".") || !$0.contains(".") || $0.contains("$(") ? nil : $0 }
    }

    private static func read(_ bundle: Bundle, _ key: String) -> String? {
        usable(bundle.object(forInfoDictionaryKey: key) as? String)
    }
}

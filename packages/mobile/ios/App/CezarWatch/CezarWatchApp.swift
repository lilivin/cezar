import SwiftUI

/// The watch app (spec 2026-12-25-phone-reply-from-notification § 1b): what waits on you, Read aloud, and
/// a dictated Reply. It talks only to the iPhone app, which does every relay call.
@main
struct CezarWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var delegate
    @StateObject private var store = WatchStore.shared

    var body: some Scene {
        WindowGroup {
            InboxView()
                .environmentObject(store)
        }
    }
}

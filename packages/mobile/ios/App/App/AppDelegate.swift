import UIKit
import UserNotifications
import Capacitor

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate {

    var window: UIWindow?
    /// Strong: the notification center keeps its delegate weakly.
    private var receiver: PushReceiver?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        KeychainReset.afterReinstall()
        // The extension opens its own relay link: keys and relay fields go where it can read them. Never a re-pair.
        ShellServices.shareWithExtension()
        let updated = AppUpdate.changed(build: ShellServices.versionWords)
        // Before the prewarm and any server view: a start after an update fetches the cockpit anew.
        if updated {
            ShellServices.startupLog.begin("app updated, cached cockpits dropped")
            ShellServices.relay.clearBundles()
        }
        // Before any server view exists, so no store is still in use (spec M2 item 9).
        Task { @MainActor in
            await WebsiteData.removeOwed()
            if updated { await WebsiteData.clearHttpCaches() }
        }
        // Before returning, so a tap that cold-launched the app is delivered (APNs and Stage 1 alike).
        UNUserNotificationCenter.current().setNotificationCategories(ReplyCategory.all())
        let reply = ReplyHandler(delivery: ShellServices.replies) { AppLock.shared.holdsReply() }
        let receiver = PushReceiver(servers: { ShellServices.connector.list() }, enabled: { ShellServices.push.enabled($0) },
                                    repost: { ShellServices.notifier.post(cezarId: $0, count: $1) }, reply: reply) {
            DispatchQueue.main.async { Self.shell()?.reopenForTap() }
        }
        self.receiver = receiver
        UNUserNotificationCenter.current().delegate = receiver
        // Spec 2026-12-25-phone-reply-from-notification § 1b: polling (Personal build only) and the watch app.
        ShellServices.inboxRefresh.register()
        PhoneWatchLink.shared.start(bridge: ShellServices.watchBridge)
        // Without an aps-environment entitlement this fails, and push stays off: Stage 1 still works.
        ApnsTokenSource.shared.onTokenChanged = {
            DispatchQueue.global(qos: .utility).async { ShellServices.push.onNewToken(ShellServices.connector.list()) }
        }
        ApnsTokenSource.shared.register(application)
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        ApnsTokenSource.shared.didRegister(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        ApnsTokenSource.shared.didFailToRegister()
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        ShellServices.notifier.refresh()
        ShellServices.inboxRefresh.foreground()
        DispatchQueue.global(qos: .utility).async {
            ShellServices.notifier.refreshBadge()
            ShellServices.badges.resumed()
        }
    }

    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Default Configuration",
                                          sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }

    private static func shell() -> ShellViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).compactMap { $0.rootViewController as? ShellViewController }.first
    }
}

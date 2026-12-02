import OSLog
import UIKit

private let pushLog = Logger(subsystem: "com.ahmed.rajib.familytasks", category: "push")

/// Push from the Kinflo server, straight from Apple (APNs, no Firebase SDK).
///
/// - Alerts: a new task, a task done, a comment… shown by iOS itself.
/// - Silent pushes ({"type":"sync"}): wake the app so it fetches the family's changes.
///
/// The token goes to the server as "apns:sandbox:<hex>" (Xcode builds) or "apns:prod:<hex>"
/// (TestFlight / App Store), so the server talks to the matching Apple server.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Works without alert permission too (silent sync pushes); iOS may hand back the same token.
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        pushLog.info("Registered for push (\(PushNotifications.environment, privacy: .public))")
        PushNotifications.shared.token = "apns:\(PushNotifications.environment):\(hex)"
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Simulators without push, or no network. Polling while open still keeps things fresh.
        pushLog.error("Push registration failed: \(error.localizedDescription, privacy: .public)")
    }

    /// Silent "sync" pushes (and alerts with content-available) while the app is in the background.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        Task { @MainActor in
            guard let session = NotificationManager.shared.session else { completionHandler(.noData); return }
            await session.syncFromPush()
            completionHandler(.newData)
        }
    }
}

@MainActor
final class PushNotifications {
    static let shared = PushNotifications()

    /// Set by AppDelegate when Apple hands over this phone's token.
    var token: String? {
        didSet { if token != oldValue { NotificationManager.shared.session?.uploadPushToken() } }
    }

    /// Which Apple push server this build's token belongs to. Builds signed with a development
    /// profile (Xcode) carry "aps-environment = development" in their embedded profile;
    /// App Store and TestFlight builds have no embedded profile at all.
    static let environment: String = {
        #if targetEnvironment(simulator)
        return "sandbox" // simulators always get development tokens
        #else
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .isoLatin1) else { return "prod" }
        let compact = text.replacingOccurrences(of: "\\s", with: "", options: .regularExpression)
        return compact.contains("<key>aps-environment</key><string>development</string>") ? "sandbox" : "prod"
        #endif
    }()
}

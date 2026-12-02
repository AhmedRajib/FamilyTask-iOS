import SwiftUI
import UserNotifications

@main
struct FamilyTasksApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var session: AppSession
    @Environment(\.scenePhase) private var scenePhase
    // Simulator checks: `simctl launch … -skipSplash` goes straight to the app.
    @State private var showSplash = !ProcessInfo.processInfo.arguments.contains("-skipSplash")

    init() {
        let session = AppSession()
        _session = StateObject(wrappedValue: session)
        // Lets notifications show (with their sound) while the app is open, and lets a reminder's
        // "Mark done" reach the family even if the app was launched in the background for it.
        NotificationManager.shared.session = session
        NotificationManager.shared.registerCategories()
        UNUserNotificationCenter.current().delegate = NotificationManager.shared
        // Before anything else: a place reminder may be why iOS launched the app.
        LocationReminders.shared.start()
        #if DEBUG
        // Simulator checks: `simctl launch … -testUrgentCall` shows the call screen for the first urgent task.
        if ProcessInfo.processInfo.arguments.contains("-testUrgentCall"),
           let task = session.store?.tasks.first(where: { $0.priority == .urgent && !$0.isDone }) {
            NotificationManager.shared.incomingCall = .init(taskID: task.id, title: "⚡ Urgent from Nadia",
                                                            body: "\(task.title) — Today · 3:30 PM")
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootView()
                    .environmentObject(session)
                // Premium urgent reminder: full-screen "incoming call" over everything.
                UrgentCallOverlay()
                    .environmentObject(session)
                    .zIndex(0.5)
                // Animated launch on top while the app builds underneath; removes itself when done.
                if showSplash {
                    SplashView { showSplash = false }
                        .zIndex(1)
                }
            }
            // The palette is designed for light mode; dark mode comes later.
            .preferredColorScheme(.light)
            .tint(Theme.brand)
            // Fetch the family's changes while the app is open.
            .onChange(of: scenePhase) { phase in
                if phase == .active { session.becameActive() } else if phase == .background { session.wentToBackground() }
            }
        }
    }
}

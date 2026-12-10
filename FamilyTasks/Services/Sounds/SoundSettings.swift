import AVFoundation
import AudioToolbox
import Combine
import UserNotifications
import UIKit

/// This phone's sound choices. Sounds are personal, so they're saved per device, not synced.
final class SoundSettings: ObservableObject {
    static let shared = SoundSettings()

    @Published var notificationToneID: String { didSet { save() } }
    @Published var ringtoneID: String { didSet { save() } }
    @Published var vibrate: Bool { didSet { save() } }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        notificationToneID = defaults.string(forKey: "sound.notification") ?? "Chime"
        ringtoneID = defaults.string(forKey: "sound.ringtone") ?? "Classic"
        vibrate = defaults.object(forKey: "sound.vibrate") as? Bool ?? true
    }

    func selected(_ kind: ToneKind) -> String {
        kind == .notification ? notificationToneID : ringtoneID
    }

    /// The sound to actually play. "Your own sounds" is Premium: once Premium ends, a sound
    /// added from Files plays the default instead (it stays in the list for when Premium returns).
    func effective(_ kind: ToneKind) -> String {
        let id = selected(kind)
        guard id.hasPrefix("custom_"), !NotificationManager.shared.isPremiumNow else { return id }
        return kind == .notification ? "Chime" : "Classic"
    }

    func select(_ id: String, for kind: ToneKind) {
        if kind == .notification { notificationToneID = id } else { ringtoneID = id }
    }

    /// If a deleted sound was in use, go back to the default.
    func toneDeleted(_ id: String) {
        if notificationToneID == id { notificationToneID = "Chime" }
        if ringtoneID == id { ringtoneID = "Classic" }
    }

    private func save() {
        defaults.set(notificationToneID, forKey: "sound.notification")
        defaults.set(ringtoneID, forKey: "sound.ringtone")
        defaults.set(vibrate, forKey: "sound.vibrate")
    }
}

/// Plays a tone inside the app so people can hear it before choosing it.
final class TonePreviewPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var playingID: String?
    private var player: AVAudioPlayer?

    func toggle(_ id: String) {
        if playingID == id { stop() } else { play(id) }
    }

    func play(_ id: String) {
        stop()
        if id == ToneLibrary.silentID { return }
        guard let url = ToneLibrary.fileURL(for: id) else {
            // "iPhone default": the standard tri-tone.
            AudioServicesPlaySystemSound(1007)
            return
        }
        do {
            // Play even when the ring/silent switch is on silent, so the preview is always heard.
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(contentsOf: url)
            player.delegate = self
            player.play()
            self.player = player
            playingID = id
        } catch {
            playingID = nil
        }
    }

    func stop() {
        player?.stop()
        player = nil
        playingID = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.playingID = nil }
    }
}

/// Local notifications: permission, test notifications with the chosen sounds, and the
/// actions on task reminders (scheduled by `TaskReminders`).
final class NotificationManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()

    /// A reminder (or an urgent alarm's "View task") was tapped: MainTabsView opens this task.
    @Published var openTaskID: UUID?
    /// Premium urgent reminder that arrived while the app was open, or was tapped: the full-screen
    /// call screen (UrgentCallView) is showing it.
    @Published var incomingCall: TaskReminders.UrgentCall?
    /// Set at launch so "Mark done" works even when the app was opened in the background.
    var session: AppSession?

    /// Checked again when a ringing reminder arrives: Premium may have ended since it was scheduled.
    var isPremiumNow: Bool { session?.store?.isPremium ?? false }

    /// The "Mark done" / "Snooze" buttons on task reminders.
    func registerCategories() {
        let done = UNNotificationAction(identifier: TaskReminders.doneAction, title: "Mark done",
                                        options: [], icon: UNNotificationActionIcon(systemImageName: "checkmark.circle"))
        let snooze = UNNotificationAction(identifier: TaskReminders.snoozeAction,
                                          title: "Snooze \(TaskReminders.snoozeMinutes) min",
                                          options: [], icon: UNNotificationActionIcon(systemImageName: "clock"))
        let category = UNNotificationCategory(identifier: TaskReminders.category, actions: [done, snooze],
                                              intentIdentifiers: [], options: [])
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let content = response.notification.request.content
        let action = response.actionIdentifier
        // Local reminders say "taskID"; pushes from the server say "taskId".
        guard let raw = (content.userInfo["taskID"] ?? content.userInfo["taskId"]) as? String,
              let id = UUID(uuidString: raw) else {
            completionHandler()
            return
        }
        Task { @MainActor in
            switch action {
            case TaskReminders.doneAction:
                if let store = self.session?.store, let task = store.task(id), !task.isDone {
                    store.toggleDone(id)
                }
            case TaskReminders.snoozeAction:
                TaskReminders.snooze(content, taskID: id)
            case UNNotificationDefaultActionIdentifier:
                if content.userInfo["ring"] as? Bool == true, self.isPremiumNow {
                    // It already rang as a notification: show the call screen to answer it.
                    self.incomingCall = TaskReminders.UrgentCall(taskID: id, title: content.title, body: content.body)
                } else {
                    self.openTaskID = id
                }
            default:
                break
            }
            completionHandler()
        }
    }

    /// Asks for permission if not asked yet. Returns whether notifications are allowed.
    func requestPermission() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        default:
            return false
        }
    }

    /// Sends a sample notification a few seconds from now, using this phone's chosen sound.
    func sendTest(_ kind: ToneKind, settings: SoundSettings, after seconds: TimeInterval = 3) async -> Bool {
        guard await requestPermission() else { return false }
        let content = UNMutableNotificationContent()
        if kind == .ringtone {
            content.title = "⚡ Urgent from Nadia"
            content.body = "Pick up Ali from school — today 3:30 PM"
        } else {
            content.title = "Reminder"
            content.body = "Pay electricity bill — due at 6:00 PM"
        }
        content.sound = ToneLibrary.notificationSound(for: settings.selected(kind))
        let request = UNNotificationRequest(
            identifier: "test-\(kind.rawValue)",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        )
        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            return false
        }
    }

    /// Show notifications (with sound) even while the app is open.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let content = notification.request.content
        // A push from the server (it has a "type"): show the change in the app now.
        if content.userInfo["type"] != nil {
            Task { @MainActor in await self.session?.syncFromPush() }
        }
        if content.userInfo["ring"] as? Bool == true,
           let raw = content.userInfo["taskID"] as? String, let id = UUID(uuidString: raw) {
            Task { @MainActor in
                guard self.isPremiumNow else {
                    // Premium ended since it was scheduled: a normal urgent banner instead.
                    completionHandler([.banner, .list, .sound])
                    return
                }
                // Premium urgent while the app is open: ring full screen like a call, no banner.
                self.incomingCall = TaskReminders.UrgentCall(taskID: id, title: content.title, body: content.body)
                UrgentRinger.shared.start()
                completionHandler([.list])
            }
            return
        }
        completionHandler([.banner, .list, .sound])
    }
}

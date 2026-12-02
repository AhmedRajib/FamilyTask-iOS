import Foundation
import SwiftUI
import AppIntents
#if canImport(AlarmKit)
import AlarmKit
import ActivityKit
#endif

/// Premium "Urgent tasks ring like a call": on iOS 26+ an urgent task's reminder is a real
/// system alarm (AlarmKit) — full screen on the lock screen with sound, even when the app is
/// closed. Older iOS, or no alarm permission: `TaskReminders` falls back to a Time Sensitive
/// notification with the urgent ringtone.
///
/// Adapted from SafeguardNote's CallAlarmScheduler — copied, not shared. Each alarm uses the
/// task's id, so rescheduling a task replaces its alarm.
enum UrgentAlarms {

    /// Schedules (or replaces) the alarm. False if AlarmKit can't be used, so the caller sends
    /// a notification instead.
    static func schedule(_ item: TaskReminders.Planned) async -> Bool {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            guard AlarmManager.shared.authorizationState == .authorized else { return false }
            let view = AlarmButton(text: "View task", textColor: .white, systemImageName: "checklist")
            let alert: AlarmPresentation.Alert
            if #available(iOS 26.1, *) {
                alert = AlarmPresentation.Alert(title: "\(item.title)", secondaryButton: view,
                                                secondaryButtonBehavior: .custom)
            } else {
                alert = AlarmPresentation.Alert(
                    title: "\(item.title)",
                    stopButton: AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.fill"),
                    secondaryButton: view,
                    secondaryButtonBehavior: .custom
                )
            }
            let attributes = AlarmAttributes<UrgentAlarmMetadata>(
                presentation: AlarmPresentation(alert: alert),
                metadata: UrgentAlarmMetadata(taskTitle: item.task.title, body: item.body),
                tintColor: Theme.urgent
            )
            let configuration = AlarmManager.AlarmConfiguration<UrgentAlarmMetadata>.alarm(
                schedule: .fixed(item.fireDate),
                attributes: attributes,
                secondaryIntent: OpenTaskFromAlarmIntent(taskID: item.task.id.uuidString),
                sound: .default
            )
            do {
                try? AlarmManager.shared.cancel(id: item.task.id)
                _ = try await AlarmManager.shared.schedule(id: item.task.id, configuration: configuration)
                return true
            } catch {
                return false
            }
        }
        #endif
        return false
    }

    /// Cancels alarms that are no longer wanted. One that's ringing right now is left alone
    /// unless its task was closed (done, declined, deleted).
    static func keepOnly(_ wanted: Set<UUID>, openTaskIDs: Set<UUID> = []) async {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            guard let alarms = try? AlarmManager.shared.alarms else { return }
            for alarm in alarms where !wanted.contains(alarm.id) {
                if alarm.state == .alerting && openTaskIDs.contains(alarm.id) { continue }
                try? AlarmManager.shared.cancel(id: alarm.id)
            }
        }
        #endif
    }
}

#if canImport(AlarmKit)
@available(iOS 26.0, *)
struct UrgentAlarmMetadata: AlarmMetadata {
    var taskTitle: String
    var body: String
}

/// "View task" on the alarm: opens the app on that task.
@available(iOS 26.0, *)
struct OpenTaskFromAlarmIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "View task"
    static var openAppWhenRun: Bool = true
    static var isDiscoverable: Bool = false

    @Parameter(title: "Task ID")
    var taskID: String

    init() {}

    init(taskID: String) {
        self.taskID = taskID
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let id = UUID(uuidString: taskID) {
            NotificationManager.shared.openTaskID = id
        }
        return .result()
    }
}
#endif

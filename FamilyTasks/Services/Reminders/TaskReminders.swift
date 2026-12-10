import Foundation
import UserNotifications

/// Due-time reminders for this phone's own tasks (assigned to the signed-in member).
///
/// - Normal tasks: a notification with the chosen notification sound, if the task has a reminder.
/// - Urgent tasks: always alert at the reminder time (or the due time if no reminder was picked),
///   as a Time Sensitive notification that breaks through Focus.
/// - Urgent + Premium ("Urgent tasks ring like a call"): on iOS 26+ a full-screen AlarmKit alarm
///   (see `UrgentAlarms`); on older iOS, the Time Sensitive notification plays the repeating
///   urgent ringtone instead.
///
/// Everything is rebuilt from the task list after every change (`sync`), so edits, completions
/// and deletions never leave a stale reminder behind.
enum TaskReminders {
    static let category = "TASK_REMINDER"
    static let doneAction = "TASK_DONE"
    static let snoozeAction = "TASK_SNOOZE"
    static let snoozeMinutes = 10

    /// Prefixes for pending notification ids: rebuilt on sync / snoozes kept until the task closes.
    private static let reminderPrefix = "task."
    private static let snoozePrefix = "snooze."
    /// iOS keeps at most 64 pending notifications per app; leave room for snoozes and Premium's.
    private static let maxPending = 56

    /// What the full-screen call screen shows.
    struct UrgentCall: Identifiable, Equatable {
        var id: UUID { taskID }
        let taskID: UUID
        let title: String
        let body: String
    }

    struct Planned {
        let task: FamilyTask
        let fireDate: Date
        let ring: Bool
        let title: String
        let body: String
    }

    private static var pendingSync: Task<Void, Never>?

    /// Reschedules everything for `memberID`. Debounced: a burst of edits schedules once.
    static func sync(family: Family, tasks: [FamilyTask], memberID: UUID) {
        LocationReminders.shared.sync(family: family, tasks: tasks, memberID: memberID)
        pendingSync?.cancel()
        pendingSync = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            await apply(plan(family: family, tasks: tasks, memberID: memberID), openTaskIDs: openIDs(tasks))
        }
    }

    /// Signed out: nothing should ring on this phone any more.
    static func clearAll() {
        LocationReminders.shared.clearAll()
        pendingSync?.cancel()
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let ids = requests.map(\.identifier).filter { $0.hasPrefix(reminderPrefix) || $0.hasPrefix(snoozePrefix) }
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
        Task { await UrgentAlarms.keepOnly([], openTaskIDs: []) }
    }

    /// "Snooze 10 min" from a notification: the same alert again shortly.
    static func snooze(_ content: UNNotificationContent, taskID: UUID) {
        let request = UNNotificationRequest(
            identifier: "\(snoozePrefix)\(taskID.uuidString)",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(snoozeMinutes * 60), repeats: false)
        )
        UNUserNotificationCenter.current().add(request)
    }

    /// "Snooze" on the in-app call screen: the same ringing reminder again shortly.
    static func snooze(_ call: UrgentCall) {
        snooze(makeContent(call, urgent: true, ring: true), taskID: call.taskID)
    }

    /// The reminder's notification. `ring` (Premium urgent) plays the urgent ringtone, and in the
    /// app it opens the full-screen call screen instead of a banner.
    static func makeContent(_ call: UrgentCall, urgent: Bool, ring: Bool) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = call.title
        content.body = call.body
        content.categoryIdentifier = category
        content.userInfo = ["taskID": call.taskID.uuidString, "ring": ring]
        content.threadIdentifier = "tasks"
        if urgent {
            content.interruptionLevel = .timeSensitive
            content.relevanceScore = 1
        }
        content.sound = ToneLibrary.notificationSound(for: SoundSettings.shared.effective(ring ? .ringtone : .notification))
        return content
    }

    // MARK: - Planning

    /// When a task should alert: the chosen reminder before the due time; Urgent always alerts
    /// (at the due time if no reminder was chosen). All-day tasks alert at 9:00 that morning.
    static func fireDate(for task: FamilyTask) -> Date? {
        guard let due = task.dueDate else { return nil }
        var reminder = task.reminder
        if reminder == .none {
            guard task.priority == .urgent else { return nil }
            reminder = .atTime
        }
        let base = task.isAllDay
            ? Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: due) ?? due
            : due
        return base.addingTimeInterval(-TimeInterval(reminder.rawValue * 60))
    }

    static func plan(family: Family, tasks: [FamilyTask], memberID: UUID, now: Date = .now) -> [Planned] {
        // Ringing like a call is Premium: only if the subscription still covers the moment it fires
        // (an AlarmKit alarm can't be stopped by the app once it's scheduled).
        let premiumUntil = family.premium?.expiresAt ?? .distantPast
        let names = Dictionary(family.members.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return tasks
            .filter { ($0.status == .open || $0.status == .requested) && $0.assigneeIDs.contains(memberID) }
            .compactMap { task -> Planned? in
                guard let fire = fireDate(for: task), fire > now, let due = task.dueDate else { return nil }
                let urgent = task.priority == .urgent
                let from = task.creatorID == memberID ? nil : names[task.creatorID]
                let title = urgent
                    ? (from.map { "⚡ Urgent from \($0)" } ?? "⚡ Urgent")
                    : (from.map { "Reminder from \($0)" } ?? "Reminder")
                let when = DueFormat.describe(due, allDay: task.isAllDay, now: fire)
                return Planned(task: task, fireDate: fire, ring: urgent && fire < premiumUntil,
                               title: title, body: "\(task.title) — \(when)")
            }
            .sorted { $0.fireDate < $1.fireDate }
    }

    private static func openIDs(_ tasks: [FamilyTask]) -> Set<UUID> {
        Set(tasks.filter { $0.status == .open || $0.status == .requested }.map(\.id))
    }

    // MARK: - Applying

    @MainActor
    private static func apply(_ plan: [Planned], openTaskIDs: Set<UUID>) async {
        let center = UNUserNotificationCenter.current()

        // Premium urgent tasks become full-screen alarms where AlarmKit is available.
        var alarmed = Set<UUID>()
        // Permission is asked on ReminderPermissionsView, never here (the prompt needs context).
        for item in plan.filter(\.ring) where await UrgentAlarms.schedule(item) {
            alarmed.insert(item.task.id)
        }
        await UrgentAlarms.keepOnly(alarmed, openTaskIDs: openTaskIDs)

        // Everything else is a notification.
        let pending = await center.pendingNotificationRequests()
        let stale = pending.map(\.identifier).filter { id in
            if id.hasPrefix(reminderPrefix) { return true }
            // Snoozes stay until their task is done, declined or deleted.
            if id.hasPrefix(snoozePrefix), let taskID = UUID(uuidString: String(id.dropFirst(snoozePrefix.count))) {
                return !openTaskIDs.contains(taskID)
            }
            return false
        }
        center.removePendingNotificationRequests(withIdentifiers: stale)

        let notify = plan.filter { !alarmed.contains($0.task.id) }.prefix(maxPending)
        guard !notify.isEmpty else { return }
        let settings = await center.notificationSettings()
        guard [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) else { return }

        for item in notify {
            let content = makeContent(UrgentCall(taskID: item.task.id, title: item.title, body: item.body),
                                      urgent: item.task.priority == .urgent, ring: item.ring)
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: item.fireDate)
            let request = UNNotificationRequest(
                identifier: "\(reminderPrefix)\(item.task.id.uuidString)",
                content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            )
            try? await center.add(request)
        }
    }
}

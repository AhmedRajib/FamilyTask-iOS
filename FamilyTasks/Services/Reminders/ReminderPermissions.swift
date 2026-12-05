import Combine
import CoreLocation
import SwiftUI
import UIKit
import UserNotifications
#if canImport(AlarmKit)
import AlarmKit
#endif

/// What this phone allows for reminders: notifications, Time Sensitive delivery, and (iOS 26+)
/// alarms for Premium urgent tasks. Shown and fixed on ReminderPermissionsView.
///
/// Nothing asks the system on its own: the user taps "Allow" on that screen, so the system
/// prompt always has context.
@MainActor
final class ReminderPermissions: ObservableObject {
    static let shared = ReminderPermissions()

    enum Status: Equatable {
        case allowed
        /// Not asked yet: "Allow" shows the system prompt.
        case notAsked
        /// Turned off: only Settings can turn it back on.
        case off
        /// This iPhone can't do it (alarms before iOS 26).
        case unavailable
    }

    @Published private(set) var notifications: Status = .notAsked
    @Published private(set) var timeSensitive: Status = .notAsked
    @Published private(set) var alarms: Status = .unavailable
    /// "Always" location, for Arriving/Leaving reminders while the app is closed.
    @Published private(set) var location: Status = .notAsked

    private static let askedAlwaysKey = "permissions.askedAlwaysLocation"

    private static let bannerKey = "permissions.bannerDismissed"

    /// "Not now" on Home's banner. The screen is still in Family → Sounds.
    @Published var bannerDismissed = UserDefaults.standard.bool(forKey: ReminderPermissions.bannerKey) {
        didSet { UserDefaults.standard.set(bannerDismissed, forKey: Self.bannerKey) }
    }

    /// Something reminders need is missing. Alarms only matter for Premium families.
    /// Location only matters when the person has a task with a place.
    func needsAttention(isPremium: Bool, hasPlaceTasks: Bool = false) -> Bool {
        notifications != .allowed
            || timeSensitive == .off
            || (isPremium && (alarms == .notAsked || alarms == .off))
            || (hasPlaceTasks && location != .allowed)
    }

    func refreshLocation() {
        switch LocationReminders.shared.authorization {
        case .authorizedAlways: location = .allowed
        case .notDetermined: location = .notAsked
        // "While Using" can be upgraded once from the app; after that only Settings can.
        case .authorizedWhenInUse:
            location = UserDefaults.standard.bool(forKey: Self.askedAlwaysKey) ? .off : .notAsked
        default: location = .off
        }
    }

    func requestLocation() async {
        if location == .off { openSettings(); return }
        UserDefaults.standard.set(LocationReminders.shared.authorization == .authorizedWhenInUse,
                                  forKey: Self.askedAlwaysKey)
        await LocationReminders.shared.requestAlways()
        if LocationReminders.shared.authorization == .authorizedWhenInUse {
            UserDefaults.standard.set(true, forKey: Self.askedAlwaysKey)
        }
        refreshLocation()
    }

    func refresh() async {
        refreshLocation()
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: notifications = .allowed
        case .notDetermined: notifications = .notAsked
        default: notifications = .off
        }
        switch settings.timeSensitiveSetting {
        case .enabled: timeSensitive = .allowed
        case .disabled: timeSensitive = notifications == .allowed ? .off : .notAsked
        default: timeSensitive = .unavailable
        }
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            switch AlarmManager.shared.authorizationState {
            case .authorized: alarms = .allowed
            case .notDetermined: alarms = .notAsked
            default: alarms = .off
            }
        }
        #endif
    }

    func requestNotifications() async {
        if notifications == .off { openSettings(); return }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        await refresh()
        rescheduleReminders()
    }

    func requestAlarms() async {
        if alarms == .off { openSettings(); return }
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            _ = try? await AlarmManager.shared.requestAuthorization()
        }
        #endif
        await refresh()
        rescheduleReminders()
    }

    func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    /// After a permission changes, schedule the reminders that couldn't be scheduled before.
    func rescheduleReminders() {
        guard let store = NotificationManager.shared.session?.store else { return }
        TaskReminders.sync(family: store.family, tasks: store.tasks, memberID: store.currentMemberID)
    }
}

/// Family → Sounds → Reminders & alarms (also from Home's banner).
struct ReminderPermissionsView: View {
    @EnvironmentObject private var store: FamilyStore
    @EnvironmentObject private var gate: PremiumGate
    @ObservedObject private var permissions = ReminderPermissions.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                header

                VStack(spacing: 0) {
                    row(icon: "bell.badge.fill", tint: Theme.brand, title: "Notifications",
                        detail: "Reminders at the right time, and updates when someone finishes a task.",
                        status: permissions.notifications) {
                        Task { await permissions.requestNotifications() }
                    }
                    RowDivider()
                    row(icon: "location.fill", tint: Theme.done, title: "Location",
                        detail: "Choose \"Always\" for 📍 Arriving and Leaving reminders. Your location stays on this phone.",
                        status: permissions.location) {
                        Task { await permissions.requestLocation() }
                    }
                    if permissions.timeSensitive == .off {
                        RowDivider()
                        row(icon: "exclamationmark.circle.fill", tint: Theme.high, title: "Time Sensitive",
                            detail: "Lets ⚡ Urgent tasks get through Focus and Do Not Disturb.",
                            status: .off) {
                            permissions.openSettings()
                        }
                    }
                    if permissions.alarms != .unavailable {
                        RowDivider()
                        alarmsRow
                    }
                }
                .card(padding: 0)
                .padding(.top, 24)

                Text(footnote)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.ink3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .padding(.top, 10)

                if permissions.notifications == .allowed
                    && !permissions.needsAttention(isPremium: store.isPremium, hasPlaceTasks: store.hasMyPlaceTasks) {
                    Label("You're all set. Reminders will arrive on time.", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.done)
                        .frame(maxWidth: .infinity)
                        .padding(14)
                        .background(Theme.doneSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .padding(.top, 20)
                        .transition(.scale(scale: 0.95).combined(with: .opacity))
                }
            }
            .padding(20)
            .animation(.quick, value: permissions.notifications)
            .animation(.quick, value: permissions.alarms)
            .animation(.quick, value: permissions.location)
        }
        .background(Theme.background)
        .navigationTitle("Reminders & alarms")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.background, for: .navigationBar)
        .task { await permissions.refresh() }
        // Coming back from Settings.
        .onChange(of: scenePhase) { phase in
            guard phase == .active else { return }
            Task {
                await permissions.refresh()
                permissions.rescheduleReminders()
            }
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            Image(systemName: "alarm.waves.left.and.right.fill")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 72, height: 72)
                .background(
                    LinearGradient(colors: [Color(hex: 0x5AA8FF), Theme.brand, Color(hex: 0x8A4FE0)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                )
                .shadow(color: Theme.brand.opacity(0.3), radius: 14, y: 8)
            Text("Never miss a task")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(Theme.ink)
                .padding(.top, 6)
            Text("Famtas needs your OK to remind you on time, and to ring for urgent tasks.")
                .font(.system(size: 15))
                .foregroundStyle(Theme.ink2)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }

    @ViewBuilder
    private var alarmsRow: some View {
        if store.isPremium {
            row(icon: "alarm.fill", tint: Theme.urgent, title: "Alarms",
                detail: "⚡ Urgent tasks ring full screen like a call, even when your phone is locked.",
                status: permissions.alarms) {
                Task { await permissions.requestAlarms() }
            }
        } else {
            Button { gate.present(for: .urgentRing, in: store) } label: {
                PermissionRow(icon: "alarm.fill", tint: Theme.urgent, title: "Alarms",
                              detail: "⚡ Urgent tasks ring full screen like a call, even when your phone is locked.") {
                    Text("Premium")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.highText)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Theme.highSoft, in: Capsule())
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var footnote: String {
        if permissions.notifications == .off || permissions.alarms == .off || permissions.timeSensitive == .off
            || permissions.location == .off {
            return "Something was turned off before, so iPhone only lets you change it in Settings → Famtas."
        }
        return "You can change these any time in Settings → Famtas."
    }

    private func row(icon: String, tint: Color, title: String, detail: String,
                     status: ReminderPermissions.Status, action: @escaping () -> Void) -> some View {
        PermissionRow(icon: icon, tint: tint, title: title, detail: detail) {
            switch status {
            case .allowed:
                Label("On", systemImage: "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.done)
            case .notAsked, .off, .unavailable:
                Button(action: action) {
                    Text(status == .off ? "Settings" : "Allow")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Theme.brand, in: Capsule())
                }
                .buttonStyle(PressableStyle())
            }
        }
    }
}

private struct PermissionRow<Trailing: View>: View {
    let icon: String
    let tint: Color
    let title: String
    let detail: String
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(tint, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                Text(detail).font(.system(size: 12.5)).foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }
}

/// Home: shown while reminders can't reach this phone. "Turn on" opens the permissions screen.
struct ReminderPermissionsBanner: View {
    @EnvironmentObject private var store: FamilyStore
    @EnvironmentObject private var router: Router
    @ObservedObject private var permissions = ReminderPermissions.shared
    @Environment(\.scenePhase) private var scenePhase

    /// `-screenshots` (test builds) hides it for App Store screenshots.
    private static var hiddenForScreenshots: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-screenshots")
        #else
        false
        #endif
    }

    private var bannerTitle: String {
        if permissions.notifications != .allowed { return "Reminders are off" }
        if store.hasMyPlaceTasks && permissions.location != .allowed { return "Place reminders are off" }
        return "Urgent tasks can't ring yet"
    }

    var body: some View {
        Group {
            if !permissions.bannerDismissed && !Self.hiddenForScreenshots
                && permissions.needsAttention(isPremium: store.isPremium, hasPlaceTasks: store.hasMyPlaceTasks) {
                HStack(spacing: 12) {
                    Image(systemName: "bell.slash.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.urgent)
                        .frame(width: 34, height: 34)
                        .background(Theme.urgentSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(bannerTitle)
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                        Text("Turn them on so you don't miss a task.")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.ink2)
                    }
                    Spacer(minLength: 4)
                    Button("Turn on") { router.push(.reminderPermissions) }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Theme.brand, in: Capsule())
                        .buttonStyle(PressableStyle())
                    Button { permissions.bannerDismissed = true } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Theme.ink3)
                            .frame(width: 24, height: 24)
                    }
                    .accessibilityLabel("Not now")
                }
                .card(padding: 12)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.quick, value: permissions.needsAttention(isPremium: store.isPremium, hasPlaceTasks: store.hasMyPlaceTasks))
        .animation(.quick, value: permissions.bannerDismissed)
        .task { await permissions.refresh() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { Task { await permissions.refresh() } }
        }
    }
}

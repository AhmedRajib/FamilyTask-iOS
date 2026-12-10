import SwiftUI
import AVFoundation
import AudioToolbox

/// Shows the call screen whenever `NotificationManager.incomingCall` is set.
struct UrgentCallOverlay: View {
    @ObservedObject private var notifications = NotificationManager.shared
    @EnvironmentObject private var session: AppSession

    var body: some View {
        ZStack {
            if let call = notifications.incomingCall {
                UrgentCallView(call: call) { action in handle(action, call) }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.86), value: notifications.incomingCall)
    }

    private func handle(_ action: UrgentCallView.Action, _ call: TaskReminders.UrgentCall) {
        UrgentRinger.shared.stop()
        switch action {
        case .snooze:
            TaskReminders.snooze(call)
        case .done:
            if let store = session.store, let task = store.task(call.taskID), !task.isDone {
                store.toggleDone(call.taskID)
            }
        case .view:
            notifications.openTaskID = call.taskID
        }
        notifications.incomingCall = nil
    }
}

/// Premium "Urgent tasks ring like a call", inside the app: the same full-screen incoming-call
/// screen as Android's UrgentCallActivity. (Over the lock screen, iOS 26+ uses an AlarmKit alarm.)
struct UrgentCallView: View {
    enum Action { case snooze, done, view }

    let call: TaskReminders.UrgentCall
    let onAction: (Action) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0x2A1D6B), Color(hex: 0x3D2FB0), Color(hex: 0x8A2A55)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                Text("FAMTAS · URGENT")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(2)
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.top, 28)

                ZStack {
                    ForEach(0..<2) { i in
                        Circle()
                            .stroke(.white, lineWidth: 1.5)
                            .frame(width: 132, height: 132)
                            .scaleEffect(pulse ? 1.85 : 0.85)
                            .opacity(pulse ? 0 : 0.55)
                            .animation(reduceMotion ? nil :
                                        .easeOut(duration: 2).repeatForever(autoreverses: false).delay(Double(i)),
                                       value: pulse)
                    }
                    Image("AppLogo")
                        .resizable()
                        .frame(width: 104, height: 104)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
                }
                .padding(.top, 56)

                Text(call.title)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.top, 48)
                Text(call.body)
                    .font(.system(size: 17))
                    .foregroundStyle(.white.opacity(0.88))
                    .multilineTextAlignment(.center)
                    .padding(.top, 10)

                Spacer()

                HStack(alignment: .top) {
                    button("Snooze \(TaskReminders.snoozeMinutes) min", icon: "zzz",
                           background: .white.opacity(0.22), foreground: .white) { onAction(.snooze) }
                    button("Done", icon: "checkmark", background: Theme.done, foreground: .white, big: true) {
                        onAction(.done)
                    }
                    button("View task", icon: "checklist", background: .white,
                           foreground: Color(hex: 0x3D2FB0)) { onAction(.view) }
                }
                .padding(.bottom, 28)
            }
            .padding(.horizontal, 28)
        }
        .onAppear { pulse = true }
        .accessibilityAddTraits(.isModal)
    }

    private func button(_ title: String, icon: String, background: Color, foreground: Color,
                        big: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: big ? 30 : 22, weight: .semibold))
                    .foregroundStyle(foreground)
                    .frame(width: big ? 76 : 62, height: big ? 76 : 62)
                    .background(background, in: Circle())
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(title)
    }
}

/// Loops the chosen urgent ringtone (and vibrates, if on) while the call screen shows.
/// Stops after a minute, like Android's UrgentRinger.
final class UrgentRinger {
    static let shared = UrgentRinger()
    static let maxRingSeconds: TimeInterval = 60

    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var stopAt = Date.distantPast

    func start() {
        stop()
        stopAt = .now.addingTimeInterval(Self.maxRingSeconds)
        let settings = SoundSettings.shared
        let toneID = settings.effective(.ringtone)
        if toneID != ToneLibrary.silentID, let url = ToneLibrary.fileURL(for: toneID) {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try? AVAudioSession.sharedInstance().setActive(true)
            player = try? AVAudioPlayer(contentsOf: url)
            player?.numberOfLoops = -1
            player?.play()
        }
        let usesSystemTone = player == nil && toneID != ToneLibrary.silentID
        let vibrate = settings.vibrate
        guard usesSystemTone || vibrate else { return }
        // "iPhone default" has no file: repeat the system alert. Vibration repeats alongside.
        timer = Timer.scheduledTimer(withTimeInterval: 1.6, repeats: true) { [weak self] _ in
            guard let self else { return }
            if Date.now > self.stopAt { self.stop(); return }
            if usesSystemTone { AudioServicesPlaySystemSound(1005) }
            if vibrate { AudioServicesPlaySystemSound(kSystemSoundID_Vibrate) }
        }
        timer?.fire()
        if player != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.maxRingSeconds) { [weak self] in
                if let self, Date.now >= self.stopAt { self.stop() }
            }
        }
    }

    func stop() {
        player?.stop()
        player = nil
        timer?.invalidate()
        timer = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

#Preview {
    UrgentCallView(call: .init(taskID: UUID(), title: "⚡ Urgent from Nadia",
                               body: "Pick up Ali from school — Today · 3:30 PM")) { _ in }
}

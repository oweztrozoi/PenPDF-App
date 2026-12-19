import SwiftUI
import UIKit

extension TimerRingLogic.RGB {
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: 1) }
}

/// The ring at the start of the reader's capsule. It fills up with the time: for an exam green, in the
/// last five minutes ever redder; for a Pomodoro in the colour of the phase. A tap tells the rest
/// briefly; held, it offers what the timer button does (the time left, pausing, ending, starting the other timer or
/// another duration: TimerMenuItems). Not there while no timer runs or when the settings hide it.
struct TimerRing: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var timer: ExamTimer
    /// Asks for a duration of one's own ("Andere Dauer …"); nil: the menu offers pausing and ending only.
    var askMinutes: (() -> Void)?
    @AppStorage(TimerSettings.Key.display) private var display = TimerSettings.Display.ring.rawValue

    var body: some View {
        let style = TimerSettings.Display(rawValue: display) ?? .ring
        if timer.isActive, style != .off {
            Menu {
                if let askMinutes {
                    TimerMenuItems(timer: timer, askMinutes: askMinutes)
                } else {
                    if !timer.hasEnded {
                        Button { timer.togglePause() } label: {
                            Label(timer.isPaused ? tr("Fortsetzen") : tr("Pausieren"), systemImage: timer.isPaused ? "play.circle" : "pause.circle")
                        }
                    }
                    Button(role: .destructive) { timer.stop() } label: {
                        Label(timer.mode == .pomodoro ? tr("Pomodoro beenden") : tr("Timer beenden"), systemImage: "stop.circle")
                    }
                }
            } label: {
                // Only the ring follows the clock; the reader around it is not drawn anew.
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    face(timer.ring(at: context.date), minutes: style == .ringMinutes)
                }
            } primaryAction: {
                timer.showStatus()
            }
            .menuOrder(.fixed)
            .accessibilityLabel(timer.mode == .pomodoro ? tr("Pomodoro") : tr("Prüfungs-Timer"))
            .accessibilityValue(timer.statusText)
        }
    }

    private func face(_ ring: TimerRingLogic.Ring?, minutes: Bool) -> some View {
        let ring = ring ?? TimerRingLogic.Ring(fraction: 0, color: TimerRingLogic.green, minutesLeft: 0)
        let color = ring.color.color
        return HStack(spacing: 7) {
            ZStack {
                Circle().stroke(color.opacity(0.3), lineWidth: 3.5)
                Circle().trim(from: 0, to: ring.fraction)
                    .stroke(color, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if timer.isPaused {
                    Image(systemName: "pause.fill").font(.system(size: 7, weight: .black)).foregroundStyle(.primary)
                }
            }
            .frame(width: 20, height: 20)
            if minutes {
                Text(tr("\(ring.minutesLeft) min"))
                    .font(.footnote.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(.primary)
            }
        }
        .opacity(timer.isPaused ? 0.6 : 1)
        .padding(.horizontal, minutes ? 10 : 0)
        .frame(minWidth: 40, minHeight: 40)
        .contentShape(Rectangle())
    }
}

/// What the timers say for a few seconds: notices as a small capsule (under the reader's bar, or at the
/// bottom of the library). Takes no touches, so the writing goes on underneath. The end of an exam is not
/// here but in `TimerBannerWindow`, above sheets and alerts.
struct TimerOverlay: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var timer: ExamTimer
    var noticesAtTop = true

    var body: some View {
        ZStack {
            Color.clear
            if let message = timer.message {
                note(message)
                    .padding(.top, noticesAtTop ? ChromeMetrics.margin + 48 : 0)
                    .padding(.bottom, noticesAtTop ? 0 : 36)
                    .padding(.horizontal, ChromeMetrics.margin)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: noticesAtTop ? .topTrailing : .bottom)
                    .id(message.id)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: noticesAtTop ? .topTrailing : .bottom)))
            }
        }
        .animation(.spring(duration: 0.3), value: timer.message)
        .allowsHitTesting(false)
    }

    private func note(_ message: ExamTimer.Message) -> some View {
        HStack(spacing: 8) {
            if let phase = message.phase {
                Circle().fill(PomodoroLogic.color(phase).color).frame(width: 10, height: 10)
            } else {
                Image(systemName: "timer").font(.subheadline.weight(.semibold))
            }
            Text(message.text).font(.subheadline.weight(.semibold))
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background { GlassBackdrop(shape: Capsule()) }
    }
}

/// The end of an exam as a red card in the middle.
struct TimerBannerCard: View {
    @Environment(\.appLanguage) private var appLanguage
    let banner: ExamTimer.Banner

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "timer").font(.system(size: 30, weight: .semibold))
            Text(banner.text).font(.system(size: 34, weight: .bold))
            if let detail = banner.detail {
                Text(detail).font(.headline).opacity(0.85)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 44).padding(.vertical, 24)
        .background {
            RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Color(red: 0.84, green: 0.13, blue: 0.11).opacity(0.94))
        }
        .shadow(color: .black.opacity(0.35), radius: 24, y: 8)
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// „Zeit abgelaufen“ above everything the app shows, sheets and alerts included: a window of its own over the
/// scene. It takes no touches (they go through to the canvas below), never becomes the key window (the keyboard
/// and the Pencil stay where they are), and leaves the status bar, the home indicator and the rotation to the
/// app's own window.
@MainActor
final class TimerBannerWindow {
    static let shared = TimerBannerWindow()

    private var window: PassThroughWindow?

    func show(_ banner: ExamTimer.Banner) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return }
        let window = self.window?.windowScene === scene ? self.window! : PassThroughWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.backgroundColor = .clear
        window.isUserInteractionEnabled = false
        let host = BannerHost(rootView: TimerBannerCard(banner: banner))
        host.view.backgroundColor = .clear
        window.rootViewController = host
        if window.isHidden {
            window.alpha = 0
            window.isHidden = false
            UIView.animate(withDuration: 0.3) { window.alpha = 1 }
        }
        self.window = window
        host.setNeedsStatusBarAppearanceUpdate()
        host.setNeedsUpdateOfHomeIndicatorAutoHidden()
        UIAccessibility.post(notification: .announcement, argument: ([banner.text] + [banner.detail].compactMap { $0 }).joined(separator: " "))
    }

    func hide() {
        guard let window else { return }
        self.window = nil
        UIView.animate(withDuration: 0.3, animations: { window.alpha = 0 }) { _ in
            window.isHidden = true
            window.rootViewController = nil
        }
    }
}

/// A window that is only looked at.
final class PassThroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
    override var canBecomeKey: Bool { false }
}

/// Hosts the banner and hands the questions of the status bar, the home indicator and the rotation to what the
/// app's own window shows full screen (the reader hides the status bar, the library does not).
private final class BannerHost: UIHostingController<TimerBannerCard> {
    private var below: UIViewController? {
        guard let scene = view.window?.windowScene ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return nil }
        let windows = scene.windows.filter { !($0 is PassThroughWindow) && !$0.isHidden }
        var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController
        // Sheets and alerts leave these questions to what they cover; a full-screen cover takes them over.
        while let next = top?.presentedViewController, next.modalPresentationCapturesStatusBarAppearance
                || [.fullScreen, .overFullScreen].contains(next.modalPresentationStyle) {
            top = next
        }
        return top
    }

    private func leaf(_ next: (UIViewController) -> UIViewController?) -> UIViewController? {
        var current = below
        while let controller = current, let child = next(controller), child !== controller { current = child }
        return current
    }

    override var prefersStatusBarHidden: Bool { leaf { $0.childForStatusBarHidden }?.prefersStatusBarHidden ?? false }
    override var preferredStatusBarStyle: UIStatusBarStyle { leaf { $0.childForStatusBarStyle }?.preferredStatusBarStyle ?? .default }
    override var prefersHomeIndicatorAutoHidden: Bool { leaf { $0.childForHomeIndicatorAutoHidden }?.prefersHomeIndicatorAutoHidden ?? false }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { below?.supportedInterfaceOrientations ?? .all }
}

/// The timers' part of the reader's menu: what runs, with pausing and ending, and the starts.
struct TimerMenuItems: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var timer: ExamTimer
    /// Asks for a duration of one's own.
    var askMinutes: () -> Void

    var body: some View {
        if timer.isActive {
            Text(timer.menuText)
            if !timer.hasEnded {
                Button { timer.togglePause() } label: {
                    Label(timer.isPaused ? tr("Fortsetzen") : tr("Pausieren"), systemImage: timer.isPaused ? "play.circle" : "pause.circle")
                }
            }
            Button(role: .destructive) { timer.stop() } label: {
                Label(timer.mode == .pomodoro ? tr("Pomodoro beenden") : tr("Timer beenden"), systemImage: "stop.circle")
            }
        }
        if timer.mode != .exam || timer.hasEnded {
            Menu {
                ForEach([30, 45, 60, 90, 120, 180], id: \.self) { minutes in
                    Button(tr("\(minutes) min")) { timer.request(.exam(minutes: minutes)) }
                }
                Button(tr("Andere Dauer …"), action: askMinutes)
            } label: {
                Label(tr("Prüfungs-Timer"), systemImage: "timer")
            }
        }
        if timer.mode != .pomodoro {
            let plan = TimerSettings.load().plan
            Button { timer.request(.pomodoro) } label: {
                Label(tr("Pomodoro (\(plan.work)/\(plan.shortBreak) min)"), systemImage: "repeat.circle")
            }
        }
    }
}

/// Asks before a start ends the timer that runs.
struct TimerSwitchConfirmation: ViewModifier {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var timer: ExamTimer

    func body(content: Content) -> some View {
        content.alert(timer.mode == .pomodoro ? tr("Pomodoro läuft noch") : tr("Prüfungs-Timer läuft noch"),
                      isPresented: Binding(get: { timer.pendingStart != nil }, set: { if !$0 { timer.pendingStart = nil } })) {
            Button(tr("Beenden und starten"), role: .destructive) { timer.confirmPendingStart() }
            Button(tr("Abbrechen"), role: .cancel) {}
        } message: {
            Text(question)
        }
    }

    private var question: String {
        switch timer.pendingStart {
        case let .exam(minutes): return tr("Der Pomodoro wird beendet und ein Prüfungs-Timer über \(minutes) min gestartet.")
        case .pomodoro: return tr("Der Prüfungs-Timer wird beendet und ein Pomodoro gestartet.")
        case nil: return ""
        }
    }
}

import SwiftUI

/// The settings of the exam timer and the Pomodoro: two sections, how the timers show and speak up, then the
/// Pomodoro's times. Stored in UserDefaults like the others and mirrored into the configuration file in Drive.
struct TimerSettingsSection: View {
    @Environment(\.appLanguage) private var appLanguage
    @AppStorage(TimerSettings.Key.display) private var display = TimerSettings.Display.ring.rawValue
    @AppStorage(TimerSettings.Key.every) private var every = 20
    @AppStorage(TimerSettings.Key.before10) private var before10 = false
    @AppStorage(TimerSettings.Key.before5) private var before5 = true
    @AppStorage(TimerSettings.Key.before1) private var before1 = false
    @AppStorage(TimerSettings.Key.toast) private var toast = true
    @AppStorage(TimerSettings.Key.haptic) private var haptic = true
    @AppStorage(TimerSettings.Key.sound) private var sound = false
    @AppStorage(TimerSettings.Key.notification) private var notification = false
    @AppStorage(TimerSettings.Key.work) private var work = 25
    @AppStorage(TimerSettings.Key.shortBreak) private var shortBreak = 5
    @AppStorage(TimerSettings.Key.longBreak) private var longBreak = 15
    @AppStorage(TimerSettings.Key.rounds) private var rounds = 4
    /// The system's permission for notifications on this iPad, looked up when the settings open and when the
    /// app comes back from the iPad's settings. Until it is known, nothing is claimed.
    @State private var permission = TimerNotificationLogic.Permission.allowed
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Section {
            Picker(tr("Anzeige im Dokument"), selection: $display) {
                Text(tr("Ring")).tag(TimerSettings.Display.ring.rawValue)
                Text(tr("Ring mit Minuten")).tag(TimerSettings.Display.ringMinutes.rawValue)
                Text(tr("Nichts")).tag(TimerSettings.Display.off.rawValue)
            }
            Picker(tr("Hinweis alle"), selection: $every) {
                ForEach(TimerSettings.everyChoices, id: \.self) { minutes in
                    Text(minutes == 0 ? tr("Aus") : tr("\(minutes) min")).tag(minutes)
                }
            }
            Toggle(tr("Hinweis 10 min vor dem Ende"), isOn: $before10)
            Toggle(tr("Hinweis 5 min vor dem Ende"), isOn: $before5)
            Toggle(tr("Hinweis 1 min vor dem Ende"), isOn: $before1)
            Toggle(tr("Hinweise einblenden"), isOn: $toast)
            Toggle(tr("Haptisches Feedback"), isOn: $haptic)
            Toggle(tr("Ton bei Ende und Phasenwechsel"), isOn: $sound)
            Toggle(tr("Mitteilung, wenn PenPDF nicht offen ist"), isOn: notificationChoice)
            if let hint = TimerNotificationLogic.hint(wanted: notification, permission: permission) {
                Text(hint).font(.footnote).foregroundStyle(permission == .denied ? Color.orange : Color.secondary)
            }
        } header: {
            Text(tr("Anzeige und Hinweise"))
        }
        // On the first section only: modifiers on both would run twice.
        .task { await lookUpPermission() }
        .onChange(of: phase) { _, new in
            if new == .active { Task { await lookUpPermission() } }
        }
        Section {
            minutesStepper(tr("Pomodoro: Arbeit"), value: $work, range: TimerSettings.workRange)
            Stepper(tr("Pomodoro: kurze Pause \(shortBreak) min"), value: $shortBreak, in: TimerSettings.shortBreakRange)
            minutesStepper(tr("Pomodoro: lange Pause"), value: $longBreak, range: TimerSettings.longBreakRange)
            Stepper(rounds == 1 ? tr("Lange Pause nach 1 Runde") : tr("Lange Pause nach \(rounds) Runden"), value: $rounds, in: TimerSettings.roundsRange)
        } header: {
            Text(tr("Pomodoro"))
        } footer: {
            Text(tr("Start im Dokument über „…“. Der Ring sitzt oben rechts in der Leiste und füllt sich mit der Zeit: beim Prüfungs-Timer grün, in den letzten 5 Minuten zunehmend rot; beim Pomodoro in der Farbe der Phase. Tippen zeigt die Restzeit, Halten pausiert oder beendet. Das Ende kommt immer als „Zeit abgelaufen“ in der Mitte, auch wenn PenPDF gerade nicht offen war. Neue Pomodoro-Zeiten gelten ab dem nächsten Start. Das iPad selbst vibriert nicht; Haptik ist höchstens im Apple Pencil Pro zu spüren."))
        }
    }

    /// Shown on only while the system allows the notifications; switched on, the system is asked first. The
    /// wish itself stays as set (it travels to other iPads with the configuration file).
    private var notificationChoice: Binding<Bool> {
        Binding(get: { TimerNotificationLogic.toggle(wanted: notification, permission: permission) }, set: { on in
            notification = on
            guard on else {
                ExamTimer.shared.scheduleNotifications()
                return
            }
            Task {
                permission = await ExamTimer.notificationPermission(asking: true)
                ExamTimer.shared.scheduleNotifications()
            }
        })
    }

    private func lookUpPermission() async {
        permission = await ExamTimer.notificationPermission(asking: false)
    }

    /// Single minutes up to five, then fives.
    private func minutesStepper(_ title: String, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        Stepper {
            Text(tr("\(title) \(value.wrappedValue) min"))
        } onIncrement: {
            value.wrappedValue = TimerSettings.step(value.wrappedValue, up: true, in: range)
        } onDecrement: {
            value.wrappedValue = TimerSettings.step(value.wrappedValue, up: false, in: range)
        }
    }
}

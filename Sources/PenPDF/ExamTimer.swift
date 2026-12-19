import Foundation
#if canImport(Combine)
import Combine
#endif
#if canImport(UIKit)
import AudioToolbox
import UIKit
import UserNotifications
#endif

/// When the exam timer speaks up: every so many minutes, some minutes before the end, and at the end.
/// The defaults are the timer as it always was: every 20 minutes and five minutes before the end.
enum ExamTimerLogic {
    struct Notice: Equatable {
        enum Kind: Equatable {
            case interval, warning, end
            /// A Pomodoro's change of phase.
            case phase
        }

        /// Seconds after the start.
        var at: TimeInterval
        var text: String
        var kind: Kind = .interval
    }

    static var endText: String { tr("Zeit abgelaufen") }

    static func minutes(_ seconds: TimeInterval) -> Int { Int((seconds / 60).rounded()) }

    /// All notices of a timer of `duration` seconds, in order: one every `every` minutes (0: none), one
    /// `before` minutes before the end each, and the end.
    static func notices(duration: TimeInterval, every: Int = 20, before: Set<Int> = [5]) -> [Notice] {
        var notices: [Notice] = []
        // A warning needs time before it; on a short timer it falls away.
        let warnings = before.filter { $0 > 0 && duration > TimeInterval($0) * 60 }.sorted(by: >)
        // A mark from the first warning on would only repeat what the warnings say.
        let cutoff = warnings.first.map { duration - TimeInterval($0) * 60 } ?? duration
        if every > 0 {
            var mark = TimeInterval(every) * 60
            while mark < cutoff {
                notices.append(Notice(at: mark, text: tr("\(minutes(mark)) min vorbei – noch \(minutes(duration - mark)) min"), kind: .interval))
                mark += TimeInterval(every) * 60
            }
        }
        for minutes in warnings {
            notices.append(Notice(at: duration - TimeInterval(minutes) * 60,
                                  text: minutes == 1 ? tr("Noch 1 Minute") : tr("Noch \(minutes) Minuten"), kind: .warning))
        }
        notices.append(Notice(at: duration, text: endText, kind: .end))
        return notices
    }

    /// The notice to show now: the latest one that became due after `shown` seconds and by `elapsed`.
    /// Several can be due at once after the app was away; only the newest still matters.
    static func due(duration: TimeInterval, shown: TimeInterval, elapsed: TimeInterval,
                    every: Int = 20, before: Set<Int> = [5]) -> Notice? {
        notices(duration: duration, every: every, before: before).last { $0.at > shown && $0.at <= elapsed }
    }

    /// Seconds the timer has run: since the start, less the pauses, standing still while paused.
    static func elapsed(start: Date, now: Date, pausedAt: Date?, pausedTotal: TimeInterval) -> TimeInterval {
        max(0, (pausedAt ?? now).timeIntervalSince(start) - pausedTotal)
    }

    static func remaining(duration: TimeInterval, elapsed: TimeInterval) -> String {
        let left = max(0, duration - elapsed)
        let total = Int((left / 60).rounded(.up))
        return total >= 60 ? tr("\(total / 60) h \(total % 60) min") : tr("\(total) min")
    }

    /// What a tap on the ring says.
    static func status(duration: TimeInterval, elapsed: TimeInterval, paused: Bool) -> String {
        if elapsed >= duration {
            let over = Int((elapsed - duration) / 60)
            return over < 1 ? endText : tr("\(endText) – vor \(over) min")
        }
        let rest = remaining(duration: duration, elapsed: elapsed)
        return paused ? tr("Pausiert – noch \(rest)") : tr("Noch \(rest)")
    }

    /// The first line of the timer's part of the reader's menu.
    static func menuText(duration: TimeInterval, elapsed: TimeInterval, paused: Bool) -> String {
        if elapsed >= duration { return tr("Prüfungs-Timer: \(endText)") }
        return tr("Prüfungs-Timer\(paused ? tr(" pausiert") : ""): noch \(remaining(duration: duration, elapsed: elapsed))")
    }
}

/// The ring in the reader as numbers: how much of the time is gone, and its colour.
enum TimerRingLogic {
    struct RGB: Equatable {
        var red: Double
        var green: Double
        var blue: Double
    }

    struct Ring: Equatable {
        /// Share of the time gone, 0…1: the ring fills up.
        var fraction: Double
        var color: RGB
        /// Minutes left, rounded up.
        var minutesLeft: Int
    }

    /// The last minutes, in which the ring turns from green to red.
    static let warning: TimeInterval = 5 * 60
    /// Hue, saturation and brightness of the system's green and red (dark mode).
    static let start = (hue: 135.0 / 360, saturation: 0.77, brightness: 0.82)
    static let end = (hue: 3.0 / 360, saturation: 0.77, brightness: 1.0)

    static var green: RGB { rgb(hue: start.hue, saturation: start.saturation, brightness: start.brightness) }
    static var red: RGB { rgb(hue: end.hue, saturation: end.saturation, brightness: end.brightness) }

    static func fraction(duration: TimeInterval, elapsed: TimeInterval) -> Double {
        guard duration > 0 else { return 1 }
        return min(max(elapsed / duration, 0), 1)
    }

    /// How far the colour has gone from green to red: 0 while more than five minutes are left, 1 at the
    /// end. A timer of five minutes or less turns over its whole length.
    static func warmth(duration: TimeInterval, elapsed: TimeInterval) -> Double {
        let window = min(warning, duration)
        guard window > 0 else { return 1 }
        return min(max(1 - (duration - elapsed) / window, 0), 1)
    }

    /// Green over yellow and orange to red: the hue moves, without a muddy middle.
    static func blend(_ warmth: Double) -> RGB {
        let t = min(max(warmth, 0), 1)
        func mix(_ a: Double, _ b: Double) -> Double { a * (1 - t) + b * t }
        return rgb(hue: mix(start.hue, end.hue), saturation: mix(start.saturation, end.saturation),
                   brightness: mix(start.brightness, end.brightness))
    }

    static func rgb(hue: Double, saturation: Double, brightness: Double) -> RGB {
        let sector = (hue - hue.rounded(.down)) * 6
        let f = sector - sector.rounded(.down)
        let p = brightness * (1 - saturation), q = brightness * (1 - saturation * f), u = brightness * (1 - saturation * (1 - f))
        switch Int(sector) % 6 {
        case 0: return RGB(red: brightness, green: u, blue: p)
        case 1: return RGB(red: q, green: brightness, blue: p)
        case 2: return RGB(red: p, green: brightness, blue: u)
        case 3: return RGB(red: p, green: q, blue: brightness)
        case 4: return RGB(red: u, green: p, blue: brightness)
        default: return RGB(red: brightness, green: p, blue: q)
        }
    }

    static func exam(duration: TimeInterval, elapsed: TimeInterval) -> Ring {
        Ring(fraction: fraction(duration: duration, elapsed: elapsed), color: blend(warmth(duration: duration, elapsed: elapsed)),
             minutesLeft: Int((max(0, duration - elapsed) / 60).rounded(.up)))
    }
}

/// Work and breaks in turn: a short break after each round of work, a long one after the last round
/// of a set, then the next set. It runs until it is stopped.
enum PomodoroLogic {
    /// Minutes, and the rounds of work before the long break.
    struct Plan: Equatable {
        var work = 25
        var shortBreak = 5
        var longBreak = 15
        var rounds = 4

        init() {}

        init(work: Int, shortBreak: Int, longBreak: Int, rounds: Int) {
            self.work = work
            self.shortBreak = shortBreak
            self.longBreak = longBreak
            self.rounds = rounds
        }

        /// As it is kept for a running Pomodoro: [work, short break, long break, rounds].
        var stored: [Int] { [work, shortBreak, longBreak, rounds] }

        init?(stored: [Int]) {
            guard stored.count == 4, TimerSettings.workRange.contains(stored[0]), TimerSettings.shortBreakRange.contains(stored[1]),
                  TimerSettings.longBreakRange.contains(stored[2]), TimerSettings.roundsRange.contains(stored[3]) else { return nil }
            self.init(work: stored[0], shortBreak: stored[1], longBreak: stored[2], rounds: stored[3])
        }
    }

    enum Kind: String, Equatable {
        case work, shortBreak, longBreak

        var name: String {
            switch self {
            case .work: return tr("Arbeit")
            case .shortBreak: return tr("Kurze Pause")
            case .longBreak: return tr("Lange Pause")
            }
        }
    }

    struct Phase: Equatable {
        var kind: Kind
        /// The round of work in its set, 1…rounds; for a break the round just done.
        var round: Int
        /// The set, counted from 1: it grows with every long break gone by.
        var set: Int
        /// Seconds of running time.
        var start: TimeInterval
        var end: TimeInterval
    }

    /// The phase at `elapsed` seconds of running time. A phase begins at its start and ends before its end.
    static func phase(at elapsed: TimeInterval, plan: Plan) -> Phase {
        let work = TimeInterval(plan.work * 60), short = TimeInterval(plan.shortBreak * 60), long = TimeInterval(plan.longBreak * 60)
        let rounds = max(1, plan.rounds)
        let cycle = TimeInterval(rounds) * work + TimeInterval(rounds - 1) * short + long
        let t = max(0, elapsed)
        let done = cycle > 0 ? (t / cycle).rounded(.down) : 0
        var at = done * cycle
        for round in 1...rounds {
            if t < at + work { return Phase(kind: .work, round: round, set: Int(done) + 1, start: at, end: at + work) }
            at += work
            let last = round == rounds
            let rest = last ? long : short
            if t < at + rest { return Phase(kind: last ? .longBreak : .shortBreak, round: round, set: Int(done) + 1, start: at, end: at + rest) }
            at += rest
        }
        // Only a rounding at the very end of a set gets here: the next set begins.
        return Phase(kind: .work, round: 1, set: Int(done) + 2, start: at, end: at + work)
    }

    /// The next `count` phases after the one at `elapsed`, each from its start.
    static func changes(after elapsed: TimeInterval, count: Int, plan: Plan) -> [Phase] {
        var phases: [Phase] = []
        var current = phase(at: elapsed, plan: plan)
        for _ in 0..<max(0, count) {
            current = phase(at: current.end, plan: plan)
            phases.append(current)
        }
        return phases
    }

    /// What is said when a phase begins.
    static func announcement(of phase: Phase, plan: Plan) -> String {
        switch phase.kind {
        case .work: return tr("Arbeit – Runde \(phase.round) von \(plan.rounds), \(plan.work) min")
        case .shortBreak: return tr("Kurze Pause – \(plan.shortBreak) min")
        case .longBreak: return tr("Lange Pause – \(plan.longBreak) min")
        }
    }

    /// The change of phase to announce now: the start of the phase that runs, if it came after `shown`.
    /// After hours away that is the newest change only.
    static func due(plan: Plan, shown: TimeInterval, elapsed: TimeInterval) -> ExamTimerLogic.Notice? {
        let current = phase(at: elapsed, plan: plan)
        guard current.start > shown, current.start > 0 else { return nil }
        return ExamTimerLogic.Notice(at: current.start, text: announcement(of: current, plan: plan), kind: .phase)
    }

    static func status(plan: Plan, elapsed: TimeInterval, paused: Bool) -> String {
        let current = phase(at: elapsed, plan: plan)
        let rest = ExamTimerLogic.remaining(duration: current.end, elapsed: elapsed)
        let text = current.kind == .work ? tr("Arbeit · Runde \(current.round) von \(plan.rounds) · noch \(rest)") : tr("\(current.kind.name) · noch \(rest)")
        return paused ? tr("Pausiert – \(text)") : text
    }

    static func menuText(plan: Plan, elapsed: TimeInterval, paused: Bool) -> String {
        "Pomodoro\(paused ? tr(" pausiert") : ""): \(status(plan: plan, elapsed: elapsed, paused: false))"
    }

    /// Tomato red for work, green for the short and blue for the long break.
    static func color(_ kind: Kind) -> TimerRingLogic.RGB {
        switch kind {
        case .work: return TimerRingLogic.RGB(red: 1.0, green: 0.45, blue: 0.25)
        case .shortBreak: return TimerRingLogic.green
        case .longBreak: return TimerRingLogic.RGB(red: 0.30, green: 0.65, blue: 1.0)
        }
    }

    static func ring(plan: Plan, elapsed: TimeInterval) -> TimerRingLogic.Ring {
        let current = phase(at: elapsed, plan: plan)
        let length = current.end - current.start
        return TimerRingLogic.Ring(fraction: length > 0 ? min(max((elapsed - current.start) / length, 0), 1) : 1,
                                   color: color(current.kind),
                                   minutesLeft: Int((max(0, current.end - max(0, elapsed)) / 60).rounded(.up)))
    }
}

/// How the exam timer and the Pomodoro speak up and what the Pomodoro's phases last, as UserDefaults
/// and the configuration file hold it. Whatever is missing or invalid keeps its default.
struct TimerSettings: Equatable {
    enum Display: String, CaseIterable {
        case ring
        case ringMinutes = "ring_minutes"
        case off = "none"
    }

    enum Key {
        static let display = "timerDisplay"
        static let every = "examNoticeEvery"
        static let before10 = "examNotice10Before"
        static let before5 = "examNotice5Before"
        static let before1 = "examNotice1Before"
        static let toast = "timerToast"
        static let haptic = "timerHaptic"
        static let sound = "timerSound"
        static let notification = "timerNotification"
        static let work = "pomodoroWork"
        static let shortBreak = "pomodoroShortBreak"
        static let longBreak = "pomodoroLongBreak"
        static let rounds = "pomodoroRounds"
    }

    /// The ring in the reader, with or without the minutes left, or nothing.
    var display = Display.ring
    /// A notice every so many minutes; 0 for none.
    var every = 20
    /// Notices so many minutes before the end. The end itself always comes.
    var before: Set<Int> = [5]
    /// Notices are shown (the end always is) …
    var toast = true
    /// … and felt.
    var haptic = true
    /// A sound at the end and at a Pomodoro's change of phase.
    var sound = false
    /// A notification of the system for the end or a change of phase while the app is not in front.
    var notification = false
    var plan = PomodoroLogic.Plan()

    static let everyChoices = [0, 10, 15, 20, 30]
    static let beforeChoices = [10, 5, 1]
    static let workRange = 1...120
    static let shortBreakRange = 1...60
    static let longBreakRange = 1...120
    static let roundsRange = 1...10

    init() {}

    /// From the `settings` object of the configuration file.
    init(settings: [String: Any]) {
        if let raw = settings["timer_display"] as? String, let display = Display(rawValue: raw) { self.display = display }
        if let every = Self.int(settings["exam_notice_every_minutes"]), Self.everyChoices.contains(every) { self.every = every }
        if let list = settings["exam_notice_before_end_minutes"] as? [Any] {
            let minutes = list.map(Self.int)
            if minutes.allSatisfy({ $0.map(Self.beforeChoices.contains) ?? false }) { before = Set(minutes.compactMap { $0 }) }
        }
        toast = Self.bool(settings["timer_notice_toast"]) ?? toast
        haptic = Self.bool(settings["timer_notice_haptic"]) ?? haptic
        sound = Self.bool(settings["timer_sound"]) ?? sound
        notification = Self.bool(settings["timer_system_notification"]) ?? notification
        plan.work = Self.int(settings["pomodoro_work_minutes"], in: Self.workRange) ?? plan.work
        plan.shortBreak = Self.int(settings["pomodoro_short_break_minutes"], in: Self.shortBreakRange) ?? plan.shortBreak
        plan.longBreak = Self.int(settings["pomodoro_long_break_minutes"], in: Self.longBreakRange) ?? plan.longBreak
        plan.rounds = Self.int(settings["pomodoro_rounds_before_long_break"], in: Self.roundsRange) ?? plan.rounds
    }

    /// Into the `settings` object of the configuration file.
    func write(to settings: inout [String: Any]) {
        settings["timer_display"] = display.rawValue
        settings["exam_notice_every_minutes"] = every
        settings["exam_notice_before_end_minutes"] = before.sorted(by: >)
        settings["timer_notice_toast"] = toast
        settings["timer_notice_haptic"] = haptic
        settings["timer_sound"] = sound
        settings["timer_system_notification"] = notification
        settings["pomodoro_work_minutes"] = plan.work
        settings["pomodoro_short_break_minutes"] = plan.shortBreak
        settings["pomodoro_long_break_minutes"] = plan.longBreak
        settings["pomodoro_rounds_before_long_break"] = plan.rounds
    }

    static func load(from defaults: UserDefaults = .standard) -> TimerSettings {
        var settings = TimerSettings()
        if let raw = defaults.string(forKey: Key.display), let display = Display(rawValue: raw) { settings.display = display }
        if let every = defaults.object(forKey: Key.every) as? Int, everyChoices.contains(every) { settings.every = every }
        for (key, minutes) in [(Key.before10, 10), (Key.before5, 5), (Key.before1, 1)] {
            guard let on = defaults.object(forKey: key) as? Bool else { continue }
            if on { settings.before.insert(minutes) } else { settings.before.remove(minutes) }
        }
        settings.toast = defaults.object(forKey: Key.toast) as? Bool ?? settings.toast
        settings.haptic = defaults.object(forKey: Key.haptic) as? Bool ?? settings.haptic
        settings.sound = defaults.object(forKey: Key.sound) as? Bool ?? settings.sound
        settings.notification = defaults.object(forKey: Key.notification) as? Bool ?? settings.notification
        func stored(_ key: String, in range: ClosedRange<Int>) -> Int? {
            guard let value = defaults.object(forKey: key) as? Int, range.contains(value) else { return nil }
            return value
        }
        settings.plan.work = stored(Key.work, in: workRange) ?? settings.plan.work
        settings.plan.shortBreak = stored(Key.shortBreak, in: shortBreakRange) ?? settings.plan.shortBreak
        settings.plan.longBreak = stored(Key.longBreak, in: longBreakRange) ?? settings.plan.longBreak
        settings.plan.rounds = stored(Key.rounds, in: roundsRange) ?? settings.plan.rounds
        return settings
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(display.rawValue, forKey: Key.display)
        defaults.set(every, forKey: Key.every)
        defaults.set(before.contains(10), forKey: Key.before10)
        defaults.set(before.contains(5), forKey: Key.before5)
        defaults.set(before.contains(1), forKey: Key.before1)
        defaults.set(toast, forKey: Key.toast)
        defaults.set(haptic, forKey: Key.haptic)
        defaults.set(sound, forKey: Key.sound)
        defaults.set(notification, forKey: Key.notification)
        defaults.set(plan.work, forKey: Key.work)
        defaults.set(plan.shortBreak, forKey: Key.shortBreak)
        defaults.set(plan.longBreak, forKey: Key.longBreak)
        defaults.set(plan.rounds, forKey: Key.rounds)
    }

    /// One step of a minutes stepper: single minutes up to five, then fives.
    static func step(_ value: Int, up: Bool, in range: ClosedRange<Int>) -> Int {
        let next: Int
        if up {
            next = value < 5 ? value + 1 : (value / 5 + 1) * 5
        } else {
            next = value <= 5 ? value - 1 : (value % 5 == 0 ? value - 5 : value / 5 * 5)
        }
        return min(max(next, range.lowerBound), range.upperBound)
    }

    // JSONSerialization hands out numbers for booleans and the other way round; only the real kind counts.
    private static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeIDCompat.isBool(number) else { return nil }
        return number.boolValue
    }

    private static func int(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, !CFGetTypeIDCompat.isBool(number) else { return nil }
        return Int(exactly: number.doubleValue)
    }

    private static func int(_ value: Any?, in range: ClosedRange<Int>) -> Int? {
        guard let number = int(value), range.contains(number) else { return nil }
        return number
    }
}

/// The exam timer and the Pomodoro as state, without the screen: which one runs since when, paused or not, and
/// how far its notices have gone. One at a time: a start ends the other. Kept in `defaults`, so that a timer goes
/// on after the app was closed. The time comes from `clock` (the tests set it); ExamTimer drives it and speaks up.
struct ExamTimerState {
    enum Mode: String {
        case exam, pomodoro
    }

    /// A start that waits until the running timer may be ended; the reader asks first.
    enum Start: Equatable {
        case exam(minutes: Int)
        case pomodoro
    }

    /// What a look at the clock found.
    struct Tick: Equatable {
        /// The notice to give now, and how long ago it fell due.
        var notice: ExamTimerLogic.Notice?
        var late: TimeInterval = 0
        /// An exam that ran out an hour ago was ended.
        var ended = false
    }

    /// An exam timer that has run out stays, red, this long before it goes by itself.
    static let keptAfterEnd: TimeInterval = 3600
    static let durations = 1...1440

    private static let startKey = "examTimerStart", durationKey = "examTimerDuration", shownKey = "examTimerShown"
    private static let modeKey = "examTimerMode", pausedAtKey = "examTimerPausedAt", pausedTotalKey = "examTimerPausedTotal"
    private static let planKey = "examTimerPlan"
    static let keys = [startKey, durationKey, shownKey, modeKey, pausedAtKey, pausedTotalKey, planKey]

    let defaults: UserDefaults
    let clock: () -> Date
    private(set) var mode: Mode?
    private(set) var start: Date?
    private(set) var duration: TimeInterval = 0
    /// The Pomodoro's phases as they were set when it started.
    private(set) var plan = PomodoroLogic.Plan()
    private(set) var pausedAt: Date?
    private(set) var pausedTotal: TimeInterval = 0
    /// Running time of the last notice given. Stored, so that a notice that fell into a time the app was
    /// closed still comes.
    private(set) var shown: TimeInterval = 0
    /// Running time up to which notices have been looked for. A notice that a change of the settings
    /// puts into the past does not come up any more.
    private(set) var checked: TimeInterval = 0

    /// A timer started before the app was closed goes on; an exam that ran out long ago is over.
    init(defaults: UserDefaults = .standard, clock: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.clock = clock
        let began = defaults.double(forKey: Self.startKey)
        guard began > 0 else { return }
        let mode = Mode(rawValue: defaults.string(forKey: Self.modeKey) ?? "") ?? .exam
        let paused = defaults.double(forKey: Self.pausedAtKey)
        start = Date(timeIntervalSince1970: began)
        pausedAt = paused > 0 ? Date(timeIntervalSince1970: paused) : nil
        pausedTotal = max(0, defaults.double(forKey: Self.pausedTotalKey))
        duration = defaults.double(forKey: Self.durationKey)
        let stored = (defaults.array(forKey: Self.planKey) ?? []).compactMap { ($0 as? NSNumber)?.intValue ?? $0 as? Int }
        plan = PomodoroLogic.Plan(stored: stored) ?? TimerSettings.load(from: defaults).plan
        self.mode = mode
        guard mode == .pomodoro || (duration > 0 && (pausedAt != nil || elapsed() < duration + Self.keptAfterEnd)) else {
            clear()
            return
        }
        shown = defaults.double(forKey: Self.shownKey)
        checked = shown
    }

    var isActive: Bool { start != nil }
    var isPaused: Bool { pausedAt != nil }

    /// The exam's time has run out; the ring stays red until the timer is ended.
    var hasEnded: Bool { mode == .exam && elapsed() >= duration }

    /// Running time: since the start, less the pauses.
    func elapsed(at date: Date? = nil) -> TimeInterval {
        guard let start else { return 0 }
        return ExamTimerLogic.elapsed(start: start, now: date ?? clock(), pausedAt: pausedAt, pausedTotal: pausedTotal)
    }

    /// When the exam's time ran out, pauses included.
    var end: Date? { start.map { $0.addingTimeInterval(duration + pausedTotal) } }

    /// Whether `start` must be confirmed first: it would end a timer that still runs.
    func asks(before start: Start) -> Bool { isActive && !hasEnded }

    /// Starts the exam timer; a timer that runs is ended. False for a duration outside a day.
    @discardableResult
    mutating func begin(minutes: Int) -> Bool {
        guard Self.durations.contains(minutes) else { return false }
        reset()
        mode = .exam
        start = clock()
        duration = TimeInterval(minutes) * 60
        save()
        return true
    }

    /// Starts the Pomodoro with `plan`; a timer that runs is ended.
    mutating func beginPomodoro(plan: PomodoroLogic.Plan) {
        reset()
        mode = .pomodoro
        self.plan = plan
        start = clock()
        save()
    }

    /// Pauses or goes on. False when nothing runs or the exam is over.
    @discardableResult
    mutating func togglePause() -> Bool {
        guard isActive, !hasEnded else { return false }
        let now = clock()
        if let pausedAt {
            pausedTotal += max(0, now.timeIntervalSince(pausedAt))
            self.pausedAt = nil
        } else {
            pausedAt = now
        }
        save()
        return true
    }

    /// Ends the timer and forgets it.
    mutating func clear() {
        reset()
        for key in Self.keys { defaults.removeObject(forKey: key) }
    }

    /// Looks at the clock while the app is in front: the notice due now, at most one (the newest), marked as
    /// given; an exam that ran out an hour ago ends.
    mutating func tick(settings: TimerSettings) -> Tick {
        guard let mode else { return Tick() }
        let elapsed = self.elapsed()
        var tick = Tick()
        switch mode {
        case .exam: tick.notice = ExamTimerLogic.due(duration: duration, shown: checked, elapsed: elapsed, every: settings.every, before: settings.before)
        case .pomodoro: tick.notice = PomodoroLogic.due(plan: plan, shown: checked, elapsed: elapsed)
        }
        checked = max(checked, elapsed)
        if let notice = tick.notice {
            tick.late = elapsed - notice.at
            shown = notice.at
            save()
        }
        if mode == .exam, elapsed >= duration + Self.keptAfterEnd {
            clear()
            tick.ended = true
        }
        return tick
    }

    private mutating func reset() {
        mode = nil
        start = nil
        duration = 0
        pausedAt = nil
        pausedTotal = 0
        shown = 0
        checked = 0
    }

    private func save() {
        defaults.set(start?.timeIntervalSince1970 ?? 0, forKey: Self.startKey)
        defaults.set(duration, forKey: Self.durationKey)
        defaults.set(shown, forKey: Self.shownKey)
        defaults.set(mode?.rawValue, forKey: Self.modeKey)
        defaults.set(pausedAt?.timeIntervalSince1970 ?? 0, forKey: Self.pausedAtKey)
        defaults.set(pausedTotal, forKey: Self.pausedTotalKey)
        defaults.set(plan.stored, forKey: Self.planKey)
    }
}

/// What the setting „Mitteilung, wenn PenPDF nicht offen ist“ comes to with the system's permission. The setting
/// travels with the configuration file to another iPad, the permission does not: it is asked for when a timer
/// starts, and the settings show what is really the case.
enum TimerNotificationLogic {
    enum Permission: Equatable {
        /// Never asked on this installation.
        case unknown
        case allowed
        case denied
    }

    static var deniedText: String { tr("Mitteilungen sind für PenPDF nicht erlaubt: iPad-Einstellungen → Mitteilungen → PenPDF.") }
    static var askText: String { tr("Beim nächsten Start eines Timers fragt das iPad, ob PenPDF Mitteilungen senden darf.") }

    /// The toggle shows on only while notifications can come (or are asked for at the next start).
    static func toggle(wanted: Bool, permission: Permission) -> Bool { wanted && permission != .denied }

    /// The line under the toggle, if any.
    static func hint(wanted: Bool, permission: Permission) -> String? {
        guard wanted else { return nil }
        switch permission {
        case .unknown: return askText
        case .denied: return deniedText
        case .allowed: return nil
        }
    }
}

#if canImport(UIKit)
/// The exam timer and the Pomodoro on the screen. The state is `ExamTimerState`; this class keeps it going when
/// another document is opened or the app was away, and speaks up as the settings say: the ring in the reader, a
/// notice now and then, and at the end of an exam a banner above everything (`TimerBannerWindow`).
@MainActor
final class ExamTimer: ObservableObject {
    static let shared = ExamTimer()

    typealias Mode = ExamTimerState.Mode
    typealias Start = ExamTimerState.Start

    /// A line shown for a few seconds.
    struct Message: Equatable {
        var id = UUID()
        var text: String
        /// The Pomodoro phase it is about, for its colour.
        var phase: PomodoroLogic.Kind?
    }

    /// The end of an exam, in the middle of the screen.
    struct Banner: Equatable {
        var id = UUID()
        var text: String
        var detail: String?
    }

    /// Changed only through `change`, which tells the views; the tick of every second does not.
    private var state = ExamTimerState()
    @Published private(set) var message: Message?
    @Published private(set) var banner: Banner?
    /// Counts up every minute of running time, so that views showing the rest stay current.
    @Published private(set) var beat = 0
    @Published var pendingStart: Start?

    private var minute = -1
    private var ticker: Timer?
    private var messageEnd: Task<Void, Never>?
    private var bannerEnd: Task<Void, Never>?
    private var feedback: UINotificationFeedbackGenerator?
    private weak var feedbackWindow: UIWindow?
    private var observers: [AnyCancellable] = []
    /// The system's permission for notifications, as last looked up.
    private var permission: TimerNotificationLogic.Permission?
    /// Counts the schedulings, so that one that waited for the permission does not overtake a later one.
    private var scheduling = 0

    private static let notificationIDs = (0..<12).map { "penpdf.timer.\($0)" }
    /// The system's alarm sound, the one of a calendar alert.
    private static let sound: SystemSoundID = 1005
    /// How long the banner at the end of an exam stays.
    private static let bannerSeconds: Double = 8

    private init() {
        if state.isActive { run() }
        if TimerSettings.load().notification {
            // Known before the app goes into the background, when there is no time to look it up.
            Task { permission = await Self.notificationPermission(asking: false) }
        }
        observers.append(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.scheduleNotifications() } })
        observers.append(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.cameBack() } })
    }

    var mode: Mode? { state.mode }
    var isActive: Bool { state.isActive }
    var isPaused: Bool { state.isPaused }
    var hasEnded: Bool { state.hasEnded }

    func elapsed(at date: Date = Date()) -> TimeInterval { state.elapsed(at: date) }

    private func change(_ body: (inout ExamTimerState) -> Void) {
        objectWillChange.send()
        body(&state)
    }

    /// What a tap on the ring says.
    var statusText: String {
        switch state.mode {
        case .exam: return ExamTimerLogic.status(duration: state.duration, elapsed: elapsed(), paused: isPaused)
        case .pomodoro: return PomodoroLogic.status(plan: state.plan, elapsed: elapsed(), paused: isPaused)
        case nil: return ""
        }
    }

    var menuText: String {
        switch state.mode {
        case .exam: return ExamTimerLogic.menuText(duration: state.duration, elapsed: elapsed(), paused: isPaused)
        case .pomodoro: return PomodoroLogic.menuText(plan: state.plan, elapsed: elapsed(), paused: isPaused)
        case nil: return ""
        }
    }

    func ring(at date: Date) -> TimerRingLogic.Ring? {
        switch state.mode {
        case .exam: return TimerRingLogic.exam(duration: state.duration, elapsed: elapsed(at: date))
        case .pomodoro: return PomodoroLogic.ring(plan: state.plan, elapsed: elapsed(at: date))
        case nil: return nil
        }
    }

    // MARK: Starting and ending

    /// Starts at once, or asks first when the other timer is still running.
    func request(_ start: Start) {
        if state.asks(before: start) { pendingStart = start } else { perform(start) }
    }

    func confirmPendingStart() {
        guard let start = pendingStart else { return }
        pendingStart = nil
        perform(start)
    }

    private func perform(_ start: Start) {
        switch start {
        case let .exam(minutes): begin(minutes: minutes)
        case .pomodoro: beginPomodoro()
        }
    }

    /// Starts the exam timer; a timer that runs is ended.
    func begin(minutes: Int) {
        guard ExamTimerState.durations.contains(minutes) else {
            say(tr("Ungültige Dauer"), seconds: 2.5)
            return
        }
        stopTicking()
        change { $0.begin(minutes: minutes) }
        say(tr("Timer läuft: \(minutes) min"), seconds: 3)
        run()
        scheduleNotifications(asking: true)
    }

    /// Starts the Pomodoro with the phases set now; a timer that runs is ended.
    func beginPomodoro() {
        stopTicking()
        let plan = TimerSettings.load().plan
        change { $0.beginPomodoro(plan: plan) }
        say(tr("Pomodoro läuft: Arbeit, \(plan.work) min"), phase: .work, seconds: 3)
        run()
        scheduleNotifications(asking: true)
    }

    func stop() {
        guard let mode = state.mode else { return }
        clear()
        say(mode == .pomodoro ? tr("Pomodoro beendet") : tr("Timer beendet"), seconds: 2)
    }

    func togglePause() {
        var paused = false
        change { paused = $0.togglePause() }
        guard paused else { return }
        say(statusText, phase: state.mode == .pomodoro ? PomodoroLogic.phase(at: elapsed(), plan: state.plan).kind : nil, seconds: 2.5)
        scheduleNotifications()
    }

    /// A tap on the ring: the rest, briefly.
    func showStatus() {
        say(statusText, phase: state.mode == .pomodoro ? PomodoroLogic.phase(at: elapsed(), plan: state.plan).kind : nil, seconds: 2.5)
    }

    /// Ends without a word: stopped, or an exam that ran out long ago.
    private func clear() {
        stopTicking()
        change { $0.clear() }
        pendingStart = nil
        scheduleNotifications()
    }

    private func stopTicking() {
        ticker?.invalidate()
        ticker = nil
        minute = -1
    }

    // MARK: Running

    private func run() {
        ticker?.invalidate()
        let ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        // Also while a page is scrolled or written on.
        RunLoop.main.add(ticker, forMode: .common)
        self.ticker = ticker
        check()
    }

    /// Also called when the app comes back to the front.
    func check() {
        guard state.isActive else { return }
        let elapsed = self.elapsed()
        if Int(elapsed / 60) != minute {
            minute = Int(elapsed / 60)
            beat += 1
        }
        // Nothing is said while the app is not in front: it comes when the app is back.
        guard UIApplication.shared.applicationState == .active else { return }
        let settings = TimerSettings.load()
        let tick = state.tick(settings: settings)
        if let notice = tick.notice { announce(notice, late: tick.late, settings: settings) }
        if tick.ended {
            objectWillChange.send()
            stopTicking()
            pendingStart = nil
            scheduleNotifications()
        }
    }

    private func announce(_ notice: ExamTimerLogic.Notice, late: TimeInterval, settings: TimerSettings) {
        switch notice.kind {
        case .end:
            var detail: String?
            if late >= 60, let end = state.end {
                // Back in the app after the end: when it was.
                let formatter = AppLanguage.formatter("HH:mm", other: "HHmm")
                detail = tr("um \(formatter.string(from: end)) Uhr")
            }
            show(Banner(text: notice.text, detail: detail))
            if settings.haptic { buzz(.error) }
            if settings.sound { AudioServicesPlaySystemSoundWithCompletion(Self.sound, nil) }
        case .phase:
            if settings.toast { say(notice.text, phase: PomodoroLogic.phase(at: notice.at, plan: state.plan).kind) }
            if settings.haptic { buzz(.success) }
            if settings.sound { AudioServicesPlaySystemSoundWithCompletion(Self.sound, nil) }
        case .interval, .warning:
            if settings.toast { say(notice.text) }
            if settings.haptic { buzz(.warning) }
        }
    }

    private func say(_ text: String, phase: PomodoroLogic.Kind? = nil, seconds: Double = 5) {
        message = Message(text: text, phase: phase)
        messageEnd?.cancel()
        messageEnd = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.message = nil
        }
    }

    /// The banner goes into a window of its own above everything, so that no sheet or alert hides it.
    private func show(_ banner: Banner) {
        self.banner = banner
        TimerBannerWindow.shared.show(banner)
        bannerEnd?.cancel()
        bannerEnd = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.bannerSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.banner = nil
            TimerBannerWindow.shared.hide()
        }
    }

    /// The iPad itself has no vibration motor. Attached to the window, the feedback can also be played on
    /// an Apple Pencil Pro (iPadOS 17.5 and later).
    private func buzz(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow else { return }
        if #available(iOS 17.5, *) {
            if feedback == nil || feedbackWindow !== window {
                feedback = UINotificationFeedbackGenerator(view: window)
                feedbackWindow = window
            }
            feedback?.notificationOccurred(type, at: CGPoint(x: window.bounds.midX, y: window.bounds.midY))
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(type)
        }
    }

    private func cameBack() {
        check()
        if TimerSettings.load().notification {
            // What the system showed while the app was away has been said in the app by now.
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: Self.notificationIDs)
            // Allowed or forbidden in the iPad's settings in the meantime.
            Task { permission = await Self.notificationPermission(asking: false) }
        }
    }

    // MARK: Notifications of the system

    /// The system's permission for PenPDF's notifications. `asking`: a permission never asked for on this
    /// installation (say, after the setting came back from Drive) is asked for now.
    static func notificationPermission(asking: Bool) async -> TimerNotificationLogic.Permission {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return .allowed
        case .denied:
            return .denied
        case .notDetermined:
            guard asking else { return .unknown }
            return (try? await center.requestAuthorization(options: [.alert, .sound])) == true ? .allowed : .denied
        @unknown default:
            return .unknown
        }
    }

    /// The end of the exam or the next changes of phase as notifications of the system, for when the app
    /// is not in front; while it is, the system keeps them silent and the app speaks up itself. Set anew
    /// with every start, pause and stop, and when the app goes into the background. At a start (`asking`)
    /// the permission is looked up and, if never given or refused, asked for; refused, the app says so.
    func scheduleNotifications(asking: Bool = false) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: Self.notificationIDs)
        scheduling += 1
        let round = scheduling
        let settings = TimerSettings.load()
        guard settings.notification, let mode = state.mode, !state.isPaused else { return }
        let elapsed = self.elapsed()
        var items: [(after: TimeInterval, title: String, body: String)] = []
        switch mode {
        case .exam:
            if elapsed < state.duration {
                items.append((state.duration - elapsed, ExamTimerLogic.endText, tr("Prüfungs-Timer, \(ExamTimerLogic.minutes(state.duration)) min")))
            }
        case .pomodoro:
            for phase in PomodoroLogic.changes(after: elapsed, count: Self.notificationIDs.count, plan: state.plan) {
                items.append((phase.start - elapsed, PomodoroLogic.announcement(of: phase, plan: state.plan), tr("Pomodoro")))
            }
        }
        let requests = items.enumerated().filter { $0.element.after > 0 }.map { index, item -> UNNotificationRequest in
            let content = UNMutableNotificationContent()
            content.title = item.title
            content.body = item.body
            if settings.sound { content.sound = .default }
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, item.after), repeats: false)
            return UNNotificationRequest(identifier: Self.notificationIDs[index], content: content, trigger: trigger)
        }
        guard !requests.isEmpty else { return }
        if !asking, permission == .allowed {
            // On the way into the background there is no time to wait.
            requests.forEach { center.add($0) }
            return
        }
        Task {
            let permission = await Self.notificationPermission(asking: asking)
            self.permission = permission
            guard permission == .allowed else {
                // The setting asks for notifications, the system does not allow them: no pretending.
                if asking, permission == .denied { say(TimerNotificationLogic.deniedText, seconds: 5) }
                return
            }
            guard round == scheduling else { return }
            requests.forEach { center.add($0) }
        }
    }
}
#endif

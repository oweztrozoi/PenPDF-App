import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  The exam timer, the Pomodoro, the tool bar's widths and the hand that holds the Pencil.
//  Each phase is a function of its own, called from main.swift (one phase per process).

// MARK: Exam timer
@MainActor
func phaseTimer() async throws {
    let ninety = ExamTimerLogic.notices(duration: 90 * 60)
    check(ninety.map { Int($0.at / 60) } == [20, 40, 60, 80, 85, 90], "90 min: every 20 min, 5 min before the end, the end")
    check(ninety.map(\.text) == ["20 min vorbei – noch 70 min", "40 min vorbei – noch 50 min", "60 min vorbei – noch 30 min",
                                 "80 min vorbei – noch 10 min", "Noch 5 Minuten", "Zeit abgelaufen"], "the texts")
    check(ExamTimerLogic.notices(duration: 60 * 60).map { Int($0.at / 60) } == [20, 40, 55, 60], "60 min: no mark in the last five minutes")
    check(ExamTimerLogic.notices(duration: 45 * 60).map { Int($0.at / 60) } == [20, 40, 45], "45 min: the 40 min mark is the 5 min notice")
    check(ExamTimerLogic.notices(duration: 15 * 60).map { Int($0.at / 60) } == [10, 15], "15 min")
    check(ExamTimerLogic.notices(duration: 3 * 60).map(\.text) == ["Zeit abgelaufen"], "3 min: only the end")
    check(ExamTimerLogic.due(duration: 5400, shown: 0, elapsed: 1199) == nil, "nothing before 20 min")
    check(ExamTimerLogic.due(duration: 5400, shown: 0, elapsed: 1200)?.at == 1200, "at 20 min")
    check(ExamTimerLogic.due(duration: 5400, shown: 1200, elapsed: 1300) == nil, "each notice once")
    check(ExamTimerLogic.due(duration: 5400, shown: 1200, elapsed: 5200)?.text == "Noch 5 Minuten", "after a pause only the newest notice")
    check(ExamTimerLogic.due(duration: 5400, shown: 5100, elapsed: 9000)?.text == "Zeit abgelaufen", "the end, however late")
    check(ExamTimerLogic.remaining(duration: 5400, elapsed: 0) == "1 h 30 min" && ExamTimerLogic.remaining(duration: 5400, elapsed: 5341) == "1 min"
          && ExamTimerLogic.remaining(duration: 5400, elapsed: 6000) == "0 min", "the rest in words")

    // The notices as chosen in the settings.
    func marks(_ notices: [ExamTimerLogic.Notice]) -> [Int] { notices.map { Int($0.at / 60) } }
    let all = ExamTimerLogic.notices(duration: 90 * 60, every: 30, before: [10, 5, 1])
    check(marks(all) == [30, 60, 80, 85, 89, 90] && all.map(\.kind) == [.interval, .interval, .warning, .warning, .warning, .end],
          "every 30 min, 10, 5 and 1 min before the end")
    check(Array(all.map(\.text).suffix(4)) == ["Noch 10 Minuten", "Noch 5 Minuten", "Noch 1 Minute", "Zeit abgelaufen"], "warnings in words, 1 in the singular")
    check(marks(ExamTimerLogic.notices(duration: 90 * 60, every: 0, before: [])) == [90], "all notices off: the end still comes")
    let tens = ExamTimerLogic.notices(duration: 60 * 60, every: 10, before: [])
    check(marks(tens) == [10, 20, 30, 40, 50, 60] && tens.last?.kind == .end, "no warnings: a mark on the end is the end")
    let onWarning = ExamTimerLogic.notices(duration: 30 * 60, every: 10, before: [10])
    check(marks(onWarning) == [10, 20, 30] && onWarning[1].kind == .warning && onWarning[1].text == "Noch 10 Minuten", "a mark on a warning comes once, as the warning")
    check(marks(ExamTimerLogic.notices(duration: 50 * 60, every: 15, before: [5, 1])) == [15, 30, 45, 49, 50], "the 45 min mark is the 5 min warning")
    check(marks(ExamTimerLogic.notices(duration: 35 * 60, every: 10, before: [10, 1])) == [10, 20, 25, 34, 35], "no mark after the first warning")
    check(marks(ExamTimerLogic.notices(duration: 60, every: 10, before: [10, 5, 1])) == [1], "1 min: only the end")
    check(ExamTimerLogic.notices(duration: 120, every: 10, before: [10, 5, 1]).map(\.text) == ["Noch 1 Minute", "Zeit abgelaufen"], "2 min: 1 min before, then the end")
    check(marks(ExamTimerLogic.notices(duration: 5 * 60, every: 20, before: [5])) == [5], "5 min: no warning at the start")
    check(marks(ExamTimerLogic.notices(duration: 6 * 60, every: 20, before: [10, 5, 1])) == [1, 5, 6], "6 min: 5 and 1 min before")
    check(marks(ExamTimerLogic.notices(duration: 10 * 60, every: 10, before: [10])) == [10] && marks(ExamTimerLogic.notices(duration: 11 * 60, every: 10, before: [10])) == [1, 11],
          "10 and 11 min with marks every 10 min and the 10 min warning")
    check(ExamTimerLogic.due(duration: 5400, shown: 0, elapsed: 1800, every: 30, before: [10, 5, 1])?.at == 1800, "the 30 min mark")
    check(ExamTimerLogic.due(duration: 5400, shown: 1800, elapsed: 5300, every: 30, before: [10, 5, 1])?.text == "Noch 5 Minuten", "away from 30 to 88 min: only the newest notice")
    check(ExamTimerLogic.due(duration: 5400, shown: 0, elapsed: 5400, every: 0, before: [])?.kind == .end, "notices off: the end is due all the same")
    // A pause: the time stands still, the notices come after going on.
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    check(ExamTimerLogic.elapsed(start: t0, now: t0.addingTimeInterval(4000), pausedAt: t0.addingTimeInterval(1140), pausedTotal: 0) == 1140, "paused at 19 min: the time stands still")
    let resumed = ExamTimerLogic.elapsed(start: t0, now: t0.addingTimeInterval(1140 + 3600 + 120), pausedAt: nil, pausedTotal: 3600)
    check(resumed == 1260 && ExamTimerLogic.due(duration: 5400, shown: 0, elapsed: 1140) == nil && ExamTimerLogic.due(duration: 5400, shown: 1140, elapsed: resumed)?.at == 1200,
          "an hour's pause at 19 min: the 20 min mark comes a minute after going on")
    check(ExamTimerLogic.elapsed(start: t0, now: t0.addingTimeInterval(-50), pausedAt: nil, pausedTotal: 0) == 0, "a clock set back: no negative time")
    check(ExamTimerLogic.status(duration: 5400, elapsed: 600, paused: false) == "Noch 1 h 20 min" && ExamTimerLogic.status(duration: 5400, elapsed: 5000, paused: true) == "Pausiert – noch 7 min"
          && ExamTimerLogic.status(duration: 5400, elapsed: 5400, paused: false) == "Zeit abgelaufen"
          && ExamTimerLogic.status(duration: 5400, elapsed: 5650, paused: false) == "Zeit abgelaufen – vor 4 min", "what a tap on the ring says")
    check(ExamTimerLogic.menuText(duration: 5400, elapsed: 600, paused: false) == "Prüfungs-Timer: noch 1 h 20 min"
          && ExamTimerLogic.menuText(duration: 5400, elapsed: 600, paused: true) == "Prüfungs-Timer pausiert: noch 1 h 20 min"
          && ExamTimerLogic.menuText(duration: 5400, elapsed: 6000, paused: false) == "Prüfungs-Timer: Zeit abgelaufen", "the line in the menu")

    // The ring: fills up, green until five minutes before the end, then ever redder, red at the end.
    let green = TimerRingLogic.green, red = TimerRingLogic.red
    check(green.green > 0.8 && green.red < 0.25 && green.blue < 0.4 && red.red == 1 && red.green < 0.3 && red.blue < 0.3, "the system's green and red")
    check(TimerRingLogic.exam(duration: 5400, elapsed: 0) == TimerRingLogic.Ring(fraction: 0, color: green, minutesLeft: 90), "at the start: empty, green, 90 min")
    let fiveLeft = TimerRingLogic.exam(duration: 5400, elapsed: 5100)
    check(abs(fiveLeft.fraction - 5100.0 / 5400) < 1e-12 && fiveLeft.color == green && fiveLeft.minutesLeft == 5, "5 min before the end: still green")
    let halfway = TimerRingLogic.exam(duration: 5400, elapsed: 5250)
    check(TimerRingLogic.warmth(duration: 5400, elapsed: 5250) == 0.5 && halfway.color.red > 0.75 && halfway.color.green > 0.75 && halfway.color.blue < 0.3
          && halfway.minutesLeft == 3, "2½ min before the end: halfway, yellow")
    let lastMinute = TimerRingLogic.exam(duration: 5400, elapsed: 5370)
    check(lastMinute.color.red > 0.95 && lastMinute.color.green < 0.5 && lastMinute.minutesLeft == 1, "half a minute before the end: nearly red")
    let atEnd = TimerRingLogic.exam(duration: 5400, elapsed: 5400)
    check(atEnd == TimerRingLogic.Ring(fraction: 1, color: red, minutesLeft: 0), "at the end: full and red")
    check(TimerRingLogic.exam(duration: 5400, elapsed: 9000) == atEnd, "after the end it stays full and red")
    var steady = true, jump = 0.0, last = TimerRingLogic.exam(duration: 5400, elapsed: 4800).color
    for second in 4801...5400 {
        let color = TimerRingLogic.exam(duration: 5400, elapsed: Double(second)).color
        if color.red < last.red - 1e-12 { steady = false }
        jump = max(jump, abs(color.red - last.red) + abs(color.green - last.green) + abs(color.blue - last.blue))
        last = color
    }
    check(steady && jump < 0.03, "the colour turns gradually, second by second (largest step \(jump))")
    check(TimerRingLogic.warmth(duration: 180, elapsed: 0) == 0 && TimerRingLogic.warmth(duration: 180, elapsed: 90) == 0.5
          && TimerRingLogic.warmth(duration: 180, elapsed: 180) == 1, "a 3 min timer turns from green to red over its whole length")

    // The settings: the defaults are the timer as it was; whatever is invalid falls back.
    let standard = TimerSettings()
    check(standard.display == .ring && standard.every == 20 && standard.before == [5] && standard.toast && standard.haptic && !standard.sound && !standard.notification
          && standard.plan == PomodoroLogic.Plan(work: 25, shortBreak: 5, longBreak: 15, rounds: 4), "defaults")
    check(TimerSettings(settings: [:]) == standard && ConfigLogic.values(from: [:]).timer == standard, "nothing in the file: defaults")
    var chosen = TimerSettings()
    chosen.display = .ringMinutes; chosen.every = 15; chosen.before = [10, 1]
    chosen.toast = false; chosen.haptic = false; chosen.sound = true; chosen.notification = true
    chosen.plan = PomodoroLogic.Plan(work: 50, shortBreak: 10, longBreak: 30, rounds: 2)
    var written: [String: Any] = [:]
    chosen.write(to: &written)
    let reread = ConfigLogic.parse(ConfigLogic.encode(["settings": written])!)?["settings"] as? [String: Any] ?? [:]
    check(TimerSettings(settings: reread) == chosen, "through the file and back")
    check(reread["timer_display"] as? String == "ring_minutes" && reread["exam_notice_before_end_minutes"] as? [Int] == [10, 1]
          && reread["pomodoro_work_minutes"] as? Int == 50 && reread["timer_sound"] as? Bool == true, "the keys in the file")
    let broken: [String: Any] = ["timer_display": "riesig", "exam_notice_every_minutes": 7, "exam_notice_before_end_minutes": [5, 7],
                                 "timer_notice_toast": "ja", "timer_notice_haptic": 1, "timer_sound": NSNull(), "timer_system_notification": "true",
                                 "pomodoro_work_minutes": 0, "pomodoro_short_break_minutes": 61, "pomodoro_long_break_minutes": 15.5,
                                 "pomodoro_rounds_before_long_break": true]
    let fromBroken = TimerSettings(settings: ConfigLogic.parse(ConfigLogic.encode(["settings": broken])!)?["settings"] as? [String: Any] ?? [:])
    check(fromBroken == standard, "invalid values in the file: defaults")
    check(TimerSettings(settings: ["exam_notice_before_end_minutes": [Int]()]).before.isEmpty && TimerSettings(settings: ["exam_notice_every_minutes": 0]).every == 0
          && TimerSettings(settings: ["exam_notice_before_end_minutes": [true]]).before == [5] && TimerSettings(settings: ["exam_notice_before_end_minutes": "5"]).before == [5],
          "no warnings and no marks are choices; a wrong kind of value is not")
    var config = ConfigValues()
    config.timer = chosen
    let composed = ConfigLogic.compose(raw: ["settings": ["unbekannt": 1]], values: config, updatedAt: Date(), appVersion: "test")
    let back = ConfigLogic.values(from: ConfigLogic.parse(ConfigLogic.encode(composed)!)!)
    check(back.timer == chosen && back.screenshotTarget == "both", "the configuration file carries the timer settings")
    check((composed["settings"] as? [String: Any])?["unbekannt"] as? Int == 1, "unknown settings stay beside them")
    chosen.save(to: defaults)
    check(TimerSettings.load(from: defaults) == chosen, "UserDefaults and back")
    defaults.set("quer", forKey: TimerSettings.Key.display)
    defaults.set(17, forKey: TimerSettings.Key.every)
    defaults.set(500, forKey: TimerSettings.Key.work)
    let mended = TimerSettings.load(from: defaults)
    check(mended.display == .ring && mended.every == 20 && mended.plan.work == 25 && mended.plan.shortBreak == 10 && mended.before == [10, 1],
          "invalid stored values: defaults, the rest stays")
    check(TimerSettings.step(4, up: true, in: 1...120) == 5 && TimerSettings.step(5, up: true, in: 1...120) == 10 && TimerSettings.step(7, up: true, in: 1...120) == 10
          && TimerSettings.step(7, up: false, in: 1...120) == 5 && TimerSettings.step(10, up: false, in: 1...120) == 5 && TimerSettings.step(5, up: false, in: 1...120) == 4
          && TimerSettings.step(1, up: false, in: 1...120) == 1 && TimerSettings.step(120, up: true, in: 1...120) == 120, "minutes stepper: ones up to 5, then fives")
}

// MARK: Pomodoro
@MainActor
func phasePomodoro() async throws {
    let plan = PomodoroLogic.Plan()
    func at(_ minutes: Double) -> PomodoroLogic.Phase { PomodoroLogic.phase(at: minutes * 60, plan: plan) }
    check(plan == PomodoroLogic.Plan(work: 25, shortBreak: 5, longBreak: 15, rounds: 4), "25/5/15, the long break after 4 rounds")
    check(at(0) == PomodoroLogic.Phase(kind: .work, round: 1, set: 1, start: 0, end: 1500), "starts with work, round 1")
    check(at(24.99).kind == .work && at(25) == PomodoroLogic.Phase(kind: .shortBreak, round: 1, set: 1, start: 1500, end: 1800), "the first short break at 25 min")
    check(at(30).kind == .work && at(30).round == 2 && at(55).kind == .shortBreak && at(60).round == 3, "rounds 2 and 3")
    check(at(90) == PomodoroLogic.Phase(kind: .work, round: 4, set: 1, start: 5400, end: 6900), "round 4 at 90 min")
    check(at(115) == PomodoroLogic.Phase(kind: .longBreak, round: 4, set: 1, start: 6900, end: 7800), "the long break after round 4: 115–130 min")
    check(at(129.99).kind == .longBreak && at(130) == PomodoroLogic.Phase(kind: .work, round: 1, set: 2, start: 7800, end: 9300), "then round 1 of the next set")
    check(at(300) == PomodoroLogic.Phase(kind: .work, round: 2, set: 3, start: 290 * 60, end: 315 * 60), "5 hours in: round 2 of the third set")
    check(at(1447) == PomodoroLogic.Phase(kind: .work, round: 1, set: 12, start: 1430 * 60, end: 1455 * 60), "a day in: round 1 of the twelfth set")
    check(PomodoroLogic.status(plan: plan, elapsed: 40 * 60, paused: false) == "Arbeit · Runde 2 von 4 · noch 15 min", "status at work")
    check(PomodoroLogic.status(plan: plan, elapsed: 26 * 60 + 30, paused: false) == "Kurze Pause · noch 4 min", "status in a short break, rounded up")
    check(PomodoroLogic.status(plan: plan, elapsed: 120 * 60, paused: true) == "Pausiert – Lange Pause · noch 10 min", "paused in the long break")
    check(PomodoroLogic.menuText(plan: plan, elapsed: 0, paused: false) == "Pomodoro: Arbeit · Runde 1 von 4 · noch 25 min"
          && PomodoroLogic.menuText(plan: plan, elapsed: 0, paused: true) == "Pomodoro pausiert: Arbeit · Runde 1 von 4 · noch 25 min", "the line in the menu")

    // A notice at each change, once; after a long absence only the newest.
    check(PomodoroLogic.due(plan: plan, shown: 0, elapsed: 0) == nil && PomodoroLogic.due(plan: plan, shown: 0, elapsed: 24 * 60 + 59) == nil, "nothing during the first round")
    check(PomodoroLogic.due(plan: plan, shown: 0, elapsed: 25 * 60) == ExamTimerLogic.Notice(at: 1500, text: "Kurze Pause – 5 min", kind: .phase), "the break at 25 min")
    check(PomodoroLogic.due(plan: plan, shown: 1500, elapsed: 29 * 60) == nil, "each change once")
    check(PomodoroLogic.due(plan: plan, shown: 1500, elapsed: 30 * 60)?.text == "Arbeit – Runde 2 von 4, 25 min", "back to work: round 2")
    check(PomodoroLogic.due(plan: plan, shown: 5400, elapsed: 116 * 60)?.text == "Lange Pause – 15 min", "the long break")
    let away = PomodoroLogic.due(plan: plan, shown: 31 * 60, elapsed: 300 * 60)
    check(away?.at == 290 * 60 && away?.text == "Arbeit – Runde 2 von 4, 25 min", "after hours away only the change into the phase that runs now")
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let pausedRun = ExamTimerLogic.elapsed(start: t0, now: t0.addingTimeInterval(20 * 60 + 3 * 3600), pausedAt: t0.addingTimeInterval(20 * 60), pausedTotal: 0)
    check(pausedRun == 1200 && PomodoroLogic.due(plan: plan, shown: 1199, elapsed: pausedRun) == nil && PomodoroLogic.ring(plan: plan, elapsed: pausedRun).minutesLeft == 5,
          "paused at 20 min for three hours: still round 1, 5 min left")
    let goneOn = ExamTimerLogic.elapsed(start: t0, now: t0.addingTimeInterval(20 * 60 + 3 * 3600 + 6 * 60), pausedAt: nil, pausedTotal: 3 * 3600)
    check(goneOn == 26 * 60 && PomodoroLogic.due(plan: plan, shown: pausedRun, elapsed: goneOn)?.text == "Kurze Pause – 5 min", "6 min after going on: the short break")

    // The ring: the share of the phase, in the phase's colour.
    let working = PomodoroLogic.ring(plan: plan, elapsed: 10 * 60)
    check(abs(working.fraction - 0.4) < 1e-12 && working.color == PomodoroLogic.color(.work) && working.minutesLeft == 15, "at work: 10 of 25 min, the work colour")
    let resting = PomodoroLogic.ring(plan: plan, elapsed: 26 * 60)
    check(abs(resting.fraction - 0.2) < 1e-12 && resting.color == PomodoroLogic.color(.shortBreak) && resting.minutesLeft == 4, "in the short break")
    let longRest = PomodoroLogic.ring(plan: plan, elapsed: 115 * 60)
    check(longRest.fraction == 0 && longRest.color == PomodoroLogic.color(.longBreak) && longRest.minutesLeft == 15, "at the start of the long break")
    let colors = [PomodoroLogic.color(.work), PomodoroLogic.color(.shortBreak), PomodoroLogic.color(.longBreak)]
    check(colors[0] != colors[1] && colors[1] != colors[2] && colors[0] != colors[2], "work and breaks in colours of their own")

    // The changes ahead (for the notifications of the system), and other plans.
    let next = PomodoroLogic.changes(after: 10 * 60, count: 9, plan: plan)
    check(next.map { Int($0.start / 60) } == [25, 30, 55, 60, 85, 90, 115, 130, 155]
          && next.map(\.kind) == [.shortBreak, .work, .shortBreak, .work, .shortBreak, .work, .longBreak, .work, .shortBreak], "the next changes")
    let long = PomodoroLogic.Plan(work: 50, shortBreak: 10, longBreak: 30, rounds: 2)
    check(PomodoroLogic.phase(at: 50 * 60, plan: long).kind == .shortBreak && PomodoroLogic.phase(at: 60 * 60, plan: long).round == 2
          && PomodoroLogic.phase(at: 110 * 60, plan: long).kind == .longBreak
          && PomodoroLogic.phase(at: 140 * 60, plan: long) == PomodoroLogic.Phase(kind: .work, round: 1, set: 2, start: 8400, end: 11400), "50/10/30 with two rounds")
    let single = PomodoroLogic.Plan(work: 25, shortBreak: 5, longBreak: 15, rounds: 1)
    check(PomodoroLogic.phase(at: 25 * 60, plan: single).kind == .longBreak
          && PomodoroLogic.phase(at: 40 * 60, plan: single) == PomodoroLogic.Phase(kind: .work, round: 1, set: 2, start: 2400, end: 3900), "one round: always the long break")
    let quick = PomodoroLogic.Plan(work: 1, shortBreak: 1, longBreak: 1, rounds: 2)
    check(PomodoroLogic.changes(after: 0, count: 5, plan: quick).map { Int($0.start) } == [60, 120, 180, 240, 300], "one-minute phases")
    check(PomodoroLogic.Plan(stored: [25, 5, 15, 4]) == plan && PomodoroLogic.Plan(stored: [0, 5, 15, 4]) == nil && PomodoroLogic.Plan(stored: [25, 5, 15]) == nil
          && PomodoroLogic.Plan(stored: long.stored) == long, "the plan of a running Pomodoro as it is stored")
}

// MARK: The exam timer and the Pomodoro as state (ExamTimerState)
@MainActor
func phaseExamtimer() async throws {
    let suite = UserDefaults(suiteName: "examtimer-test")!
    suite.removePersistentDomain(forName: "examtimer-test")
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    func fresh() -> ExamTimerState { ExamTimerState(defaults: suite, clock: { clock.now }) }   // a start of the app
    let standard = TimerSettings()

    var timer = fresh()
    check(!timer.isActive && timer.mode == nil && !timer.asks(before: .pomodoro), "nothing runs at first")
    check(!timer.begin(minutes: 0) && !timer.begin(minutes: 1441) && !timer.isActive, "no exam of no time or of more than a day")
    check(timer.begin(minutes: 90) && timer.mode == .exam && timer.duration == 5400 && timer.isActive && timer.elapsed() == 0, "an exam of 90 min starts")
    check(timer.tick(settings: standard) == ExamTimerState.Tick(), "no notice at the start")
    clock.advance(minutes: 20)
    var tick = timer.tick(settings: standard)
    check(tick.notice?.text == "20 min vorbei – noch 70 min" && tick.late == 0 && timer.shown == 1200, "at 20 min: the notice, given once")
    check(timer.tick(settings: standard).notice == nil, "not twice")

    // The app is closed at 30 min and opened at 50: the 40 min notice still comes, late.
    clock.advance(minutes: 10)
    _ = timer.tick(settings: standard)
    clock.advance(minutes: 20)
    timer = fresh()
    check(timer.mode == .exam && timer.isActive && timer.elapsed() == 3000 && timer.shown == 1200 && timer.checked == 1200, "restored after a restart")
    tick = timer.tick(settings: standard)
    check(tick.notice?.text == "40 min vorbei – noch 50 min" && tick.late == 600, "a notice that fell into the closed time comes, 10 min late")
    // A notice the settings put into the past does not come.
    var tens = standard
    tens.every = 10
    clock.advance(minutes: 5)
    check(timer.tick(settings: tens).notice == nil, "every 10 min from now on: the 50 min mark is not given at 55")

    // A pause: the time stands still, also across a restart, and the notices with it.
    check(timer.togglePause() && timer.isPaused, "paused at 55 min")
    clock.advance(minutes: 120)
    timer = fresh()
    check(timer.isPaused && timer.elapsed() == 3300 && timer.tick(settings: standard).notice == nil && timer.isActive, "two hours later, after a restart: still paused at 55 min")
    check(timer.togglePause() && !timer.isPaused && timer.pausedTotal == 7200, "going on: the pause is counted out")
    clock.advance(minutes: 30)
    check(timer.elapsed() == 5100 && timer.tick(settings: standard).notice?.text == "Noch 5 Minuten", "85 min of running time: 5 minutes left")

    // The end: the banner's notice, then the timer stays an hour before it goes.
    clock.advance(minutes: 5)
    tick = timer.tick(settings: standard)
    check(tick.notice?.kind == .end && timer.hasEnded && !tick.ended, "at 90 min: the end")
    check(timer.end == Date(timeIntervalSince1970: 1_800_000_000 + 5400 + 7200), "the end lies 90 min of running time after the start")
    check(!timer.asks(before: .pomodoro) && !timer.togglePause(), "an exam that is over: another start does not ask, no pausing")
    clock.advance(minutes: 59)
    check(!timer.tick(settings: standard).ended && timer.isActive, "kept for an hour after the end")
    clock.advance(minutes: 1)
    tick = timer.tick(settings: standard)
    check(tick.ended && !timer.isActive && suite.double(forKey: "examTimerStart") == 0, "then it goes, and is forgotten")
    check(!fresh().isActive, "and does not come back after a restart")

    // An exam that ran out long ago while the app was closed is over at the next start; a paused one is not.
    timer.begin(minutes: 30)
    clock.advance(minutes: 120)
    check(!fresh().isActive, "closed for two hours after a 30 min exam: over")
    timer = fresh()
    timer.begin(minutes: 30)
    clock.advance(minutes: 10)
    timer.togglePause()
    clock.advance(minutes: 600)
    check(fresh().isPaused && fresh().elapsed() == 600, "a paused exam stays, however long")

    // One at a time.
    timer = fresh()
    timer.begin(minutes: 45)
    check(timer.asks(before: .pomodoro) && timer.asks(before: .exam(minutes: 30)), "an exam that runs: a start asks first")
    let plan = PomodoroLogic.Plan(work: 50, shortBreak: 10, longBreak: 30, rounds: 2)
    timer.beginPomodoro(plan: plan)
    check(timer.mode == .pomodoro && timer.plan == plan && timer.elapsed() == 0 && timer.duration == 0 && timer.asks(before: .exam(minutes: 30)),
          "the Pomodoro ends the exam; now the exam would ask")
    var settings = standard
    settings.plan = PomodoroLogic.Plan(work: 20, shortBreak: 5, longBreak: 10, rounds: 3)
    settings.save(to: suite)
    clock.advance(minutes: 50)
    timer = fresh()
    check(timer.mode == .pomodoro && timer.plan == plan, "after a restart: the Pomodoro with the phases it started with")
    check(timer.tick(settings: standard).notice?.text == "Kurze Pause – 10 min", "its change of phase at 50 min")
    clock.advance(minutes: 24 * 60)
    check(fresh().isActive, "a Pomodoro runs until it is stopped")
    suite.set([0, 5, 15, 4], forKey: "examTimerPlan")
    check(fresh().plan == settings.plan, "a stored plan that makes no sense: the phases of the settings")
    timer = fresh()
    timer.clear()
    check(!timer.isActive && !fresh().isActive && ExamTimerState.keys.allSatisfy { suite.object(forKey: $0) == nil }, "stopped: nothing kept")

    // The setting „Mitteilung, wenn PenPDF nicht offen ist“ and the system's permission.
    typealias N = TimerNotificationLogic
    check(N.toggle(wanted: true, permission: .allowed) && N.hint(wanted: true, permission: .allowed) == nil, "allowed: on, no hint")
    check(!N.toggle(wanted: true, permission: .denied) && N.hint(wanted: true, permission: .denied) == N.deniedText, "refused by the system: shown off, with the way to allow it")
    check(N.toggle(wanted: true, permission: .unknown) && N.hint(wanted: true, permission: .unknown) == N.askText,
          "restored from Drive, never asked here: on, and the next start asks")
    check(!N.toggle(wanted: false, permission: .allowed) && N.hint(wanted: false, permission: .denied) == nil, "not wanted: off, no hint")
}

// MARK: The timer settings in the configuration file
@MainActor
func phaseTimerConfig() async throws {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PenPDF")
    func local() -> [String: Any] { (try? Data(contentsOf: support.appendingPathComponent(ConfigLogic.fileName))).flatMap(ConfigLogic.parse) ?? [:] }
    let store = ConfigStore(library: library)
    store.collect()
    check(ConfigLogic.values(from: local()).timer == TimerSettings(), "a new installation writes the defaults")
    let written = local()["settings"] as? [String: Any] ?? [:]
    check(written["timer_display"] as? String == "ring" && written["exam_notice_every_minutes"] as? Int == 20 && written["exam_notice_before_end_minutes"] as? [Int] == [5]
          && written["timer_sound"] as? Bool == false && written["pomodoro_rounds_before_long_break"] as? Int == 4, "the keys in penpdf-config.json")
    var chosen = TimerSettings()
    chosen.display = .off; chosen.every = 30; chosen.before = [10, 5, 1]; chosen.sound = true
    chosen.plan = PomodoroLogic.Plan(work: 45, shortBreak: 10, longBreak: 20, rounds: 3)
    chosen.save(to: defaults)
    store.collect()
    check(ConfigLogic.values(from: local()).timer == chosen, "changed settings reach the file")

    // Another device wrote a newer file with one value broken: it wins, the broken value falls back.
    let before = await remoteConfig()
    var remote = before?.json ?? ["schema_version": 2]
    remote["updated_at"] = ConfigLogic.isoString(Date().addingTimeInterval(3600))
    var remoteSettings = remote["settings"] as? [String: Any] ?? [:]
    var other = TimerSettings()
    other.display = .ringMinutes; other.every = 10; other.before = []; other.toast = false; other.haptic = false; other.notification = true
    other.plan = PomodoroLogic.Plan(work: 30, shortBreak: 5, longBreak: 20, rounds: 6)
    other.write(to: &remoteSettings)
    remoteSettings["pomodoro_long_break_minutes"] = 500
    remote["settings"] = remoteSettings
    let text = String(decoding: ConfigLogic.encode(remote)!, as: UTF8.self)
    var created: Remote?
    if let file = before?.file {
        await put(["id": file.id, "text": text])
    } else {
        let folder = try await drive.ensureFolder(named: Config.appFolderName)
        created = await put(["name": ConfigLogic.fileName, "mimeType": "application/json", "parents": [folder.id], "text": text])
    }
    let later = ConfigStore(library: library)   // the next start of the app
    later.drive = { drive }
    await later.reconcile()
    later.drive = { nil }
    var expected = other
    expected.plan.longBreak = 15
    check(TimerSettings.load(from: defaults) == expected, "a newer file from Drive brings its timer settings, the broken one as default")
    check(ConfigLogic.values(from: local()).timer == expected, "… and the local file has them, too")
    // What lay in Drive goes back, for whatever runs after this phase.
    if let file = before?.file, let original = file.text { await put(["id": file.id, "text": original]) }
    if let created { await put(["id": created.id, "trashed": true]) }
}

// MARK: Widths of the tool bar's inks
@MainActor
func phaseWidths() async throws {
    // A pen as PencilKit might have it: its usual three widths and what it allows.
    let usual = [1.5, 3, 7.5], range = 0.88...25.65
    func shown(_ widths: [Double?]?) -> [Double] { ToolWidthLogic.resolve(widths, usual: usual, range: range) }
    func set(_ level: Int, _ width: Double?, _ widths: [Double?]?) -> [Double?]? {
        ToolWidthLogic.set(level, to: width, in: widths, usual: usual, range: range)
    }

    // What the three levels draw with.
    check(shown(nil) == usual && shown([]) == usual && shown([nil, nil, nil]) == usual, "nothing set: the usual widths")
    check(shown([nil, 2.5, nil]) == [1.5, 2.5, 7.5], "one level set, the others usual")
    check(shown([0.01, nil, 400]) == [0.88, 3, 25.65], "set widths outside what PencilKit allows are moved inside")
    check(shown([.nan, .infinity, -.infinity]) == usual, "widths that are no finite numbers count as unset")
    check(shown([nil, 2]) == [1.5, 2, 7.5] && shown([1, 2, 3, 4]) == [1, 2, 3], "too few or too many entries")
    check(shown([5, 2, nil]) == [5, 5, 7.5], "set widths out of order: raised to the one before")
    check(shown([nil, 1, nil]) == [1, 1, 7.5] && shown([nil, nil, 2]) == [1.5, 2, 2] && shown([9, nil, nil]) == [9, 9, 9],
          "a usual width yields to a set one beside it (set where the usual widths differ)")
    check(ToolWidthLogic.resolve(nil, usual: [], range: 1...3) == [1, 2, 3]
          && ToolWidthLogic.resolve(nil, usual: [8, 4, 1], range: range) == [8, 8, 8], "no usual widths, or ones out of order")

    // Setting a level: the rule for the order.
    check(set(1, 5, nil) == [nil, 5, nil], "a level set between its neighbours changes alone")
    check(set(0, 10, nil) == [10, 10, 10], "thin set above medium and thick pushes both along")
    check(set(2, 1, nil) == [1, 1, 1], "thick set below the others pushes them down")
    check(set(1, 9, nil) == [nil, 9, 9], "medium past thick takes thick along, thin stays")
    check(set(0, 2, nil) == [2, nil, nil], "back below them from the same start: the neighbours keep what they had")
    check(set(1, 100, nil) == [nil, 25.65, 25.65] && set(1, 0, nil) == [0.88, 0.88, nil], "no further than PencilKit allows")
    check(set(1, nil, [nil, 9, 9]) == [nil, nil, 9], "reset: the level is usual again, what was set elsewhere stays")
    check(set(1, nil, [1, 1, 1]) == [1, nil, 3] && shown([1, nil, 3]) == [1, 3, 3], "a reset pushes a neighbour in its way like any setting")
    check(set(0, nil, [4, nil, nil]) == nil, "all usual again: nothing stored")
    check(set(1, .nan, [nil, 4, nil]) == nil && set(1, .infinity, [nil, 4, nil]) == nil, "a width that is no finite number sets the usual one")
    check(set(3, 2, [nil, 4, nil]) == [nil, 4, nil] && set(-1, 2, nil) == nil, "no level beyond the three")
    check(set(2, 8, [5, 2, nil]) == [5, 5, 8], "widths stored out of order are put right by the next setting")
    var orderly = true
    for start: [Double?]? in [nil, [nil, 2.5, nil], [1, 1, 1], [20, nil, nil], [5, 2, nil], [nil, nil, 0.9], [.nan, 30, nil]] {
        for level in 0..<3 {
            for width in [0.5, 0.88, 1, 2.9, 3, 7.5, 12, 25.65, 40] {
                let result = shown(set(level, width, start))
                if result[level] != min(max(width, 0.88), 25.65) || result != result.sorted() {
                    orderly = false
                    print("    \(String(describing: start)), level \(level) to \(width): \(result)")
                }
            }
            let reset = shown(set(level, nil, start))
            if reset[level] != usual[level] || reset != reset.sorted() {
                orderly = false
                print("    \(String(describing: start)), level \(level) reset: \(reset)")
            }
        }
    }
    check(orderly, "from any start: the level gets exactly the width chosen (a reset its usual one), thin ≤ medium ≤ thick")

    // Through the state, as the panel does it: from the same start while it is open.
    var bar = ToolBarState()
    let start = bar.inks["pen"]?.widths
    bar.setWidth(20, level: 0, of: .pen, from: start, usual: usual, range: range)
    check(bar.widths(of: .pen, usual: usual, range: range) == [20, 20, 20] && bar.inks["pen"]?.level == 0, "setting a width selects its level")
    bar.setWidth(2, level: 0, of: .pen, from: start, usual: usual, range: range)
    check(bar.widths(of: .pen, usual: usual, range: range) == [2, 3, 7.5], "the slider back again: the others return to what they had")
    bar.setWidth(nil, level: 0, of: .pen, from: start, usual: usual, range: range)
    check(bar.inks["pen"]?.widths == nil && bar.inks["pen"]?.level == 0, "reset: nothing stored, the level stays selected")
    bar.setWidth(30, level: 2, of: .marker, from: nil, usual: [7.5, 15, 35], range: 3.6...50)
    bar.setWidth(5, level: 1, of: .pencil, from: nil, usual: [2.4, 4, 10], range: 2.4...16)
    check(bar.inks["marker"]?.widths == [nil, nil, 30] && bar.inks["pencil"]?.widths == [nil, 5, nil] && bar.inks["pen"]?.widths == nil,
          "each ink keeps its own widths")
    var other = bar
    other.setWidth(3, level: 1, of: .eraser, from: nil, usual: [], range: range)
    other.setWidth(3, level: 1, of: .lasso, from: nil, usual: [], range: range)
    check(other == bar, "the eraser and the lasso have no widths in the bar")

    // Stored as JSONEncoder writes it (UserDefaults, and the configuration file).
    check(!String(decoding: try! JSONEncoder().encode(ToolBarState()), as: UTF8.self).contains("widths"),
          "while nothing is set the stored state is the same as before")
    var custom = ToolBarState()
    custom.setWidth(2.5, level: 0, of: .pen, from: nil, usual: usual, range: range)
    let data = try! JSONEncoder().encode(custom)
    check(String(decoding: data, as: UTF8.self).contains(#""widths":[2.5,null,null]"#), "the width set, null for the usual ones")
    check((try? JSONDecoder().decode(ToolBarState.self, from: data)) == custom, "comes back the same")
    let old = #"{"inks":{"pen":{"level":2,"rgba":[0.05,0.27,0.8,1]},"marker":{"level":0,"rgba":[1,0.86,0.1,1]}},"kind":"marker","pixelEraser":true}"#
    let loaded = try? JSONDecoder().decode(ToolBarState.self, from: Data(old.utf8))
    check(loaded?.kind == .marker && loaded?.pixelEraser == true && loaded?.inks["pen"]?.level == 2 && loaded?.inks["pen"]?.widths == nil,
          "a state stored before widths could be set loads as it was")
    check(loaded?.widths(of: .pen, usual: usual, range: range) == usual, "… with the usual widths")
    // An older version, reading what this one wrote: its own fields, the widths skipped.
    struct Before: Decodable {
        struct Ink: Decodable { var rgba: [Double]; var level: Int }
        var kind: ToolBarState.Kind; var inks: [String: Ink]; var colors: [[Double]]?; var pixelEraser: Bool
    }
    let older = try? JSONDecoder().decode(Before.self, from: data)
    check(older?.kind == .pen && older?.inks["pen"]?.level == 0 && older?.inks["marker"]?.level == 1,
          "an older version reads it (and draws its usual width for the level)")
    func stored(_ widths: String) -> ToolBarState? {
        try? JSONDecoder().decode(ToolBarState.self, from: Data(#"{"inks":{"pen":{"level":1,"rgba":[0,0,0,1],"widths":\#(widths)}},"kind":"pen","pixelEraser":false}"#.utf8))
    }
    check(stored("[1e400,2,null]")?.inks["pen"]?.widths == [nil, 2, nil], "a number too large for a Double counts as unset")
    check(stored(#"[2,"dick",true,[1]]"#)?.inks["pen"]?.widths == [2, nil, nil, nil], "entries that are no numbers count as unset")
    check(stored(#""dick""#).map { $0.inks["pen"]?.widths == nil && $0.inks["pen"]?.level == 1 && $0.inks["pen"]?.rgba == [0, 0, 0, 1] } == true
          && stored("{}").map { $0.inks["pen"]?.widths == nil } == true && stored("null").map { $0.inks["pen"]?.widths == nil } == true,
          "widths that are no list: the usual ones, the rest of the state stays")
    check(stored("[-3,0,1000]").map { $0.widths(of: .pen, usual: usual, range: range) } == [0.88, 0.88, 25.65], "widths outside the range are moved inside")
    var values = ConfigValues()
    values.toolBar = data
    let file = ConfigLogic.encode(ConfigLogic.compose(raw: [:], values: values, updatedAt: Date(), appVersion: Config.appVersion))
    let synced = file.flatMap(ConfigLogic.parse).map(ConfigLogic.values(from:))?.toolBar
    check(synced.flatMap { try? JSONDecoder().decode(ToolBarState.self, from: $0) } == custom, "the widths travel with the configuration file")

    // The slider: logarithmic, in tenths of a point.
    check(ToolWidthLogic.position(of: 0.88, in: range) == 0 && ToolWidthLogic.position(of: 25.65, in: range) == 1
          && ToolWidthLogic.width(at: 0, in: range) == 0.88 && ToolWidthLogic.width(at: 1, in: range) == 25.65, "its ends are the range's")
    check(ToolWidthLogic.width(at: 0.5, in: range) == 4.8, "its middle is the geometric mean (4.75), to a tenth")
    var smooth = true, previous = 0.0
    for step in 1..<100 {
        let place = Double(step) / 100, width = ToolWidthLogic.width(at: place, in: range)
        if width < previous || abs((width * 10).rounded() - width * 10) > 1e-9 || abs(ToolWidthLogic.position(of: width, in: range) - place) > 0.02 {
            smooth = false
        }
        previous = width
    }
    check(smooth, "in between: tenths, growing with the slider, back to (nearly) the same place")
    check(ToolWidthLogic.position(of: 3, in: 3...3) == 0 && ToolWidthLogic.width(at: 0.5, in: 3...3) == 3
          && ToolWidthLogic.position(of: .nan, in: range) == 0 && ToolWidthLogic.position(of: -1, in: range) == 0
          && ToolWidthLogic.width(at: .nan, in: range) == 0.88, "no division by nothing, no nonsense")
    check(ToolWidthLogic.usable(0.88...25.65) == 0.88...25.65 && ToolWidthLogic.usable(0...1000) == 0.1...50
          && ToolWidthLogic.usable(60...80) == 50...50 && ToolWidthLogic.usable(nil) == 0.5...50, "its range: PencilKit's, within 0.1 to 50 points")

    // The dots in the bar, the value in the panel.
    let dots = [0.1, 0.5, 0.88, 1.5, 3, 7.5, 15, 25.65, 40, 400].map(ToolWidthLogic.dotDiameter(for:))
    check(dots.first == 5 && dots.last == 22 && dots == dots.sorted(), "dots grow with the width, from 5 to 22 points")
    let pen = [1.5, 3, 7.5].map(ToolWidthLogic.dotDiameter(for:))
    check(pen[1] - pen[0] > 2 && pen[2] - pen[1] > 2, "thin, medium and thick look different")
    check(ToolWidthLogic.dotDiameter(for: .nan) == 5 && ToolWidthLogic.dotDiameter(for: -1) == 5, "nonsense: the smallest dot")
    check(ToolWidthLogic.label(2.5) == "2,5 pt" && ToolWidthLogic.label(3) == "3 pt" && ToolWidthLogic.label(0.88) == "0,88 pt"
          && ToolWidthLogic.label(25.65) == "25,65 pt" && ToolWidthLogic.label(0.05) == "0,05 pt" && ToolWidthLogic.label(12.30000001) == "12,3 pt",
          "the value in points, with a decimal comma")
    check(ToolWidthLogic.spoken(2.5) == "2,5 Punkt" && ToolWidthLogic.label(.nan) == "– pt", "for VoiceOver; nonsense")
    check(ToolWidthLogic.nearestLevel(to: 2.6, in: [1.5, 3, 7.5]) == 1 && ToolWidthLogic.nearestLevel(to: 5, in: [5, 5, 9]) == 0
          && ToolWidthLogic.nearestLevel(to: 1, in: []) == nil, "a width the reader reports selects the nearest level")
    check(ToolWidthLogic.nearestLevel(to: 5, in: [5, 5, 9], preferring: 1) == 1 && ToolWidthLogic.nearestLevel(to: 9, in: [5, 5, 9], preferring: 1) == 2
          && ToolWidthLogic.nearestLevel(to: 5, in: [5, 5, 9], preferring: 7) == 0, "of levels with the same width the selected one stays")
}

// MARK: The hand that holds the Pencil (PalmLogic) and the setting "Handballen ignorieren"
@MainActor
func phasePalm() async throws {
    typealias P = PalmLogic
    // Too large for a fingertip: the low end of the radius (radius − tolerance) counts.
    check(!P.isLarge(radius: 20.84, tolerance: 5.21) && !P.isLarge(radius: 31.26, tolerance: 5.21)
          && !P.isLarge(radius: 46.89, tolerance: 5.21), "fingertip, thumb and a finger pressed flat are no palm")
    check(P.isLarge(radius: 52.10, tolerance: 5.21) && P.isLarge(radius: 80, tolerance: 10), "the side of the hand and the palm are")
    check(P.isLarge(radius: 50, tolerance: 5) && !P.isLarge(radius: 49.875, tolerance: 5), "the bound: radius − tolerance ≥ 45 pt")
    check(!P.isLarge(radius: 60, tolerance: 25), "a size this uncertain is not taken for a palm")
    check(P.isLarge(radius: 45, tolerance: -3) && !P.isLarge(radius: .nan, tolerance: 5) && !P.isLarge(radius: .infinity, tolerance: 1)
          && !P.isLarge(radius: 50, tolerance: .nan), "odd values")

    check(P.lowEnd(radius: 38, tolerance: 5) == 33 && P.lowEnd(radius: 20, tolerance: -2) == 20
          && P.lowEnd(radius: .nan, tolerance: 5) == 0, "the low end of a contact's size")

    // What a touch is taken for when it begins.
    let pen = CGPoint(x: 500, y: 600)
    let near = CGPoint(x: 700, y: 750)    // 250 pt from the Pencil
    let close = CGPoint(x: 560, y: 680)   // 100 pt
    let far = CGPoint(x: 100, y: 300)     // 500 pt
    func kind(_ at: CGPoint, radius: CGFloat = 20.84, time: TimeInterval = 100, _ pencil: P.Pencil) -> P.Kind {
        P.classify(radius: radius, tolerance: 5.21, location: at, at: time, pencil: pencil)
    }
    let never = P.Pencil()
    check(kind(near, never) == .finger && kind(far, never) == .finger, "no Pencil yet: a fingertip scrolls")
    let writing = P.Pencil(isTouching: true, touched: 100, touchedAt: pen)
    let lifted = P.Pencil(touched: 100, touchedAt: pen)
    let hovering = P.Pencil(touched: 90, touchedAt: pen, isHovering: true, hovered: 100, hoveredAt: pen, hoverMoved: 99.9)
    // Rule "Größe": a palm never scrolls, whatever the Pencil does.
    check(kind(close, radius: 60, writing) == .large && kind(near, radius: 60, writing) == .large
          && kind(close, radius: 60, time: 100.05, lifted) == .large && kind(close, radius: 60, time: 129, lifted) == .large
          && kind(close, radius: 60, hovering) == .large, "palm-sized contact beside the Pencil: refused")
    check(kind(far, radius: 60, writing) == .finger && kind(far, radius: 60, hovering) == .finger
          && kind(far, radius: 60, time: 100.05, lifted) == .finger, "the free hand's thumb, as large but farther out: scrolls")
    check(kind(close, radius: 60, never) == .finger && kind(close, radius: 60, time: 131, lifted) == .finger,
          "no Pencil for half a minute: nobody writes, a flat thumb scrolls")
    check(kind(far, radius: 100, writing) == .large && kind(far, radius: 100, never) == .large
          && kind(far, radius: 94, never) == .finger, "a contact of 90 pt and more is no finger anywhere")
    // Rule "Strich": while the Pencil writes, a contact larger than a fingertip is refused; a fingertip is let through
    // (held back by mayScroll while the Pencil is down) and is suspect.
    check(kind(near, radius: 38, writing) == .duringStroke && kind(far, radius: 38, writing) == .finger,
          "larger than a fingertip while the Pencil writes: refused")
    check(kind(near, writing) == .finger && kind(close, writing) == .finger && P.isSuspect(lowEnd: 15.63, pencil: writing),
          "a fingertip that comes down during a stroke is not refused, but suspect")
    // The user's case: a fingertip comes down during a stroke, the Pencil lifts, the finger moves: it scrolls.
    check(kind(close, writing) == .finger && !P.mayScroll(enabled: true, pencil: writing)
          && P.mayScroll(enabled: true, pencil: lifted), "touch begun during a stroke, Pencil lifted, finger moves: scrolls")
    // Rule "Absetzen": only the instant between two strokes, only right beside the tip.
    check(kind(close, time: 100.0625, lifted) == .afterStroke && kind(close, time: 100.125, lifted) == .afterStroke
          && kind(close, time: 100.1875, lifted) == .finger, "beside the tip up to 0.15 s after lifting")
    check(kind(CGPoint(x: 650, y: 600), time: 100.1, lifted) == .afterStroke
          && kind(CGPoint(x: 651, y: 600), time: 100.1, lifted) == .finger, "the reach after lifting is 150 pt")
    check(kind(near, time: 100.05, lifted) == .finger && kind(far, time: 100.05, lifted) == .finger,
          "farther out a finger scrolls right after a stroke")
    check(kind(close, time: 99, lifted) == .afterStroke, "a time before the Pencil's counts as at once")
    check(kind(close, time: 100.1, P.Pencil(touched: 100)) == .finger, "without a place for the Pencil nothing is near it")
    // The user's cases.
    check(kind(close, time: 100.3, lifted) == .finger && !P.isSuspect(lowEnd: 15.63, pencil: lifted)
          && P.mayScroll(enabled: true, pencil: lifted), "finger scroll 0.3 s after a stroke, 100 pt from the tip: allowed")
    check(kind(close, hovering) == .finger && kind(CGPoint(x: 505, y: 610), hovering) == .finger
          && !P.isSuspect(lowEnd: 15.63, pencil: hovering) && P.mayScroll(enabled: true, pencil: hovering),
          "finger scroll with the Pencil hovering in the same hand: allowed, not suspect")
    var gone = hovering
    gone.isHovering = false    // the hover ended at 100
    check(kind(close, time: 100.1, gone) == .finger, "right after the hover ended: allowed")
    check(lifted.sinceTouch(at: 102) == 2 && writing.sinceTouch(at: 300) == 0 && never.sinceTouch(at: 5) == nil,
          "time since the Pencil touched the screen")

    // Hover, for the diagnostics.
    var still = hovering
    still.hoverMoved = 98.25   // 1.75 s without moving
    check(still.sinceFreshHover(at: 100) == nil && hovering.sinceFreshHover(at: 100) == 0, "a hover gone still is not fresh")
    check(P.hoverHasMoved(from: nil, to: pen) && P.hoverHasMoved(from: pen, to: CGPoint(x: 508, y: 600))
          && !P.hoverHasMoved(from: pen, to: CGPoint(x: 505, y: 605)), "a hover moves by 8 pt; a trembling hand does not")
    var both = lifted
    both.hovered = 100.5
    both.hoveredAt = far
    both.hoverMoved = 100.25
    check(both.lastSeen(at: 101)?.location == far && lifted.lastSeen(at: 101)?.location == pen && never.lastSeen(at: 1) == nil,
          "where the Pencil was last seen: the later of touching and hovering")

    // Suspect: let scroll, but perhaps the hand all the same.
    check(P.isSuspect(lowEnd: 33, pencil: never) && P.isSuspect(lowEnd: 33, pencil: hovering), "larger than a fingertip")
    check(!P.isSuspect(lowEnd: 18, pencil: never) && !P.isSuspect(lowEnd: 18, pencil: lifted) && !P.isSuspect(lowEnd: 18, pencil: hovering),
          "a fingertip, the Pencil off the glass: not suspect")

    // While the Pencil touches the screen, scrolling and zooming do not begin; every way its touch ends frees them.
    check(!P.mayScroll(enabled: true, pencil: writing), "pan/pinch do not begin while the Pencil is down")
    check(P.mayScroll(enabled: true, pencil: lifted) && P.mayScroll(enabled: true, pencil: hovering), "lifted or hovering: free again")
    check(P.mayScroll(enabled: true, pencil: never), "forgotten (app in the background, reader closed): free")
    check(P.mayScroll(enabled: false, pencil: writing), "the setting switched off: free at once")
    check(P.isTouching(reportedDown: true, lastReport: 100, at: 105) && !P.isTouching(reportedDown: false, lastReport: 100, at: 100.0625),
          "down while UIKit reports it down; lifted or cancelled, not")
    check(!P.isTouching(reportedDown: true, lastReport: 100, at: 110.5)
          && P.mayScroll(enabled: true, pencil: P.Pencil(isTouching: P.isTouching(reportedDown: true, lastReport: 100, at: 110.5))),
          "a touch whose end got lost lets scrolling go after ten seconds")

    // Which fingers moved the page: scrolling had them, and they got 8 pt from where they were when it began to move.
    check(P.movesPage(scrolls: true, travel: 30, movementUnderWay: true), "a finger that scrolls and travels moves the page")
    check(!P.movesPage(scrolls: true, travel: 5, movementUnderWay: true), "a palm that lies still while another finger scrolls does not")
    check(!P.movesPage(scrolls: false, travel: 30, movementUnderWay: true), "nor one scrolling never had (or let go of)")
    check(!P.movesPage(scrolls: true, travel: 30, movementUnderWay: false) && !P.movesPage(scrolls: true, travel: .nan, movementUnderWay: true),
          "nor one moving after the movement ended")

    // When the Pencil touches down, the movement goes back only when the hand that holds the Pencil made it.
    // R1: after a pause the hand lands with the Pencil, the page flies off, the Pencil touches down, the hand still lies.
    let tip = CGPoint(x: 560, y: 560)
    let paused = P.Pencil(touched: 197, touchedAt: tip)
    let hand = CGPoint(x: 700, y: 700)
    check(kind(hand, time: 200, paused) == .finger && !P.isSuspect(lowEnd: 18, pencil: paused),
          "after a pause the landing hand is let scroll, and is not suspect")
    let landed = P.Movement(began: 200.0625, resting: [CGPoint(x: 690, y: 680)])   // 177 pt from the tip
    check(P.takeBack(landed, distance: 240, pencilAt: 200.375, location: tip) == .resting, "R1: the hand still lies on the page: back")
    check(P.takeBack(landed, distance: 240, pencilAt: 201, location: tip) == .resting
          && P.takeBack(landed, distance: 240, pencilAt: 201.125, location: tip) == nil, "up to a second after the page began to move")
    check(P.takeBack(landed, distance: 240, pencilAt: 200.375, location: CGPoint(x: 1300, y: 680)) == nil,
          "a contact 610 pt from the Pencil is the other hand: the page stays")
    check(P.takeBack(landed, distance: 7.5, pencilAt: 200.375, location: tip) == nil
          && P.takeBack(landed, distance: .nan, pencilAt: 200.375, location: tip) == nil, "less than 8 pt is not worth it")
    check(P.takeBack(landed, distance: 240, pencilAt: 200, location: tip) == nil, "nothing before the movement")
    check(P.takeBack(P.Movement(began: 200.0625), distance: 240, pencilAt: 200.375, location: tip) == nil,
          "nothing resting, nothing lifted: the page only stops")
    // R1 with a hand that came down during the previous stroke (a fingertip, let through) and slid between strokes.
    check(kind(hand, writing) == .finger, "the fingertip of the hand during a stroke is let through …")
    check(P.takeBack(P.Movement(began: 300.05, resting: [hand]), distance: 60, pencilAt: 300.3, location: tip) == .resting,
          "… and when it slides the page between strokes, R1 takes it back at the next touch-down")
    // R2: the hand lifted a moment before the Pencil touched down: its edge is larger than a fingertip.
    check(P.isSuspect(lowEnd: 33, pencil: paused), "the edge of the hand is suspect")
    let brushed = P.Movement(began: 200.0625, ended: 200.25, suspectLifted: P.Lift(time: 200.25, location: CGPoint(x: 690, y: 680)))
    check(P.takeBack(brushed, distance: 240, pencilAt: 200.375, location: tip) == .brushed, "R2: lifted 0.125 s before: back")
    check(P.takeBack(brushed, distance: 240, pencilAt: 200.4375, location: tip) == nil, "lifted 0.19 s before: the page stays")
    check(P.takeBack(brushed, distance: 240, pencilAt: 200.375, location: CGPoint(x: 1300, y: 680)) == nil,
          "lifted far from the Pencil: the other hand")
    var earlier = brushed
    earlier.suspectLifted = P.Lift(time: 200, location: CGPoint(x: 690, y: 680))
    check(P.takeBack(earlier, distance: 240, pencilAt: 200.125, location: tip) == nil, "a lift from before the movement does not count")

    // Deliberate scroll, then writing a moment later: never taken back.
    // With the Pencil hovering in the same hand, a fingertip 100 pt from the tip flicks the page and lifts; the Pencil
    // is right there and touches down 0.1 s later. The fingertip is not suspect, so R2 has no lift to go by.
    let approach = P.Pencil(touched: 390, touchedAt: pen, isHovering: true, hovered: 400, hoveredAt: pen, hoverMoved: 399.875)
    let flickSuspect = P.isSuspect(lowEnd: 15.63, pencil: approach)
    check(kind(close, time: 400, approach) == .finger && !flickSuspect, "the flicking fingertip beside the hovering Pencil scrolls, not suspect")
    let flick = P.Movement(began: 400.0625, ended: 400.25,
                           suspectLifted: flickSuspect ? P.Lift(time: 400.25, location: close) : nil)
    check(P.takeBack(flick, distance: 400, pencilAt: 400.35, location: pen) == nil,
          "deliberate scroll with the Pencil hovering, writing 0.1 s later: the page stays")
    // The reviewer's case: writing at the bottom, the index finger pushes the page up (0.25 s), the Pencil comes back
    // 0.3 s after it was lifted. With or without hover, the page stays where the finger put it.
    let bottom = CGPoint(x: 500, y: 900)
    let written = P.Pencil(touched: 300, touchedAt: bottom)
    let index = CGPoint(x: 540, y: 830)   // 80 pt from where the Pencil was lifted
    check(kind(index, time: 300.3, written) == .finger && !P.isSuspect(lowEnd: 18, pencil: written),
          "0.3 s after writing the index finger right beside the tip scrolls")
    var under = written                   // the Pencil hovers right above the finger
    under.isHovering = true
    under.hovered = 300.3
    under.hoveredAt = CGPoint(x: 540, y: 840)
    under.hoverMoved = 300.3
    check(kind(index, time: 300.3, under) == .finger, "… also right under the hovering tip")
    let push = P.Movement(began: 300.35, ended: 300.6)
    check(P.takeBack(push, distance: 230, pencilAt: 300.7, location: CGPoint(x: 520, y: 640)) == nil,
          "the Pencil back 0.1 s after the finger was lifted: the page stays")

    // A contact that grows to palm size while it scrolls.
    let young = P.Movement(began: 500.0625)
    check(P.shouldTakeBack(grown: 500, travel: 40, movement: young, distance: 60, at: 500.375), "the palm moved the page from the start: back")
    check(!P.shouldTakeBack(grown: 500, travel: 3, movement: young, distance: 60, at: 500.375),
          "it lay still while another finger scrolled: the page only stops")
    check(!P.shouldTakeBack(grown: 500, travel: 40, movement: young, distance: 60, at: 501.25), "a movement over a second old only stops")
    check(!P.shouldTakeBack(grown: 500.125, travel: 40, movement: young, distance: 60, at: 500.375),
          "it joined a movement under way: the page only stops")
    var over = young
    over.ended = 500.25
    check(!P.shouldTakeBack(grown: 500, travel: 40, movement: over, distance: 60, at: 500.375)
          && P.shouldTakeBack(grown: 500, travel: 40, movement: over, distance: 60, at: 500.28125),
          "not after the movement ended (the scroll view may hear of it a moment earlier)")
    check(!P.shouldTakeBack(grown: 500, travel: 40, movement: young, distance: 7.5, at: 500.375), "less than 8 pt is not worth it")

    // A movement whose touch the system cancelled (a palm after all, going home, Control Center).
    let swept = P.Movement(began: 20)
    check(P.shouldTakeBack(cancelled: 19.875, travel: 120, movement: swept, distance: 120, at: 20.25), "cancelled while quick: back, Pencil or not")
    check(!P.shouldTakeBack(cancelled: 19.875, travel: 120, movement: swept, distance: 120, at: 20.5), "a longer scroll stays")
    check(!P.shouldTakeBack(cancelled: 19.875, travel: 120, movement: swept, distance: 4, at: 20.25)
          && !P.shouldTakeBack(cancelled: 19.875, travel: 120, movement: swept, distance: 120, at: 19.5), "not for a few points, not before it began")
    check(!P.shouldTakeBack(cancelled: 19.875, travel: 3, movement: swept, distance: 120, at: 20.25)
          && !P.shouldTakeBack(cancelled: 20.125, travel: 120, movement: swept, distance: 120, at: 20.25), "not when another finger moved the page")
    var heard = swept
    heard.ended = 20.25
    check(P.shouldTakeBack(cancelled: 19.875, travel: 120, movement: heard, distance: 120, at: 20.28125)
          && !P.shouldTakeBack(cancelled: 19.875, travel: 120, movement: heard, distance: 120, at: 20.375),
          "the scroll view may hear of it a moment earlier; a movement that had ended stays")

    // The setting in the configuration file.
    check(ConfigValues().palmRejection && ConfigLogic.values(from: [:]).palmRejection, "on unless switched off")
    var off = ConfigValues()
    off.palmRejection = false
    let reread = ConfigLogic.parse(ConfigLogic.encode(ConfigLogic.compose(raw: [:], values: off, updatedAt: Date(), appVersion: "test")) ?? Data()) ?? [:]
    check((reread["settings"] as? [String: Any])?["palm_rejection"] as? Bool == false, "written as settings.palm_rejection")
    check(!ConfigLogic.values(from: reread).palmRejection, "and read back")
    check(ConfigLogic.values(from: ConfigLogic.parse(Data(#"{"settings":{"palm_rejection":0}}"#.utf8)) ?? [:]).palmRejection
          && !ConfigLogic.values(from: ConfigLogic.parse(Data(#"{"settings":{"palm_rejection":false}}"#.utf8)) ?? [:]).palmRejection,
          "only a real boolean counts")
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PenPDF")
    func localSetting() -> Bool? {
        let raw = (try? Data(contentsOf: support.appendingPathComponent(ConfigLogic.fileName))).flatMap { ConfigLogic.parse($0) }
        return (raw?["settings"] as? [String: Any])?["palm_rejection"] as? Bool
    }
    let store = ConfigStore(library: library)
    check(defaults.object(forKey: ConfigStore.Key.palmRejection) as? Bool == true, "on in a new installation")
    store.collect()
    check(localSetting() == true, "mirrored into penpdf-config.json")
    defaults.set(false, forKey: ConfigStore.Key.palmRejection)
    store.collect()
    check(localSetting() == false, "switched off: the file follows")
    if await remoteConfig() == nil {
        // Run on its own: the file the config phases would have left in Drive.
        let seed = ConfigStore(library: library)
        seed.drive = { drive }
        await seed.reconcile()
        seed.drive = { nil }
    }
    guard let shared = await remoteConfig() else { check(false, "a configuration in Drive"); return }
    // Another device switched it on: the newer file in Drive wins; switched off here, that goes up.
    var newer = shared.json
    newer["updated_at"] = ConfigLogic.isoString(Date().addingTimeInterval(7200))
    var newerSettings = newer["settings"] as? [String: Any] ?? [:]
    newerSettings["palm_rejection"] = true
    newer["settings"] = newerSettings
    await put(["id": shared.file.id, "text": String(decoding: ConfigLogic.encode(newer)!, as: UTF8.self)])
    let next = ConfigStore(library: library)
    next.drive = { drive }
    await next.reconcile()
    check(defaults.object(forKey: ConfigStore.Key.palmRejection) as? Bool == true, "switched on in Drive: on here")
    defaults.set(false, forKey: ConfigStore.Key.palmRejection)
    next.collect()
    await next.push()
    check(((await remoteConfig())?.json["settings"] as? [String: Any])?["palm_rejection"] as? Bool == false, "switched off here: off in Drive")
    // The file in Drive as the phases before left it.
    next.drive = { nil }
    await put(["id": shared.file.id, "text": shared.file.text ?? ""])
}


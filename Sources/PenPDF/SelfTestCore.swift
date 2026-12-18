import Foundation

//  The self test (Einstellungen › Ablage › Selbsttest): steps that run the app's own code on the device, each in a
//  temporary folder of its own with its own instances (a library, a sticker store, UserDefaults of its own) — never
//  the real library, the real settings, the clipboard or Drive. A step passes, fails with the reasons its checks gave,
//  or is skipped (it needs Google or an API key). The result as a text to send to the developer. Foundation only: the
//  runner and the text are checked off the device (Tests/DriveSync, phase "selftest"); the steps are in
//  SelfTestLogic.swift (Foundation) and SelfTestDevice.swift (UIKit, PencilKit, PDFKit, ImageIO).

enum SelfTestOutcome: Equatable, Sendable {
    case passed
    case failed(String)
    case skipped(String)

    var symbol: String {
        switch self {
        case .passed: return "✓"
        case .failed: return "✗"
        case .skipped: return "–"
        }
    }
}

/// What a step needs that the self test does not use: such a step is not run but shown as skipped.
enum SelfTestNeed: String, Sendable {
    case signIn = "braucht Anmeldung"
    case apiKey = "braucht API-Schlüssel"
}

/// Where a step works and what it may use: a folder of its own, UserDefaults of its own, and how a real PDF is made
/// and checked on this platform.
struct SelfTestContext {
    /// Empty at the start of the step, removed after the run.
    let folder: URL
    /// A suite of its own, emptied after the run.
    let defaults: UserDefaults
    /// A PDF of `pages` pages (a real one on the device; a minimal one off it), each call a different one.
    let makePDF: (_ pages: Int) throws -> Data
    /// Whether a file opens as a PDF (PDFKit on the device).
    let validatePDF: (URL) -> Bool
}

/// The checks of one step. `expect` notes what did not hold; the step fails with all of them.
final class SelfTestProbe {
    private(set) var problems: [String] = []
    private(set) var checks = 0

    /// `what` says what should hold (it is shown when it did not).
    func expect(_ condition: Bool, _ what: @autoclosure () -> String) {
        checks += 1
        if !condition { problems.append(what()) }
    }

    /// The value, or a noted problem and a thrown stop.
    func require<T>(_ value: T?, _ what: @autoclosure () -> String) throws -> T {
        checks += 1
        guard let value else {
            let text = what()
            problems.append(text)
            throw SelfTestStop(text)
        }
        return value
    }
}

/// Ends a step at once; the reason is noted already (`require`).
struct SelfTestStop: Error {
    var reason: String
    init(_ reason: String) { self.reason = reason }
}

/// Thrown by a step that finds it cannot run here: shown as skipped, not as failed.
struct SelfTestSkip: Error {
    var reason: String
    init(_ reason: String) { self.reason = reason }
}

struct SelfTestStep {
    /// Short, unique; the folder's name.
    let id: String
    /// "Ablage", "Schreiben", "Korrekturmodus" …
    let group: String
    let title: String
    var needs: SelfTestNeed? = nil
    let run: @MainActor (SelfTestContext, SelfTestProbe) async throws -> Void
}

struct SelfTestResult: Equatable, Sendable {
    var id: String
    var group: String
    var title: String
    var outcome: SelfTestOutcome
    var checks: Int
    var seconds: Double
}

/// What the text names besides the steps.
struct SelfTestEnvironment: Equatable, Sendable {
    var appVersion: String
    var system: String
    var device: String
    var date: Date
}

enum SelfTestRunner {
    /// Runs the steps one after the other, each in a folder of its own below `base` and with UserDefaults of its own;
    /// `progress` hears of each result as it comes. Removes everything it made.
    @MainActor
    static func run(_ steps: [SelfTestStep], base: URL, makePDF: @escaping (Int) throws -> Data, validatePDF: @escaping (URL) -> Bool,
                    progress: (Int, SelfTestResult) -> Void = { _, _ in }) async -> [SelfTestResult] {
        let fileManager = FileManager.default
        let root = base.appendingPathComponent("PenPDF-Selbsttest-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        var results: [SelfTestResult] = []
        for (index, step) in steps.enumerated() {
            let started = Date()
            var outcome: SelfTestOutcome
            let probe = SelfTestProbe()
            if let need = step.needs {
                outcome = .skipped(need.rawValue)
            } else {
                let folder = root.appendingPathComponent(step.id, isDirectory: true)
                let suite = "PenPDF.selbsttest.\(UUID().uuidString)"
                let defaults = UserDefaults(suiteName: suite) ?? UserDefaults()
                do {
                    try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
                    let context = SelfTestContext(folder: folder, defaults: defaults, makePDF: makePDF, validatePDF: validatePDF)
                    try await step.run(context, probe)
                    outcome = probe.problems.isEmpty ? .passed : .failed(probe.problems.joined(separator: "; "))
                } catch let skip as SelfTestSkip {
                    outcome = .skipped(skip.reason)
                } catch is SelfTestStop {
                    outcome = .failed(probe.problems.joined(separator: "; "))
                } catch {
                    let problems = probe.problems + ["Fehler: \(describe(error))"]
                    outcome = .failed(problems.joined(separator: "; "))
                }
                defaults.removePersistentDomain(forName: suite)
                try? fileManager.removeItem(at: folder)
            }
            let result = SelfTestResult(id: step.id, group: step.group, title: step.title, outcome: outcome, checks: probe.checks,
                                        seconds: Date().timeIntervalSince(started))
            results.append(result)
            progress(index, result)
        }
        return results
    }

    static func describe(_ error: Error) -> String {
        let text = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        return text.isEmpty ? String(describing: type(of: error)) : text
    }
}

enum SelfTestReport {
    struct Counts: Equatable {
        var passed = 0, failed = 0, skipped = 0
        var total: Int { passed + failed + skipped }
    }

    static func counts(_ results: [SelfTestResult]) -> Counts {
        var counts = Counts()
        for result in results {
            switch result.outcome {
            case .passed: counts.passed += 1
            case .failed: counts.failed += 1
            case .skipped: counts.skipped += 1
            }
        }
        return counts
    }

    /// One line: "Alle 24 Tests bestanden" / "2 von 24 fehlgeschlagen", with what was skipped.
    static func headline(_ results: [SelfTestResult]) -> String {
        let counts = counts(results)
        let run = counts.passed + counts.failed
        var text = counts.failed == 0 ? (run == 1 ? "Der Test bestanden" : "Alle \(run) Tests bestanden")
                                      : "\(counts.failed) von \(run) fehlgeschlagen"
        if counts.skipped > 0 { text += ", \(counts.skipped) übersprungen" }
        return text
    }

    /// The reason after the title: the failure's or the skip's.
    static func detail(_ outcome: SelfTestOutcome) -> String? {
        switch outcome {
        case .passed: return nil
        case let .failed(reason): return reason
        case let .skipped(reason): return "übersprungen (\(reason))"
        }
    }

    /// The text for "Ergebnis kopieren": the app, the system, the device, the counts and every step.
    static func text(_ results: [SelfTestResult], environment: SelfTestEnvironment,
                     appendix: [(title: String, lines: [String])] = []) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "de_AT")
        format.dateFormat = "dd.MM.yyyy HH:mm"
        let seconds = results.reduce(0) { $0 + $1.seconds }
        var lines = ["PenPDF-Selbsttest",
                     "App \(environment.appVersion) · \(environment.system) · \(environment.device) · \(format.string(from: environment.date))",
                     "\(headline(results)) (\(String(format: "%.1f", seconds)) s)",
                     ""]
        for result in results {
            var line = "\(result.outcome.symbol) \(result.group) · \(result.title)"
            if let detail = detail(result.outcome) { line += ": \(detail)" }
            lines.append(line)
        }
        for part in appendix where !part.lines.isEmpty {
            lines += ["", part.title] + part.lines
        }
        return lines.joined(separator: "\n")
    }
}

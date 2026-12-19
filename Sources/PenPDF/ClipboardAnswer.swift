import Foundation

/// An answer the app waits for in the clipboard: the user copied a request into a chat with an AI and
/// comes back with the answer. Every request carries a code of six digits that the answer must repeat;
/// when the app is entered again and the clipboard holds a text with the code of a waiting request, the
/// answer is taken without asking. Nothing is read from the clipboard while no answer is awaited.
enum ClipboardAnswer {
    /// What is waited for: one request per kind ("sorting", "template", "sticker", "review" …).
    struct Waiting: Codable, Equatable {
        var code: String
        var since: Date
    }

    /// An answer is waited for this long; after that the clipboard is left alone again.
    static let lifetime: TimeInterval = 24 * 3600
    private static let key = "clipboardAnswers"

    /// Six digits, never starting with 0 (a chat may drop a leading zero).
    static func newCode<G: RandomNumberGenerator>(using generator: inout G) -> String {
        String(Int.random(in: 100_000...999_999, using: &generator))
    }

    static func newCode() -> String {
        var generator = SystemRandomNumberGenerator()
        return newCode(using: &generator)
    }

    /// The line a request ends with, and that an answer has to carry somewhere.
    static func marker(_ code: String) -> String { "PenPDF-Code: \(code)" }

    /// The text holds the code as a number of its own (not as part of a longer number).
    static func matches(_ text: String, code: String) -> Bool {
        guard code.count == 6, code.allSatisfy(\.isNumber) else { return false }
        var search = text.startIndex..<text.endIndex
        while let found = text.range(of: code, range: search) {
            let before = found.lowerBound > text.startIndex ? text[text.index(before: found.lowerBound)] : " "
            let after = found.upperBound < text.endIndex ? text[found.upperBound] : " "
            if !before.isNumber, !after.isNumber { return true }
            search = found.upperBound..<text.endIndex
        }
        return false
    }

    // MARK: What is waited for (kept across restarts)

    static func all(in defaults: UserDefaults = .standard, now: Date = Date()) -> [String: Waiting] {
        guard let data = defaults.data(forKey: key),
              let stored = try? JSONDecoder().decode([String: Waiting].self, from: data) else { return [:] }
        return stored.filter { now.timeIntervalSince($0.value.since) < lifetime && now >= $0.value.since.addingTimeInterval(-60) }
    }

    private static func store(_ waiting: [String: Waiting], in defaults: UserDefaults) {
        if waiting.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(waiting) {
            defaults.set(data, forKey: key)
        }
    }

    /// From now on an answer of this kind with this code is waited for.
    static func expect(_ kind: String, code: String, in defaults: UserDefaults = .standard, now: Date = Date()) {
        var waiting = all(in: defaults, now: now)
        waiting[kind] = Waiting(code: code, since: now)
        store(waiting, in: defaults)
    }

    static func pending(_ kind: String, in defaults: UserDefaults = .standard, now: Date = Date()) -> String? {
        all(in: defaults, now: now)[kind]?.code
    }

    static func clear(_ kind: String, in defaults: UserDefaults = .standard, now: Date = Date()) {
        var waiting = all(in: defaults, now: now)
        waiting[kind] = nil
        store(waiting, in: defaults)
    }

    /// Whether anything is waited for at all: only then the clipboard is looked at.
    static func isWaiting(in defaults: UserDefaults = .standard, now: Date = Date()) -> Bool {
        !all(in: defaults, now: now).isEmpty
    }

    /// The kind whose code the text carries; nil when it answers nothing that is waited for.
    static func kind(answeredBy text: String, in defaults: UserDefaults = .standard, now: Date = Date()) -> String? {
        all(in: defaults, now: now).sorted { $0.value.since > $1.value.since }.first { matches(text, code: $0.value.code) }?.key
    }

    // MARK: Requests and answers

    /// A line every request carries and no answer may: the request copied back is never taken as its answer.
    static var requestMarker: String { AppLanguage.prompt(requestMarkers[0], requestMarkers[1]) }
    /// In both languages: a request copied before the language was changed is still none.
    private static let requestMarkers = ["PenPDF-Anfrage", "PenPDF-Request"]

    /// What a request copied for a chat ends with.
    /// `inside`: how the code is also put into the block the answer consists of, so that copying the block alone (a
    /// chat's own copy button on a code block) still carries it.
    static func promptSuffix(_ code: String, inside: String? = nil) -> String {
        "\n\n\(requestMarker): \(inside.map { $0 + " " } ?? "")" + AppLanguage.prompt("""
        Schreibe ganz am Ende deiner Antwort, nach allem anderen, genau diese Zeile unverändert ab:
        \(marker(code))
        """, EnglishPrompts.copyLine(marker(code)))
    }

    /// The code as the first field of the answer's JSON object.
    static func insideJSON(_ code: String) -> String {
        AppLanguage.prompt("Setze im äußersten JSON-Objekt als erstes Feld \"code\": \"\(code)\", damit der Code auch im Codeblock steht.", EnglishPrompts.insideJSON(code))
    }

    /// The code as a comment inside the answer's SVG.
    static func insideSVG(_ code: String) -> String {
        AppLanguage.prompt("Schreibe direkt nach dem öffnenden <svg …>-Tag den Kommentar <!-- \(marker(code)) -->, damit der Code auch im Codeblock steht.", EnglishPrompts.insideSVG(marker(code)))
    }

    static func isOwnRequest(_ text: String) -> Bool { requestMarkers.contains { text.range(of: $0, options: .caseInsensitive) != nil } }

    /// The codes given after "PenPDF-Code" in a chat's answer, however the chat dressed the line: bold, in a code block,
    /// "PenPDF Code", "PENPDF-CODE =", "PenPDF-Code: 123 456" or "123.456" (the digits in groups). At most 16 characters
    /// of punctuation and space between the label and the digits, none of them a letter, digit or line break.
    static func labelledCodes(in text: String) -> [String] {
        let pattern = "(?i)penpdf[\\s_\\-\u{2010}-\u{2014}]?code[^\\p{L}\\p{N}\\n]{0,16}?(\\d(?:[ .'\u{00A0}\u{202F}\u{2009}]?\\d){5})(?!\\d)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0].filter(\.isNumber)) }
        }
    }

    /// The answer carries the code: after the label (`labelledCodes`) or as a number of its own (`matches`; the
    /// sorting's JSON gives it as "anfrage"). Spaced digits count only after the label.
    static func carries(_ text: String, code: String) -> Bool {
        labelledCodes(in: text).contains(code) || matches(text, code: code)
    }

    /// What a clipboard text is to the waiting requests.
    enum Verdict: Equatable {
        case ownRequest
        case noCode
        case answer(String)
    }

    /// The newest waiting kind whose code the text carries; the request itself never answers.
    static func verdict(_ text: String, waiting: [String: Waiting]) -> Verdict {
        if isOwnRequest(text) { return .ownRequest }
        let kind = waiting.sorted { ($0.value.since, $0.key) > ($1.value.since, $1.key) }.first { carries(text, code: $0.value.code) }?.key
        return kind.map(Verdict.answer) ?? .noCode
    }

    /// Whether the clipboard is to be read at all: switched on, something awaited, content not seen before (the
    /// pasteboard's change count), text in it. Reading another app's text shows the system's paste notice.
    static func shouldLook(enabled: Bool, waiting: Bool, changeCount: Int, seen: Int?, hasStrings: Bool) -> Bool {
        enabled && waiting && changeCount != seen && hasStrings
    }

    /// The manual "Einsetzen" asks first ("Antwort ohne Code übernehmen?") when a code is waited for and the text
    /// lacks it.
    static func needsConfirmation(_ text: String, kind: String, in defaults: UserDefaults = .standard, now: Date = Date()) -> Bool {
        guard let code = pending(kind, in: defaults, now: now) else { return false }
        return !carries(text, code: code)
    }

    /// "Antworten aus der Zwischenablage automatisch übernehmen", on unless switched off; in the configuration.
    static let autoKey = "clipboardAutoAnswer"
    /// The pasteboard's change count last looked at (or written by the app itself).
    static let seenKey = "clipboardSeenChange"

    // MARK: Who takes an answer

    /// The app's own handler per kind: shows the answer even when its sheet is closed. True when it took the text.
    @MainActor static var handlers: [String: @MainActor (String) -> Bool] = [:]
    /// A sheet on screen that takes its kind's answer itself, before the app's handler.
    @MainActor private static var open: [String: (token: UUID, handler: @MainActor (String) -> Bool)] = [:]

    @MainActor static func register(_ kind: String, handler: @escaping @MainActor (String) -> Bool) {
        handlers[kind] = handler
    }

    @MainActor @discardableResult
    static func attach(_ kind: String, handler: @escaping @MainActor (String) -> Bool) -> UUID {
        let token = UUID()
        open[kind] = (token, handler)
        return token
    }

    @MainActor static func detach(_ kind: String, token: UUID?) {
        if let token, open[kind]?.token == token { open[kind] = nil }
    }

    /// Hands the text to the sheet on screen or the app's handler; the expectation ends when one took it.
    @MainActor @discardableResult
    static func deliver(_ text: String, kind: String, in defaults: UserDefaults = .standard) -> Bool {
        guard let handler = open[kind]?.handler ?? handlers[kind], handler(text) else { return false }
        clear(kind, in: defaults)
        return true
    }
}

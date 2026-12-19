import Foundation

//  "Neue Sprache mit KI" (Foundation only): the app's texts (Sprachen/en.json, German with the English beside it) go
//  to an AI in portions, through the Claude API or copied into a chat, and come back as a table of translations. Only
//  the app's own texts and the name of the language are sent, nothing of the user's. Every text of an answer is
//  checked (LanguageStore.fit: not empty, the same placeholders); what does not pass stays missing, shows in English
//  and goes along with the next portion. A language is saved after every portion, so that nothing paid for is lost and
//  an interrupted one goes on where it stopped.

enum LanguageAI {
    /// The kind of answer waited for in the clipboard (ClipboardAnswer).
    static let clipboardKind = "language"
    static let defaultModel = "claude-sonnet-5-5"
    static let defaultEffort: String? = "low"
    /// German characters in one portion: for the API what is answered within a minute or two, for a chat what it still
    /// writes out in one answer.
    static let apiPortion = 6_000
    static let chatPortion = 11_000
    /// Portions asked for at the same time.
    static let parallel = 3

    static func systemPrompt(_ language: String) -> String {
        guard AppLanguage.isGerman else { return EnglishPrompts.translation(language) }
        return """
        Du übersetzt die Oberfläche von PenPDF, einer iPad-App: Man schreibt mit dem Apple Pencil auf PDFs, ordnet sie \
        in Ordnern, gleicht sie mit Google Drive ab und lässt eigene Rechnungen von einer KI prüfen. Zielsprache: \
        „\(language)“. Jeder Text kommt auf Deutsch (das Original) und auf Englisch (damit die Bedeutung klar ist).

        - Übersetze den Sinn, nicht Wort für Wort. Knöpfe, Menüpunkte und Überschriften bleiben so kurz wie das \
        Original, sie haben wenig Platz. Nimm die Wörter, die iPadOS in dieser Sprache selbst benutzt (Einstellungen, \
        Dateien, Teilen, Papierkorb, Sichern …), und für dieselbe Sache immer dasselbe Wort.
        - {1}, {2} … sind Platzhalter, in die die App etwas einsetzt: Jeder kommt in der Übersetzung genau so oft vor wie \
        im Original; die Reihenfolge darf eine andere sein.
        - Unverändert bleiben Eigennamen (PenPDF, Claude, Google Drive, Apple Pencil, Pomodoro …), Dateinamen und \
        Pfade wie „Name (Notizen).pdf“, „… (bearbeitet).pdf“ oder „_aktuell/aktuell.png“, Feldnamen wie „layers“ oder \
        "anfrage", Modellnamen, Zeichen wie ›, → und ✨.
        - Zeilenumbrüche im Text bleiben. Setze die Anführungszeichen, die in der Zielsprache üblich sind.
        - Sprich die Leute so an, wie es gute Apps in dieser Sprache tun; im Zweifel freundlich und knapp.
        - Ist die Zielsprache ein Dialekt, ein Stil oder erfunden, triff ihren Ton, aber so, dass man die App noch \
        bedienen kann.
        """
    }

    // MARK: Portions

    /// `pairs` cut into portions of about `size` German characters, none empty.
    static func portions(_ pairs: [LanguagePair], size: Int) -> [[LanguagePair]] {
        var result: [[LanguagePair]] = []
        var current: [LanguagePair] = [], length = 0
        for pair in pairs {
            let own = pair.de.count + 12
            if !current.isEmpty, length + own > size {
                result.append(current)
                (current, length) = ([], 0)
            }
            current.append(pair)
            length += own
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// The texts of a portion, numbered from 1, as JSON, one a line.
    static func list(_ portion: [LanguagePair]) -> String {
        "[\n" + portion.enumerated().map { number, pair in
            "{\"n\": \(number + 1), \"de\": \(quoted(pair.de)), \"en\": \(quoted(pair.en))}"
        }.joined(separator: ",\n") + "\n]"
    }

    private static func quoted(_ text: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes]),
              let array = String(data: data, encoding: .utf8) else { return "\"\"" }
        return String(array.dropFirst().dropLast())
    }

    static func request(_ portion: [LanguagePair]) -> String {
        AppLanguage.prompt("Übersetze diese \(portion.count) Texte:\n\n", EnglishPrompts.translationRequest(portion.count)) + list(portion)
    }

    /// The whole task for an ordinary chat; the code makes the answer known to the app again.
    static func chatPrompt(_ portion: [LanguagePair], language: String, code: String) -> String {
        systemPrompt(language) + "\n\n" + request(portion) + AppLanguage.prompt("""


        Antworte ausschließlich mit einem Codeblock, der ein JSON-Objekt enthält, weil die Antwort von einem Programm \
        gelesen wird: {"code": "\(code)", "texts": {"1": "…", "2": "…"}}, mit jeder Nummer von 1 bis \(portion.count) und \
        ihrer Übersetzung. Anführungszeichen im Text werden zu \\", Zeilenumbrüche zu \\n. Schreib die Antwort ganz aus, \
        ohne Auslassungen.
        """, EnglishPrompts.translationChatForm(portion.count, code: code)) + ClipboardAnswer.promptSuffix(code)
    }

    static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "texts": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": ["n": ["type": "integer"], "t": ["type": "string"]],
                    "required": ["n", "t"],
                    "additionalProperties": false,
                ] as [String: Any],
            ] as [String: Any],
        ],
        "required": ["texts"],
        "additionalProperties": false,
    ]

    static var answerForm: String {
        AppLanguage.prompt("\n\nAntwort: {\"texts\": [{\"n\": Nummer, \"t\": Übersetzung}]}, jede Nummer genau einmal.", EnglishPrompts.translationForm)
    }

    // MARK: Answers

    /// The translations in an answer (the API's or a chat's, with or without text around the JSON) by German text: only
    /// those that fit. Nil when there is no JSON with texts in it.
    static func read(_ text: String, portion: [LanguagePair]) -> [String: String]? {
        guard let object = jsonObject(in: text), let raw = object["texts"] else { return nil }
        var found: [Int: String] = [:]
        if let list = raw as? [Any] {
            for case let item as [String: Any] in list {
                if let number = number(item["n"]), let text = (item["t"] ?? item["text"]) as? String { found[number] = found[number] ?? text }
            }
        } else if let table = raw as? [String: Any] {
            for (key, value) in table { if let number = Int(key), let text = value as? String { found[number] = text } }
        } else {
            return nil
        }
        var result: [String: String] = [:]
        for (number, text) in found where portion.indices.contains(number - 1) {
            let german = portion[number - 1].de
            if let fitted = LanguageStore.fit(text, to: german) { result[german] = fitted }
        }
        return result
    }

    private static func number(_ value: Any?) -> Int? { value as? Int ?? (value as? String).flatMap { Int($0) } }

    /// The first object in the text that holds "texts": the whole text, or what lies between its braces.
    private static func jsonObject(in text: String) -> [String: Any]? {
        func object(_ text: Substring) -> [String: Any]? {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any], object["texts"] != nil else { return nil }
            return object
        }
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close else { return nil }
        if let whole = object(text[open...close]) { return whole }
        // Text with braces of its own around it: from the first brace to the one that closes it.
        var start = text.startIndex
        while let brace = text[start...].firstIndex(of: "{") {
            if let end = closing(text, from: brace), let found = object(text[brace...end]) { return found }
            start = text.index(after: brace)
            if text.distance(from: brace, to: text.endIndex) < 10 { break }
            // One try at each object that starts a line or the text; the braces inside strings need no look.
            guard let next = text[start...].range(of: "{\"") else { break }
            start = next.lowerBound
        }
        return nil
    }

    private static func closing(_ text: String, from open: String.Index) -> String.Index? {
        var depth = 0, inString = false, escaped = false
        var index = open
        while index < text.endIndex {
            let character = text[index]
            if inString {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
            } else if character == "\"" {
                inString = true
            } else if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 { return index }
            }
            index = text.index(after: index)
        }
        return nil
    }

    // MARK: Asking Claude

    /// Why a run stopped, in the user's words.
    static func message(_ failure: LibrarySorting.Failure) -> String {
        switch failure {
        case .noKey: return tr("Kein Claude-API-Key hinterlegt. Trag ihn in den Einstellungen › Claude ein – oder nimm den Weg über einen Chat.")
        case .refused: return tr("Claude hat die Übersetzung abgelehnt. Ein anderes Modell oder ein anderer Name für die Sprache kann helfen.")
        case .truncated: return tr("Claudes Antwort wurde abgeschnitten. Eine niedrigere Stärke hilft.")
        default: return failure.message
        }
    }

    /// One portion through the API; an answer that cannot be read counts as one without translations.
    static func translate(_ portion: [LanguagePair], to language: String, key: String, choice: ClaudeChoice, endpoint: URL = ClaudeAPI.endpoint,
                          waits: [TimeInterval] = [2, 6], idle: TimeInterval = ClaudeAPI.idleTimeout) async -> Result<[String: String], LibrarySorting.Failure> {
        await LibrarySorting.ask(system: systemPrompt(language) + answerForm, text: request(portion), schema: schema, key: key, choice: choice,
                                 use: .translation, endpoint: endpoint, waits: waits, idle: idle)
            .map { read($0, portion: portion) ?? [:] }
    }

    /// Translates `pairs` in portions, a few at a time, and hands every portion's translations to `take` as they come.
    /// What an answer left out or got wrong is asked for once more at the end. Stops at the first failure (the portions
    /// on their way are still taken); returns it, or nil when the run went through.
    static func run(_ pairs: [LanguagePair], to language: String, key: String, choice: ClaudeChoice, endpoint: URL = ClaudeAPI.endpoint,
                    waits: [TimeInterval] = [2, 6], idle: TimeInterval = ClaudeAPI.idleTimeout,
                    take: @Sendable ([String: String]) async -> Void) async -> LibrarySorting.Failure? {
        var open = pairs
        for _ in 0..<2 where !open.isEmpty {
            var done = Set<String>()
            var failure: LibrarySorting.Failure?
            var waiting = portions(open, size: apiPortion)[...]
            await withTaskGroup(of: Result<[String: String], LibrarySorting.Failure>.self) { group in
                func next() {
                    guard failure == nil, !Task.isCancelled, let portion = waiting.popFirst() else { return }
                    group.addTask {
                        await translate(portion, to: language, key: key, choice: choice, endpoint: endpoint, waits: waits, idle: idle)
                    }
                }
                for _ in 0..<parallel { next() }
                for await outcome in group {
                    switch outcome {
                    case let .success(texts):
                        done.formUnion(texts.keys)
                        await take(texts)
                    case let .failure(problem):
                        failure = failure ?? problem
                    }
                    next()
                }
            }
            if Task.isCancelled { return .cancelled }
            if let failure { return failure }
            open.removeAll { done.contains($0.de) }
        }
        return nil
    }
}

/// The portion a chat is asked for, kept until its answer comes (also across a restart).
struct LanguageChatRequest: Codable, Equatable, Sendable {
    static let key = "languageChatRequest"

    var code: String
    /// The language it belongs to (OwnLanguage.id).
    var language: String
    /// The German texts by their number.
    var texts: [String]

    static func waiting(in defaults: UserDefaults = .standard) -> LanguageChatRequest? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(LanguageChatRequest.self, from: $0) }
    }

    func keep(in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    static func forget(in defaults: UserDefaults = .standard) { defaults.removeObject(forKey: key) }

    /// The texts with their English, as `LanguageAI.read` numbers them.
    func portion(of pairs: [LanguagePair]) -> [LanguagePair] {
        let english = Dictionary(pairs.map { ($0.de, $0.en) }, uniquingKeysWith: { first, _ in first })
        return texts.map { LanguagePair(de: $0, en: english[$0] ?? "") }
    }
}

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
// The Keychain exists only on the device; the rest of this file is checked off it, too.
#if canImport(Security)
import Security

/// The Claude API key. It lives in the Keychain; sideloaded builds may be signed without a usable
/// keychain entitlement, so a failed Keychain call falls back to a file in the app's own folder.
enum ClaudeKey {
    private static let service = "penpdf.claude"
    private static let account = "api-key"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static var fallbackFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PenPDF", isDirectory: true)
            .appendingPathComponent("claude-key")
    }

    static func load() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        if SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty {
            return key
        }
        if let key = try? String(contentsOf: fallbackFile, encoding: .utf8), !key.isEmpty { return key }
        return nil
    }

    static func save(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { clear(); return }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(trimmed.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        if status == errSecSuccess {
            try? FileManager.default.removeItem(at: fallbackFile)
        } else {
            try? FileManager.default.createDirectory(at: fallbackFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(trimmed.utf8).write(to: fallbackFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            // Device only: not into backups.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var file = fallbackFile
            try? file.setResourceValues(values)
        }
    }

    /// True when the key could not go into the Keychain and lies in the app's protected file instead.
    static var usesFallbackFile: Bool { FileManager.default.fileExists(atPath: fallbackFile.path) }

    static func clear() {
        _ = SecItemDelete(query as CFDictionary)
        try? FileManager.default.removeItem(at: fallbackFile)
    }
}
#endif

/// One answer from Claude: what it said about the work at that time.
struct ReviewRound: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    /// "visible" or "document".
    var scope: String
    var feedback: String
    var errors: Int
    var model: String
    /// The correction mode of this round (nil: an answer without the block, or from before the mode).
    var correction: CorrectionSet?
    /// The whole answer, when its correction block could not be read: kept to be read again by a later version.
    var unread: UnreadAnswer? = nil

    var scopeText: String {
        switch scope {
        case "document": return tr("Ganzes Dokument")
        case "recheck": return tr("Nachkontrolle")
        default: return tr("Ausschnitt")
        }
    }
}

/// An answer whose correction block could not be read, kept with its round: a later version of the app may read it.
struct UnreadAnswer: Codable, Equatable {
    /// The answer as it came.
    var text: String
    /// Its pictures and what it answers (the code is empty for an answer through the API).
    var request: CorrectionChatRequest
    /// The app version that last tried to read it.
    var version: String
}

/// The feedback texts of one document, oldest first, kept beside its ink.
enum ReviewHistory {
    static func file(in directory: URL) -> URL { directory.appendingPathComponent("feedback.json") }

    static func load(from directory: URL) -> [ReviewRound] {
        guard let data = try? Data(contentsOf: file(in: directory)) else { return [] }
        return decode(data)
    }

    static func decode(_ data: Data) -> [ReviewRound] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ReviewRound].self, from: data)) ?? []
    }

    /// The round whose correction mode is the current one: the last with one.
    static func activeIndex(_ rounds: [ReviewRound]) -> Int? { rounds.lastIndex { $0.correction != nil } }

    /// The id of the active round.
    static func activeID(_ rounds: [ReviewRound]) -> UUID? { activeIndex(rounds).map { rounds[$0].id } }

    /// The round whose unread answer `version` should try once: the last round keeping one, not tried by this
    /// version yet, with no round of a correction after it (its answer would take that one's place) and — for a
    /// re-check — still meant for the active round.
    static func retryIndex(_ rounds: [ReviewRound], version: String) -> Int? {
        guard let index = rounds.lastIndex(where: { $0.unread != nil }), let unread = rounds[index].unread,
              unread.version != version, !rounds[(index + 1)...].contains(where: { $0.correction != nil }) else { return nil }
        return unread.request.fits(activeRound: activeID(rounds)) ? index : nil
    }

    /// The request `code` was answered readably after all: rounds that only kept an unreadable answer of it go (the
    /// new round says the same, now with the block).
    static func dropUnread(_ rounds: inout [ReviewRound], code: String) {
        guard !code.isEmpty else { return }
        rounds.removeAll { $0.correction == nil && $0.unread?.request.code == code }
    }

    static func save(_ rounds: [ReviewRound], to directory: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(rounds) {
            try? data.write(to: file(in: directory), options: .atomic)
        }
    }

    static func exists(in directory: URL) -> Bool { FileManager.default.fileExists(atPath: file(in: directory).path) }

    /// Forgets every round: the feedback texts and the corrections to walk through.
    static func clear(in directory: URL) { try? FileManager.default.removeItem(at: file(in: directory)) }

    /// The raw file, for carrying inside the uploaded PDF.
    static func data(in directory: URL) -> Data? { try? Data(contentsOf: file(in: directory)) }
}

/// A prompt of the user's own, kept in the app and switched on per document.
struct ReviewPreset: Identifiable, Codable, Equatable {
    var id = UUID().uuidString
    var text: String
}

enum ReviewPresets {
    private static let key = "reviewPrompts"

    static var all: [ReviewPreset] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([ReviewPreset].self, from: data)) ?? []
    }

    static func save(_ prompts: [ReviewPreset]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(prompts), forKey: key)
    }

    /// The text sent along with the task; empty when nothing is switched on or written.
    static func instructions(selected: [String], custom: String?) -> String {
        var lines = all.filter { selected.contains($0.id) }.map(\.text)
        if let custom = custom?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty { lines.append(custom) }
        guard !lines.isEmpty else { return "" }
        return AppLanguage.prompt("Zusätzliche Wünsche zu diesem Dokument; wo sie den allgemeinen Regeln widersprechen, gelten die Wünsche:\n",
                                  "Additional wishes for this document; where they contradict the general rules, the wishes apply:\n")
            + lines.map { "- " + $0 }.joined(separator: "\n")
    }
}

/// A mark Claude places on a picture.
struct ReviewMark: Codable, Equatable, Sendable {
    /// `ReviewImage.index`.
    var image: Int
    /// Top-left corner, 0…1000 relative to the picture.
    var x: Double, y: Double
    /// 0…1000 relative to the picture.
    var width: Double, height: Double
    /// "error" | "hint" | "ok"
    var kind: String
    /// Short correction (may contain formulas as plain text); may be empty.
    var text: String
}

struct ReviewResult {
    let feedback: String
    let marks: [ReviewMark]
    let model: String
    /// The block for the correction mode, if the answer had one.
    var correction: CorrectionDraft? = nil
    /// The answer had a block (fence or object with "examples") that could not be read: only its text is here.
    var unreadableBlock = false
    /// The whole answer when its block could not be read (kept so that it can be read again later).
    var raw: String? = nil
}

/// Sends pictures of the written pages to Claude and gets corrections back: marks placed on the
/// pictures and a text. Raw HTTP, since there is no Anthropic SDK for Swift.
enum ClaudeClient {
    static let defaultModel = "claude-opus-5-5"
    static let defaultEffort = "high"
    /// The API takes 32 MB per request; base64 adds a third.
    static let maxImageBytes = 21_000_000
    static let maxImages = 100

    enum ReviewError: LocalizedError {
        case noKey
        case tooMuch(images: Int, megabytes: Int)
        case refused
        case truncated
        case unreadable
        /// The API could not be reached; nothing went out.
        case network
        /// The request went out, then its answer was lost; it is not sent again by itself.
        case lost(ClaudeAPI.Loss)
        /// An error in the middle of the answer.
        case aborted(type: String, message: String)
        case api(status: Int, message: String)

        var errorDescription: String? {
            switch self {
            case .noKey:
                return tr("Kein Claude-API-Key hinterlegt. Trag ihn in den Einstellungen ein.")
            case let .tooMuch(images, megabytes):
                return tr("Das Dokument ist zu groß für eine Anfrage (\(images) Bilder, \(megabytes) MB). Prüfe stattdessen den sichtbaren Ausschnitt.")
            case .refused:
                return tr("Claude hat die Korrektur abgelehnt. Ein anderes Review-Modell in den Einstellungen kann helfen.")
            case .truncated:
                return tr("Die Antwort war zu lang und wurde abgeschnitten. Eine niedrigere Review-Stärke in den Einstellungen oder weniger Seiten (der sichtbare Ausschnitt statt des ganzen Dokuments) helfen.")
            case .unreadable:
                return tr("Die Antwort von Claude war nicht lesbar. Erwartet wird das JSON-Objekt mit feedback und marks.")
            case .network:
                return tr("Die Claude-API ist nicht erreichbar. Besteht eine Internetverbindung?")
            case .lost(.background):
                return tr("PenPDF war zu lange im Hintergrund, iPadOS hat die Verbindung zu Claude getrennt. Die Antwort ist verloren; die Anfrage wird nicht von selbst wiederholt.")
            case .lost(.silence):
                return tr("Claude hat zu lange nichts mehr geschickt, die Verbindung gilt als abgerissen. Die Anfrage wird nicht von selbst wiederholt, damit sie nicht doppelt bezahlt wird.")
            case .lost(.connection):
                return tr("Die Verbindung zu Claude ist während der Antwort abgerissen. Die Anfrage wird nicht von selbst wiederholt, damit sie nicht doppelt bezahlt wird.")
            case .lost(.tooLong):
                return tr("Claudes Antwort hat zu lange gedauert und wurde abgebrochen. Eine niedrigere Review-Stärke in den Einstellungen oder weniger Seiten helfen.")
            case let .aborted(type, message):
                return type == "overloaded_error"
                    ? tr("Claude war überlastet und hat die Antwort abgebrochen. Versuch es gleich noch einmal.")
                    : tr("Claude hat die Antwort abgebrochen (\(type)): \(message)")
            case let .api(status, message):
                switch status {
                case 401: return tr("Der Claude-API-Key ist ungültig.")
                case 429: return tr("Zu viele Anfragen oder Guthaben aufgebraucht: \(message)")
                case 529: return tr("Claude ist gerade überlastet. Versuch es gleich noch einmal.")
                default: return tr("Claude-API-Fehler \(status): \(message)")
                }
            }
        }
    }

    static var systemPrompt: String {
        guard AppLanguage.isGerman else { return EnglishPrompts.review + " " + AppLanguage.answerRule }
        return """
        Du gibst Rückmeldung zu handschriftlicher Arbeit. Du bekommst nummerierte Bilder von Seiten: oft gedruckter \
        Text (Angabe, Vorlage, Skript), darauf oder daneben die Handschrift. Worum es geht und woran die Arbeit zu \
        messen ist, erkennst du selbst. Beurteilt wird die Handschrift; das Gedruckte ist ihr Kontext. Wie ausführlich \
        du wirst und ob ein Anstoß reicht oder du den ganzen Weg zeigst, entscheidest du danach, was dieser Person \
        beim Lernen am meisten hilft.

        Deine Antwort hat zwei Teile.

        marks: Markierungen, die die App direkt auf das Blatt zeichnet; jede umrahmt eine Stelle der Handschrift. \
        Koordinaten relativ zum Bild image, von 0 bis 1000: x von links, y von oben, (x, y) ist die linke obere Ecke; \
        der Rahmen liegt eng um die gemeinte Stelle. kind ist "error" für einen Fehler, "hint" für einen Hinweis, der \
        kein Fehler ist, und "ok" für eine Stelle, die stimmt. text steht neben dem Rahmen auf dem Blatt und muss dort \
        Platz finden: wenige Worte, bei "ok" leer oder ein Wort. Er wird als reiner Text gezeichnet, also Symbole und \
        Formeln in Unicode (x², √, ·, π, →), kein LaTeX und kein Markdown. Markiere einen Fehler dort, wo er entsteht, \
        nicht jede Folgestelle. Gibt es keine Handschrift, bleibt marks leer.

        feedback: ein Text zum späteren Nachlesen und Kopieren, reiner Text ohne Markdown, auch ohne das Blatt \
        verständlich; nenne Stellen so, dass man sie wiederfindet. Aufbau und Länge wählst du selbst.

        Stehen frühere Durchgänge dabei, dann vergleiche: Nenne ausdrücklich, welche der damals \
        genannten Fehler jetzt behoben sind ("nach der Verbesserung richtig"), welche noch da sind \
        und was neu ist. Was du nicht sicher lesen kannst, sagst du, statt zu raten. \(AppLanguage.answerRule)
        """
    }

    private static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "feedback": ["type": "string"],
            "marks": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "image": ["type": "integer"],
                        "x": ["type": "number"],
                        "y": ["type": "number"],
                        "width": ["type": "number"],
                        "height": ["type": "number"],
                        "kind": ["type": "string", "enum": ["error", "hint", "ok"]],
                        "text": ["type": "string"],
                    ],
                    "required": ["image", "x", "y", "width", "height", "kind", "text"],
                    "additionalProperties": false,
                ] as [String: Any],
            ] as [String: Any],
        ],
        "required": ["feedback", "marks"],
        "additionalProperties": false,
    ]

    /// The same task as one message for an ordinary Claude chat: paste the picture, then this text.
    /// The chat has no fixed answer format, so the text spells it out.
    static func chatPrompt(history: [ReviewRound], extra: String = "") -> String {
        var text = systemPrompt + "\n\n"
        if !history.isEmpty {
            text += AppLanguage.prompt("Frühere Durchgänge zu diesem Dokument, ältester zuerst:\n", "Earlier rounds on this document, oldest first:\n")
            for (number, round) in history.enumerated() {
                text += "\n[\(number + 1)] \(round.scopeText):\n\(round.feedback)\n"
            }
            text += "\n"
        }
        guard AppLanguage.isGerman else { return text + EnglishPrompts.reviewChat(extra: extra) }
        text += """
        Das angehängte Bild ist Bild 0: der Ausschnitt, der gerade auf dem Bildschirm steht. \
        Korrigiere die Handschrift darin.\(extra.isEmpty ? "" : "\n\n" + extra)

        Antworte ausschließlich mit einem JSON-Objekt in einem Codeblock, ohne Text davor oder \
        danach, weil die Antwort von einem Programm gelesen wird. Form:

        {"feedback": "…", "marks": [{"image": 0, "x": 0, "y": 0, "width": 0, "height": 0, "kind": "error", "text": "…"}]}

        kind ist "error", "hint" oder "ok"; alle sieben Felder stehen in jeder Markierung.
        """
        return text
    }

    /// Reads an answer of the correction mode (also one copied out of a chat, in any of the forms): the prose, the
    /// block and the marks derived from it — or the old JSON form. Unreadable only when nothing is in it.
    static func result(ofText text: String, model: String) throws -> ReviewResult {
        let parsed = CorrectionAnswer.parse(text)
        if let draft = parsed.draft {
            // Only the block ("Nur Korrekturmodus" or a terse chat): the overall explanations stand in for the text.
            let feedback = parsed.prose.isEmpty
                ? draft.examples.map { "\($0.title): \($0.summary.isEmpty ? ($0.correct ? tr("richtig") : tr("Fehler")) : $0.summary)" }
                    .joined(separator: "\n")
                : parsed.prose
            return ReviewResult(feedback: feedback, marks: draft.marks, model: model, correction: draft)
        }
        if let marks = parsed.legacyMarks { return ReviewResult(feedback: parsed.prose, marks: marks, model: model) }
        guard !parsed.prose.isEmpty else { throw ReviewError.unreadable }
        return ReviewResult(feedback: parsed.prose, marks: [], model: model, unreadableBlock: parsed.unreadableBlock,
                            raw: parsed.unreadableBlock ? text : nil)
    }

    /// Reads an answer copied out of a chat: the JSON object, with or without a code fence around it.
    static func parseChatAnswer(_ text: String) throws -> ReviewResult {
        struct Answer: Decodable { let feedback: String; let marks: [ReviewMark] }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let answer = try? JSONDecoder().decode(Answer.self, from: Data(text[start...end].utf8)) else {
            throw ReviewError.unreadable
        }
        return ReviewResult(feedback: answer.feedback.trimmingCharacters(in: .whitespacesAndNewlines),
                            marks: answer.marks, model: "Claude-Chat")
    }

    /// The request body. `images` are JPEGs in the order of their numbers; `effort` nil sends none. The answer
    /// is streamed, the thinking comes back summarised, so the stream keeps moving while the model thinks.
    static func body(images: [Data], context: String = "", wholeDocument: Bool, extra: String = "",
                     model: String = defaultModel, effort: String? = defaultEffort, fallbacks: Bool,
                     answer: CorrectionAnswerMode = .text, task: String? = nil) -> [String: Any] {
        var content: [[String: Any]] = []
        // Only what earlier rounds found in what the pictures show (CorrectionPrompt.context), never the whole history.
        if !context.isEmpty { content.append(["type": "text", "text": context]) }
        for (index, image) in images.enumerated() {
            content.append(["type": "text", "text": CorrectionChatPicture.label(index) + ":"])
            content.append(["type": "image",
                            "source": ["type": "base64", "media_type": "image/jpeg", "data": image.base64EncodedString()]])
        }
        let task = task ?? (wholeDocument
            ? AppLanguage.prompt("Das sind alle Seiten des Dokuments in ihrer Reihenfolge. Korrigiere die Handschrift.",
                                 "These are all pages of the document in their order. Correct the handwriting.")
            : AppLanguage.prompt("Das ist der Ausschnitt, der gerade auf dem Bildschirm steht. Korrigiere die Handschrift darin.",
                                 "This is the part that is on the screen right now. Correct the handwriting in it."))
        content.append(["type": "text", "text": extra.isEmpty ? task : task + "\n\n" + extra])

        // The correction mode's answer is prose and a block, read tolerantly (no schema: a large one was refused).
        var output: [String: Any] = answer == .text ? ["format": ["type": "json_schema", "schema": schema]] : [:]
        if let effort { output["effort"] = effort }
        var body: [String: Any] = [
            "model": model,
            // Thinking counts toward this, and the top strengths think the most.
            "max_tokens": ClaudeUse.review.maxTokens(effort),
            "stream": true,
            "thinking": ["type": "adaptive", "display": "summarized"],
            "system": CorrectionPrompt.system(answer),
            "messages": [["role": "user", "content": content]],
        ]
        if !output.isEmpty { body["output_config"] = output }
        // If a safety classifier declines, the API reruns the request on another model by itself.
        if fallbacks { body["fallbacks"] = "default" }
        return body
    }

    /// The beta the fallback option needs.
    static let fallbackBeta = "server-side-fallback-2026-07-01"

    /// Asks with the model and strength of the settings (or `choice`). A 400 that names the fallback option
    /// or the strength is asked once more without it (a 400 costs nothing); the answer format stays. Busy or
    /// unreachable: asked again after a wait (see `ClaudeAPI`), never after the request went out.
    static func review(images: [Data], context: String = "", wholeDocument: Bool, extra: String = "",
                       answer: CorrectionAnswerMode = .text, task: String? = nil, apiKey: String,
                       choice: ClaudeChoice = ClaudeUse.review.current, endpoint: URL = ClaudeAPI.endpoint,
                       waits: [TimeInterval] = [2, 6], idle: TimeInterval = ClaudeAPI.idleTimeout) async throws -> ReviewResult {
        let bytes = images.reduce(0) { $0 + $1.count }
        guard images.count <= maxImages, bytes <= maxImageBytes else {
            throw ReviewError.tooMuch(images: images.count, megabytes: bytes / 1_000_000)
        }
        var fallbacks = ClaudeModels.model(choice.model)?.fallbacks ?? false
        var effort = choice.effort
        while true {
            let request = body(images: images, context: context, wholeDocument: wholeDocument, extra: extra,
                               model: choice.model, effort: effort, fallbacks: fallbacks, answer: answer, task: task)
            switch await ClaudeAPI.request(request, key: apiKey, beta: fallbacks ? fallbackBeta : nil, endpoint: endpoint,
                                           waits: waits, idle: idle) {
            case let .success(result):
                return try parse(result, model: choice.model, mode: answer)
            case let .failure(.status(400, error)):
                let text = error.message.lowercased()
                if fallbacks, text.contains("fallback") {
                    // The fallback option is a beta; without it the request is an ordinary one.
                    fallbacks = false
                } else if effort != nil, text.contains("effort") || text.contains("output_config") {
                    // A model that does not take the strength works at its own.
                    effort = nil
                } else {
                    throw ReviewError.api(status: 400, message: error.message)
                }
            case let .failure(failure):
                throw ReviewError(failure)
            }
        }
    }

    /// Reads a finished stream of a request for `model`.
    static func parse(_ answer: ClaudeAPI.Answer, model: String = defaultModel, mode: CorrectionAnswerMode = .text) throws -> ReviewResult {
        switch answer.stopReason {
        // A refusal can come after part of the answer; that part is incomplete.
        case "refusal": throw ReviewError.refused
        case "max_tokens", "model_context_window_exceeded": throw ReviewError.truncated
        default: break
        }
        if mode != .text {
            return try result(ofText: answer.text, model: answer.model.isEmpty ? model : answer.model)
        }
        struct Answer: Decodable { let feedback: String; let marks: [ReviewMark] }
        guard let decoded = try? JSONDecoder().decode(Answer.self, from: Data(answer.text.utf8)) else { throw ReviewError.unreadable }
        // The answer format does not guarantee the case of an enum value.
        let marks = decoded.marks.map { mark -> ReviewMark in
            var mark = mark
            mark.kind = mark.kind.lowercased()
            return mark
        }
        return ReviewResult(feedback: decoded.feedback.trimmingCharacters(in: .whitespacesAndNewlines),
                            marks: marks, model: answer.model.isEmpty ? model : answer.model)
    }
}

extension ClaudeClient.ReviewError {
    /// What the person at the iPad is told about a request that failed.
    init(_ failure: ClaudeAPI.Failure) {
        switch failure {
        case let .status(status, error):
            self = .api(status: status, message: error.message)
        case let .event(error):
            self = .aborted(type: error.type, message: error.message)
        case .unreachable:
            self = .network
        case let .lost(loss):
            self = .lost(loss)
        case .cancelled:
            self = .lost(.connection)
        }
    }
}

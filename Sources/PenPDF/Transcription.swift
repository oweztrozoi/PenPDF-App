import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Has Claude copy out the handwriting of a page, word for word, mistakes included: another Claude
/// later corrects the work from that text without seeing the picture.
enum Transcription {
    static let defaultModel = "claude-sonnet-5-5"
    /// How much the model thinks and writes unless the settings say otherwise; copying out needs little.
    static let defaultEffort = "low"
    /// Longest edge of a picture sent to the API.
    static let pictureEdge = 1568

    static var systemPrompt: String { AppLanguage.prompt(germanPrompt, EnglishPrompts.transcription) }
    private static let germanPrompt = #"""
    WICHTIGSTE REGEL: Du bist ein Abschreiber, kein Korrektor. Ein falsch abgetippter Fehler
    ist schlimmer als ein unlesbares Zeichen. Steht etwas Falsches da, schreibst du das
    Falsche ab.

    Du transkribierst eine Seite (gedruckter Text wie eine Angabe + Handschrift darauf) für
    einen Korrektor. Der Korrektor sieht das Bild nicht.
    Regeln:
    1. Gib die HANDSCHRIFT wortgetreu wieder, Zeile für Zeile, in der Reihenfolge auf dem
       Blatt. Korrigiere NICHTS: Fehler jeder Art, falsche Zeichen, fehlende Klammern,
       unvollständige Zeilen und Schreibfehler bleiben genau so stehen. Ergänze keine
       fehlenden Schritte oder Wörter und vervollständige nichts. Auslassungspunkte („…“) der
       schreibenden Person als „…“ übernehmen.
    2. Formeln in LaTeX zwischen $…$. Übernimm exakt, was dasteht, auch wenn es falsch ist
       (z. B. $\frac{0}{-h}=1$).
    3. Unsicher gelesene Zeichen: [?x] mit deiner besten Lesung; ganz unlesbare Stellen:
       [unlesbar]. Rate nie stillschweigend, und wähle im Zweifel NICHT die Lesung, die
       inhaltlich besser passt, sondern markiere. Besonders achten auf leicht Verwechselbares:
       Indizes, Hochzahlen, Vorzeichen, Bruchstriche, Klammern, Satzzeichen, Akzente, a/α,
       b/6, h/n, 1/l, x/×.
    4. Durchgestrichenes als ~~…~~ wiedergeben. Andersfarbige Einträge mit [rot] bzw. der
       Farbe kennzeichnen.
    5. Skizzen in einem Satz beschreiben: [Skizze: …].
    6. Gedruckten Text NICHT abtippen. Nenne nur Nummer und Titel jeder gedruckten Aufgabe als
       Überschrift (## 3.1 Titel der Aufgabe) und ordne die Handschrift darunter ein.
       Handschrift ohne klare Zuordnung unter „## Ohne Zuordnung“.
    7. Keine Bewertung, keine Kommentare zur Richtigkeit, keine Lösungshinweise, keine
       Einleitung, kein Schlusswort.
    8. Letzte Zeile: „Unsichere Stellen: <Anzahl>“.
    Steht auf der Seite keine Handschrift, antworte nur: „Keine Handschrift auf dieser Seite.“
    """#

    enum Failure: Error, Equatable, Codable {
        case noKey
        case invalidKey
        case noCredit
        case refused
        case empty
        /// Stopped at `max_tokens` before any text: all of it went into thinking.
        case truncated
        /// The API could not be reached; nothing went out.
        case network
        /// The request went out, then its answer was lost; it is not sent again by itself.
        case lost(ClaudeAPI.Loss)
        /// An error in the middle of the answer (its type, e.g. "overloaded_error").
        case aborted(String)
        case api(status: Int, message: String)

        /// Short, for `aktuell.txt`.
        var reason: String {
            switch self {
            case .noKey: return tr("kein API-Key")
            case .invalidKey: return tr("API-Key ungültig")
            case .noCredit: return tr("API-Guthaben aufgebraucht")
            case .refused: return tr("von Claude abgelehnt")
            case .empty: return tr("leere Antwort")
            case .truncated: return tr("Antwort zu lang")
            case .network: return tr("Claude-API nicht erreichbar")
            case .lost(.background): return tr("abgebrochen, PenPDF war im Hintergrund")
            case .lost(.tooLong): return tr("Antwort dauerte zu lange")
            case .lost: return tr("Verbindung während der Antwort abgerissen")
            case .aborted("overloaded_error"): return tr("Claude überlastet, Antwort abgebrochen")
            case .aborted: return tr("Antwort abgebrochen")
            case let .api(status, _): return tr("API-Fehler \(status)")
            }
        }

        /// For the person at the iPad.
        var message: String {
            switch self {
            case .noKey: return tr("Kein Claude API-Key eingestellt – Einstellungen → Claude API-Key")
            case .invalidKey: return tr("API-Key ungültig")
            case .noCredit: return tr("API-Guthaben aufgebraucht")
            case .refused: return tr("Claude hat die Transkription abgelehnt – ein anderes Modell (Einstellungen → Transkription) kann helfen")
            case .empty: return tr("Claude hat nichts geantwortet")
            case .truncated: return tr("Die Antwort wurde zu lang und abgeschnitten – eine niedrigere Stärke oder ein kleinerer Ausschnitt hilft")
            case .network: return tr("Claude-API nicht erreichbar")
            case .lost(.background):
                return tr("PenPDF war zu lange im Hintergrund, iPadOS hat die Verbindung zu Claude getrennt – nicht von selbst wiederholt")
            case .lost(.silence):
                return tr("Claude hat zu lange nichts mehr geschickt, die Verbindung gilt als abgerissen – nicht von selbst wiederholt, damit nichts doppelt bezahlt wird")
            case .lost(.connection):
                return tr("Die Verbindung zu Claude ist während der Antwort abgerissen – nicht von selbst wiederholt, damit nichts doppelt bezahlt wird")
            case .lost(.tooLong):
                return tr("Claudes Antwort hat zu lange gedauert und wurde abgebrochen – eine niedrigere Stärke oder ein kleinerer Ausschnitt hilft")
            case .aborted("overloaded_error"): return tr("Claude war überlastet und hat die Antwort abgebrochen – später noch einmal")
            case let .aborted(type): return tr("Claude hat die Antwort abgebrochen (\(type))")
            case let .api(status, message):
                switch status {
                case 429: return tr("Zu viele Anfragen an die Claude-API – später noch einmal")
                case 529: return tr("Claude ist gerade überlastet – später noch einmal")
                default: return message.isEmpty ? tr("Claude-API-Fehler \(status)") : tr("Claude-API-Fehler \(status): \(message)")
                }
            }
        }

        /// The request reached Claude and may have cost something: its outcome stands and is not asked for again.
        var mayHaveCost: Bool {
            switch self {
            case .refused, .empty, .truncated, .lost, .aborted: return true
            case .noKey, .invalidKey, .noCredit, .network, .api: return false
            }
        }
    }

    struct Result: Equatable, Codable {
        var text: String
        var uncertain: Int
        var model: String
    }

    /// The request body: the pictures top to bottom, then the one-line task. No `temperature`: the API version
    /// takes none. `effort`: how much the model thinks and writes; copying out needs little. The thinking comes
    /// back summarised, so the stream keeps moving while the model thinks.
    static func body(images: [Data], model: String, effort: String? = nil, maxTokens: Int,
                     system: String? = systemPrompt, task: String = AppLanguage.prompt("Transkribiere diese Seite.", EnglishPrompts.transcriptionTask)) -> [String: Any] {
        var content: [[String: Any]] = images.map { image in
            ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": image.base64EncodedString()]]
        }
        content.append(["type": "text", "text": task])
        var body: [String: Any] = ["model": model, "max_tokens": maxTokens, "stream": true,
                                   "thinking": ["type": "adaptive", "display": "summarized"],
                                   "messages": [["role": "user", "content": content]]]
        if let system { body["system"] = system }
        if let effort { body["output_config"] = ["effort": effort] }
        return body
    }

    /// The number in the last line „Unsichere Stellen: N“; without that line, the marks are counted.
    static func uncertainCount(in text: String) -> Int {
        if let range = text.range(of: #"(?:Unsichere Stellen|Uncertain spots):\s*(\d+)"#, options: [.regularExpression, .backwards]) {
            let digits = text[range].filter(\.isNumber)
            if let count = Int(digits) { return count }
        }
        return text.components(separatedBy: "[?").count - 1 + text.components(separatedBy: "[unlesbar]").count - 1
            + text.components(separatedBy: "[illegible]").count - 1
    }

    /// What became of a request. A text cut off at `max_tokens` is kept, with a note at its end.
    static func read(_ outcome: Swift.Result<ClaudeAPI.Answer, ClaudeAPI.Failure>) -> Swift.Result<Result, Failure> {
        switch outcome {
        case let .success(answer):
            // A refusal can come after part of the text; that part is incomplete and dropped.
            if answer.stopReason == "refusal" { return .failure(.refused) }
            let cut = answer.stopReason == "max_tokens" || answer.stopReason == "model_context_window_exceeded"
            var text = answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return .failure(cut ? .truncated : .empty) }
            if cut { text += AppLanguage.prompt("\n\n[Transkript abgeschnitten: die Antwort war zu lang. Eine niedrigere Stärke oder ein kleinerer Ausschnitt hilft.]", EnglishPrompts.transcriptionCut) }
            return .success(Result(text: text, uncertain: uncertainCount(in: text), model: answer.model))
        case let .failure(.status(status, error)):
            if status == 401 || error.type == "authentication_error" { return .failure(.invalidKey) }
            if status == 402 || error.type == "billing_error" || error.code == "enforced_spend_limit_reached"
                || error.message.lowercased().contains("credit balance") { return .failure(.noCredit) }
            return .failure(.api(status: status, message: String(error.message.prefix(200))))
        case let .failure(.event(error)):
            return .failure(.aborted(error.type))
        case .failure(.unreachable):
            return .failure(.network)
        case let .failure(.lost(loss)):
            return .failure(.lost(loss))
        case .failure(.cancelled):
            return .failure(.lost(.connection))
        }
    }

    private static func isEffortRejection(_ failure: Failure) -> Bool {
        guard case let .api(status, message) = failure, status == 400 else { return false }
        let text = message.lowercased()
        return text.contains("effort") || text.contains("output_config")
    }

    /// One request with everything around it: asked once more without the effort should a model turn it down
    /// (a 400 costs nothing), and again after a wait while the API is busy or unreachable (see `ClaudeAPI`).
    static func request(_ make: (_ effort: Bool) -> [String: Any], key: String, endpoint: URL = ClaudeAPI.endpoint,
                        waits: [TimeInterval] = [2, 6], idle: TimeInterval = ClaudeAPI.idleTimeout) async -> Swift.Result<Result, Failure> {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .failure(.noKey) }
        var effort = true
        while true {
            let outcome = read(await ClaudeAPI.request(make(effort), key: key, endpoint: endpoint, waits: waits, idle: idle))
            if effort, case let .failure(failure) = outcome, isEffortRejection(failure) {
                effort = false
                continue
            }
            return outcome
        }
    }

    /// Transcribes the pictures (top to bottom) in one request, at strength `effort` (nil: none). A higher
    /// strength thinks more, which counts toward `max_tokens`: that grows with it.
    static func run(images: [Data], model: String, effort: String? = defaultEffort, key: String, endpoint: URL = ClaudeAPI.endpoint,
                    waits: [TimeInterval] = [2, 6], idle: TimeInterval = ClaudeAPI.idleTimeout) async -> Swift.Result<Result, Failure> {
        let room = ClaudeUse.transcription.maxTokens(effort)
        return await request({ body(images: images, model: model, effort: $0 ? effort : nil, maxTokens: room) },
                             key: key, endpoint: endpoint, waits: waits, idle: idle)
    }

    /// Whether the key works with `model`: a small request at the lowest strength, judged by the API's first
    /// answer alone (200: the key works), so neither thinking nor the text matters and little is spent.
    static func test(key: String, model: String, endpoint: URL = ClaudeAPI.endpoint) async -> Failure? {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .noKey }
        var effort = true
        while true {
            let request = body(images: [], model: model, effort: effort ? "low" : nil, maxTokens: 1024, system: nil, task: "Antworte mit: ok")
            guard case let .failure(failure) = await ClaudeAPI.request(request, key: key, endpoint: endpoint, waits: [], idle: 30,
                                                                       untilResponse: true) else { return nil }
            guard case let .failure(reason) = read(.failure(failure)) else { return nil }
            if effort, isEffortRejection(reason) {
                effort = false
                continue
            }
            return reason
        }
    }

    /// `aktuell.md`: a head that says what the text belongs to, then the transcript.
    static func document(pdfName: String, pdfDriveFileID: String, page: Int, pages: Int, date: Date, model: String,
                         appVersion: String, text: String, timeZone: TimeZone = .current) -> String {
        """
        pdf_name: \(pdfName)
        pdf_drive_file_id: \(pdfDriveFileID)
        seite: \(page) / seiten_gesamt: \(pages)
        zeitpunkt: \(ScreenshotLogic.isoString(date, timeZone: timeZone))
        modell: \(model)
        app_version: \(appVersion)
        ---

        \(text)

        """
    }
}

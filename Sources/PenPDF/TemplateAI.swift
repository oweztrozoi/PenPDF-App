import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  "Vorlage mit KI erstellen": one request to the Messages API with the format description as system prompt; the
//  answer is plain JSON text (the API refuses the template's schema as an answer format: too large). Sent are only the wish typed by the user, the format
//  description and, when chosen, the template to start from — nothing of a document, no names, IDs or keys besides
//  the API key in its header. The answer goes through the same strict reading as a pasted one (TemplateSpec.parse).
//  Foundation only, so it is checked off the device.

enum TemplateAI {
    static let defaultModel = "claude-sonnet-5-5"
    static let defaultEffort = "low"
    /// Longest wish sent.
    static let maxWish = 2000

    enum Failure: LocalizedError, Equatable {
        case noKey
        case emptyWish
        case refused
        case truncated
        /// The answer is no readable template.
        case unreadable(TemplateProblem)
        case network
        case lost(ClaudeAPI.Loss)
        case aborted(type: String, message: String)
        case api(status: Int, message: String)
        /// Apple Intelligence on the iPad could not answer.
        case onDevice(AppleIntelligence.Failure)

        var errorDescription: String? {
            switch self {
            case .noKey: return tr("Kein Claude-API-Key hinterlegt. Trag ihn in den Einstellungen › Claude ein – oder nimm „Prompt kopieren“ für einen Chat.")
            case let .onDevice(failure): return failure.message
            case .emptyWish: return tr("Beschreib zuerst, wie die Seite aussehen soll.")
            case .refused: return tr("Claude hat die Anfrage abgelehnt. Ein anderes Modell (Einstellungen › Claude › Vorlagen) oder eine andere Beschreibung kann helfen.")
            case .truncated: return tr("Die Antwort war zu lang und wurde abgeschnitten. Eine niedrigere Stärke in den Einstellungen › Claude › Vorlagen hilft.")
            case let .unreadable(problem): return tr("Claudes Antwort ist keine brauchbare Vorlage: \(problem.errorDescription ?? "")")
            case .network: return tr("Die Claude-API ist nicht erreichbar. Besteht eine Internetverbindung?")
            case .lost(.background): return tr("PenPDF war zu lange im Hintergrund, die Verbindung zu Claude wurde getrennt. Versuch es noch einmal.")
            case .lost: return tr("Die Verbindung zu Claude ist während der Antwort abgerissen. Versuch es noch einmal.")
            case let .aborted(type, message):
                return type == "overloaded_error" ? tr("Claude war überlastet. Versuch es gleich noch einmal.") : tr("Claude hat die Antwort abgebrochen (\(type)): \(message)")
            case let .api(status, message):
                switch status {
                case 401: return tr("Der Claude-API-Key ist ungültig.")
                case 429: return tr("Zu viele Anfragen oder Guthaben aufgebraucht: \(message)")
                case 529: return tr("Claude ist gerade überlastet. Versuch es gleich noch einmal.")
                default: return tr("Claude-API-Fehler \(status): \(message)")
                }
            }
        }

        init(_ failure: ClaudeAPI.Failure) {
            switch failure {
            case let .status(status, error): self = .api(status: status, message: error.message)
            case let .event(error): self = .aborted(type: error.type, message: error.message)
            case .unreachable: self = .network
            case let .lost(loss): self = .lost(loss)
            case .cancelled: self = .lost(.connection)
            }
        }
    }

    static var systemPrompt: String {
        TemplateSpec.formatDescription + AppLanguage.prompt("""


        Du entwirfst solche Vorlagen. Setze den Wunsch genau um, mit sinnvollen Maßen für Handschrift. Lege jedes \
        Muster mit "area" in den Teil der Seite, den es füllen soll (ohne Einschränkung: die ganze Seite). Antworte \
        mit genau einer Vorlage im verlangten Format: ausschließlich das JSON-Objekt, ohne Text davor oder danach.
        """, EnglishPrompts.templateTask) + AppLanguage.note("Unless the wish asks for something else, write the name of the template and its labels")
    }

    /// The user message: the wish, and the template to start from.
    static func userText(wish: String, base: TemplateSpec?) -> String {
        var text = AppLanguage.prompt("Wunsch:\n", "Wish:\n") + String(wish.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxWish))
        if let base {
            text += "\n\n" + AppLanguage.prompt("Gehe von dieser Vorlage aus und ändere nur, was der Wunsch verlangt:\n", EnglishPrompts.templateBase) + base.json.text(pretty: true)
        }
        return text
    }

    // MARK: The answer format

    private static func number() -> [String: Any] { ["type": "number"] }
    private static func string() -> [String: Any] { ["type": "string"] }
    private static func nullableColor() -> [String: Any] { ["anyOf": [["type": "string"], ["type": "null"]]] }
    private static func unit() -> [String: Any] { ["type": "string", "enum": ["mm", "%"]] }

    private static func object(_ properties: [String: Any]) -> [String: Any] {
        ["type": "object", "properties": properties, "required": properties.keys.sorted(), "additionalProperties": false]
    }

    private static func layer(_ type: String, _ properties: [String: Any]) -> [String: Any] {
        var all = properties
        all["type"] = ["type": "string", "enum": [type]]
        return object(all)
    }

    static var schema: [String: Any] {
        let area = object(["x": number(), "y": number(), "w": number(), "h": number(), "unit": unit()])
        let layers: [[String: Any]] = [
            layer("lines", ["spacing": number(), "width": number(), "color": string(), "area": area]),
            layer("grid", ["spacing": number(), "width": number(), "color": string(), "major_every": ["type": "integer"],
                           "major_width": number(), "major_color": string(), "area": area]),
            layer("dots", ["spacing": number(), "radius": number(), "color": string(), "area": area]),
            layer("margin", ["side": ["type": "string", "enum": ["left", "right", "top", "bottom"]], "at": number(),
                             "width": number(), "color": string()]),
            layer("line", ["x1": number(), "y1": number(), "x2": number(), "y2": number(), "unit": unit(), "width": number(),
                           "color": string()]),
            layer("rect", ["x": number(), "y": number(), "w": number(), "h": number(), "unit": unit(), "stroke": nullableColor(),
                           "fill": nullableColor(), "width": number()]),
            layer("text", ["x": number(), "y": number(), "unit": unit(), "size": number(), "color": string(), "text": string(),
                           "bold": ["type": "boolean"]]),
        ]
        return object([
            "penpdf_template": ["type": "integer"],
            "name": string(),
            "format": ["anyOf": [["type": "string", "enum": TemplateSpec.formats.map(\.id)],
                                 object(["width": number(), "height": number()])]],
            "orientation": ["type": "string", "enum": ["portrait", "landscape"]],
            "paper": string(),
            "layers": ["type": "array", "items": ["anyOf": layers]],
        ])
    }

    /// The request body; `effort` nil sends none.
    static func body(wish: String, base: TemplateSpec?, model: String = defaultModel, effort: String? = defaultEffort,
                     fallbacks: Bool) -> [String: Any] {
        // No answer format: the API refuses this schema ("compiled grammar is too large"). The answer is plain
        // JSON text, read by the same tolerant reader as a pasted one.
        var body: [String: Any] = [
            "model": model,
            "max_tokens": ClaudeUse.template.maxTokens(effort),
            "stream": true,
            "thinking": ["type": "adaptive", "display": "summarized"],
            "system": systemPrompt,
            "messages": [["role": "user", "content": [["type": "text", "text": userText(wish: wish, base: base)]]]],
        ]
        if let effort { body["output_config"] = ["effort": effort] }
        if fallbacks { body["fallbacks"] = "default" }
        return body
    }

    /// Asks once (a 400 naming the fallback option or the strength once more without it); busy or unreachable is
    /// asked again after a wait, never a request that went out.
    static func generate(wish: String, base: TemplateSpec?, apiKey: String?, choice: ClaudeChoice,
                         endpoint: URL = ClaudeAPI.endpoint, waits: [TimeInterval] = [2, 6],
                         idle: TimeInterval = ClaudeAPI.idleTimeout) async throws -> TemplateSpec.Reading {
        guard !wish.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.emptyWish }
        if choice.provider == .apple { return try await generateOnDevice(wish: wish, base: base) }
        guard let apiKey, !apiKey.isEmpty else { throw Failure.noKey }
        var fallbacks = ClaudeModels.model(choice.model)?.fallbacks ?? false
        var effort = choice.effort
        while true {
            let request = body(wish: wish, base: base, model: choice.model, effort: effort, fallbacks: fallbacks)
            switch await ClaudeAPI.request(request, key: apiKey, beta: fallbacks ? ClaudeClient.fallbackBeta : nil,
                                           endpoint: endpoint, waits: waits, idle: idle) {
            case let .success(answer):
                return try parse(answer)
            case let .failure(.status(400, error)):
                let text = error.message.lowercased()
                if fallbacks, text.contains("fallback") {
                    fallbacks = false
                } else if effort != nil, text.contains("effort") || text.contains("output_config") {
                    effort = nil
                } else {
                    throw Failure.api(status: 400, message: error.message)
                }
            case let .failure(failure):
                throw Failure(failure)
            }
        }
    }

    /// The same task for Apple Intelligence on the iPad: the same prompts, the answer read as a pasted one (plain
    /// JSON text, the strict template reading); what is left of the small context goes to the answer.
    static func generateOnDevice(wish: String, base: TemplateSpec?) async throws -> TemplateSpec.Reading {
        let system = systemPrompt, user = userText(wish: wish, base: base)
        let room = AppleIntelligence.contextTokens - AppleIntelligence.tokens(system) - AppleIntelligence.tokens(user) - 200
        switch await AppleIntelligence.respond(instructions: system, prompt: user, answerTokens: max(room, 500)) {
        case let .success(text):
            return try parse(ClaudeAPI.Answer(text: text, stopReason: "end_turn", model: AppleIntelligence.modelID))
        case let .failure(failure):
            throw Failure.onDevice(failure)
        }
    }

    static func parse(_ answer: ClaudeAPI.Answer) throws -> TemplateSpec.Reading {
        switch answer.stopReason {
        case "refusal": throw Failure.refused
        case "max_tokens", "model_context_window_exceeded": throw Failure.truncated
        default: break
        }
        switch TemplateSpec.parse(text: answer.text) {
        case let .success(reading): return reading
        case let .failure(problem): throw Failure.unreadable(problem)
        }
    }
}

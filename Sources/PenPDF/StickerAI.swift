import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  "Sticker mit KI erstellen": one request to the Messages API with the SVG subset as system prompt (StickerSVG.swift);
//  the answer is plain text, the <svg> taken out of it as from a pasted chat answer. No answer format (the API refused
//  the template's schema as too large; an SVG needs none). Sent are only the wish and the format description — nothing
//  of a document, no names, IDs or keys besides the API key in its header. Foundation only, so it is checked off the
//  device.

enum StickerAI {
    static let defaultModel = "claude-haiku-5-5"
    static let defaultEffort = "low"
    static let maxWish = 1000

    enum Failure: LocalizedError, Equatable {
        case noKey
        case emptyWish
        case refused
        case truncated
        case unreadable
        case network
        case lost(ClaudeAPI.Loss)
        case aborted(type: String, message: String)
        case api(status: Int, message: String)
        /// Apple Intelligence on the iPad could not answer.
        case onDevice(AppleIntelligence.Failure)

        var errorDescription: String? {
            switch self {
            case .noKey: return "Kein Claude-API-Key hinterlegt. Trag ihn in den Einstellungen › Claude ein – oder nimm „Prompt kopieren“ für einen Chat."
            case let .onDevice(failure): return failure.message
            case .emptyWish: return "Beschreib zuerst, wie der Sticker aussehen soll."
            case .refused: return "Claude hat die Anfrage abgelehnt. Eine andere Beschreibung oder ein anderes Modell (Einstellungen › Claude › Sticker) kann helfen."
            case .truncated: return "Die Antwort war zu lang und wurde abgeschnitten. Ein einfacheres Motiv oder eine niedrigere Stärke hilft."
            case .unreadable: return "In Claudes Antwort ist kein brauchbares SVG. Versuch es noch einmal oder beschreib ein einfacheres Motiv."
            case .network: return "Die Claude-API ist nicht erreichbar. Besteht eine Internetverbindung?"
            case .lost(.background): return "PenPDF war zu lange im Hintergrund, die Verbindung zu Claude wurde getrennt. Versuch es noch einmal."
            case .lost: return "Die Verbindung zu Claude ist während der Antwort abgerissen. Versuch es noch einmal."
            case let .aborted(type, message):
                return type == "overloaded_error" ? "Claude war überlastet. Versuch es gleich noch einmal." : "Claude hat die Antwort abgebrochen (\(type)): \(message)"
            case let .api(status, message):
                switch status {
                case 401: return "Der Claude-API-Key ist ungültig."
                case 429: return "Zu viele Anfragen oder Guthaben aufgebraucht: \(message)"
                case 529: return "Claude ist gerade überlastet. Versuch es gleich noch einmal."
                default: return "Claude-API-Fehler \(status): \(message)"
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

    /// The SVG subset, as the model is told it.
    static let formatDescription = """
        Ein Sticker ist ein einzelnes SVG-Bild für eine Notiz-App, die nur eine kleine Teilmenge von SVG zeichnen kann:
        - Wurzel: <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512">, der Hintergrund bleibt durchsichtig (keine Fläche über das ganze Bild).
        - Elemente: <g>, <path d>, <rect> (auch rx/ry), <circle>, <ellipse>, <line>, <polyline>, <polygon>.
        - Pfadbefehle: M L H V C S Q T A Z, groß (absolut) und klein (relativ).
        - transform: translate, scale, rotate, matrix, skewX, skewY.
        - Darstellung als Attribute oder in style="…": fill, stroke, stroke-width, opacity, fill-opacity, stroke-opacity, fill-rule, stroke-linecap, stroke-linejoin.
        - Farben: #rgb, #rrggbb, rgb(r,g,b) oder einfache Namen (red, blue, …); "none" für keine.
        - Nicht erlaubt (wird nicht gezeichnet): Verläufe, Muster, Filter, Masken, Clip-Pfade, Text, <style>, CSS-Klassen, <use>, Bilder.
        Gestaltung: flach, klare Formen mit kräftigen Konturen, wenige Farben, gut erkennbar auch klein; das Motiv füllt das Bild mit etwas Rand.
        """

    static var systemPrompt: String {
        formatDescription + """


        Du zeichnest solche Sticker. Setze den Wunsch genau um. Antworte ausschließlich mit dem SVG-Code, von <svg bis </svg>, \
        ohne Text davor oder danach.
        """
    }

    static func userText(wish: String) -> String {
        "Wunsch:\n" + String(wish.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxWish))
    }

    /// The prompt for a chat ("Prompt kopieren").
    /// With `code`, the answer is asked to end with the code's line (ClipboardAnswer.swift).
    static func chatPrompt(wish: String, code: String? = nil) -> String {
        let text = formatDescription + "\n\nZeichne diesen Sticker: " + wish.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxWish)
        guard let code else {
            return text + "\n\nAntworte nur mit dem SVG-Code, von <svg bis </svg>, weil die Antwort von einem Programm gelesen wird."
        }
        return text + "\n\nAntworte nur mit dem SVG-Code, von <svg bis </svg>, und der Code-Zeile unten, weil die Antwort von einem Programm gelesen wird."
            + ClipboardAnswer.promptSuffix(code, inside: ClipboardAnswer.insideSVG(code))
    }

    /// The request body; `effort` nil sends none. A model that may go without thinking (Haiku) does: the cheapest.
    static func body(wish: String, model: String = defaultModel, effort: String? = defaultEffort, fallbacks: Bool) -> [String: Any] {
        let skipsThinking = ClaudeModels.model(model)?.skipsThinking(at: effort) ?? false
        var body: [String: Any] = [
            "model": model,
            "max_tokens": ClaudeUse.sticker.maxTokens(effort),
            "stream": true,
            "thinking": skipsThinking ? ["type": "disabled"] : ["type": "adaptive", "display": "summarized"],
            "system": systemPrompt,
            "messages": [["role": "user", "content": [["type": "text", "text": userText(wish: wish)]]]],
        ]
        if let effort { body["output_config"] = ["effort": effort] }
        if fallbacks { body["fallbacks"] = "default" }
        return body
    }

    /// The SVG text of the answer (one Claude call; a 400 about the fallback or the strength is asked once more without).
    static func generate(wish: String, apiKey: String?, choice: ClaudeChoice, endpoint: URL = ClaudeAPI.endpoint,
                         waits: [TimeInterval] = [2, 6], idle: TimeInterval = ClaudeAPI.idleTimeout) async throws -> String {
        guard !wish.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.emptyWish }
        if choice.provider == .apple { return try await generateOnDevice(wish: wish) }
        guard let apiKey, !apiKey.isEmpty else { throw Failure.noKey }
        var fallbacks = ClaudeModels.model(choice.model)?.fallbacks ?? false
        var effort = choice.effort
        while true {
            let request = body(wish: wish, model: choice.model, effort: effort, fallbacks: fallbacks)
            switch await ClaudeAPI.request(request, key: apiKey, beta: fallbacks ? ClaudeClient.fallbackBeta : nil,
                                           endpoint: endpoint, waits: waits, idle: idle) {
            case let .success(answer):
                switch answer.stopReason {
                case "refusal": throw Failure.refused
                case "max_tokens", "model_context_window_exceeded": throw Failure.truncated
                default: break
                }
                guard let svg = StickerSVG.extract(from: answer.text), StickerSVG.parse(svg) != nil else { throw Failure.unreadable }
                return svg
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

    /// The same task for Apple Intelligence on the iPad: the same prompts, a plain-text answer read the same way;
    /// what is left of its small context goes to the SVG.
    static func generateOnDevice(wish: String) async throws -> String {
        let system = systemPrompt, user = userText(wish: wish)
        let room = AppleIntelligence.contextTokens - AppleIntelligence.tokens(system) - AppleIntelligence.tokens(user) - 200
        switch await AppleIntelligence.respond(instructions: system, prompt: user, answerTokens: max(room, 600)) {
        case let .success(text):
            guard let svg = StickerSVG.extract(from: text), StickerSVG.parse(svg) != nil else { throw Failure.unreadable }
            return svg
        case let .failure(failure):
            throw Failure.onDevice(failure)
        }
    }
}

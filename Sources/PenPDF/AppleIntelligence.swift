import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

//  Apple Intelligence as one more model of the API way: the language model on the iPad (Apple's Foundation Models
//  framework, iOS 26 and later), no key, nothing leaves the device. As Apple documents it in November 2026
//  (developer.apple.com/documentation/foundationmodels): `SystemLanguageModel.default.availability` says whether it
//  can be asked (not on this device / Apple Intelligence off / model still loading), a `LanguageModelSession` asks it,
//  text in, text out, or JSON along a schema built at run time (`DynamicGenerationSchema`: no `@Generable`, whose
//  macro plugin the Linux build lacks). The context is small: 4096 tokens for instructions, prompt and answer
//  together on iOS 26 (`contextSize`). Pictures only from iOS 27 on (`Transcript.ImageAttachment`); the app's calls
//  with pictures (review, transcription) therefore do not offer it (`ClaudeUse.needsImages`).
//
//  Without the framework (the Linux tests, an SDK without it) everything compiles and the model counts as
//  "not in this build".

/// Whether the on-device model can be asked now, and if not, why.
enum AppleModelStatus: Equatable, Sendable {
    case available
    case deviceNotEligible
    case notEnabled
    case notReady
    /// iPadOS older than 26.
    case systemTooOld
    /// Built without the Foundation Models framework.
    case notInBuild

    /// Why it cannot be chosen; nil when it can.
    var reason: String? {
        switch self {
        case .available: return nil
        case .deviceNotEligible: return tr("Dieses iPad unterstützt Apple Intelligence nicht.")
        case .notEnabled: return tr("Apple Intelligence ist ausgeschaltet (Einstellungen › Apple Intelligence & Siri).")
        case .notReady: return tr("Das Modell von Apple Intelligence wird noch geladen – später noch einmal.")
        case .systemTooOld: return tr("Apple Intelligence braucht iPadOS 26 oder neuer.")
        case .notInBuild: return tr("Diese PenPDF-Version wurde ohne Apple Intelligence gebaut.")
        }
    }
}

/// The shape of a JSON answer, as the on-device model is held to it (guided generation).
indirect enum AnswerShape: Equatable, Sendable {
    case string
    case integer
    case array(AnswerShape)
    /// A named object with its properties, all required.
    case object(String, [Property])

    struct Property: Equatable, Sendable {
        var name: String
        var shape: AnswerShape
    }
}

enum AppleIntelligence {
    static let modelID = "apple-on-device"
    static var name: String { tr("Apple Intelligence (auf dem Gerät)") }
    /// Where a call reads pictures.
    static var imagesMessage: String { tr("Apple Intelligence kann keine Bilder lesen – bitte ein Claude-Modell wählen oder Copy-and-paste nutzen.") }
    /// Tokens for instructions, prompt and answer together, as iOS 26 has it.
    static let contextTokens = 4096

    enum Failure: Error, Equatable, Sendable {
        case unavailable(AppleModelStatus)
        /// Instructions, prompt and answer did not fit into the context.
        case tooLong
        /// Turned down by Apple's guardrails.
        case refused
        /// The language of the request is not one the model takes.
        case language
        /// Too many requests at once, or the system is busy.
        case busy
        case cancelled
        case failed(String)

        var message: String {
            switch self {
            case let .unavailable(status): return status.reason ?? tr("Apple Intelligence ist nicht verfügbar.")
            case .tooLong: return tr("Für Apple Intelligence war die Anfrage zu lang (das Modell auf dem Gerät hat nur wenig Platz). Weniger auf einmal oder ein Claude-Modell hilft.")
            case .refused: return tr("Apple Intelligence hat die Anfrage abgelehnt. Eine andere Beschreibung oder ein Claude-Modell kann helfen.")
            case .language: return tr("Apple Intelligence versteht die Sprache dieser Anfrage nicht.")
            case .busy: return tr("Apple Intelligence ist gerade beschäftigt. Versuch es gleich noch einmal.")
            case .cancelled: return tr("Abgebrochen.")
            case let .failed(text): return tr("Apple Intelligence hat nicht geantwortet: \(text)")
            }
        }
    }

    /// Whether the model can be asked now.
    static var status: AppleModelStatus {
#if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case let .unavailable(reason):
                switch reason {
                case .deviceNotEligible: return .deviceNotEligible
                case .appleIntelligenceNotEnabled: return .notEnabled
                case .modelNotReady: return .notReady
                @unknown default: return .deviceNotEligible
                }
            }
        }
        return .systemTooOld
#else
        return .notInBuild
#endif
    }

    /// About how many tokens a text costs (German, roughly 3.5 characters a token; the device model's tokenizer
    /// is not asked, it counts from iOS 26.4 on only).
    static func tokens(_ text: String) -> Int { Int((Double(text.unicodeScalars.count) / 3.5).rounded(.up)) }

    /// One request, a fresh session each: `instructions` as the system prompt, `prompt` as the user's text. With
    /// `shape` the answer is JSON of that shape (its text); without, plain text. `answerTokens`: the room the
    /// answer gets (instructions and prompt take the rest of the context).
    static func respond(instructions: String, prompt: String, shape: AnswerShape? = nil, answerTokens: Int? = nil,
                        temperature: Double? = nil) async -> Result<String, Failure> {
        let status = self.status
        guard status == .available else { return .failure(.unavailable(status)) }
        if let answerTokens, tokens(instructions) + tokens(prompt) + answerTokens > contextTokens { return .failure(.tooLong) }
#if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) {
            let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
            let options = GenerationOptions(temperature: temperature, maximumResponseTokens: answerTokens)
            do {
                if let shape {
                    let schema = try GenerationSchema(root: dynamic(shape), dependencies: [])
                    let response = try await session.respond(to: prompt, schema: schema, includeSchemaInPrompt: true, options: options)
                    return .success(response.content.jsonString)
                }
                let response = try await session.respond(to: prompt, options: options)
                return .success(response.content)
            } catch is CancellationError {
                return .failure(.cancelled)
            } catch let error as LanguageModelSession.GenerationError {
                return .failure(failure(error))
            } catch {
                return .failure(guess(error))
            }
        }
#endif
        return .failure(.unavailable(status))
    }

#if canImport(FoundationModels)
    @available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
    private static func dynamic(_ shape: AnswerShape) -> DynamicGenerationSchema {
        switch shape {
        case .string: return DynamicGenerationSchema(type: String.self)
        case .integer: return DynamicGenerationSchema(type: Int.self)
        case let .array(item): return DynamicGenerationSchema(arrayOf: dynamic(item))
        case let .object(name, properties):
            return DynamicGenerationSchema(name: name, properties: properties.map {
                DynamicGenerationSchema.Property(name: $0.name, schema: dynamic($0.shape))
            })
        }
    }

    @available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
    private static func failure(_ error: LanguageModelSession.GenerationError) -> Failure {
        switch error {
        case .exceededContextWindowSize: return .tooLong
        case .guardrailViolation, .refusal: return .refused
        case .unsupportedLanguageOrLocale: return .language
        case .assetsUnavailable: return .unavailable(.notReady)
        case .rateLimited, .concurrentRequests: return .busy
        default: return guess(error)
        }
    }
#endif

    /// An error of another kind (iOS 27 throws its own types), read by what it says of itself.
    private static func guess(_ error: Error) -> Failure {
        let text = String(describing: error)
        let lower = text.lowercased()
        if lower.contains("context") { return .tooLong }
        if lower.contains("guardrail") || lower.contains("refusal") { return .refused }
        if lower.contains("language") || lower.contains("locale") { return .language }
        if lower.contains("ratelimit") || lower.contains("concurrent") { return .busy }
        if lower.contains("assets") { return .unavailable(.notReady) }
        return .failed(String(error.localizedDescription.prefix(200)))
    }
}

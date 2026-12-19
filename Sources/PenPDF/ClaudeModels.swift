import Foundation

//  The Claude models the app offers for its four calls, the review, the transcription, the templates and the
//  sorting of the library, and the strengths ("effort" in the API) each of them takes, as the API documentation lists them in
//  November 2026 (platform.claude.com: models overview, effort, adaptive thinking, refusals and fallback).
//  Foundation only, so it can be checked off the device.

/// Who answers: Claude through the API (the user's key), or the model on the iPad (AppleIntelligence.swift).
enum AIProvider: Equatable, Sendable {
    case claude, apple
}

/// One model as the settings offer it.
struct ClaudeModel: Equatable {
    let id: String
    let name: String
    /// The strengths the model takes, lowest first; empty when it takes none.
    let efforts: [String]
    /// Takes `fallbacks: "default"`: a request its safety classifiers decline is rerun on another model.
    let fallbacks: Bool
    /// Takes `thinking: {"type": "disabled"}` up to "high" (the others think always): the cheapest for small tasks.
    var thinkingOff = false
    var provider: AIProvider = .claude
    /// Reads pictures (the review and the transcription need them).
    var readsImages = true

    /// Whether a request at `effort` may go without thinking.
    func skipsThinking(at effort: String?) -> Bool { thinkingOff && !["xhigh", "max"].contains(effort ?? "medium") }

    /// `wanted` if the model takes it; else the strength it has nearest to `wanted` (a level it lacks) or to
    /// `fallback` (anything else); nil when it takes none.
    func effort(_ wanted: String?, otherwise fallback: String?) -> String? {
        let ladder = ClaudeModels.efforts
        let rank = { (effort: String) in ladder.firstIndex(of: effort) ?? 0 }
        guard let goal = wanted.flatMap({ ladder.firstIndex(of: $0) }) ?? fallback.flatMap({ ladder.firstIndex(of: $0) }) else {
            return efforts.first
        }
        return efforts.min { abs(rank($0) - goal) < abs(rank($1) - goal) }
    }
}

enum ClaudeModels {
    /// Every strength the API knows, lowest first.
    static let efforts = ["low", "medium", "high", "xhigh", "max"]

    /// The current models. All of them read pictures and take all five strengths.
    static let all = [
        ClaudeModel(id: "claude-fable-5-2", name: "Fable 5.2", efforts: efforts, fallbacks: true),
        ClaudeModel(id: "claude-opus-5-5", name: "Opus 5.5", efforts: efforts, fallbacks: true),
        ClaudeModel(id: "claude-sonnet-5-5", name: "Sonnet 5.5", efforts: efforts, fallbacks: true),
        // Haiku has no server-side fallback: with "default" a refusal stays a refusal. It is the only one that may
        // be asked without thinking (up to "high").
        ClaudeModel(id: "claude-haiku-5-5", name: "Haiku 5.5", efforts: efforts, fallbacks: false, thinkingOff: true),
    ]

    /// Apple Intelligence, on the iPad: no key, no strengths, no fallback, text only (iOS 26).
    static var apple: ClaudeModel {
        ClaudeModel(id: AppleIntelligence.modelID, name: AppleIntelligence.name, efforts: [], fallbacks: false, provider: .apple, readsImages: false)
    }

    /// What the model pickers list: the Claude models, then Apple Intelligence.
    static var offered: [ClaudeModel] { all + [apple] }

    static func model(_ id: String?) -> ClaudeModel? { offered.first { $0.id == id } }

    /// The strength as the settings show it.
    static func effortName(_ effort: String) -> String {
        switch effort {
        case "low": return tr("niedrig")
        case "medium": return tr("mittel")
        case "high": return tr("hoch")
        case "xhigh": return tr("sehr hoch")
        case "max": return tr("maximal")
        default: return effort
        }
    }
}

/// Model and strength of one call.
struct ClaudeChoice: Equatable {
    var model: String
    /// nil: the model takes no strength, the request goes without one.
    var effort: String?

    /// Who answers this choice.
    var provider: AIProvider { ClaudeModels.model(model)?.provider ?? .claude }
}

/// The calls the app makes, each with its own model and strength in the settings.
enum ClaudeUse {
    case review, transcription, template, sorting, sticker
    /// A language for the app (LanguageAI.swift).
    case translation

    var modelKey: String {
        switch self {
        case .review: return ConfigStore.Key.reviewModel
        case .transcription: return ConfigStore.Key.transcriptionModel
        case .template: return ConfigStore.Key.templateModel
        case .sorting: return ConfigStore.Key.sortingModel
        case .sticker: return ConfigStore.Key.stickerModel
        case .translation: return "translationModel"
        }
    }

    var effortKey: String {
        switch self {
        case .review: return ConfigStore.Key.reviewEffort
        case .transcription: return ConfigStore.Key.transcriptionEffort
        case .template: return ConfigStore.Key.templateEffort
        case .sorting: return ConfigStore.Key.sortingEffort
        case .sticker: return ConfigStore.Key.stickerEffort
        case .translation: return "translationEffort"
        }
    }

    /// Opus 5.5 at "high" for the review, Sonnet 5.5 at "low" for copying out handwriting and for templates,
    /// Haiku 5.5 at "low" for sorting the library and for stickers (small tasks, as cheap as it gets).
    var defaults: ClaudeChoice {
        switch self {
        case .review: return ClaudeChoice(model: ClaudeClient.defaultModel, effort: ClaudeClient.defaultEffort)
        case .transcription: return ClaudeChoice(model: Transcription.defaultModel, effort: Transcription.defaultEffort)
        case .template: return ClaudeChoice(model: TemplateAI.defaultModel, effort: TemplateAI.defaultEffort)
        case .sorting: return ClaudeChoice(model: LibrarySorting.defaultModel, effort: LibrarySorting.defaultEffort)
        case .sticker: return ClaudeChoice(model: StickerAI.defaultModel, effort: StickerAI.defaultEffort)
        case .translation: return ClaudeChoice(model: LanguageAI.defaultModel, effort: LanguageAI.defaultEffort)
        }
    }

    /// The call sends pictures: only a model that reads them can take it.
    var needsImages: Bool { self == .review || self == .transcription }

    /// Why `model` cannot be chosen for this call (shown under the picker); nil when it can.
    func unavailableReason(_ model: ClaudeModel, apple: AppleModelStatus) -> String? {
        if needsImages && !model.readsImages { return AppleIntelligence.imagesMessage }
        if self == .translation && model.provider == .apple { return tr("Für die ganze App ist das Modell auf dem iPad zu klein.") }
        if model.provider == .apple { return apple.reason }
        return nil
    }

    /// `model` and `effort` as this version can send them: a model it does not offer becomes the default one,
    /// a strength the model does not take the default strength (or the nearest one the model has). A model that
    /// reads no pictures is never the choice of a call with pictures.
    func valid(model: Any?, effort: Any?) -> ClaudeChoice {
        let asked = ClaudeModels.model(model as? String).flatMap {
            (!needsImages || $0.readsImages) && (self != .translation || $0.provider != .apple) ? $0 : nil
        }
        let chosen = asked ?? ClaudeModels.model(defaults.model) ?? ClaudeModels.all[0]
        return ClaudeChoice(model: chosen.id, effort: chosen.effort(effort as? String, otherwise: defaults.effort))
    }

    /// `max_tokens` at `effort`. Thinking counts toward it, and the higher the strength, the more the model
    /// thinks; the documentation asks for a large value from "high" on (at least 64k at "xhigh" and "max"), and
    /// all four models write up to 128k. Only what is written is billed, and the value does not count against the
    /// rate limits, so the room is generous: a cut-off answer is paid for and lost. A model without strengths
    /// thinks at its own default ("high" at most).
    func maxTokens(_ effort: String?) -> Int {
        switch (self, effort ?? "high") {
        case (_, "xhigh"), (_, "max"): return 128_000
        case (_, "high"): return 64_000
        case (.review, "medium"): return 64_000
        case (.review, _): return 32_000
        case (.transcription, "medium"), (.template, "medium"): return 32_000
        case (.transcription, _), (.template, _): return 16_000
        // A list of folder numbers: short, whatever the library.
        case (.sorting, _): return 16_000
        // One picture as SVG text.
        case (.sticker, "medium"): return 32_000
        case (.sticker, _): return 16_000
        // One portion of the app's texts.
        case (.translation, _): return 32_000
        }
    }

    /// The choice as the settings hold it.
    var current: ClaudeChoice {
        let defaults = UserDefaults.standard
        return valid(model: defaults.string(forKey: modelKey), effort: defaults.string(forKey: effortKey))
    }
}

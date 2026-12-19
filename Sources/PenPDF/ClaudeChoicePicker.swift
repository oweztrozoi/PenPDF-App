import SwiftUI

/// Model and strength of one Claude call, as two rows of a settings section. The strength picker offers only
/// what the chosen model takes; a model that takes none leaves it switched off, with a word why.
struct ClaudeChoicePicker: View {
    @Environment(\.appLanguage) private var appLanguage
    private let use: ClaudeUse
    @AppStorage private var model: String
    @AppStorage private var effort: String

    init(_ use: ClaudeUse) {
        self.use = use
        _model = AppStorage(wrappedValue: use.defaults.model, use.modelKey)
        _effort = AppStorage(wrappedValue: use.defaults.effort ?? "", use.effortKey)
    }

    var body: some View {
        // What is stored, made valid: a model this version does not offer shows as the default one.
        let choice = use.valid(model: model, effort: effort)
        let levels = ClaudeModels.model(choice.model)?.efforts ?? []
        // Apple Intelligence is listed always; where it cannot be taken (pictures, not on this iPad), greyed, with why.
        let apple = AppleIntelligence.status
        let blocked = use.unavailableReason(ClaudeModels.apple, apple: apple)
        let appleChosen = choice.model == ClaudeModels.apple.id
        Picker(use == .review ? tr("Review-Modell") : tr("Modell"), selection: Binding(get: { choice.model }, set: { id in
            guard let picked = ClaudeModels.model(id), use.unavailableReason(picked, apple: apple) == nil else { return }
            model = id
            // A strength the new model lacks becomes the nearest one it has.
            effort = use.valid(model: id, effort: choice.effort).effort ?? ""
        })) {
            ForEach(ClaudeModels.offered, id: \.id) { option in
                Text(option.name).tag(option.id)
                    .disabled(option.provider == .apple && blocked != nil && !appleChosen)
            }
        }
        if let blocked {
            Text("\(AppleIntelligence.name): \(blocked)").font(.footnote).foregroundStyle(appleChosen ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
        } else if appleChosen {
            Text(tr("Läuft auf dem iPad: kein API-Key, nichts verlässt das Gerät. Das Modell ist klein – Claude ist gründlicher."))
                .font(.footnote).foregroundStyle(.secondary)
        }
        Picker(use == .review ? tr("Review-Stärke") : tr("Stärke"), selection: Binding(get: { choice.effort ?? "" }, set: { effort = $0 })) {
            if levels.isEmpty { Text("–").tag("") }
            ForEach(levels, id: \.self) { Text(ClaudeModels.effortName($0)).tag($0) }
        }
        .disabled(levels.isEmpty)
        if levels.isEmpty {
            Text(tr("Dieses Modell lässt sich nicht in der Stärke einstellen.")).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

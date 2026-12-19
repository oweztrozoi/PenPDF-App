import SwiftUI
import UIKit

/// What Claude wrote about this document, newest first, to read and to copy.
struct FeedbackView: View {
    @Environment(\.appLanguage) private var appLanguage
    let directory: URL
    @Environment(\.dismiss) private var dismiss
    @State private var rounds: [ReviewRound] = []
    @State private var copied: UUID?

    private static var dateFormat: DateFormatter { AppLanguage.formatter("d. MMM yyyy, HH:mm", other: "dMMMyyyyHHmm") }

    var body: some View {
        NavigationStack {
            Group {
                if rounds.isEmpty {
                    ContentUnavailableView(tr("Noch kein Feedback"), systemImage: "text.bubble",
                                           description: Text(tr("Lass mit dem Funkel-Knopf den Ausschnitt oder das ganze Dokument prüfen.")))
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            ForEach(rounds.reversed()) { round in
                                card(round)
                            }
                        }
                        .padding(18)
                    }
                }
            }
            .navigationTitle(tr("Feedback"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !rounds.isEmpty {
                        Button(tr("Alles kopieren")) {
                            UIPasteboard.general.string = rounds.map(text).joined(separator: "\n\n")
                            // The app's own copy is never read back as an answer.
                            ClipboardWatcher.markSeen()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button(tr("Fertig")) { dismiss() } }
            }
        }
        .onAppear { rounds = ReviewHistory.load(from: directory) }
    }

    private func text(_ round: ReviewRound) -> String {
        "\(Self.dateFormat.string(from: round.date)) – \(round.scopeText)\n\(round.feedback)"
    }

    private func card(_ round: ReviewRound) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.dateFormat.string(from: round.date)).font(.subheadline.weight(.semibold))
                    Text("\(round.scopeText) · \(round.errors == 0 ? tr("keine Fehler") : round.errors == 1 ? tr("1 Fehler") : tr("\(round.errors) Fehler"))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    UIPasteboard.general.string = round.feedback
                    ClipboardWatcher.markSeen()
                    copied = round.id
                } label: {
                    Label(copied == round.id ? tr("Kopiert") : tr("Kopieren"), systemImage: copied == round.id ? "checkmark" : "doc.on.doc")
                        .font(.footnote.weight(.medium))
                }
                .buttonStyle(.bordered)
            }
            Text(round.feedback)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}

/// What goes to Claude with every review of one document: the app's prompt, always; the user's own
/// prompts, switched on here; and a text only for this document.
struct ReviewPromptView: View {
    @Environment(\.appLanguage) private var appLanguage
    let docID: UUID
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var prompts: [ReviewPreset] = []
    @State private var selected: Set<String> = []
    @State private var custom = ""
    @State private var new = ""
    @State private var showAppPrompt = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DisclosureGroup(tr("App-Prompt"), isExpanded: $showAppPrompt) {
                        // The prompt of the answer chosen in the settings ("Antwort der KI").
                        Text(CorrectionPrompt.system(CorrectionAnswerMode.current))
                            .font(.caption).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                } footer: {
                    Text(tr("Geht bei jedem Review mit und legt fest, in welcher Form die KI antwortet."))
                }
                Section {
                    ForEach(prompts) { prompt in
                        Button {
                            if selected.contains(prompt.id) { selected.remove(prompt.id) } else { selected.insert(prompt.id) }
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Image(systemName: selected.contains(prompt.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected.contains(prompt.id) ? AnyShapeStyle.accent() : AnyShapeStyle(Color.secondary))
                                Text(prompt.text).foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { offsets in
                        for index in offsets { selected.remove(prompts[index].id) }
                        prompts.remove(atOffsets: offsets)
                        ReviewPresets.save(prompts)
                    }
                    HStack(alignment: .bottom) {
                        TextField(tr("Neuer Prompt"), text: $new, axis: .vertical)
                            .lineLimit(1...5)
                        Button(tr("Hinzufügen"), action: add)
                            .disabled(new.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } header: {
                    Text(tr("Eigene Prompts"))
                } footer: {
                    Text(tr("Eigene Prompts gelten für alle Dokumente; angehakt werden sie je Dokument. Wischen löscht einen."))
                }
                Section {
                    TextEditor(text: $custom)
                        .frame(minHeight: 120)
                } header: {
                    Text(tr("Nur für dieses Dokument"))
                }
            }
            .navigationTitle(tr("Prompt für dieses Dokument"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(tr("Fertig")) { dismiss() } }
            }
        }
        .onAppear {
            prompts = ReviewPresets.all
            selected = Set(library.doc(docID)?.reviewPresets ?? [])
            custom = library.doc(docID)?.reviewPrompt ?? ""
        }
        .onDisappear(perform: save)
    }

    /// A new prompt is switched on for this document right away.
    private func add() {
        let prompt = ReviewPreset(text: new.trimmingCharacters(in: .whitespacesAndNewlines))
        prompts.append(prompt)
        selected.insert(prompt.id)
        new = ""
        ReviewPresets.save(prompts)
    }

    private func save() {
        addPending()
        let presets = prompts.map(\.id).filter(selected.contains)
        let text = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let doc = library.doc(docID),
              (doc.reviewPresets ?? []) != presets || (doc.reviewPrompt ?? "") != text else { return }
        library.update(docID) {
            $0.reviewPresets = presets.isEmpty ? nil : presets
            $0.reviewPrompt = text.isEmpty ? nil : text
        }
    }

    /// Text typed into the new-prompt field but not added is not lost on closing.
    private func addPending() {
        if !new.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { add() }
    }
}

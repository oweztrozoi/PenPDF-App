import SwiftUI
import UIKit

//  "Sticker mit KI erstellen": a wish → an SVG from Claude (StickerAI.swift) or pasted from a chat → drawn as PNG
//  (StickerImport) → saved into the pack "KI". Sent are only the wish and the SVG subset's description.

struct StickerMakerView: View {
    @Environment(\.appLanguage) private var appLanguage
    /// Called with the saved picture when it should go onto the page too ("Sichern und einfügen").
    var place: ((URL) -> Void)?
    /// A chat's answer taken from the clipboard (ClipboardWatcher), shown at once.
    var answer: String? = nil
    /// Closes a sheet presented by UIKit (ClipboardWatcher.present).
    var close: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var token: UUID?
    @State private var unconfirmed: String?
    @AppStorage("stickerWish") private var wish = ""
    @State private var working = false
    @State private var task: Task<Void, Never>?
    @State private var result: (png: Data, image: UIImage)?
    @State private var problem: String?
    @State private var copied = false

    private var hasWish: Bool { !wish.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                if let result {
                    Section {
                        Image(uiImage: result.image)
                            .resizable().scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 280)
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
                    } header: {
                        Text(tr("Vorschau"))
                    }
                    Section {
                        Button(tr("Sichern")) { save(result.png, andPlace: false) }
                        if place != nil {
                            Button(tr("Sichern und einfügen")) { save(result.png, andPlace: true) }
                        }
                        Button(tr("Nochmal")) {
                            self.result = nil
                            generate()
                        }
                        .disabled(!hasWish)
                        Button(tr("Verwerfen"), role: .destructive) { self.result = nil }
                    }
                } else {
                    Section {
                        TextField(tr("z. B. eine lachende Sonne mit Sonnenbrille"), text: $wish, axis: .vertical)
                            .lineLimit(2...6)
                    } header: {
                        Text(tr("Wie soll der Sticker aussehen?"))
                    } footer: {
                        Text(tr("Gesendet werden nur dieser Text und die Beschreibung des SVG-Formats – nichts aus deinen Dokumenten."))
                    }
                    if AIRoutes.current.offersAPI { Section {
                        Button {
                            generate()
                        } label: {
                            HStack {
                                Label(tr("Mit Claude erstellen"), systemImage: "sparkles")
                                if working { Spacer(); ProgressView() }
                            }
                        }
                        .disabled(working || !hasWish)
                        if working {
                            Button(tr("Abbrechen"), role: .cancel) { task?.cancel() }
                        }
                    } footer: {
                        Text(tr("Braucht den Claude-API-Key; Modell und Stärke unter Einstellungen › Claude › Sticker."))
                    } }
                    Section {
                        Button {
                            let code = ClipboardAnswer.newCode()
                            ClipboardWatcher.copyRequest(StickerAI.chatPrompt(wish: wish, code: code), kind: "sticker", code: code)
                            copied = true
                        } label: {
                            Label(copied ? tr("Prompt kopiert") : tr("Prompt kopieren"), systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .disabled(!hasWish || !AIRoutes.current.offersChat)
                        PasteButton(payloadType: String.self) { strings in
                            let text = strings.joined(separator: "\n")
                            Task { @MainActor in
                                if ClipboardAnswer.needsConfirmation(text, kind: "sticker") { unconfirmed = text } else { take(text) }
                            }
                        }
                    } header: {
                        Text(tr("Ohne API: über einen Chat"))
                    } footer: {
                        Text(tr("„Prompt kopieren“, in einen Chat mit einer KI einfügen, deren Antwort kopieren und zurück in die App wechseln: Eine Antwort mit dem Code des Prompts wird von selbst übernommen. Sonst hier mit „Einsetzen“. Auch ein anderes einfaches SVG lässt sich so einsetzen."))
                    }
                }
            }
            .navigationTitle(tr("Sticker mit KI erstellen"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Schließen")) { task?.cancel(); done() } } }
            .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") {} }
            .alert(tr("Antwort ohne Code übernehmen?"), isPresented: Binding(get: { unconfirmed != nil }, set: { if !$0 { unconfirmed = nil } })) {
                Button(tr("Übernehmen")) { if let text = unconfirmed { take(text) } }
                Button(tr("Abbrechen"), role: .cancel) {}
            } message: {
                Text(tr("Der Text enthält den Code des zuletzt kopierten Prompts nicht – vielleicht die Antwort auf einen älteren."))
            }
            .onAppear {
                if let answer, result == nil { take(answer) }
                token = ClipboardAnswer.attach("sticker") { text in take(text) }
            }
            .onDisappear { ClipboardAnswer.detach("sticker", token: token) }
        }
    }

    private func generate() {
        let wish = self.wish
        working = true
        task = Task {
            do {
                let svg = try await StickerAI.generate(wish: wish, apiKey: ClaudeKey.load(), choice: ClaudeUse.sticker.current)
                if !Task.isCancelled { show(svg) }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
            working = false
        }
    }

    @discardableResult
    private func take(_ text: String) -> Bool {
        guard let svg = StickerSVG.extract(from: text) else {
            problem = tr("In der Zwischenablage ist kein SVG (<svg …>…</svg>).")
            return false
        }
        guard show(svg) else { return false }
        ClipboardAnswer.clear("sticker")
        return true
    }

    @discardableResult
    private func show(_ svg: String) -> Bool {
        guard let png = StickerImport.svgPNG(svg), let image = UIImage(data: png) else {
            problem = StickerAI.Failure.unreadable.errorDescription
            return false
        }
        result = (png, image)
        return true
    }

    private func done() { if let close { close() } else { dismiss() } }

    private func save(_ png: Data, andPlace: Bool) {
        do {
            let name = try StickerStore.shared.add(png, toPack: StickerStore.aiPack, name: "KI")
            done()
            if andPlace { place?(StickerStore.shared.imageURL(pack: StickerStore.aiPack, name: name)) }
        } catch {
            problem = error.localizedDescription
        }
    }
}

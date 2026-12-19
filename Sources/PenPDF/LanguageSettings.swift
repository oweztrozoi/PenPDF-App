import SwiftUI
import UIKit
import UniformTypeIdentifiers

//  "Sprache" in the settings: the app's language (Language.swift), the languages of one's own, and "Neue Sprache mit
//  KI" (LanguageAI.swift). A change shows at once and everywhere: every view has the language in its environment and is
//  drawn anew when it changes.

private struct AppLanguageKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    /// Counts the changes of the language; the views read it only to be drawn anew.
    var appLanguage: Int {
        get { self[AppLanguageKey.self] }
        set { self[AppLanguageKey.self] = newValue }
    }
}

/// The language for the views, and the run that has a new one translated: it goes on while the settings are closed.
@MainActor
final class LanguageModel: ObservableObject {
    static let shared = LanguageModel()

    struct Run: Equatable {
        var language: String
        var done: Int
        var all: Int
    }

    /// Goes up with every change of the language or its texts.
    @Published private(set) var stamp = 0
    @Published private(set) var languages: [OwnLanguage] = []
    @Published private(set) var run: Run?
    /// How the last run or the last answer of a chat went; by language.
    @Published var notes: [String: String] = [:]

    private var task: Task<Void, Never>?
    private var observer: NSObjectProtocol?

    private init() {
        languages = AppLanguage.store.languages()
        observer = NotificationCenter.default.addObserver(forName: AppLanguage.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stamp += 1 }
        }
    }

    func reload() {
        languages = AppLanguage.store.languages()
        AppLanguage.refresh()
    }

    func language(_ id: String) -> OwnLanguage? { languages.first { $0.id == id } }

    func missing(_ language: OwnLanguage) -> [LanguagePair] { language.missing(of: AppLanguage.pairs) }

    // MARK: Changing the own languages

    /// The language of that name: the one there is, or a new one without texts.
    func start(_ name: String) -> OwnLanguage? {
        let name = LanguageStore.cleanName(name)
        guard !name.isEmpty else { return nil }
        if let known = languages.first(where: { $0.name.lowercased() == name.lowercased() }) { return known }
        let language = OwnLanguage(id: UUID().uuidString, name: name, code: LanguageStore.code(for: name), updated: Date(), texts: [:])
        do { try AppLanguage.store.save(language) } catch { return nil }
        reload()
        return language
    }

    /// Puts translations into a language and saves it.
    @discardableResult
    func add(_ texts: [String: String], to id: String) -> Bool {
        guard !texts.isEmpty, var language = AppLanguage.store.language(id) else { return false }
        language.texts.merge(texts) { _, new in new }
        language.updated = Date()
        do { try AppLanguage.store.save(language) } catch {
            notes[id] = tr("Die Übersetzung konnte nicht gespeichert werden: \(error.localizedDescription)")
            return false
        }
        reload()
        return true
    }

    func delete(_ language: OwnLanguage) {
        if run?.language == language.id { cancel() }
        if LanguageChatRequest.waiting()?.language == language.id { forgetChat() }
        AppLanguage.store.delete(language.id)
        notes[language.id] = nil
        if UserDefaults.standard.string(forKey: AppLanguage.key) == AppLanguage.ownPrefix + language.id { AppLanguage.choose(AppLanguage.system) }
        reload()
    }

    /// A language from a file; one with the same id is replaced.
    func take(file url: URL) throws -> OwnLanguage {
        let inside = url.startAccessingSecurityScopedResource()
        defer { if inside { url.stopAccessingSecurityScopedResource() } }
        guard let language = LanguageStore.decode(try Data(contentsOf: url)) else { throw FileProblem.noLanguage }
        try AppLanguage.store.save(language)
        reload()
        return language
    }

    enum FileProblem: LocalizedError {
        case noLanguage
        var errorDescription: String? { tr("Das ist keine Sprachdatei von PenPDF.") }
    }

    /// A file of the language to pass on.
    func file(_ language: OwnLanguage) -> URL? {
        guard let data = try? LanguageStore.encode(language) else { return nil }
        let name = MirrorNames.clean("PenPDF \(language.name)", limit: 120) + ".json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        return (try? data.write(to: url, options: .atomic)) == nil ? nil : url
    }

    // MARK: Through the API

    func translate(_ id: String) {
        guard run == nil, let language = language(id) else { return }
        let open = missing(language), all = AppLanguage.pairs.count
        guard !open.isEmpty else { return }
        notes[id] = nil
        run = Run(language: id, done: all - open.count, all: all)
        // The iPad going to sleep would cut the answers off.
        UIApplication.shared.isIdleTimerDisabled = true
        let key = ClaudeKey.load() ?? "", choice = ClaudeUse.translation.current
        task = Task {
            let failure = await LanguageAI.run(open, to: language.name, key: key, choice: choice) { [weak self] texts in
                await self?.arrived(texts, for: id)
            }
            UIApplication.shared.isIdleTimerDisabled = false
            run = nil
            task = nil
            if let failure, failure != .cancelled { notes[id] = LanguageAI.message(failure) } else if failure == nil { sayLeft(id) }
        }
    }

    private func arrived(_ texts: [String: String], for id: String) {
        guard add(texts, to: id), let language = language(id), run?.language == id else { return }
        run?.done = AppLanguage.pairs.count - missing(language).count
    }

    func cancel() { task?.cancel() }

    private func sayLeft(_ id: String) {
        guard let language = language(id) else { return }
        let left = missing(language).count
        notes[id] = left == 0 ? nil : left == 1 ? tr("1 Text ließ sich nicht übersetzen; er erscheint auf Englisch.")
            : tr("\(left) Texte ließen sich nicht übersetzen; sie erscheinen auf Englisch.")
    }

    // MARK: Through a chat

    /// Copies the next portion; false when nothing is missing.
    @discardableResult
    func copyPortion(_ id: String) -> Bool {
        guard let language = language(id), let portion = LanguageAI.portions(missing(language), size: LanguageAI.chatPortion).first else { return false }
        let code = ClipboardAnswer.newCode()
        LanguageChatRequest(code: code, language: id, texts: portion.map(\.de)).keep()
        ClipboardWatcher.copyRequest(LanguageAI.chatPrompt(portion, language: language.name, code: code), kind: LanguageAI.clipboardKind, code: code)
        notes[id] = nil
        objectWillChange.send()
        return true
    }

    /// The portions still to be copied into a chat.
    func portionsLeft(_ language: OwnLanguage) -> Int { LanguageAI.portions(missing(language), size: LanguageAI.chatPortion).count }

    /// A chat's answer, from the clipboard or pasted. True when it was one for the portion asked for.
    @discardableResult
    func take(answer text: String) -> Bool {
        guard let request = LanguageChatRequest.waiting(), let language = language(request.language) else { return false }
        guard let texts = LanguageAI.read(text, portion: request.portion(of: AppLanguage.pairs)), !texts.isEmpty else {
            notes[language.id] = tr("In der Antwort steht keine lesbare Übersetzung. Kopiere den ganzen Codeblock, oder bitte den Chat, die Antwort vollständig zu wiederholen.")
            return false
        }
        guard add(texts, to: language.id) else { return false }
        let lost = request.texts.count - texts.count
        notes[language.id] = lost == 0 ? tr("\(texts.count) Texte übernommen.")
            : tr("\(texts.count) Texte übernommen, \(lost) fehlten in der Antwort oder passten nicht; sie kommen in die nächste Portion.")
        forgetChat()
        return true
    }

    private func forgetChat() {
        LanguageChatRequest.forget()
        ClipboardAnswer.clear(LanguageAI.clipboardKind)
    }
}

// MARK: - The page

struct LanguageSettings: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject private var model = LanguageModel.shared
    @AppStorage(AppLanguage.key) private var choice = AppLanguage.system
    @State private var importing = false
    @State private var problem: String?
    @State private var deleting: OwnLanguage?
    /// The language whose translation goes on, on a page of its own.
    @State private var continuing: String?

    var body: some View {
        Form {
            Section {
                row(AppLanguage.system, title: tr("Wie das iPad"), detail: AppLanguage.systemLanguage() == AppLanguage.german ? "Deutsch" : "English")
                // Each in its own language, so that everybody finds theirs.
                row(AppLanguage.german, title: "Deutsch")
                row(AppLanguage.english, title: "English")
            }
            Section {
                ForEach(model.languages) { language in
                    own(language)
                }
                NavigationLink { LanguageMakerView() } label: { Label(tr("Neue Sprache mit KI …"), systemImage: "sparkles") }
                Button { importing = true } label: { Label(tr("Sprachdatei einlesen …"), systemImage: "square.and.arrow.down") }
            } header: {
                Text(tr("Eigene Sprachen"))
            } footer: {
                Text(tr("Eine KI übersetzt die Texte der App in jede Sprache, die du ihr nennst. Was noch fehlt, erscheint auf Englisch; nach einem Update der App lassen sich die neuen Texte nachholen. Eigene Sprachen bleiben auf diesem iPad: Als Datei geteilt, kannst du sie sichern und weitergeben."))
            }
            Section {
            } footer: {
                Text(tr("Die KI antwortet in der gewählten Sprache. Dateinamen wie „Name (Notizen).pdf“, der Selbsttest und die Diagnose bleiben deutsch; Fenster von iPadOS richten sich nach dem iPad."))
            }
        }
        .navigationDestination(item: $continuing) { LanguageMakerView(language: $0) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { outcome in
            do {
                let language = try model.take(file: try outcome.get())
                AppLanguage.choose(AppLanguage.ownPrefix + language.id)
            } catch {
                problem = error.localizedDescription
            }
        }
        .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") {} }
        .confirmationDialog(deleting.map { tr("„\($0.name)“ löschen?") } ?? "", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button(tr("Löschen"), role: .destructive) { if let deleting { model.delete(deleting) } }
        } message: {
            Text(tr("Die Übersetzung wird von diesem iPad gelöscht. Als Datei geteilt, lässt sie sich wieder einlesen."))
        }
    }

    private func row(_ id: String, title: String, detail: String? = nil) -> some View {
        Button {
            AppLanguage.choose(id)
        } label: {
            HStack {
                Text(title).foregroundStyle(Color.primary)
                Spacer()
                if let detail { Text(detail).foregroundStyle(.secondary) }
                if AppLanguage.valid(choice) == id { Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold) }
            }
        }
        .accessibilityAddTraits(AppLanguage.valid(choice) == id ? .isSelected : [])
    }

    private func own(_ language: OwnLanguage) -> some View {
        let missing = model.missing(language).count, all = AppLanguage.pairs.count
        return HStack {
            Button {
                AppLanguage.choose(AppLanguage.ownPrefix + language.id)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(language.name).foregroundStyle(Color.primary)
                        if let run = model.run, run.language == language.id {
                            Text(tr("Übersetzt … \(run.done) von \(run.all) Texten")).font(.footnote).foregroundStyle(.secondary)
                        } else if missing > 0 {
                            Text(tr("\(all - missing) von \(all) Texten")).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if choice == AppLanguage.ownPrefix + language.id { Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            Menu {
                if missing > 0 { Button { continuing = language.id } label: { Label(tr("Weiter übersetzen"), systemImage: "sparkles") } }
                if let url = model.file(language) {
                    ShareLink(item: url) { Label(tr("Als Datei teilen …"), systemImage: "square.and.arrow.up") }
                }
                Button(role: .destructive) { deleting = language } label: { Label(tr("Löschen"), systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis.circle").imageScale(.large)
            }
            .accessibilityLabel(tr("Mehr"))
        }
    }
}

/// Makes a language, or goes on with one: its name, then the way through the API or a chat.
struct LanguageMakerView: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject private var model = LanguageModel.shared
    @AppStorage(AppLanguage.key) private var choice = AppLanguage.system
    @State private var language: String?
    @State private var name = ""
    @State private var token: UUID?
    @State private var unconfirmed: String?

    init(language: String? = nil) { _language = State(initialValue: language) }

    private var current: OwnLanguage? { language.flatMap(model.language) }
    private var running: Bool { model.run != nil && model.run?.language == language }
    private var hasName: Bool { current != nil || !LanguageStore.cleanName(name).isEmpty }

    /// Languages to tap, named in the language of the app.
    private static let suggestions = ["fr", "es", "it", "pt", "nl", "pl", "cs", "sk", "hu", "sl", "hr", "sr", "ro", "bg", "tr", "el", "uk", "ru", "sv", "da", "nb", "fi", "ar", "he", "fa", "hi", "zh", "ja", "ko", "vi"]

    var body: some View {
        Form {
            if let current {
                progress(current)
            } else {
                Section {
                    TextField(tr("z. B. Türkisch, Spanisch oder Plattdeutsch"), text: $name)
                        .autocorrectionDisabled()
                    Menu(tr("Vorschläge")) {
                        ForEach(Self.suggestions, id: \.self) { code in
                            if let title = Locale(identifier: "de").localizedString(forLanguageCode: code) {
                                Button(AppLanguage.locale.localizedString(forLanguageCode: code) ?? title) { name = title }
                            }
                        }
                    }
                } header: {
                    Text(tr("In welche Sprache?"))
                } footer: {
                    Text(tr("Jede Sprache geht, die die KI kann, auch ein Dialekt. Arabisch und Hebräisch erscheinen richtig geschrieben, die Anordnung der App bleibt aber von links nach rechts."))
                }
            }
            if current.map({ !model.missing($0).isEmpty }) ?? true {
                if AIRoutes.current.offersAPI { api }
                if AIRoutes.current.offersChat { chat }
            }
        }
        .navigationTitle(current?.name ?? tr("Neue Sprache mit KI"))
        .navigationBarTitleDisplayMode(.inline)
        .settingsDone()
        .alert(tr("Antwort ohne Code übernehmen?"), isPresented: Binding(get: { unconfirmed != nil }, set: { if !$0 { unconfirmed = nil } })) {
            Button(tr("Übernehmen")) { if let text = unconfirmed { model.take(answer: text) } }
            Button(tr("Abbrechen"), role: .cancel) {}
        } message: {
            Text(tr("Der Text enthält den Code des zuletzt kopierten Prompts nicht – vielleicht die Antwort auf einen älteren."))
        }
        .onAppear {
            if language == nil, let run = model.run { language = run.language }
            token = ClipboardAnswer.attach(LanguageAI.clipboardKind) { model.take(answer: $0) }
        }
        .onDisappear { ClipboardAnswer.detach(LanguageAI.clipboardKind, token: token) }
    }

    @ViewBuilder private func progress(_ language: OwnLanguage) -> some View {
        let all = AppLanguage.pairs.count, missing = model.missing(language).count
        Section {
            if missing > 0 || running {
                ProgressView(value: Double(all - missing), total: Double(max(all, 1))) {
                    Text(tr("\(all - missing) von \(all) Texten"))
                }
            } else {
                Label(tr("Alle Texte sind übersetzt."), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
            if let note = model.notes[language.id] { Text(note).font(.footnote).foregroundStyle(.secondary) }
            if missing < all, choice != AppLanguage.ownPrefix + language.id {
                Button(tr("Diese Sprache verwenden")) { AppLanguage.choose(AppLanguage.ownPrefix + language.id) }
            }
        }
    }

    private var api: some View {
        Section {
            if running {
                HStack {
                    Text(tr("Claude übersetzt …"))
                    Spacer()
                    ProgressView()
                }
                Button(tr("Abbrechen"), role: .cancel) { model.cancel() }
            } else {
                Button { begin { model.translate($0) } } label: { Label(tr("Mit Claude übersetzen"), systemImage: "sparkles") }
                    .disabled(!hasName || model.run != nil)
                ClaudeChoicePicker(.translation)
            }
        } header: {
            Text(tr("Mit dem API-Key"))
        } footer: {
            Text(tr("Das dauert ein paar Minuten; lass PenPDF so lange offen. Abgerechnet wird über deinen API-Key: mit Haiku wenige Cent, mit Sonnet grob ein halber, mit Opus grob ein ganzer Dollar (Stand Dezember 2026). Gesendet werden nur die Texte der App und der Name der Sprache, nichts aus deinen Dokumenten."))
        }
    }

    private var chat: some View {
        let waiting = LanguageChatRequest.waiting().map { $0.language == language } ?? false
        let portions = current.map(model.portionsLeft) ?? LanguageAI.portions(AppLanguage.pairs, size: LanguageAI.chatPortion).count
        return Section {
            Button { begin { model.copyPortion($0) } } label: {
                Label(waiting ? tr("Portion noch einmal kopieren") : portions == 1 ? tr("Letzte Portion kopieren") : tr("Nächste Portion kopieren (noch \(portions))"),
                      systemImage: "doc.on.doc")
            }
            .disabled(!hasName || model.run != nil)
            if waiting {
                PasteButton(payloadType: String.self) { strings in
                    let text = strings.joined(separator: "\n")
                    Task { @MainActor in
                        if ClipboardAnswer.needsConfirmation(text, kind: LanguageAI.clipboardKind) { unconfirmed = text } else { model.take(answer: text) }
                    }
                }
            }
        } header: {
            Text(tr("Ohne API: über einen Chat"))
        } footer: {
            Text(tr("Die Portion in einen Chat mit einer KI einfügen, die Antwort kopieren und hierher zurückkommen – sie wird von selbst übernommen, sonst mit „Einsetzen“. Danach die nächste Portion, am besten im selben Chat."))
        }
    }

    /// The language is created with the first step, not with typing its name.
    private func begin(_ step: (String) -> Void) {
        if language == nil { language = model.start(name)?.id }
        if let language { step(language) }
    }
}

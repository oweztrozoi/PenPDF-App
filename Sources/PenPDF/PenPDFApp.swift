import SwiftUI

@main
struct PenPDFApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var phase
    /// "Akzentfarbe": the tint of the whole app, live.
    @AppStorage(AccentTint.key) private var accent = ""
    /// "Sprache": every view hears of a change through its environment (LanguageSettings.swift).
    @ObservedObject private var language = LanguageModel.shared

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(model)
                .environmentObject(model.library)
                .tint(AccentTint.color(accent))
                .environment(\.locale, AppLanguage.viewLocale)
                .onChange(of: accent, initial: true) { _, value in
                    AccentTint.applyToWindows(value)
                    // "App-Symbol" › "An Akzentfarbe anpassen" (AppIconSettings.swift).
                    let defaults = UserDefaults.standard
                    AppIconChoice.apply(chosen: defaults.string(forKey: AppIconChoice.key),
                                        follows: defaults.bool(forKey: AppIconChoice.followKey), accent: value)
                }
                // The timers speak up in the library, too; the reader shows them on its own.
                .overlay { TimerOverlay(timer: .shared, noticesAtTop: false).readerChrome() }
                .environment(\.appLanguage, language.stamp)
                // A PDF handed over by another app ("Öffnen mit", "Teilen") or opened from the Files app.
                .onOpenURL { url in model.openIncoming(url) }
                .onAppear { registerClipboardAnswers() }
                .onChange(of: phase) { _, new in
                    switch new {
                    case .active:
                        // What lay in the trash for 30 days goes (the app may stay in memory for days).
                        if !model.library.purgeExpired().isEmpty { model.scheduleMirror() }
                        model.startTimer()
                        ExamTimer.shared.check()
                        Task { await model.syncAll() }
                        // A chat's answer awaited in the clipboard (ClipboardAnswer.swift).
                        ClipboardWatcher.check()
                    case .inactive:
                        // The ink is rendered on the GPU, which the system forbids in the background.
                        // So the upload starts while the app is still on its way out.
                        model.syncInBackground()
                    case .background:
                        model.stopTimer()
                        model.library.saveNow()
                    default:
                        break
                    }
                }
        }
    }
}

extension PenPDFApp {
    /// What the clipboard's answers open when their sheet is closed: as after "Einsetzen" there.
    @MainActor
    private func registerClipboardAnswers() {
        let model = self.model
        // The correction's answers: to the reader of the waiting request's document, or kept until it opens.
        CorrectionClipboard.register()
        ClipboardAnswer.register("sorting") { text in
            guard let asked = model.pasteSnapshot,
                  case let .success(proposal) = LibrarySorting.read(text, snapshot: asked, tolerant: true) else { return false }
            ClipboardWatcher.present { close in
                NavigationStack {
                    SortingProposalView(proposal: proposal) { moves in
                        model.applySorting(moves)
                        close()
                    } discard: {
                        close()
                    }
                    .navigationTitle(tr("Sortieren per Copy-and-paste"))
                    .navigationBarTitleDisplayMode(.inline)
                }
            }
            return true
        }
        ClipboardAnswer.register("template") { text in
            guard case .success = TemplateSpec.parse(text: text) else { return false }
            ClipboardWatcher.present { close in TemplateMakerView(bases: [], use: { _ in }, answer: text, close: close) }
            return true
        }
        ClipboardAnswer.register(LanguageAI.clipboardKind) { text in LanguageModel.shared.take(answer: text) }
        ClipboardAnswer.register("sticker") { text in
            guard let svg = StickerSVG.extract(from: text), StickerImport.svgPNG(svg) != nil else { return false }
            ClipboardWatcher.present { close in StickerMakerView(answer: text, close: close) }
            return true
        }
    }
}

extension Date {
    /// "vor 3 Min." and the like.
    var relativeText: String {
        let f = RelativeDateTimeFormatter()
        f.locale = AppLanguage.locale
        f.unitsStyle = .short
        if abs(timeIntervalSinceNow) < 5 { return tr("gerade eben") }
        return f.localizedString(for: self, relativeTo: Date())
    }
}

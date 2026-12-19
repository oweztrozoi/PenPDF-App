import SwiftUI

//  The settings: a short list of topics, each with a line of what is set there now (SettingsSummary.swift), and a
//  page per topic with the sections that belong to it. Shown as a sheet from the library and from the reader;
//  "Fertig" closes the whole sheet from every page. The values live where they always did (UserDefaults under the
//  same keys, mirrored into penpdf-config.json by ConfigStore).

/// Closes the settings sheet from any page of it: a page's own `dismiss` would only go back one step.
private struct CloseSettingsKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    fileprivate var closeSettings: () -> Void {
        get { self[CloseSettingsKey.self] }
        set { self[CloseSettingsKey.self] = newValue }
    }
}

private struct SettingsDone: ViewModifier {
    @Environment(\.appLanguage) private var appLanguage
    @Environment(\.closeSettings) private var close

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .confirmationAction) { Button(tr("Fertig")) { close() } }
        }
    }
}

extension View {
    /// "Fertig", closing the settings, on a page inside them.
    func settingsDone() -> some View { modifier(SettingsDone()) }

    /// A page of the settings: its title, and "Fertig".
    fileprivate func settingsPage(_ title: String) -> some View {
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .settingsDone()
    }
}

struct SettingsView: View {
    @Environment(\.appLanguage) private var appLanguage
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var language = LanguageModel.shared
    // Read for the lines under the topics; the pages change them.
    @AppStorage(ConfigStore.Key.twoFingerTap) private var twoFingerTap = "undo"
    @AppStorage(ConfigStore.Key.threeFingerTap) private var threeFingerTap = "redo"
    @AppStorage(ConfigStore.Key.palmRejection) private var palmRejection = true
    @AppStorage(PaperTint.key) private var paperTint = 0.0
    @AppStorage(ReaderBackground.Key.kind) private var background = ReaderBackground.Kind.black.rawValue
    @AppStorage(ConfigStore.Key.chromeTint) private var chromeTint = ""
    @AppStorage(ConfigStore.Key.screenshotTarget) private var screenshotTarget = "both"
    @AppStorage(ConfigStore.Key.screenshotCrop) private var screenshotCrop = "screen"
    @AppStorage(ConfigStore.Key.transcription) private var transcription = true
    @AppStorage(ConfigStore.Key.reviewModel) private var reviewModel = ClaudeUse.review.defaults.model
    @AppStorage(ConfigStore.Key.reviewEffort) private var reviewEffort = ClaudeUse.review.defaults.effort ?? ""
    @AppStorage(ConfigStore.Key.transcriptionModel) private var transcriptionModel = ClaudeUse.transcription.defaults.model
    @AppStorage(ConfigStore.Key.transcriptionEffort) private var transcriptionEffort = ClaudeUse.transcription.defaults.effort ?? ""
    @AppStorage(TimerSettings.Key.display) private var timerDisplay = TimerSettings.Display.ring.rawValue
    @AppStorage(TimerSettings.Key.work) private var work = 25
    @AppStorage(TimerSettings.Key.shortBreak) private var shortBreak = 5
    @AppStorage(TimerSettings.Key.longBreak) private var longBreak = 15
    /// Looked up again whenever the list shows (the key lives in the Keychain, not in UserDefaults).
    @State private var hasClaudeKey = ClaudeKey.load() != nil

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row(.account, summary: SettingsSummary.account(signedIn: model.signedIn, email: model.email, lastSync: model.lastSync?.relativeText))
                }
                Section {
                    row(.writing, summary: SettingsSummary.writing(twoFingers: twoFingerTap, threeFingers: threeFingerTap, palmRejection: palmRejection))
                    row(.look, summary: SettingsSummary.look(paperTint: paperTint, background: ReaderBackground.kind(from: background), chromeTint: chromeTint))
                    row(.screenshot, summary: SettingsSummary.screenshot(target: screenshotTarget, crop: screenshotCrop))
                    row(.claude, summary: SettingsSummary.claude(
                        hasKey: hasClaudeKey, review: ClaudeUse.review.valid(model: reviewModel, effort: reviewEffort),
                        transcription: transcription ? ClaudeUse.transcription.valid(model: transcriptionModel, effort: transcriptionEffort) : nil))
                    row(.timer, summary: SettingsSummary.timer(display: TimerSettings.Display(rawValue: timerDisplay) ?? .ring, work: work,
                                                               shortBreak: shortBreak, longBreak: longBreak))
                }
                Section {
                    row(.language, summary: AppLanguage.active.ownName)
                    row(.storage, summary: SettingsSummary.storage(documents: library.docs.count, trash: library.trash.count,
                                                                   driveProblem: model.signedIn && model.driveTree.state.lastError != nil))
                    row(.about, summary: tr("Version \(Config.appVersion) · Tipps"))
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(tr("Einstellungen"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(tr("Fertig")) { dismiss() } }
            }
            // A page is built only when it is opened.
            .navigationDestination(for: SettingsTopic.self) { topic in
                switch topic {
                case .account: AccountSettings()
                case .writing: WritingSettings()
                case .look: LookSettings()
                case .screenshot: ScreenshotSettings()
                case .claude: ClaudeSettings()
                case .timer: Form { TimerSettingsSection() }.settingsPage(SettingsTopic.timer.title)
                case .language: LanguageSettings().settingsPage(SettingsTopic.language.title)
                case .storage: StorageSettings()
                case .about: AboutSettings()
                }
            }
            .onAppear { hasClaudeKey = ClaudeKey.load() != nil }
        }
        // `dismiss` here is the sheet's: the pages close it through this.
        .environment(\.closeSettings, { dismiss() })
    }

    private func row(_ topic: SettingsTopic, summary: String) -> some View {
        NavigationLink(value: topic) {
            HStack(spacing: 14) {
                Image(systemName: topic.icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(topic.color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(topic.title)
                    Text(summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
        }
    }
}

/// The topics of the settings, each a page of its own.
private enum SettingsTopic: Hashable {
    case account, writing, look, screenshot, claude, timer, language, storage, about

    var title: String {
        switch self {
        case .account: return tr("Konto & Sync")
        case .writing: return tr("Schreiben & Gesten")
        case .look: return tr("Darstellung")
        case .screenshot: return tr("Screenshot")
        case .claude: return "Claude"
        case .timer: return tr("Prüfungsmodus & Pomodoro")
        // With the English word beside it: found again from a language one cannot read.
        case .language: return AppLanguage.active.id == AppLanguage.english ? "Language" : "\(tr("Sprache")) (Language)"
        case .storage: return tr("Ablage")
        case .about: return tr("Über PenPDF")
        }
    }

    var icon: String {
        switch self {
        case .account: return "person.crop.circle.fill"
        case .writing: return "hand.draw.fill"
        case .look: return "paintpalette.fill"
        case .screenshot: return "camera.viewfinder"
        case .claude: return "sparkles"
        case .timer: return "timer"
        case .language: return "globe"
        case .storage: return "archivebox.fill"
        case .about: return "info.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .account: return .blue
        case .writing: return .orange
        case .look: return .purple
        case .screenshot: return .teal
        case .claude: return Color(red: 0.85, green: 0.47, blue: 0.34)
        case .timer: return .red
        case .language: return .green
        case .storage: return .brown
        case .about: return .gray
        }
    }
}

// MARK: Pages

/// The Google account, the sync, the configuration file in Drive, and the client ID where the app has none built in.
private struct AccountSettings: View {
    @Environment(\.appLanguage) private var appLanguage
    @EnvironmentObject private var model: AppModel
    @Environment(\.closeSettings) private var close
    @AppStorage("copyLinkOnSync") private var copyLinkOnSync = false
    @State private var clientID = ""
    @State private var busy = false

    var body: some View {
        Form {
            Section(tr("Google Drive")) {
                if model.signedIn {
                    LabeledContent(tr("Angemeldet"), value: model.email ?? tr("Google-Konto"))
                    Button(tr("Abmelden"), role: .destructive) { Task { await model.signOut() } }
                } else {
                    Button {
                        busy = true
                        Task {
                            await model.signIn()
                            busy = false
                            if model.signedIn { close() }
                        }
                    } label: {
                        HStack {
                            Text(tr("Bei Google anmelden"))
                            if busy { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(!model.hasClientID || busy)
                }
                if let error = model.syncError {
                    Text(error).font(.footnote).foregroundStyle(.orange)
                }
            }
            Section {
                LabeledContent(tr("Automatisch"), value: tr("alle \(Int(Config.syncInterval / 60)) Minuten"))
                LabeledContent(tr("Zuletzt"), value: model.lastSync?.relativeText ?? tr("noch nie"))
                Button(tr("Jetzt synchronisieren")) { Task { await model.syncAll(discover: true) } }
                    .disabled(!model.signedIn || model.syncing)
                Toggle(tr("Beim Sync im Dokument Drive-Link kopieren"), isOn: $copyLinkOnSync)
            } header: {
                Text(tr("Sync"))
            } footer: {
                Text(tr("Sobald du in ein PDF geschrieben hast, wird eine Kopie mit deinen Notizen als „Name (Notizen).pdf“ in den Drive-Ordner „PenPDF“ hochgeladen, dort in denselben Ordner wie in der Bibliothek, und danach laufend aktualisiert. Das Original bleibt unverändert, wo es ist."))
            }
            Section {
                LabeledContent(tr("Datei"), value: "PenPDF › penpdf-config.json")
            } header: {
                Text(tr("Einstellungen in Drive"))
            } footer: {
                Text(tr("Einstellungen und App-Stand liegen als „penpdf-config.json“ im Drive-Ordner „PenPDF“, damit sie eine Neuinstallation überstehen: Nach der Anmeldung holt die App sie von dort zurück, die Dokumente samt hochgeladener Notizen. Passwörter, Anmeldedaten und der Claude API-Key stehen nicht darin."))
            }
            if Config.googleClientID.isEmpty {
                Section {
                    TextField("…apps.googleusercontent.com", text: $clientID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { model.setClientID(clientID) }
                    Button(tr("Übernehmen")) { model.setClientID(clientID) }
                } header: {
                    Text(tr("OAuth-Client-ID"))
                } footer: {
                    Text(tr("Client-ID vom Typ „iOS“ aus der Google Cloud Console."))
                }
            }
        }
        .settingsPage(SettingsTopic.account.title)
        .onAppear { clientID = model.clientID }
    }
}

/// The gestures in the reader and the hand at the pen.
private struct WritingSettings: View {
    @Environment(\.appLanguage) private var appLanguage
    @AppStorage(ConfigStore.Key.twoFingerTap) private var twoFingerTap = "undo"
    @AppStorage(ConfigStore.Key.threeFingerTap) private var threeFingerTap = "redo"
    @AppStorage(ConfigStore.Key.palmRejection) private var palmRejection = true
    @AppStorage("palmDiagnostics") private var palmDiagnostics = false
    @AppStorage(ConfigStore.Key.scribbleErase) private var scribbleErase = true
    @AppStorage(ConfigStore.Key.maxZoomOut) private var maxZoomOut = ReaderZoomOut.standard
    @AppStorage(ConfigStore.Key.freeMove) private var freeMove = false
    @AppStorage(ReaderViewMode.key) private var readerView = ReaderViewMode.scroll.rawValue

    var body: some View {
        Form {
            Section {
                Picker(tr("2× tippen mit zwei Fingern"), selection: $twoFingerTap) {
                    ForEach(SettingsSummary.tapActions, id: \.id) { Text($0.name).tag($0.id) }
                }
                Picker(tr("2× tippen mit drei Fingern"), selection: $threeFingerTap) {
                    ForEach(SettingsSummary.tapActions, id: \.id) { Text($0.name).tag($0.id) }
                }
            } header: {
                Text(tr("Gesten im Dokument"))
            } footer: {
                Text(tr("Mit dem Finger zeichnen, die Stiftleiste und Apples Stiftleiste schaltest du im Dokument über „…“."))
            }
            Section {
                Picker(tr("Weitestes Herauszoomen"), selection: $maxZoomOut) {
                    ForEach(ReaderZoomOut.choices, id: \.self) { pages in
                        Text(pages == 1 ? tr("1 Seite") : tr("\(pages) Seiten")).tag(pages)
                    }
                }
                Toggle(tr("Frei bewegen"), isOn: $freeMove)
                Picker(tr("Ansicht"), selection: $readerView) {
                    ForEach(ReaderViewMode.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
            } header: {
                Text(tr("Bewegen im Dokument"))
            } footer: {
                Text(tr("Weitestes Herauszoomen: So viele Seiten passen beim kleinsten Zoom übereinander auf den Bildschirm; sie bleiben in einer Spalte. 1 Seite ist wie bisher. Frei bewegen: Das Dokument lässt sich auch schräg und seitlich schieben, herausgezoomt so weit, dass es die Bildschirmmitte nie verlässt. Ansicht: wie Dokumente sich öffnen – Scrollen (die Seiten untereinander) oder Buch (eine Seite ganz auf dem Bildschirm, mit dem Finger seitlich wischen oder am Rand tippen blättert um, der Stift schreibt nur). Im Dokument unter „…“ für jedes Dokument einzeln umschaltbar."))
            }
            Section {
                Toggle(tr("Kritzeln zum Löschen"), isOn: $scribbleErase)
                ScribblePenSettingsRows(scribbleErase: scribbleErase)
            } footer: {
                Text(tr("Schnell über Geschriebenes hin- und herkritzeln löscht es. Mit Stift, Füller, Fineliner und Bleistift, nicht mit dem Marker. Rückgängig holt es in einem Schritt zurück und nimmt danach das zuvor Geschriebene weiter Strich für Strich zurück; was davor radiert oder mit dem Lasso verändert wurde, lässt sich danach nicht mehr zurücknehmen."))
            }
            Section {
                Toggle(tr("Handballen ignorieren"), isOn: $palmRejection)
                Toggle(tr("Handballen-Diagnose anzeigen"), isOn: $palmDiagnostics)
            } header: {
                Text(tr("Handballen"))
            } footer: {
                Text(tr("Handballen und Handkante verschieben das Dokument nicht. Solange der Stift aufliegt, beginnt kein Scrollen oder Zoomen; setzt er auf, hält ein gleitendes Dokument an. Liegt der Stift nicht auf, scrollt ein Finger immer – auch mit dem Stift in derselben Hand und gleich nach einem Strich. Hat die Hand das Dokument beim Aufsetzen verschoben, springt es zurück. Die Diagnose zeigt, wie groß die letzten Berührungen waren und welche Regel entschied."))
            }
        }
        .settingsPage(SettingsTopic.writing.title)
    }
}

/// The paper, what lies around it, and the floating bars in the reader.
private struct LookSettings: View {
    @Environment(\.appLanguage) private var appLanguage
    @AppStorage(ConfigStore.Key.chromeTint) private var chromeTint = ""
    @AppStorage(AccentTint.key) private var accent = ""
    @AppStorage(PenBarPlacement.key) private var penBar = PenBarPlacement.floating.rawValue

    var body: some View {
        Form {
            PaperTintSection()
            DarkPaperSection()
            ReaderBackgroundSection()
            StickerSizeSection()
            Section {
                ColorPicker(tr("Farbe der Leisten"), selection: Binding(
                    get: { ChromeTint.picked(chromeTint) ?? .black },
                    set: { chromeTint = ChromeTint.hex($0, alpha: true) }), supportsOpacity: true)
                if !chromeTint.isEmpty {
                    Button(tr("Farbe zurücksetzen")) { chromeTint = "" }
                }
            } header: {
                Text(tr("Leisten"))
            } footer: {
                Text(tr("Färbt den Hintergrund der schwebenden Leisten im Dokument. Mit dem Regler „Deckkraft“ im Farbwähler werden sie durchsichtiger. Symbole und Schrift bleiben weiß, dunkle Farben lesen sich deshalb am besten."))
            }
            Section {
                Picker(tr("Stiftleiste"), selection: $penBar) {
                    ForEach(PenBarPlacement.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                NavigationLink(tr("Leisten anpassen")) { ReaderBarCustomizeView(inSettings: true).settingsDone() }
            } header: {
                Text(tr("Leisten im Dokument"))
            } footer: {
                Text(tr("Die Stiftleiste frei verschiebbar, fest an einer Kante oder mit den anderen beiden Leisten zu einer großen oben oder unten verschmolzen. „Leisten anpassen“: was in der Leiste liegt, was im Mehr-Menü, was ausgeblendet ist, und welcher Knopf der Hauptknopf ist."))
            }
            Section {
                ColorPicker(tr("Akzentfarbe"), selection: Binding(
                    get: { AccentTint.color(accent) ?? .blue },
                    set: { accent = AccentTint.valid(ChromeTint.hex($0)) }), supportsOpacity: false)
                if !accent.isEmpty {
                    Button(tr("Zurücksetzen")) { accent = "" }
                }
            } header: {
                Text(tr("Akzentfarbe"))
            } footer: {
                Text(tr("Die Farbe von Knöpfen, Häkchen und Markierungen in der ganzen App; zurückgesetzt das Blau des Systems."))
            }
            AppIconSection()
        }
        .settingsPage(SettingsTopic.look.title)
    }
}

private struct ScreenshotSettings: View {
    @Environment(\.appLanguage) private var appLanguage
    @AppStorage(ConfigStore.Key.screenshotTarget) private var screenshotTarget = "both"
    @AppStorage(ConfigStore.Key.screenshotCrop) private var screenshotCrop = "screen"

    var body: some View {
        Form {
            Section {
                Picker(tr("Screenshot-Ziel"), selection: $screenshotTarget) {
                    Text(tr("Zwischenablage")).tag("clipboard")
                    Text(tr("Google Drive")).tag("drive")
                    Text(tr("Beides")).tag("both")
                }
                Picker(tr("Screenshot-Ausschnitt"), selection: $screenshotCrop) {
                    Text(tr("Bildschirm")).tag("screen")
                    Text(tr("Handschrift")).tag("handwriting")
                    Text(tr("Ganze Seite")).tag("page")
                }
                .disabled(screenshotTarget == "clipboard")
            } footer: {
                Text(tr("Zwischenablage: der sichtbare Ausschnitt, wie bisher. Google Drive: je nach Ausschnitt das, was gerade auf dem Bildschirm zu sehen ist, der beschriebene Teil der aktuellen Seite oder die ganze Seite, als „PenPDF/_aktuell/aktuell.png“ (ist ein Seitenausschnitt höher als breit, zusätzlich „aktuell_1.png“ und „aktuell_2.png“), daneben „aktuell.txt“ mit Dokument, Seite und Ausschnitt. Das ist immer der neueste Screenshot. Die letzten 10 bleiben zusätzlich in „_aktuell/verlauf“ liegen, der älteste wird jeweils gelöscht."))
            }
        }
        .settingsPage(SettingsTopic.screenshot.title)
    }
}

/// The API key, and model and strength of the review, the transcription and the sorting.
private struct ClaudeSettings: View {
    @Environment(\.appLanguage) private var appLanguage
    @AppStorage(ConfigStore.Key.transcription) private var transcription = true
    @AppStorage(ConfigStore.Key.autoSort) private var autoSort = true
    @AppStorage(CorrectionAnswerMode.key) private var correctionAnswer = CorrectionAnswerMode.both.rawValue
    @AppStorage(ClipboardAnswer.autoKey) private var clipboardAuto = true
    /// "Chat-Anfragen" (ChatRequestStyle), read through the old switch of the 1.1.1 test builds.
    @State private var chatRequests = ChatRequestStyle.current()
    @AppStorage(AIRoutes.key) private var aiRoutes = AIRoutes.both.rawValue
    @State private var claudeKey = ""
    @State private var hasClaudeKey = ClaudeKey.load() != nil
    @State private var keyTest: String?
    @State private var testingKey = false

    var body: some View {
        Form {
            Section {
                if hasClaudeKey {
                    LabeledContent(tr("API-Key"), value: ClaudeKey.usesFallbackFile ? tr("gespeichert (geschützte Datei)") : tr("gespeichert (Schlüsselbund)"))
                } else {
                    SecureField("sk-ant-…", text: $claudeKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(saveClaudeKey)
                    Button(tr("Sichern"), action: saveClaudeKey)
                        .disabled(claudeKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Button(action: testClaudeKey) {
                    HStack {
                        Text(tr("Testen"))
                        if testingKey { Spacer(); ProgressView() }
                    }
                }
                .disabled(testingKey || (!hasClaudeKey && claudeKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                if let keyTest {
                    Text(keyTest).font(.footnote).foregroundStyle(keyTest == "Key funktioniert" ? .green : .orange)
                }
                if hasClaudeKey {
                    Button(tr("API-Key entfernen"), role: .destructive) {
                        ClaudeKey.clear()
                        hasClaudeKey = false
                        keyTest = nil
                    }
                }
            } header: {
                Text(tr("Claude API-Key"))
            } footer: {
                Text(tr("Der Key bleibt auf diesem iPad, im Schlüsselbund. Er steht in keiner Datei in Drive und muss nach einer Neuinstallation neu eingegeben werden. Gebraucht wird er für die Transkription, für das Review mit dem Funkel-Knopf und fürs Sortieren der Bibliothek; für das Review gelten Review-Modell und Review-Stärke (voreingestellt Opus 5.5, hoch)."))
            }
            Section {
                ClaudeChoicePicker(.review)
                Picker(tr("Antwort der KI"), selection: $correctionAnswer) {
                    ForEach(CorrectionAnswerMode.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
            } header: {
                Text(tr("Review"))
            }
            Section {
                ClaudeChoicePicker(.template)
            } header: {
                Text(tr("Vorlagen"))
            } footer: {
                Text(tr("Für „Vorlage mit KI erstellen“ (Bibliothek › „+“ › „Vorlagen …“). Gesendet wird nur die Beschreibung der Seite, nichts aus Dokumenten; „niedrig“ reicht meist."))
            }
            Section {
                ClaudeChoicePicker(.sticker)
            } header: {
                Text(tr("Sticker"))
            } footer: {
                Text(tr("Für „Sticker mit KI erstellen“ (im Dokument „…“ › „Sticker …“ › ✨). Gesendet wird nur die Beschreibung des Stickers und des SVG-Formats; Haiku auf „niedrig“ reicht für einfache Motive und kostet am wenigsten."))
            }
            Section {
                Toggle(tr("Transkription"), isOn: $transcription)
                ClaudeChoicePicker(.transcription).disabled(!transcription)
            } header: {
                Text(tr("Transkription"))
            } footer: {
                Text(tr("Beim Screenshot nach Drive schreibt Claude die Handschrift wortgetreu ab, Fehler eingeschlossen. Der Text liegt als „aktuell.md“ neben dem Bild. Das braucht den Claude API-Key und wird darüber abgerechnet. Mehr Stärke heißt gründlicher, aber langsamer und teurer; zum Abschreiben reicht „niedrig“."))
            }
            Section {
                Toggle(tr("Neue PDFs automatisch einsortieren"), isOn: $autoSort)
                ClaudeChoicePicker(.sorting)
            } header: {
                Text(tr("Sortieren"))
            } footer: {
                Text(tr("„Mit KI sortieren“ im Sortieren-Menü der Bibliothek schlägt für alle Dokumente Ordner vor; du siehst den Vorschlag, bevor etwas verschoben wird. Modell und Stärke oben gelten dafür. Neue PDFs ordnet Claude gleich beim Import ein, immer mit Haiku 5.5 auf „niedrig“ (am günstigsten), viele auf einmal in einer Anfrage, höchstens eine neue Ordnerebene je Dokument – ohne Key, ohne Netz oder bei einem Fehler bleiben sie still, wo sie hinkommen. Gesendet werden nur Dateinamen, Ordnernamen und der Anfang der ersten Seite, E-Mail-Adressen, Links und lange IDs vorher entfernt; ohne Key geht „Sortieren per Copy-and-paste“ über einen Claude-Chat."))
            }
            Section {
                Picker(tr("KI-Wege"), selection: $aiRoutes) {
                    ForEach(AIRoutes.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
            } header: {
                Text(tr("Wege zur KI"))
            } footer: {
                Text(tr("Wer nur einen Weg nutzt, blendet den anderen aus: „Nur Claude-API“ nimmt die Copy-and-paste-Einträge aus Review, Korrektur und Vorlagen, „Nur Copy-and-paste“ die über den API-Key; wo dann nur noch einer bleibt, löst der Knopf ihn gleich aus. Gespeichertes (Key, Anfragen, Antworten) bleibt, und eine schon kopierte Anfrage lässt sich weiter einsetzen."))
            }
            Section {
                Toggle(tr("Antworten aus der Zwischenablage automatisch übernehmen"), isOn: $clipboardAuto)
            } header: {
                Text(tr("Über einen Chat"))
            } footer: {
                Text(tr("Kopierte Anfragen (Sortieren, Vorlagen, Sticker) enden mit einer Zeile „PenPDF-Code“ und sechs Ziffern. Wechselst du mit der kopierten Antwort zurück, übernimmt die App sie von selbst, wenn sie diesen Code enthält. Die Zwischenablage wird nur gelesen, solange eine Antwort erwartet wird (höchstens 24 Stunden), und jeder Inhalt nur einmal; iPadOS zeigt dabei „eingefügt aus …“ oder fragt, je nach Einstellung."))
            }
            Section {
                Picker(tr("Chat-Anfragen"), selection: $chatRequests) {
                    ForEach(ChatRequestStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .onChange(of: chatRequests) { _, value in UserDefaults.standard.set(value.rawValue, forKey: ChatRequestStyle.key) }
            } footer: {
                switch chatRequests {
                case .full:
                    Text(tr("Jede kopierte Korrektur-Anfrage enthält alles: Regeln, Antwortformat und was frühere Antworten gefunden haben. Stellst du alle Anfragen eines Dokuments im selben Chat, kennt der Chat seine Antworten schon – dann reicht „Ohne frühere Antworten“. Über den API-Key geht immer alles mit, die API erinnert sich an nichts."))
                case .noHistory:
                    Text(tr("Für alle Anfragen eines Dokuments im selben Chat: Neue Korrektur und Nachkontrolle nennen nur noch die Aufgaben und die Nummern der Befunde statt der früheren Texte, der Chat kennt sie schon. Über den API-Key geht immer alles mit, die API erinnert sich an nichts."))
                case .short:
                    Text(tr("Wie „Ohne frühere Antworten“, und ab der zweiten Anfrage eines Dokuments fehlt auch die lange Formatbeschreibung; die erste Anfrage (und jede nach einer unlesbaren Antwort) ist vollständig. Achtung: Nach einem langen Gespräch oder in einem neuen Chat hält sich der Chat womöglich nicht mehr ans Format – dann kann PenPDF die Antwort nicht lesen und bietet an, die vollständige Anfrage zu kopieren. Über den API-Key geht immer alles mit."))
                }
            }
        }
        .settingsPage(SettingsTopic.claude.title)
    }

    private func saveClaudeKey() {
        ClaudeKey.save(claudeKey)
        claudeKey = ""
        hasClaudeKey = ClaudeKey.load() != nil
    }

    /// A small request with the stored key, or with the one just typed (which is then stored), to the
    /// transcription's model as this version sends it.
    private func testClaudeKey() {
        if !hasClaudeKey { saveClaudeKey() }
        guard let key = ClaudeKey.load() else {
            keyTest = tr("Der Key konnte nicht gespeichert werden.")
            return
        }
        testingKey = true
        keyTest = nil
        let model = ClaudeUse.transcription.current.model
        Task {
            let failure = await Transcription.test(key: key, model: model)
            testingKey = false
            keyTest = failure.map { $0.message } ?? tr("Key funktioniert")
        }
    }
}

/// The trash, the storage on the iPad, a word on the Files app, and what the app keeps in Drive.
private struct StorageSettings: View {
    @Environment(\.appLanguage) private var appLanguage
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @AppStorage(ConfigStore.Key.driveOriginalCopies) private var ownCopies = false
    @AppStorage(ConfigStore.Key.copiesOverCellular) private var overCellular = false
    @State private var usage: Library.DriveUsage?
    @State private var recoveryResult: String?
    @Environment(\.closeSettings) private var close

    /// "4 von 4 gesichert": this iPad's packs that lie in Drive as they are here (StickerCloud.swift).
    private var stickerStatus: String {
        let packs = StickerStore.shared.packs()
        return tr("\(StickerCloud.saved(StickerCloud.load(), packs: packs)) von \(packs.count) gesichert")
    }

    var body: some View {
        Form {
            Section {
                NavigationLink(tr("Papierkorb (\(library.trash.count))")) { TrashView().settingsDone() }
                NavigationLink(tr("Speicher und Aufräumen")) { StorageView().settingsDone() }
                NavigationLink(tr("Selbsttest")) { SelfTestView(closeSettings: close).settingsDone() }
            } footer: {
                Text(tr("Gelöschte Dokumente bleiben 30 Tage im Papierkorb. In der Dateien-App liegen deine Dokumente als Kopie unter „Auf meinem iPad › PenPDF“, in den Ordnern der Bibliothek; was du dort änderst, kommt in PenPDF nicht an, und PDFs, die du dort ablegst, werden nicht importiert."))
            }
            Section {
                LabeledContent(tr("Im Ordner „PenPDF“"), value: usage.map(Self.describe) ?? "…")
                Toggle(tr("Eigene Kopie der Originale in Drive anlegen"), isOn: $ownCopies)
                if ownCopies {
                    LabeledContent(tr("Kopien der Originale"), value: usage.map(Self.copies) ?? "…")
                    Toggle(tr("Kopien auch über Mobilfunk"), isOn: $overCellular)
                }
                if ownCopies, let pause = model.driveTree.state.copiesPaused {
                    Text(pause.text).font(.footnote).foregroundStyle(.orange)
                }
                LabeledContent(tr("Ordner abgeglichen"), value: treeStatus)
                LabeledContent(tr("Stickerpakete in Drive"), value: stickerStatus)
                if let note = model.driveTree.state.rootNote {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
                if let error = model.driveTree.state.lastError {
                    Text(error).font(.footnote).foregroundStyle(.orange)
                }
                Button(tr("In Google Drive nach fehlenden Dokumenten suchen")) {
                    Task {
                        let restored = await model.discoverFromDrive(force: true)
                        recoveryResult = restored.map { $0 == 0 ? tr("Keine fehlenden Dokumente gefunden.") : $0 == 1 ? tr("1 Dokument wiederhergestellt.") : tr("\($0) Dokumente wiederhergestellt.") }
                            ?? tr("Google Drive war nicht erreichbar.")
                    }
                }
                .disabled(!model.signedIn || model.recoveryRunning)
                if model.recoveryRunning {
                    Text(tr("Sucht …")).font(.footnote).foregroundStyle(.secondary)
                } else if let recoveryResult {
                    Text(recoveryResult).font(.footnote).foregroundStyle(.secondary)
                }
                NavigationLink(tr("Doppelte Dateien in PenPDF (Drive) (\(model.recovery.state.groups.count))")) { DuplicateFilesView().settingsDone() }
                Button(tr("Drive-Ordner jetzt abgleichen")) {
                    Task {
                        await model.syncDriveTree(copies: true, check: true)
                        usage = await library.driveUsage(ownCopies: ownCopies)
                    }
                }
                .disabled(!model.signedIn || model.treeRunning)
            } header: {
                Text(tr("Google Drive"))
            } footer: {
                Text(tr("Im Drive-Ordner „PenPDF“ legt die App dieselben Ordner an wie in der Bibliothek und sortiert ihre eigenen Dateien hinein: die Notizen-Kopien, eingefügte PDFs und – nur wenn der Schalter an ist – eine eigene Kopie jedes Originals, ein paar bei jedem Sync, über WLAN (über Mobilfunk nur mit dem Schalter darunter) und nur, solange in deinem Google-Speicher danach mindestens 1 GB bzw. ein Zehntel frei bleibt – für die Notizen. Mit ihr lässt sich ein Dokument auch dann wiederherstellen, wenn das Original in Drive verschwindet. Deine Originale außerhalb von „PenPDF“ werden nie verschoben, umbenannt oder gelöscht. Was du in Drive selbst mit den Dateien der App machst – verschieben, in den Papierkorb legen, löschen –, lässt die App so; einen Ordner, den du dort löschst, legt sie erst wieder an, wenn eine neue Datei hinein muss. Ist der Schalter aus, kommen keine neuen Kopien dazu und die vorhandenen bleiben, wo sie sind. Fehlt der Bibliothek ein Dokument, dessen Dateien die App in „PenPDF“ abgelegt hat, holt sie es zurück – bei der Anmeldung, bei „Jetzt synchronisieren“, beim Herunterziehen der Bibliothek und sonst höchstens einmal am Tag."))
            }
        }
        .settingsPage(SettingsTopic.storage.title)
        .task(id: ownCopies) { usage = await library.driveUsage(ownCopies: ownCopies) }
    }

    /// "12 von 87, noch ca. 3,4 GB": the copies made, of all there will be, and what the rest will take in Drive.
    private static func copies(_ usage: Library.DriveUsage) -> String {
        let all = usage.copies + usage.pending
        guard usage.pending > 0 else { return all == 0 ? tr("keine") : tr("alle \(all) angelegt") }
        let rest = ByteCountFormatter.string(fromByteCount: usage.pendingBytes, countStyle: .file)
        return tr("\(usage.copies) von \(all), noch ca. \(rest)")
    }

    private var treeStatus: String {
        if model.treeRunning { return tr("läuft …") }
        guard let last = model.driveTree.state.lastRun?.relativeText else { return tr("noch nie") }
        return model.driveTree.state.unfinished == true ? tr("\(last), geht weiter") : last
    }

    /// "12 Notizen-Kopien (34 MB) · 10 Kopien der Originale (120 MB) · 2 eingefügte PDFs (3 MB)".
    private static func describe(_ usage: Library.DriveUsage) -> String {
        func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        var parts = [tr("\(usage.notes) Notizen-Kopien (\(size(usage.notesBytes)))")]
        parts.append(usage.copies == 1 ? tr("1 Kopie der Originale (\(size(usage.copiesBytes)))")
                     : tr("\(usage.copies) Kopien der Originale (\(size(usage.copiesBytes)))"))
        if usage.uploads > 0 { parts.append(tr("\(usage.uploads) eingefügte PDFs (\(size(usage.uploadsBytes)))")) }
        return parts.joined(separator: " · ")
    }
}

private struct AboutSettings: View {
    @Environment(\.appLanguage) private var appLanguage
    var body: some View {
        Form {
            Section {
                LabeledContent(tr("Version"), value: Config.appVersion)
            }
            Section(tr("Tipps")) {
                tip("hand.draw", tr("Mit dem Finger zeichnen, die Stiftleiste und Apples Stiftleiste schaltest du im Dokument über „…“."))
                tip("timer", tr("Prüfungs-Timer und Pomodoro startest du im Dokument über „…“."))
                tip("folder", tr("Die Ordner der Bibliothek gehören PenPDF: „+“ › „Neuer Ordner“. Ein neues Dokument kommt zuerst in den Ordner, in dem sein Original in Google Drive liegt, oder Claude ordnet es ein; danach bleibt es, wo du es hinlegst. Im Drive-Ordner „PenPDF“ stehen dieselben Ordner."))
                tip("sparkles", tr("„Sortieren“ › „Mit KI sortieren“ schlägt für die ganze Bibliothek Ordner vor, „Sortieren per Copy-and-paste“ geht ohne API-Key über einen Claude-Chat."))
                tip("hand.tap", tr("Ein Dokument lange drücken: Verschieben, Umbenennen, Sicherungen, Papierkorb, seine Herkunft in Drive – und aus der Suche oder „Zuletzt geöffnet“ „Im Ordner anzeigen“. Ein Dokument lässt sich auch auf einen Ordner ziehen."))
                tip("arrow.down", tr("Die Bibliothek nach unten ziehen: Es wird synchronisiert und in Google Drive neu nachgesehen, wo die Originale liegen."))
                tip("square.and.arrow.down", tr("PDFs aus anderen Apps kommen über „Teilen“ oder „Öffnen mit“ zu PenPDF und liegen dann im Ordner „Importiert“."))
            }
        }
        .settingsPage(SettingsTopic.about.title)
    }

    private func tip(_ icon: String, _ text: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: icon).foregroundStyle(AnyShapeStyle.accent())
        }
    }
}

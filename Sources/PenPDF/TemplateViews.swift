import SwiftUI
import UIKit
import UniformTypeIdentifiers

//  The templates on screen: the list to choose from (for a new document, for a new page, or just to keep them in
//  order), the small editor of the built-in ones, and making one from text or with Claude. Model: TemplateSpec.swift,
//  storage: TemplateLibrary.swift, drawing: TemplateRendering.swift.

/// The templates on this iPad, refreshed after every change.
@MainActor
final class TemplateModel: ObservableObject {
    @Published private(set) var entries: [TemplateEntry] = []
    private var observer: NSObjectProtocol?

    init() {
        reload()
        observer = NotificationCenter.default.addObserver(forName: TemplateStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func reload() { entries = TemplateStore.shared.entries() }
}

extension AppModel {
    /// What a new document is made from.
    enum TemplateSource {
        case spec(TemplateSpec)
        /// Page `page` of a PDF template `count` times, or the whole PDF once.
        case pdf(id: String, page: Int, whole: Bool)
    }

    /// A new document from a template: a real PDF written here (vectors) and taken in like a PDF from the Files app,
    /// so it goes to Drive once and is a document like any other; put into `folder`.
    func createDocument(from source: TemplateSource, name: String, pages: Int, folder: [String]) async throws -> Doc {
        let incoming = library.store.incomingURL
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let staged = try await Task.detached(priority: .userInitiated) { () throws -> URL in
            try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
            let url = incoming.appendingPathComponent(UUID().uuidString + ".pdf")
            do {
                switch source {
                case let .spec(spec):
                    try TemplatePDF.write(spec: spec, pages: pages, title: title, to: url)
                case let .pdf(id, page, whole):
                    let file = TemplateStore.shared.pdfURL(id)
                    let count = try TemplatePDF.pageCount(of: file)
                    try TemplatePDF.write(pdf: file, pages: TemplateNewDocument.pdfPages(templatePages: count, chosen: page,
                                                                                         count: pages, whole: whole),
                                          title: title, to: url)
                }
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
            return url
        }.value
        let doc = try await importStaged(staged, name: TemplateNewDocument.fileName(for: title), fallback: tr("Neues Dokument"), origin: .created)
        if !folder.isEmpty { library.moveDocuments([doc.id], to: folder) }
        return doc
    }

    /// "Als Vorlage sichern": the document's original PDF (without the notes) kept as a PDF template.
    func keepAsTemplate(_ doc: Doc) async throws {
        let original = library.files(for: doc.id).original
        let name = doc.name
        try await Task.detached(priority: .userInitiated) {
            let pages = try TemplatePDF.pageCount(of: original)
            guard pages <= TemplateStore.maxPDFPages else { throw TemplateFlowProblem.tooManyPages }
            try TemplateStore.shared.addPDF(from: original, name: name, pages: pages)
        }.value
    }
}

enum TemplateFlowProblem: LocalizedError {
    case tooManyPages

    var errorDescription: String? {
        tr("Das PDF hat mehr als \(TemplateStore.maxPDFPages) Seiten; als Vorlage taugt ein kürzeres.")
    }
}

// MARK: - The list

/// Where the list was opened from.
enum TemplatePurpose {
    /// "Neues Dokument …" in a folder of the library.
    case document(folder: [String])
    /// "Seite aus Vorlage …": inserted after a sheet (nil: the current one).
    case page(after: Int?)
    /// Just the templates ("Vorlagen …").
    case manage
}

/// A template one can choose: a built-in one with its options, or one of the iPad's own.
private enum TemplateChoice: Identifiable, Equatable {
    case builtIn(TemplateOptions)
    case own(TemplateEntry)

    var id: String {
        switch self {
        case let .builtIn(options): return "builtin:" + options.pattern.rawValue
        case let .own(entry): return entry.id
        }
    }

    var name: String {
        switch self {
        case let .builtIn(options): return options.pattern.name
        case let .own(entry): return entry.name
        }
    }

    var spec: TemplateSpec? {
        switch self {
        case let .builtIn(options): return options.spec
        case let .own(entry): return entry.spec
        }
    }
}

struct TemplateListView: View {
    @Environment(\.appLanguage) private var appLanguage
    let purpose: TemplatePurpose
    /// The reader, for `.page`.
    var controller: ReaderController?
    /// Called with the new document (`.document`).
    var opened: (Doc) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @StateObject private var templates = TemplateModel()
    @State private var editing: TemplateOptions?
    @State private var editingID: String?
    @State private var making = false
    @State private var newDocument: TemplateChoice?
    @State private var renaming: TemplateEntry?
    @State private var newName = ""
    @State private var deleting: TemplateEntry?
    @State private var importingPDF = false
    @State private var problem: String?
    @AppStorage(TemplateStore.matchFormatKey) private var matchFormat = false

    var body: some View {
        NavigationStack {
            List {
                if case .page = purpose {
                    Section {
                        Toggle(tr("Format der Seite davor"), isOn: $matchFormat)
                    } footer: {
                        Text(matchFormat ? tr("Die neue Seite bekommt das Format der Seite davor; das Muster füllt sie in Millimetern wie auf der Vorlage.")
                                         : tr("Die neue Seite bekommt das Format der Vorlage."))
                    }
                }
                Section {
                    ForEach(TemplateOptions.builtIn, id: \.pattern) { options in
                        row(.builtIn(options))
                    }
                } header: {
                    Text(tr("Vorlagen"))
                } footer: {
                    Text(tr("„Anpassen“ ändert Abstand, Strichstärke, Farbe, Rand, Papier und Format; das Ergebnis lässt sich als eigene Vorlage sichern."))
                }
                Section {
                    if templates.entries.isEmpty {
                        Text(tr("Noch keine eigenen Vorlagen.")).foregroundStyle(.secondary)
                    }
                    ForEach(templates.entries) { entry in
                        row(.own(entry))
                    }
                } header: {
                    Text(tr("Eigene Vorlagen"))
                } footer: {
                    Text(tr("Eigene Vorlagen kommen über die Einstellungsdatei in Drive auf deine anderen Geräte. PDF-Vorlagen bleiben auf diesem iPad und gibt es nur für neue Dokumente, nicht für einzelne Seiten."))
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Fertig")) { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { making = true } label: { Label(tr("Mit KI oder aus Text erstellen"), systemImage: "sparkles") }
                        Button { importingPDF = true } label: { Label(tr("PDF als Vorlage"), systemImage: "doc.badge.plus") }
                    } label: {
                        Label(tr("Neue Vorlage"), systemImage: "plus")
                    }
                }
            }
            .navigationDestination(item: $newDocument) { choice in
                NewDocumentForm(choice: choice, folder: folder, opened: { doc in
                    dismiss()
                    opened(doc)
                })
            }
        }
        .sheet(item: Binding(get: { editing.map { EditingOptions(options: $0) } }, set: { editing = $0?.options })) { item in
            TemplateEditor(options: item.options, savedID: editingID, purpose: purpose) { spec in use(spec) }
        }
        .sheet(isPresented: $making) {
            TemplateMakerView(bases: baseChoices) { spec in use(spec) }
        }
        .fileImporter(isPresented: $importingPDF, allowedContentTypes: [.pdf]) { result in
            guard case let .success(url) = result else { return }
            importPDF(url)
        }
        .alert(tr("Umbenennen"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            let entry = renaming
            TextField(tr("Name"), text: $newName)
            Button(tr("Abbrechen"), role: .cancel) {}
            Button(tr("Sichern")) { if let entry { attempt { try TemplateStore.shared.rename(entry.id, to: newName) } } }
        }
        .confirmationDialog(tr("Vorlage „\(deleting?.name ?? "")“ löschen?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { entry in
            Button(tr("Löschen"), role: .destructive) { TemplateStore.shared.delete(entry.id) }
            Button(tr("Abbrechen"), role: .cancel) {}
        } message: { entry in
            Text(entry.spec == nil ? tr("Das PDF der Vorlage wird von diesem iPad gelöscht. Dokumente, die daraus entstanden sind, bleiben.")
                                   : tr("Die Vorlage wird auch auf deinen anderen Geräten gelöscht. Seiten, die schon aus ihr entstanden sind, bleiben, wie sie sind."))
        }
        .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") {} }
    }

    private var title: String {
        switch purpose {
        case .document: return tr("Neues Dokument")
        case .page: return tr("Seite aus Vorlage")
        case .manage: return tr("Vorlagen")
        }
    }

    private var folder: [String] {
        if case let .document(folder) = purpose { return folder }
        return []
    }

    private var baseChoices: [(name: String, spec: TemplateSpec)] {
        TemplateOptions.builtIn.map { ($0.pattern.name, $0.spec) } + templates.entries.compactMap { entry in entry.spec.map { (entry.name, $0) } }
    }

    @ViewBuilder
    private func row(_ choice: TemplateChoice) -> some View {
        let pdfOnly: Bool = { if case let .own(entry) = choice { return entry.spec == nil }; return false }()
        let disabled = pdfOnly && { if case .page = purpose { return true }; return false }()
        HStack(spacing: 14) {
            TemplateThumbnail(choice: choice).frame(width: 54, height: 72)
            VStack(alignment: .leading, spacing: 2) {
                Text(choice.name)
                Text(detail(choice)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if case let .builtIn(options) = choice {
                Button(tr("Anpassen")) {
                    editingID = nil
                    editing = options
                }
                .buttonStyle(.borderless)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if !disabled { choose(choice) } }
        .opacity(disabled ? 0.45 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .contextMenu {
            if case let .own(entry) = choice {
                if let spec = entry.spec {
                    if let options = TemplateOptions(spec: spec) {
                        Button {
                            editingID = entry.id
                            editing = options
                        } label: { Label(tr("Bearbeiten"), systemImage: "slider.horizontal.3") }
                    }
                    Button { UIPasteboard.general.string = spec.text; ClipboardWatcher.markSeen() } label: { Label(tr("Als Text kopieren"), systemImage: "doc.on.doc") }
                }
                Button {
                    newName = entry.name
                    renaming = entry
                } label: { Label(tr("Umbenennen"), systemImage: "pencil") }
                Button { attempt { try TemplateStore.shared.duplicate(entry.id) } } label: { Label(tr("Duplizieren"), systemImage: "plus.square.on.square") }
                Button(role: .destructive) { deleting = entry } label: { Label(tr("Löschen"), systemImage: "trash") }
            } else if let spec = choice.spec {
                Button { UIPasteboard.general.string = spec.text; ClipboardWatcher.markSeen() } label: { Label(tr("Als Text kopieren"), systemImage: "doc.on.doc") }
            }
        }
    }

    private func detail(_ choice: TemplateChoice) -> String {
        if case let .own(entry) = choice, case let .pdf(pages) = entry.kind {
            return pages == 1 ? tr("PDF, 1 Seite") : tr("PDF, \(pages) Seiten")
        }
        guard let spec = choice.spec else { return "" }
        let format = TemplateSpec.format(width: spec.width, height: spec.height)?.name ?? "\(JSONValue.numberText(spec.width)) × \(JSONValue.numberText(spec.height)) mm"
        return spec.isLandscape ? tr("\(format) quer") : tr("\(format) hoch")
    }

    private func choose(_ choice: TemplateChoice) {
        switch purpose {
        case .document:
            newDocument = choice
        case .page:
            if let spec = choice.spec { use(spec) }
        case .manage:
            switch choice {
            case let .builtIn(options):
                editingID = nil
                editing = options
            case let .own(entry):
                if let spec = entry.spec, let options = TemplateOptions(spec: spec) {
                    editingID = entry.id
                    editing = options
                }
            }
        }
    }

    /// A template chosen, edited or made: a page is inserted with it, a document form opens, or it is just kept.
    private func use(_ spec: TemplateSpec) {
        switch purpose {
        case let .page(after):
            UserDefaults.standard.set(spec.text, forKey: TemplateStore.lastPageKey)
            controller?.addTemplatePage(after: after, spec: spec, matchFormat: matchFormat)
            // After a sheet over this one (editor, maker) has gone.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { dismiss() }
        case .document:
            // Through the form like a chosen one (name and pages).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                newDocument = .own(TemplateEntry(id: "unsaved", name: spec.name, kind: .spec(spec), updated: Date()))
            }
        case .manage:
            break
        }
    }

    private func attempt(_ body: () throws -> Void) {
        do { try body() } catch { problem = error.localizedDescription }
    }

    private func importPDF(_ url: URL) {
        Task {
            do {
                let staged = try await Task.detached(priority: .userInitiated) { () throws -> (URL, Int) in
                    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("template-import", isDirectory: true)
                    let copy = try AppModel.copyIn(url, to: folder)
                    do {
                        let pages = try TemplatePDF.pageCount(of: copy)
                        guard pages <= TemplateStore.maxPDFPages else { throw TemplateFlowProblem.tooManyPages }
                        return (copy, pages)
                    } catch {
                        try? FileManager.default.removeItem(at: copy)
                        throw error
                    }
                }.value
                defer { try? FileManager.default.removeItem(at: staged.0) }
                try TemplateStore.shared.addPDF(from: staged.0, name: url.deletingPathExtension().lastPathComponent, pages: staged.1)
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

/// For `.sheet(item:)`.
private struct EditingOptions: Identifiable {
    var options: TemplateOptions
    var id: String { options.pattern.rawValue }
}

extension TemplateEntry: Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(name)
    }
}

extension TemplateChoice: Hashable {
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// A small picture of a template, made off the main thread.
private struct TemplateThumbnail: View {
    @Environment(\.appLanguage) private var appLanguage
    let choice: TemplateChoice
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Rectangle().fill(Color(uiColor: .secondarySystemBackground))
            }
        }
        .overlay(Rectangle().stroke(Color.secondary.opacity(0.35), lineWidth: 0.5))
        .task(id: choice.id + "\(choice.spec.map { $0.hashValue } ?? 0)") { await load() }
    }

    private func load() async {
        let choice = self.choice
        let made: UIImage? = await Task.detached(priority: .utility) {
            switch choice {
            case let .builtIn(options): return TemplatePreview.image(options.spec, width: 108)
            case let .own(entry):
                if let spec = entry.spec { return TemplatePreview.image(spec, width: 108) }
                return TemplatePreview.image(pdf: TemplateStore.shared.pdfURL(entry.id), page: 0, width: 108)
            }
        }.value
        image = made
    }
}

/// A template page, large, drawn by the reader's painter.
struct TemplatePagePreview: View {
    @Environment(\.appLanguage) private var appLanguage
    let spec: TemplateSpec
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
        .task(id: spec) {
            let spec = self.spec
            image = await Task.detached(priority: .userInitiated) { TemplatePreview.image(spec, width: 420) }.value
        }
    }
}

// MARK: - New document

private struct NewDocumentForm: View {
    @Environment(\.appLanguage) private var appLanguage
    let choice: TemplateChoice
    let folder: [String]
    let opened: (Doc) -> Void
    @EnvironmentObject private var model: AppModel
    @State private var name = ""
    @State private var pages = 5
    @State private var page = 0
    @State private var whole = false
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                if let spec = choice.spec {
                    TemplatePagePreview(spec: spec).frame(maxHeight: 260).frame(maxWidth: .infinity)
                } else if case let .own(entry) = choice {
                    PDFPagePreview(id: entry.id, page: page).frame(maxHeight: 260).frame(maxWidth: .infinity)
                }
            }
            Section {
                TextField(tr("Name"), text: $name)
                if case let .own(entry) = choice, case let .pdf(count) = entry.kind {
                    if count > 1 {
                        Toggle(tr("Ganzes PDF einmal"), isOn: $whole)
                    }
                    if !whole {
                        if count > 1 {
                            Stepper(tr("Seite \(page + 1) von \(count)"), value: $page, in: 0...(count - 1))
                        }
                        Stepper(pages == 1 ? tr("1 Seite") : tr("\(pages) Seiten"), value: $pages, in: TemplateNewDocument.pageRange)
                    }
                } else {
                    Stepper(pages == 1 ? tr("1 Seite") : tr("\(pages) Seiten"), value: $pages, in: TemplateNewDocument.pageRange)
                }
            } footer: {
                Text(folder.isEmpty ? tr("Das Dokument wird als PDF angelegt und wie ein importiertes PDF einmal in den Drive-Ordner „PenPDF“ gelegt. Weitere Seiten fügst du im Dokument über „Seite aus Vorlage …“ an.")
                    : tr("Das Dokument wird als PDF im Ordner „\(folder.last ?? "")“ angelegt und wie ein importiertes PDF einmal in den Drive-Ordner „PenPDF“ gelegt. Weitere Seiten fügst du im Dokument über „Seite aus Vorlage …“ an."))
            }
            Section {
                Button {
                    create()
                } label: {
                    HStack {
                        Text(tr("Anlegen"))
                        if working { Spacer(); ProgressView() }
                    }
                }
                .disabled(working || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .navigationTitle(choice.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if name.isEmpty { name = TemplateNewDocument.suggestedName(template: choice.name, date: Date()) } }
        .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") {} }
    }

    private func create() {
        let source: AppModel.TemplateSource
        switch choice {
        case let .builtIn(options): source = .spec(options.spec)
        case let .own(entry):
            if let spec = entry.spec { source = .spec(spec) } else { source = .pdf(id: entry.id, page: page, whole: whole) }
        }
        working = true
        Task {
            do {
                let doc = try await model.createDocument(from: source, name: name, pages: pages, folder: folder)
                working = false
                opened(doc)
            } catch {
                working = false
                problem = error.localizedDescription
            }
        }
    }
}

private struct PDFPagePreview: View {
    @Environment(\.appLanguage) private var appLanguage
    let id: String
    let page: Int
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() } else { ProgressView() }
        }
        .task(id: page) {
            let id = self.id, page = self.page
            image = await Task.detached(priority: .userInitiated) {
                TemplatePreview.image(pdf: TemplateStore.shared.pdfURL(id), page: page, width: 420)
            }.value
        }
    }
}

// MARK: - The editor of the built-in templates

private struct TemplateEditor: View {
    @Environment(\.appLanguage) private var appLanguage
    @State var options: TemplateOptions
    /// The own template being edited; nil: a built-in one (saving makes a new one).
    let savedID: String?
    let purpose: TemplatePurpose
    let use: (TemplateSpec) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var naming = false
    @State private var name = ""
    @State private var problem: String?

    init(options: TemplateOptions, savedID: String?, purpose: TemplatePurpose, use: @escaping (TemplateSpec) -> Void) {
        _options = State(initialValue: options)
        self.savedID = savedID
        self.purpose = purpose
        self.use = use
    }

    private static var colors: [(String, ReaderColor)] { [
        (tr("Blau"), TemplateSpec.lineBlue), (tr("Grau"), TemplateSpec.dotGrey), (tr("Hellgrau"), ReaderColor(hex: "#C8CDD3")!),
        (tr("Grün"), ReaderColor(hex: "#9CC5A1")!), (tr("Rot"), TemplateSpec.marginRed),
    ] }
    private static var papers: [(String, ReaderColor)] { [
        (tr("Weiß"), .white), (tr("Creme"), ReaderColor(hex: "#FBF6E9")!), (tr("Hellgrau"), ReaderColor(hex: "#F3F4F6")!),
        (tr("Dunkel"), ReaderColor(hex: "#2B2D31")!),
    ] }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TemplatePagePreview(spec: spec).frame(maxHeight: 300).frame(maxWidth: .infinity)
                }
                Section(tr("Muster")) {
                    Picker(tr("Muster"), selection: $options.pattern) {
                        ForEach(TemplateOptions.Pattern.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    if options.pattern != .blank {
                        Stepper(tr("Abstand \(JSONValue.numberText(options.spacing)) mm"), value: $options.spacing, in: 2...30, step: 0.5)
                        Stepper(options.pattern == .dots ? tr("Punktgröße \(JSONValue.numberText(options.weight)) mm")
                                                         : tr("Strichstärke \(JSONValue.numberText(options.weight)) mm"),
                                value: $options.weight, in: 0.05...(options.pattern == .dots ? 1.5 : 1.5), step: 0.05)
                        colorRow(tr("Farbe"), selection: $options.color, presets: Self.colors)
                    }
                }
                Section(tr("Rand")) {
                    Toggle(tr("Randlinie links"), isOn: $options.margin)
                    if options.margin {
                        Stepper(tr("\(JSONValue.numberText(options.marginAt)) mm vom Rand"), value: $options.marginAt, in: 5...80, step: 1)
                        colorRow(tr("Farbe"), selection: $options.marginColor, presets: Self.colors)
                    }
                }
                Section(tr("Seite")) {
                    colorRow(tr("Papier"), selection: $options.paper, presets: Self.papers)
                    Picker(tr("Format"), selection: $options.format) {
                        ForEach(TemplateSpec.formats, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    Picker(tr("Ausrichtung"), selection: $options.landscape) {
                        Text(tr("Hoch")).tag(false)
                        Text(tr("Quer")).tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    if !isManage {
                        Button(tr("Verwenden")) {
                            dismiss()
                            use(spec)
                        }
                    }
                    Button(savedID == nil ? tr("Als eigene Vorlage sichern …") : tr("Änderungen sichern")) {
                        if savedID == nil {
                            name = options.pattern.name
                            naming = true
                        } else {
                            save(named: nil)
                        }
                    }
                }
            }
            .navigationTitle(options.pattern.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Abbrechen")) { dismiss() } } }
            .alert(tr("Eigene Vorlage"), isPresented: $naming) {
                TextField(tr("Name"), text: $name)
                Button(tr("Abbrechen"), role: .cancel) {}
                Button(tr("Sichern")) { save(named: name) }
            }
            .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") {} }
        }
    }

    private var isManage: Bool {
        if case .manage = purpose { return true }
        return false
    }

    private var spec: TemplateSpec { options.spec }

    private func save(named: String?) {
        var spec = self.spec
        if let savedID, let existing = TemplateStore.shared.entry(savedID) { spec.name = existing.name }
        if let named {
            let trimmed = named.trimmingCharacters(in: .whitespaces)
            spec.name = trimmed.isEmpty ? options.pattern.name : trimmed
        }
        do {
            try TemplateStore.shared.save(spec, id: savedID)
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }

    private func colorRow(_ title: String, selection: Binding<ReaderColor>, presets: [(String, ReaderColor)]) -> some View {
        HStack {
            Text(title)
            Spacer()
            ForEach(presets, id: \.0) { preset in
                Button {
                    selection.wrappedValue = preset.1
                } label: {
                    Circle().fill(Color(uiColor: preset.1.uiColor)).frame(width: 24, height: 24)
                        .overlay(Circle().stroke(selection.wrappedValue.hex == preset.1.hex ? AnyShapeStyle.accent() : AnyShapeStyle(Color.secondary.opacity(0.4)),
                                                 lineWidth: selection.wrappedValue.hex == preset.1.hex ? 3 : 0.5))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(preset.0)
            }
            ColorPicker(title, selection: Binding(get: { Color(uiColor: selection.wrappedValue.uiColor) }, set: { color in
                var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
                UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
                selection.wrappedValue = ReaderColor(red: Double(min(max(r, 0), 1)), green: Double(min(max(g, 0), 1)),
                                                     blue: Double(min(max(b, 0), 1))).quantized
            }), supportsOpacity: false)
            .labelsHidden()
        }
    }
}

// MARK: - Making a template: Claude, or a chat and the clipboard

struct TemplateMakerView: View {
    @Environment(\.appLanguage) private var appLanguage
    /// Templates to start from.
    let bases: [(name: String, spec: TemplateSpec)]
    /// Called with a template saved and chosen ("Sichern und verwenden").
    let use: (TemplateSpec) -> Void
    /// A chat's answer taken from the clipboard (ClipboardWatcher), shown at once.
    var answer: String? = nil
    /// Closes a sheet presented by UIKit (ClipboardWatcher.present).
    var close: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @AppStorage("templateWish") private var wish = ""
    @State private var token: UUID?
    @State private var unconfirmed: String?
    @State private var baseIndex = -1
    @State private var working = false
    @State private var task: Task<Void, Never>?
    @State private var result: TemplateSpec.Reading?
    @State private var problem: String?
    @State private var copied = false
    @State private var saved = false

    var body: some View {
        NavigationStack {
            Form {
                if let result {
                    Section {
                        TemplatePagePreview(spec: result.spec).frame(maxHeight: 340).frame(maxWidth: .infinity)
                    } header: {
                        Text(result.spec.name)
                    } footer: {
                        if !result.notes.isEmpty {
                            Text(tr("Angepasst: \(result.notes.joined(separator: " "))"))
                        }
                    }
                    Section {
                        Button(tr("Sichern")) { save(result.spec, andUse: false) }
                        if close == nil { Button(tr("Sichern und verwenden")) { save(result.spec, andUse: true) } }
                        Button(tr("Nochmal")) {
                            self.result = nil
                            generate()
                        }
                        .disabled(wish.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button(tr("Verwerfen"), role: .destructive) { self.result = nil }
                    }
                } else {
                    Section {
                        TextField(tr("z. B. Cornell-Notizen mit 5-mm-Karo rechts, Titelzeile oben"), text: $wish, axis: .vertical)
                            .lineLimit(3...8)
                        Picker(tr("Ausgehend von"), selection: $baseIndex) {
                            Text(tr("Nichts")).tag(-1)
                            ForEach(bases.indices, id: \.self) { Text(bases[$0].name).tag($0) }
                        }
                    } header: {
                        Text(tr("Wie soll die Seite aussehen?"))
                    } footer: {
                        Text(tr("Gesendet werden nur dieser Text, die Beschreibung des Vorlagenformats und, falls gewählt, die Ausgangsvorlage – nichts aus deinen Dokumenten."))
                    }
                    // "KI-Wege" (AIRoutes): only the ways that are offered.
                    if AIRoutes.current.offersAPI {
                    Section {
                        Button {
                            generate()
                        } label: {
                            HStack {
                                Label(tr("Mit Claude erstellen"), systemImage: "sparkles")
                                if working { Spacer(); ProgressView() }
                            }
                        }
                        .disabled(working || wish.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if working {
                            Button(tr("Abbrechen"), role: .cancel) { task?.cancel() }
                        }
                    } footer: {
                        Text(tr("Braucht den Claude-API-Key; Modell und Stärke unter Einstellungen › Claude › Vorlagen."))
                    }
                    }
                    // Without the chat way only "Einsetzen" stays (also for a template passed on as text).
                    let chat = AIRoutes.current.offersChat
                    Section {
                        if chat {
                        Button {
                            let code = ClipboardAnswer.newCode()
                            ClipboardWatcher.copyRequest(TemplateSpec.chatPrompt(wish: wish, base: base, code: code), kind: "template", code: code)
                            copied = true
                        } label: {
                            Label(copied ? tr("Prompt kopiert") : tr("Prompt kopieren"), systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .disabled(wish.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        PasteButton(payloadType: String.self) { strings in
                            let text = strings.joined(separator: "\n")
                            Task { @MainActor in
                                if ClipboardAnswer.needsConfirmation(text, kind: "template") { unconfirmed = text } else { take(text) }
                            }
                        }
                    } header: {
                        Text(chat ? tr("Ohne API: über einen Chat") : tr("Vorlage als Text einsetzen"))
                    } footer: {
                        Text(chat ? tr("„Prompt kopieren“, in einen Chat mit einer KI einfügen, deren Antwort kopieren und zurück in die App wechseln: Eine Antwort mit dem Code des Prompts wird von selbst übernommen. Sonst hier mit „Einsetzen“. Auch eine Vorlage, die du mit „Als Text kopieren“ weitergegeben hast, lässt sich so einsetzen.") : tr("Eine Vorlage, die du mit „Als Text kopieren“ weitergegeben hast, lässt sich hier einsetzen."))
                    }
                }
            }
            .navigationTitle(tr("Neue Vorlage"))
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
                token = ClipboardAnswer.attach("template") { text in take(text) }
            }
            .onDisappear { ClipboardAnswer.detach("template", token: token) }
        }
    }

    private var base: TemplateSpec? { bases.indices.contains(baseIndex) ? bases[baseIndex].spec : nil }

    private func generate() {
        let wish = self.wish, base = self.base
        working = true
        task = Task {
            do {
                let reading = try await TemplateAI.generate(wish: wish, base: base, apiKey: ClaudeKey.load(), choice: ClaudeUse.template.current)
                if !Task.isCancelled { result = reading }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
            working = false
        }
    }

    @discardableResult
    private func take(_ text: String) -> Bool {
        switch TemplateSpec.parse(text: text) {
        case let .success(reading):
            result = reading
            ClipboardAnswer.clear("template")
            return true
        case let .failure(failure):
            problem = failure.errorDescription
            return false
        }
    }

    private func done() { if let close { close() } else { dismiss() } }

    private func save(_ spec: TemplateSpec, andUse: Bool) {
        do {
            try TemplateStore.shared.save(spec)
            done()
            if andUse { use(spec) }
        } catch {
            problem = error.localizedDescription
        }
    }
}

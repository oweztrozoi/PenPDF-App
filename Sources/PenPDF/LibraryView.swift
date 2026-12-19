import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Wrapper so a document can drive `fullScreenCover(item:)`.
struct OpenDoc: Identifiable {
    let id: UUID
}

/// The library: a stack of pages (LibraryPages.swift), the top and the folders opened from it, with the reader,
/// the imports and the questions about a document laid over all of them.
///
/// It does not watch the library itself: the pages draw from LibraryIndex, which follows the library a moment
/// later and not at all while the reader lies over it (every stroke changes a document; the screen behind the
/// reader used to be worked out anew each time). What it does to the library goes through `model.library`.
struct LibraryView: View {
    @Environment(\.appLanguage) private var appLanguage
    @EnvironmentObject private var model: AppModel
    @StateObject private var index = LibraryIndex()

    private var library: Library { model.library }

    /// The folders open above the top; the system's back swipe and the path bar take them off.
    @State private var path: [LibraryRoute] = []
    @State private var showImport = false
    @State private var showSettings = false
    @State private var showTrash = false
    @State private var open: OpenDoc?
    /// A name asked for: a document renamed, a folder made or renamed.
    @State private var naming: Naming?
    @State private var newName = ""
    /// The folder picker: where documents or a folder go.
    @State private var moving: Moving?
    @State private var deletingFolder: [String]?
    /// Documents and folders chosen together for "Löschen": the documents into the trash, the folders deleted.
    @State private var removingChoice: RemovingChoice?

    struct RemovingChoice: Identifiable {
        let id = UUID()
        var docs: [Doc]
        var folders: [[String]]
    }
    /// What went wrong with a folder, told after the question has gone.
    @State private var folderProblem: String?
    /// Documents with notes not uploaded yet, asked about before they go into the trash.
    @State private var deleting: [Doc] = []
    @State private var backupsOf: Doc?
    /// "Exportieren …" for one or more documents (ExportSheetView.swift).
    @State private var exporting: ExportRequest?

    struct ExportRequest: Identifiable {
        let id = UUID()
        var sources: [ExportSource]
    }
    @State private var showFileImport = false
    @State private var dropTargeted = false
    /// The documents last put into the trash, offered back for a moment.
    @State private var trashed: [Doc] = []
    /// The templates: for a new document in a folder, or to keep them in order.
    @State private var templates: TemplatePurposeItem?
    /// Sorting the library with Claude, by the API or through a chat.
    @State private var sorting: SortingSheet.Mode?
    /// A document whose lost files came back from Drive without its notes (AppModel.NotesUnavailable): not opened.
    @State private var notesFailure: NotesFailure?
    /// An entry of "+" with a screen of its own (LibraryCreateActions.swift).
    @State private var createRequest: LibraryCreateRequest?
    /// A PDF lies in the clipboard (asked without reading it: no question about pasting).
    @State private var clipboardHasPDF = false

    struct NotesFailure: Identifiable {
        let id = UUID()
        var doc: Doc
        var message: String
    }

    var body: some View {
        NavigationStack(path: $path) {
            LibraryPage(route: nil, path: $path, actions: actions, clipboardHasPDF: clipboardHasPDF)
                .navigationDestination(for: LibraryRoute.self) { route in
                    LibraryPage(route: route, path: $path, actions: actions, clipboardHasPDF: clipboardHasPDF)
                }
        }
        .environmentObject(index)
        .onAppear {
            index.attach(model)
            checkClipboard()
        }
        // Behind the reader the library rests; it catches up when the reader closes.
        .onChange(of: open?.id) { _, id in index.paused = id != nil }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in checkClipboard() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in checkClipboard() }
        .safeAreaInset(edge: .bottom, spacing: 0) { statusLine }
        // PDFs from the Files app, and dropped on the library.
        .fileImporter(isPresented: $showFileImport, allowedContentTypes: [.pdf], allowsMultipleSelection: true) { result in
            guard case let .success(urls) = result, !urls.isEmpty else { return }
            Task {
                let outcome = await model.importFiles(urls)
                if !outcome.errors.isEmpty { model.syncError = outcome.errors.joined(separator: " ") }
                if outcome.docs.count == 1, let doc = outcome.docs.first { open = OpenDoc(id: doc.id) }
            }
        }
        .onDrop(of: [.pdf], isTargeted: $dropTargeted) { providers in model.importDropped(providers) }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 16).stroke(AnyShapeStyle.accent(), lineWidth: 3).padding(6).allowsHitTesting(false)
            }
        }
        .onChange(of: model.openRequest) { _, id in
            guard let id else { return }
            model.openRequest = nil
            // A PDF from another app: opened, or added as a tab when a document is open already.
            if open == nil { open = OpenDoc(id: id) } else { library.openTab(id) }
        }
        .sheet(isPresented: $showImport) {
            DriveBrowser { doc in
                showImport = false
                // Let the sheet go before the reader comes up.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { open = OpenDoc(id: doc.id) }
            }
            .environmentObject(model)
            .environmentObject(library)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView().environmentObject(model).environmentObject(library)
        }
        .sheet(isPresented: $showTrash) {
            NavigationStack {
                TrashView()
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Fertig")) { showTrash = false } } }
            }
            .environmentObject(model)
            .environmentObject(library)
        }
        .sheet(item: $sorting) { mode in
            SortingSheet(mode: mode).environmentObject(model).environmentObject(library)
        }
        .sheet(item: $createRequest) { request in
            LibraryCreateSheet(request: request) { doc in
                createRequest = nil
                // Let the sheet go before the reader comes up.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { open = OpenDoc(id: doc.id) }
            }
            .environmentObject(model)
            .environmentObject(library)
        }
        .fullScreenCover(item: $open) { item in
            ReaderTabs(docID: item.id)
                .environmentObject(model)
                .environmentObject(library)
        }
        .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            let request = naming
            TextField(tr("Name"), text: $newName)
            Button(tr("Abbrechen"), role: .cancel) {}
            Button(request?.confirm ?? tr("Sichern")) { if let request { commit(request) } }
        } message: {
            if case let .newFolder(parent)? = naming { Text(tr("In „\(parent.last ?? LibraryTree.topName)“")) }
        }
        .sheet(item: $moving) { task in
            Group {
                switch task {
                case let .documents(docs):
                    let places = Set(docs.map { FolderName.keys(LibraryTree.folder(of: $0)) })
                    FolderPicker(title: docs.count == 1 ? tr("„\(docs[0].name)“ verschieben") : tr("\(docs.count) Dokumente verschieben"),
                                 current: places.count == 1 ? docs.first.map(LibraryTree.folder(of:)) : nil) { target in
                        library.moveDocuments(docs.map(\.id), to: target)
                    }
                case let .folder(path):
                    FolderPicker(title: tr("„\(path.last ?? "")“ verschieben"), current: Array(path.dropLast()), moving: path) { target in
                        try library.moveFolder(path, into: target)
                    }
                case let .choice(docs, folders):
                    choicePicker(docs, folders)
                }
            }
            .environmentObject(model)
            .environmentObject(library)
        }
        // On views of their own: one question per view is what SwiftUI shows reliably.
        .background {
            Color.clear
                .confirmationDialog(tr("Ordner „\(deletingFolder?.last ?? "")“ löschen?"),
                                    isPresented: Binding(get: { deletingFolder != nil }, set: { if !$0 { deletingFolder = nil } }),
                                    titleVisibility: .visible, presenting: deletingFolder) { path in
                    Button(tr("Löschen"), role: .destructive) { library.deleteFolder(path) }
                    Button(tr("Abbrechen"), role: .cancel) {}
                } message: { path in
                    let inside = LibraryTree.contents(of: library.docs, folders: library.folders, at: path)
                    Text(inside.folders.isEmpty && inside.documents.isEmpty
                         ? tr("Der Ordner ist leer.")
                         : tr("Was darin liegt, kommt nach „\(path.dropLast().last ?? LibraryTree.topName)“. Es geht nichts verloren."))
                }
            removeChoiceQuestion
        }
        .overlay {
            Color.clear
                .allowsHitTesting(false)
                .alert(folderProblem ?? "", isPresented: Binding(get: { folderProblem != nil }, set: { if !$0 { folderProblem = nil } })) {
                    Button("OK") {}
                }
        }
        .background {
            Color.clear
                .alert(tr("Notizen konnten nicht geladen werden"), isPresented: Binding(get: { notesFailure != nil }, set: { if !$0 { notesFailure = nil } }),
                       presenting: notesFailure) { failure in
                    Button(tr("Erneut versuchen")) { openDoc(failure.doc) }
                    Button(tr("Ohne Notizen öffnen"), role: .destructive) { openDoc(failure.doc, withoutNotes: true) }
                    Button(tr("Abbrechen"), role: .cancel) {}
                } message: { failure in
                    Text(tr("„\(failure.doc.name)“: \(failure.message) Das Dokument bleibt geschlossen, damit die Notizen in Drive nicht durch ein leeres Blatt ersetzt werden. „Ohne Notizen öffnen“ lässt die Kopie mit Notizen in Drive unverändert; was du jetzt schreibst, kommt in eine neue, eigene Kopie."))
                }
        }
        .sheet(item: $backupsOf) { doc in BackupsView(doc: doc).environmentObject(model) }
        .sheet(item: $exporting) { request in ExportSheetView(sources: request.sources) }
        .sheet(item: $templates) { item in
            TemplateListView(purpose: item.purpose, opened: { doc in
                // Let the sheet go before the reader comes up.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { open = OpenDoc(id: doc.id) }
            })
            .environmentObject(model)
            .environmentObject(library)
        }
        .confirmationDialog(deleting.count > 1 ? tr("\(deleting.count) Dokumente in den Papierkorb legen?") : tr("In den Papierkorb legen?"),
                            isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } }),
                            titleVisibility: .visible) {
            let chosen = deleting
            Button(tr("In den Papierkorb"), role: .destructive) { trash(chosen) }
            Button(tr("Abbrechen"), role: .cancel) {}
        } message: {
            let unsent = deleting.filter(\.needsSync)
            if unsent.count == 1, let doc = unsent.first {
                Text(tr("„\(doc.name)“ hat Notizen, die noch nicht hochgeladen sind. Im Papierkorb werden sie nicht hochgeladen; nach 30 Tagen wird das Dokument endgültig vom iPad gelöscht."))
            } else {
                Text(tr("\(unsent.count) Dokumente haben Notizen, die noch nicht hochgeladen sind. Im Papierkorb werden sie nicht hochgeladen; nach 30 Tagen werden die Dokumente endgültig vom iPad gelöscht."))
            }
        }
    }

    private var actions: LibraryActions {
        LibraryActions(
            open: { openDoc($0) },
            rename: { doc in
                newName = doc.name
                naming = .document(doc)
            },
            trash: { trashAsking([$0]) },
            backups: { backupsOf = $0 },
            moveDocument: { moving = .documents([$0]) },
            newFolder: { parent in
                newName = ""
                naming = .newFolder(parent)
            },
            renameFolder: { path in
                newName = path.last ?? ""
                naming = .folder(path)
            },
            moveFolder: { moving = .folder($0) },
            deleteFolder: { deletingFolder = $0 },
            dropDocuments: { ids, folder in
                let known = ids.filter { library.doc($0) != nil }
                guard !known.isEmpty else { return false }
                library.moveDocuments(known, to: folder)
                return true
            },
            settings: { showSettings = true },
            importFromDrive: startImport,
            importFromFiles: { showFileImport = true },
            paste: paste,
            sortWithAI: { sorting = .api },
            newDocument: { templates = TemplatePurposeItem(purpose: .document(folder: $0)) },
            templates: { templates = TemplatePurposeItem(purpose: .manage) },
            keepAsTemplate: { doc in
                Task {
                    do {
                        try await model.keepAsTemplate(doc)
                        // Shown where it now is.
                        templates = TemplatePurposeItem(purpose: .manage)
                    } catch {
                        model.syncError = tr("„\(doc.name)“ konnte nicht als Vorlage gesichert werden: \(error.localizedDescription)")
                    }
                }
            },
            sortByPaste: { sorting = .paste },
            undoSorting: model.sortingUndo == nil ? nil : { model.undoSorting() },
            moveDocuments: { docs in if !docs.isEmpty { moving = .documents(docs) } },
            trashDocuments: { trashAsking($0) },
            moveChoice: { docs, folders in if !docs.isEmpty || !folders.isEmpty { moving = .choice(docs, folders) } },
            removeChoice: { docs, folders in
                if folders.isEmpty { trashAsking(docs) } else { removingChoice = RemovingChoice(docs: docs, folders: folders) }
            },
            exportDocuments: { [library] docs in
                let sources = docs.map { doc in
                    let files = library.files(for: doc.id)
                    return ExportSource(id: doc.id, name: doc.name, original: files.original, directory: files.dir,
                                        sheetCount: doc.pageCount, currentSheet: doc.lastPage >= 0 ? doc.lastPage : nil)
                }
                if !sources.isEmpty { exporting = ExportRequest(sources: sources) }
            },
            syncNow: { Task { await model.syncAll() } },
            showTrash: { showTrash = true },
            create: { create($0, in: $1) },
            files: { [library] in library.files(for: $0) })
    }

    /// An entry of "+", in the folder at `folder`.
    private func create(_ action: LibraryCreateAction, in folder: [String]) {
        guard action.isAvailable else { return }
        if action.hasOwnSheet {
            createRequest = LibraryCreateRequest(action: action, folder: folder)
            return
        }
        switch action {
        case .newDocument: templates = TemplatePurposeItem(purpose: .document(folder: folder))
        case .newFolder:
            newName = ""
            naming = .newFolder(folder)
        case .importFiles: showFileImport = true
        case .importDrive: startImport()
        case .templates: templates = TemplatePurposeItem(purpose: .manage)
        case .scan, .photos: break
        }
    }

    /// For `.sheet(item:)`.
    struct TemplatePurposeItem: Identifiable {
        let id = UUID()
        var purpose: TemplatePurpose
    }

    /// A name asked for.
    enum Naming: Equatable {
        case document(Doc)
        /// In the folder at the path ([] the top).
        case newFolder([String])
        case folder([String])

        var title: String {
            switch self {
            case .document: return tr("Umbenennen")
            case .newFolder: return tr("Neuer Ordner")
            case .folder: return tr("Ordner umbenennen")
            }
        }

        var confirm: String {
            if case .newFolder = self { return tr("Anlegen") }
            return tr("Sichern")
        }
    }

    /// Where something goes: the folder picker.
    enum Moving: Identifiable {
        case documents([Doc])
        case folder([String])
        /// Documents and folders chosen together on a page ("Auswählen").
        case choice([Doc], [[String]])

        var id: String {
            switch self {
            case let .documents(docs): return docs.map(\.id.uuidString).joined(separator: ",")
            case let .folder(path): return "folder:" + path.joined(separator: "/")
            case let .choice(docs, folders):
                return "choice:" + docs.map(\.id.uuidString).joined(separator: ",") + ":" + folders.map { $0.joined(separator: "/") }.joined(separator: ",")
            }
        }
    }

    private func commit(_ request: Naming) {
        switch request {
        case let .document(doc):
            let name = newName.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return }
            // The copy on Drive keeps its name; only the name shown here changes.
            library.update(doc.id) { $0.name = name }
            library.saveNow()
        case let .newFolder(parent):
            do { try library.createFolder(named: newName, in: parent) } catch { tell(error) }
        case let .folder(path):
            do { try library.renameFolder(path, to: newName) } catch { tell(error) }
        }
    }

    /// After the question has gone, or the alert would not show.
    private func tell(_ error: Error) {
        let message = (error as? FolderName.Problem)?.message ?? error.localizedDescription
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { folderProblem = message }
    }

    /// Whether a PDF lies in the clipboard, asked by its type only (reading it would ask the user).
    private func checkClipboard() {
        let has = UIPasteboard.general.contains(pasteboardTypes: [UTType.pdf.identifier])
        if has != clipboardHasPDF { clipboardHasPDF = has }
    }

    /// The system's paste button hands over the clipboard without the "allow paste" question.
    private func paste(_ providers: [NSItemProvider]) {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) }) else { return }
        let name = provider.suggestedName
        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.pdf.identifier) { data, error in
            Task { @MainActor in
                do {
                    guard let data else { throw error ?? AppModel.PasteError.notAPDF }
                    let doc = try await model.importPasted(data, suggestedName: name)
                    open = OpenDoc(id: doc.id)
                } catch {
                    model.syncError = error.localizedDescription
                }
            }
        }
    }

    private func startImport() {
        if model.signedIn { showImport = true } else { showSettings = true }
    }

    /// Only unsent notes are worth a question: the trash gives everything back for 30 days.
    /// "Verschieben" for documents and folders chosen together: all into one folder.
    private func choicePicker(_ docs: [Doc], _ folders: [[String]]) -> FolderPicker {
        let docPlaces: [[String]] = docs.map { FolderName.keys(LibraryTree.folder(of: $0)) }
        let folderPlaces: [[String]] = folders.map { FolderName.keys(Array($0.dropLast())) }
        let places = Set(docPlaces + folderPlaces)
        let title = tr("\(LibraryView.choiceTitle(docs: docs.count, folders: folders.count)) verschieben")
        return FolderPicker(title: title, current: places.count == 1 ? places.first : nil, movingAlso: folders) { [library] target in
            // The folders first: a problem with one (a name taken there) and no document has moved yet.
            for path in folders where FolderName.keys(Array(path.dropLast())) != FolderName.keys(target) {
                try library.moveFolder(path, into: target)
            }
            if !docs.isEmpty { library.moveDocuments(docs.map(\.id), to: target) }
        }
    }

    /// The question before documents and folders chosen together go ("Löschen" in the selection bar).
    private var removeChoiceQuestion: some View {
        let title = tr("\(LibraryView.choiceTitle(docs: removingChoice?.docs.count ?? 0, folders: removingChoice?.folders.count ?? 0)) löschen?")
        let shown = Binding<Bool>(get: { removingChoice != nil }, set: { if !$0 { removingChoice = nil } })
        return Color.clear
            .confirmationDialog(title, isPresented: shown, titleVisibility: .visible, presenting: removingChoice) { (choice: RemovingChoice) in
                Button(tr("Löschen"), role: .destructive) { removeChoice(choice) }
                Button(tr("Abbrechen"), role: .cancel) {}
            } message: { (choice: RemovingChoice) in
                Text(LibraryView.removeChoiceMessage(hasDocuments: !choice.docs.isEmpty))
            }
    }

    private func removeChoice(_ choice: RemovingChoice) {
        // Deeper folders first: what lies in them moves up, into the folder above.
        for path in choice.folders.sorted(by: { $0.count > $1.count }) { library.deleteFolder(path) }
        trashAsking(choice.docs)
    }

    static func removeChoiceMessage(hasDocuments: Bool) -> String {
        hasDocuments
            ? tr("Die Dokumente kommen in den Papierkorb. Was in den Ordnern liegt, kommt in den Ordner darüber. Es geht nichts verloren.")
            : tr("Was in den Ordnern liegt, kommt in den Ordner darüber. Es geht nichts verloren.")
    }

    /// What a choice holds, in words: "2 Ordner und 3 Dokumente", "1 Ordner", "4 Dokumente".
    static func choiceTitle(docs: Int, folders: Int) -> String {
        let folderText = folders == 1 ? tr("1 Ordner") : tr("\(folders) Ordner")
        let docText = docs == 1 ? tr("1 Dokument") : tr("\(docs) Dokumente")
        switch (folders > 0, docs > 0) {
        case (true, true): return tr("\(folderText) und \(docText)")
        case (true, false): return folderText
        default: return docText
        }
    }

    private func trashAsking(_ docs: [Doc]) {
        guard !docs.isEmpty else { return }
        if docs.contains(where: \.needsSync) { deleting = docs } else { trash(docs) }
    }

    private func trash(_ docs: [Doc]) {
        for doc in docs { model.moveToTrash(doc) }
        trashed = docs
        let ids = docs.map(\.id)
        Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if trashed.map(\.id) == ids { trashed = [] }
        }
    }

    /// A document whose files were lost is fetched from Drive again first, with its notes; one whose notes cannot be
    /// fetched stays closed (`notesFailure`) unless the user chooses `withoutNotes`.
    private func openDoc(_ doc: Doc, withoutNotes: Bool = false) {
        guard !library.hasOriginal(doc.id) else {
            open = OpenDoc(id: doc.id)
            return
        }
        Task {
            do {
                try await model.refetchOriginal(doc.id, withoutNotes: withoutNotes)
                if library.hasOriginal(doc.id) { open = OpenDoc(id: doc.id) }
            } catch let error as AppModel.NotesUnavailable {
                notesFailure = NotesFailure(doc: doc, message: error.localizedDescription)
            } catch {
                model.syncError = tr("„\(doc.name)“: Das Original fehlt auf dem iPad und konnte nicht aus Drive geladen werden. \(error.localizedDescription)")
            }
        }
    }

    /// What just happened, to change at once: a document put into the trash, a document filed by Claude. The notices
    /// that stay (conflicts, sign-in, errors) are gathered at the top of the page (LibraryNoticeBar).
    @ViewBuilder private var statusLine: some View {
        if let first = trashed.first {
            HStack(spacing: 8) {
                Image(systemName: "trash").foregroundStyle(.secondary)
                Text(trashed.count == 1 ? tr("„\(first.name)“ liegt im Papierkorb (Mehr › Papierkorb).") : tr("\(trashed.count) Dokumente liegen im Papierkorb (Mehr › Papierkorb)."))
                    .lineLimit(2)
                Spacer()
                Button(tr("Wiederherstellen")) {
                    for doc in trashed {
                        if let gone = library.trashed(doc.id) { model.restoreFromTrash(gone) }
                    }
                    trashed = []
                }
            }
            .font(.footnote)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.bar)
        } else if let filed = model.autoFiled, let doc = library.doc(filed.id) {
            // A new document filed by Claude (LibrarySorting.swift): where it went, to change at once; the first time
            // also what went to Claude for it.
            let place = filed.path.isEmpty ? LibraryTree.topName : filed.path.joined(separator: " › ")
            let what = filed.others > 0 ? tr("„\(doc.name)“ und \(filed.others) weitere einsortiert, „\(doc.name)“ in \(place)")
                : tr("„\(doc.name)“ einsortiert in \(place)")
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(what).lineLimit(2)
                    if filed.firstTime {
                        Text(tr("Dafür gingen Name, Ordnerliste und der Anfang der ersten Seite an Claude (Haiku 5.5, E-Mail-Adressen und Links entfernt). Abschalten: Einstellungen › Claude › Sortieren."))
                            .foregroundStyle(.secondary).lineLimit(3)
                    }
                }
                Spacer()
                Button(tr("Ändern")) {
                    model.autoFiled = nil
                    moving = .documents([doc])
                }
                if filed.firstTime {
                    Button("OK") { model.autoFiled = nil }
                }
            }
            .font(.footnote)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.bar)
        }
    }
}

/// The copies of a document's notes kept on the iPad; one of them can be put back.
struct BackupsView: View {
    @Environment(\.appLanguage) private var appLanguage
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let doc: Doc
    @State private var entries: [NotesBackup.Entry] = []
    @State private var chosen: NotesBackup.Entry?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if entries.isEmpty {
                        Text(tr("Noch keine Sicherung vorhanden.")).foregroundStyle(.secondary)
                    }
                    ForEach(entries.reversed()) { entry in
                        Button { chosen = entry } label: {
                            LabeledContent {
                                Text(entry.strokes.map { $0 == 1 ? tr("1 Strich") : tr("\($0) Striche") } ?? "")
                            } label: {
                                Text(entry.date.formatted(.dateTime.day().month().hour().minute().second().locale(AppLanguage.locale)))
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                } footer: {
                    Text(tr("Die App behält die letzten \(NotesBackup.limit) Stände der Notizen auf dem iPad: beim Öffnen und vor jedem Hochladen. Beim Zurückholen wird der jetzige Stand vorher ebenfalls gesichert."))
                }
            }
            .navigationTitle(doc.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("Fertig")) { dismiss() } } }
            .confirmationDialog(tr("Diesen Stand zurückholen?"), isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }),
                                titleVisibility: .visible, presenting: chosen) { entry in
                Button(tr("Zurückholen")) {
                    if model.restoreBackup(entry, of: doc.id) { dismiss() } else { failed = true }
                }
                Button(tr("Abbrechen"), role: .cancel) {}
            } message: { _ in
                Text(tr("Die Notizen werden durch diesen Stand ersetzt. Der jetzige Stand bleibt als Sicherung erhalten."))
            }
            .alert(tr("Der Stand konnte nicht zurückgeholt werden."), isPresented: $failed) { Button("OK") {} }
        }
        .onAppear { entries = model.backups(of: doc.id) }
    }
}

/// The sync button with its state, in the library (from LibraryIndex: not worked out anew for every stroke while
/// the reader lies over it).
struct SyncButton: View {
    @Environment(\.appLanguage) private var appLanguage
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var index: LibraryIndex

    var body: some View {
        Button {
            Task { await model.syncAll() }
        } label: {
            if model.syncing {
                ProgressView()
            } else {
                Image(systemName: icon)
            }
        }
        .disabled(model.syncing || !model.signedIn)
        .accessibilityLabel(tr("Sync"))
    }

    private var icon: String {
        if !model.signedIn { return "icloud.slash" }
        if model.syncError != nil { return "exclamationmark.icloud" }
        return (index.counts[.waiting] ?? 0) > 0 ? "arrow.triangle.2.circlepath.icloud" : "checkmark.icloud"
    }
}

import SwiftUI
import UIKit
import UniformTypeIdentifiers

//  The pages of the library, held in a NavigationStack by LibraryView: the top and one page per folder, both made
//  by LibraryPage. From the top down: the search (always in view), the notices gathered into one bar, the quick
//  filters, "Weitermachen" (the three documents opened last, as cards that open on the page last seen), the folders
//  as chips (the one used last first, two rows, then "Alle Ordner"), the documents as grid or list in the order
//  chosen. A folder's page has its path bar instead of "Weitermachen" and the filters, and searches inside it.
//  Everything shown comes from LibraryIndex (worked out once per change of the library, LibraryHome.swift); the
//  pieces are in LibraryTiles.swift, the pictures in LibraryPictures.swift.

/// A folder opened in the library, by its path (LibraryTree); `reveal` marks a document to show in it.
struct LibraryRoute: Hashable {
    var keys: [String]
    var reveal: UUID?
}

/// What the pages ask the library screen to do.
struct LibraryActions {
    var open: (Doc) -> Void
    var rename: (Doc) -> Void
    /// Into the trash; with notes not uploaded yet, after a question.
    var trash: (Doc) -> Void
    var backups: (Doc) -> Void
    /// "Verschieben nach …": the folder picker for a document.
    var moveDocument: (Doc) -> Void
    /// A new folder in the folder at the path ([] the top), after asking for its name.
    var newFolder: ([String]) -> Void
    var renameFolder: ([String]) -> Void
    var moveFolder: ([String]) -> Void
    var deleteFolder: ([String]) -> Void
    /// Documents dropped on a folder; true when they were taken.
    var dropDocuments: ([UUID], [String]) -> Bool
    var settings: () -> Void
    var importFromDrive: () -> Void
    var importFromFiles: () -> Void
    var paste: ([NSItemProvider]) -> Void
    /// "Mit KI sortieren" (LibrarySorting.swift), shown once this is set.
    var sortWithAI: (() -> Void)?
    /// "Neues Dokument …" from a template, in the folder at the path; "Vorlagen …"; "Als Vorlage sichern".
    var newDocument: ([String]) -> Void = { _ in }
    var templates: () -> Void = {}
    var keepAsTemplate: (Doc) -> Void = { _ in }
    /// "Sortieren per Copy-and-paste": the same through an ordinary Claude chat, without a key.
    var sortByPaste: (() -> Void)?
    /// "Sortierung rückgängig", while the last sorting can be undone.
    var undoSorting: (() -> Void)?
    /// Several documents chosen: the folder picker for all of them; into the trash (with a question for unsent notes).
    var moveDocuments: ([Doc]) -> Void = { _ in }
    var trashDocuments: ([Doc]) -> Void = { _ in }
    /// Documents and folders chosen together ("Auswählen" on a page with folders): all into one folder; the documents
    /// into the trash and the folders deleted (what lies in them moves up), after a question.
    var moveChoice: ([Doc], [[String]]) -> Void = { _, _ in }
    var removeChoice: ([Doc], [[String]]) -> Void = { _, _ in }
    /// "Exportieren …" (ExportSheetView.swift) for one document or several chosen ones.
    var exportDocuments: ([Doc]) -> Void = { _ in }
    /// "Jetzt hochladen".
    var syncNow: () -> Void = {}
    var showTrash: () -> Void = {}
    /// An entry of the "+" menu, in the folder at the path.
    var create: (LibraryCreateAction, [String]) -> Void = { _, _ in }
    /// The files of a document (for its pictures).
    var files: (UUID) -> DocFiles
}

extension AppModel {
    /// The library pulled down: the places in Drive asked for anew, then the usual sync.
    func refreshLibrary() async {
        await refreshLocations(force: true)
        await syncAll(discover: true)
    }
}

// MARK: The page

/// The top of the library (`route` nil) or one folder.
struct LibraryPage: View {
    @Environment(\.appLanguage) private var appLanguage
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var index: LibraryIndex
    let route: LibraryRoute?
    @Binding var path: [LibraryRoute]
    let actions: LibraryActions
    /// A PDF lies in the clipboard: the paste button shows.
    let clipboardHasPDF: Bool
    @AppStorage(LibraryTree.Order.key) private var storedOrder = LibraryTree.Order.lastOpened.rawValue
    @AppStorage(LibraryHome.Style.key) private var storedStyle = LibraryHome.Style.grid.rawValue
    /// "Alle Ordner" at the top: every folder, not just two rows.
    @AppStorage("libraryFoldersOpen") private var foldersOpen = false
    @State private var search = ""
    @State private var filter: LibraryHome.Filter?
    @State private var selecting = false
    @State private var selection = LibraryHome.Selection()
    /// The document "Im Ordner anzeigen" came for, ringed for a moment.
    @State private var highlighted: UUID?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var folder: [String] { route?.keys ?? [] }
    private var isTop: Bool { route == nil }

    var body: some View {
        let order = LibraryTree.Order.stored(storedOrder)
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let contents = index.contents(at: folder, order: order)
        let results = !query.isEmpty || filter != nil
        let shown = results ? index.found(query: query, filter: filter, in: folder, order: order) : contents.documents
        let name = contents.path.last?.name ?? folder.last ?? tr("Ordner")
        // The folders on the page, chosen with the documents ("Auswählen" on the start page too).
        let shownFolders = results ? index.foundFolders(query: query, in: folder) : contents.folders
        Group {
            if !index.ready {
                Color.clear
            } else if isTop && index.docs.isEmpty && index.folders.isEmpty {
                LibraryEmptyState(actions: actions, clipboardHasPDF: clipboardHasPDF)
            } else if !isTop && !contents.exists {
                ContentUnavailableView {
                    Label(tr("Diesen Ordner gibt es nicht mehr"), systemImage: "folder.badge.questionmark")
                } description: {
                    Text(tr("Er wurde umbenannt, verschoben oder gelöscht."))
                } actions: {
                    Button(tr("Zur Bibliothek")) { path = [] }
                }
            } else {
                LibraryScroll(reveal: route?.reveal, refresh: { [model] in await model.refreshLibrary() }) { grid in
                    content(grid: grid, contents: contents, order: order, query: query, shown: shown)
                }
            }
        }
        .navigationTitle(isTop ? LibraryTree.topName : name)
        .navigationBarTitleDisplayMode(isTop ? .automatic : .inline)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: isTop ? tr("Dokumente und Ordner suchen") : tr("In „\(name)“ suchen"))
        .toolbar {
            LibraryToolbar(atTop: isTop, folder: folder, actions: actions, selecting: selecting,
                           canSelect: !shown.isEmpty || !shownFolders.isEmpty, trashCount: index.trashCount, clipboardHasPDF: clipboardHasPDF,
                           startSelecting: { startSelecting(with: nil) }, stopSelecting: stopSelecting)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if selecting { selectionBar(shown, folders: shownFolders.map(\.keys)) }
        }
        .onChange(of: index.docs) { _, docs in selection.keep(docs.map(\.id)) }
        .onChange(of: index.folders) { _, folders in selection.keep(folders: folders) }
        .task(id: route?.reveal) {
            guard let id = route?.reveal else { return }
            highlighted = id
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.4)) { highlighted = nil }
        }
    }

    // MARK: Content

    @ViewBuilder
    private func content(grid: LibraryGrid, contents: LibraryTree.Contents, order: LibraryTree.Order, query: String, shown: [Doc]) -> some View {
        let layout = LibraryHome.Layout(width: grid.width, largeText: typeSize.isAccessibilitySize)
        VStack(alignment: .leading, spacing: 0) {
            if !isTop {
                PathBar(crumbs: LibraryTree.crumbs(at: contents.path.map(\.key)), margin: grid.margin, go: go(to:),
                        drop: actions.dropDocuments)
            }
            LibraryNoticeBar(top: isTop, actions: actions, show: { chosen in filter = chosen; search = "" })
                .padding(.horizontal, grid.margin)
            if isTop {
                FilterChips(counts: index.counts, chosen: $filter, margin: grid.margin)
            }
            if query.isEmpty && filter == nil {
                if isTop && !selecting && LibraryHome.showsResume(documents: index.docs.count, topFolders: contents.folders.count) {
                    ResumeSection(docs: index.resume, layout: layout, actions: actions, revision: index.pictures,
                                  reveal: revealAction)
                        .padding(.horizontal, grid.margin)
                }
                if !contents.folders.isEmpty {
                    // While choosing all of them, not two rows: what "Alle" takes is on screen.
                    FolderSection(title: tr("Ordner"), folders: isTop ? LibraryHome.folderChips(contents.folders) : contents.folders,
                                  layout: layout, foldable: isTop && !selecting, open: $foldersOpen, actions: actions,
                                  selecting: selecting, selection: selection, toggle: { selection.toggle(folder: $0.keys) },
                                  openFolder: { path.append(LibraryRoute(keys: $0.keys)) })
                        .padding(.horizontal, grid.margin)
                }
                if !contents.documents.isEmpty {
                    documents(title: isTop && !contents.folders.isEmpty ? tr("Nicht einsortiert") : tr("Dokumente"), docs: contents.documents,
                              grid: grid, order: order, places: false)
                } else if !isTop && contents.folders.isEmpty {
                    emptyFolder.padding(.horizontal, grid.margin)
                }
            } else {
                let folders = index.foundFolders(query: query, in: folder)
                if shown.isEmpty && folders.isEmpty {
                    nothingFound(query: query).padding(.horizontal, grid.margin)
                } else {
                    if !folders.isEmpty {
                        FolderSection(title: tr("Ordner"), folders: folders, layout: layout, place: { LibraryTree.placeText(Array($0.keys.dropLast())) },
                                      foldable: false, open: .constant(true), actions: actions,
                                      selecting: selecting, selection: selection, toggle: { selection.toggle(folder: $0.keys) },
                                      openFolder: { path.append(LibraryRoute(keys: $0.keys)) })
                            .padding(.horizontal, grid.margin)
                    }
                    if !shown.isEmpty {
                        documents(title: resultsTitle(shown.count), docs: shown, grid: grid, order: order, places: true)
                    }
                }
            }
        }
    }

    private func resultsTitle(_ count: Int) -> String {
        let documents = count == 1 ? tr("1 Dokument") : tr("\(count) Dokumente")
        guard let filter else { return documents }
        return "\(documents) \(filter.heading)"
    }

    private func documents(title: String, docs: [Doc], grid: LibraryGrid, order: LibraryTree.Order, places: Bool) -> some View {
        DocumentSection(title: title, docs: docs, grid: grid, style: .stored(storedStyle), order: order, places: places,
                        highlighted: highlighted, selecting: selecting, selection: selection, revision: index.pictures,
                        actions: actions, storedOrder: $storedOrder, storedStyle: $storedStyle,
                        toggle: { selection.toggle($0) }, select: { startSelecting(with: $0) },
                        reveal: { places ? revealAction($0) : nil })
    }

    private var emptyFolder: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder").font(.system(size: 40)).foregroundStyle(.tertiary)
            Text(tr("Dieser Ordner ist leer")).font(.headline)
            Text(tr("Ein Dokument lange drücken und „Verschieben nach …“ wählen, es auf diesen Ordner ziehen, oder hier etwas Neues anlegen."))
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            // Side by side while both fit on one line each, else one above the other (never a word broken).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { emptyFolderButtons(folder) }.fixedSize(horizontal: true, vertical: false)
                VStack(spacing: 10) { emptyFolderButtons(folder) }.fixedSize(horizontal: true, vertical: false)
            }
        }
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    @ViewBuilder
    private func emptyFolderButtons(_ folder: [String]) -> some View {
        Button { actions.create(.newDocument, folder) } label: { Label(tr("Neues Dokument"), systemImage: "doc.badge.plus").lineLimit(1) }
            .buttonStyle(.borderedProminent)
        Button { actions.newFolder(folder) } label: { Label(tr("Neuer Ordner"), systemImage: "folder.badge.plus").lineLimit(1) }
            .buttonStyle(.bordered)
    }

    private func nothingFound(query: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 36)).foregroundStyle(.tertiary)
            Text(tr("Nichts gefunden")).font(.headline)
            Text(query.isEmpty ? tr("Kein Dokument passt zum Filter.") : tr("Kein Dokument und kein Ordner passt zu „\(query)“."))
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if filter != nil {
                Button(tr("Filter aufheben")) { filter = nil }.buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    // MARK: Choosing several

    private func startSelecting(with id: UUID?) {
        selection.clear()
        if let id { selection.toggle(id) }
        withAnimation(reduceMotion ? nil : .default) { selecting = true }
    }

    private func stopSelecting() {
        withAnimation(reduceMotion ? nil : .default) { selecting = false }
        selection.clear()
    }

    private func selectionBar(_ shown: [Doc], folders shownFolders: [[String]]) -> some View {
        let chosen = selection.chosen(index.docs)
        let chosenFolders = selection.chosen(folders: index.folders)
        let all = (!shown.isEmpty || !shownFolders.isEmpty) && shown.allSatisfy { selection.contains($0.id) }
            && shownFolders.allSatisfy { selection.contains(folder: $0) }
        let count = chosen.count + chosenFolders.count
        let hint = shownFolders.isEmpty ? tr("Dokumente antippen") : shown.isEmpty ? tr("Ordner antippen") : tr("Dokumente oder Ordner antippen")
        return HStack(spacing: 16) {
            Button(all ? tr("Keine") : tr("Alle")) { selection.toggleAll(shown.map(\.id), folders: shownFolders) }
                .lineLimit(1)
                .fixedSize()
            Text(count == 0 ? hint : count == 1 ? tr("1 ausgewählt") : tr("\(count) ausgewählt"))
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity)
                .lineLimit(1)
            ViewThatFits(in: .horizontal) {
                selectionButtons(chosen, folders: chosenFolders)
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                selectionButtons(chosen, folders: chosenFolders)
                    .labelStyle(.iconOnly)
            }
            .disabled(count == 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func selectionButtons(_ chosen: [Doc], folders: [[String]]) -> some View {
        // A folder's documents go into the export with it.
        let exported = folders.isEmpty ? chosen : LibraryHome.documents(index.docs, chosen: Set(chosen.map(\.id)), inFolders: folders)
        return HStack(spacing: 16) {
            Button { exportChosen(exported) } label: { Label(tr("Exportieren"), systemImage: "square.and.arrow.up") }
                .disabled(exported.isEmpty)
            Button { move(chosen, folders: folders) } label: { Label(tr("Verschieben"), systemImage: "arrowshape.turn.up.right") }
            Button(role: .destructive) { trash(chosen, folders: folders) } label: {
                Label(folders.isEmpty ? tr("Papierkorb") : tr("Löschen"), systemImage: "trash")
            }
        }
    }

    private func move(_ docs: [Doc], folders: [[String]]) {
        if folders.isEmpty { actions.moveDocuments(docs) } else { actions.moveChoice(docs, folders) }
        stopSelecting()
    }

    private func trash(_ docs: [Doc], folders: [[String]]) {
        if folders.isEmpty { actions.trashDocuments(docs) } else { actions.removeChoice(docs, folders) }
        stopSelecting()
    }

    /// The selection stays: the export changes nothing in the library.
    private func exportChosen(_ docs: [Doc]) {
        actions.exportDocuments(docs)
    }

    // MARK: Ways

    /// "Im Ordner anzeigen": opens the folder the document lies in, with the document marked; nil when it lies here.
    private func revealAction(_ doc: Doc) -> (() -> Void)? {
        let place = LibraryTree.folder(of: doc)
        guard !place.isEmpty, FolderName.keys(place) != FolderName.keys(folder) else { return nil }
        return {
            search = ""
            filter = nil
            path.append(LibraryRoute(keys: place, reveal: doc.id))
        }
    }

    /// A step of the path bar: back to a folder open below this one, or the folder opened in its place.
    private func go(to keys: [String]) {
        let (keep, open) = LibraryTree.jump(to: keys, from: path.map(\.keys))
        path = Array(path.prefix(keep)) + (open.map { [LibraryRoute(keys: $0)] } ?? [])
    }
}

// MARK: Parts of the page

/// "Weitermachen": the three documents opened last, side by side on a wide window, one below the other on a narrow one.
private struct ResumeSection: View {
    @Environment(\.appLanguage) private var appLanguage
    let docs: [Doc]
    let layout: LibraryHome.Layout
    let actions: LibraryActions
    let revision: Int
    let reveal: (Doc) -> (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeading(title: tr("Weitermachen"))
            let columns = Array(repeating: GridItem(.flexible(), spacing: LibraryGrid.gap / 2, alignment: .top), count: layout.resumeColumns)
            LazyVGrid(columns: columns, alignment: .leading, spacing: LibraryGrid.gap / 2) {
                ForEach(docs) { doc in
                    let place = LibraryTree.placeText(LibraryTree.folder(of: doc))
                    DocItem(doc: doc, actions: actions, reveal: reveal(doc), label: ResumeCard.label(doc, place: place)) {
                        ResumeCard(doc: doc, files: actions.files(doc.id), place: place, compact: layout.compactCards, revision: revision)
                    }
                }
            }
        }
    }
}

/// Folders as chips; at the top two rows of them, then "Alle Ordner".
private struct FolderSection: View {
    @Environment(\.appLanguage) private var appLanguage
    let title: String
    let folders: [LibraryTree.Folder]
    let layout: LibraryHome.Layout
    var place: ((LibraryTree.Folder) -> String)? = nil
    let foldable: Bool
    @Binding var open: Bool
    let actions: LibraryActions
    var selecting = false
    var selection = LibraryHome.Selection()
    var toggle: (LibraryTree.Folder) -> Void = { _ in }
    let openFolder: (LibraryTree.Folder) -> Void

    var body: some View {
        let folded = LibraryHome.foldedCount(folders.count, columns: layout.chipColumns)
        let showing = foldable && !open ? folded : folders.count
        let canFold = foldable && folded < folders.count
        VStack(alignment: .leading, spacing: 0) {
            SectionHeading(title: title, detail: "\(folders.count)") {
                if canFold {
                    Button(open ? tr("Weniger") : tr("Alle Ordner")) { open.toggle() }
                        .font(.subheadline)
                }
            }
            let columns = Array(repeating: GridItem(.flexible(), spacing: LibraryGrid.gap / 2, alignment: .top), count: layout.chipColumns)
            LazyVGrid(columns: columns, alignment: .leading, spacing: LibraryGrid.gap / 2) {
                ForEach(folders.prefix(showing)) { folder in
                    FolderItem(folder: folder, place: place?(folder), actions: actions,
                               selected: selecting ? selection.contains(folder: folder.keys) : nil, toggle: { toggle(folder) }) {
                        openFolder(folder)
                    }
                }
                if canFold && !open {
                    MoreFoldersChip(hidden: folders.count - showing) { open = true }
                }
            }
        }
    }
}

/// The documents of a page, as grid or list, with the order and the style at the heading.
private struct DocumentSection: View {
    @Environment(\.appLanguage) private var appLanguage
    let title: String
    let docs: [Doc]
    let grid: LibraryGrid
    let style: LibraryHome.Style
    let order: LibraryTree.Order
    /// Where each lies, under its name (search, filters).
    let places: Bool
    let highlighted: UUID?
    let selecting: Bool
    let selection: LibraryHome.Selection
    let revision: Int
    let actions: LibraryActions
    @Binding var storedOrder: String
    @Binding var storedStyle: String
    let toggle: (UUID) -> Void
    let select: (UUID) -> Void
    let reveal: (Doc) -> (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeading(title: title, detail: places ? nil : "\(docs.count)") {
                Menu {
                    Picker(tr("Sortieren nach"), selection: Binding(get: { order }, set: { storedOrder = $0.rawValue })) {
                        ForEach(LibraryTree.Order.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                } label: {
                    Label(order.title, systemImage: "arrow.up.arrow.down")
                        .font(.subheadline)
                        .lineLimit(1)
                }
                .accessibilityLabel(tr("Sortieren nach, \(order.title)"))
                Button { storedStyle = style.other.rawValue } label: {
                    Image(systemName: style.other.symbol)
                        .font(.subheadline.weight(.semibold))
                        .frame(minWidth: 32, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(tr("Als \(style.other.title) zeigen"))
            }
            .padding(.horizontal, grid.margin)
            switch style {
            case .grid: tiles
            case .list: rows.padding(.horizontal, grid.margin)
            }
        }
    }

    private var tiles: some View {
        let columns = Array(repeating: GridItem(.fixed(grid.tileWidth), spacing: grid.spacing, alignment: .top), count: grid.columns)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: grid.spacing) {
            ForEach(docs) { doc in
                item(doc) {
                    DocTile(doc: doc, files: actions.files(doc.id), grid: grid, place: place(doc), highlighted: highlighted == doc.id,
                            selected: selecting ? selection.contains(doc.id) : nil, revision: revision)
                }
            }
        }
        .padding(.horizontal, grid.margin)
    }

    private var rows: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(docs.enumerated()), id: \.element.id) { offset, doc in
                if offset > 0 { Divider().padding(.leading, selecting ? 103 : 63) }
                item(doc) {
                    DocRow(doc: doc, files: actions.files(doc.id), place: place(doc), order: order, highlighted: highlighted == doc.id,
                           selected: selecting ? selection.contains(doc.id) : nil, revision: revision)
                }
            }
        }
        .background(Color(uiColor: .secondarySystemBackground).opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func place(_ doc: Doc) -> String? { places ? LibraryTree.placeText(LibraryTree.folder(of: doc)) : nil }

    private func item<Content: View>(_ doc: Doc, @ViewBuilder content: () -> Content) -> some View {
        DocItem(doc: doc, actions: actions, reveal: reveal(doc), select: { select(doc.id) }, selecting: selecting,
                selected: selection.contains(doc.id), toggle: { toggle(doc.id) }, content: content)
    }
}

/// The quick filters under the search: each finds the documents of the whole library in that state, with how many.
private struct FilterChips: View {
    @Environment(\.appLanguage) private var appLanguage
    let counts: [LibraryHome.Filter: Int]
    @Binding var chosen: LibraryHome.Filter?
    let margin: Double

    var body: some View {
        let chips = LibraryHome.chips(counts, chosen: chosen)
        if !chips.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(chips, id: \.self) { chip in
                        let on = chosen == chip
                        Button { chosen = on ? nil : chip } label: {
                            HStack(spacing: 6) {
                                Image(systemName: chip.symbol)
                                Text(chip.title)
                                Text("\(counts[chip] ?? 0)").monospacedDigit().foregroundStyle(.secondary)
                                if on { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
                            }
                            .font(.subheadline)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .foregroundStyle(on ? AnyShapeStyle.accent() : AnyShapeStyle(Color.primary))
                            .background(on ? AnyShapeStyle.accent(0.16) : AnyShapeStyle(Color(uiColor: .secondarySystemBackground)), in: Capsule())
                            .overlay(Capsule().strokeBorder(on ? AnyShapeStyle.accent() : AnyShapeStyle(Color.clear), lineWidth: 1))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(chip.title), \(counts[chip] ?? 0)")
                        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                    }
                }
                .padding(.horizontal, margin)
                .padding(.vertical, 2)
            }
            .padding(.top, 10)
        }
    }
}

/// The notices of the library in one place at the top: the most pressing one, the others folded below it.
struct LibraryNoticeBar: View {
    @Environment(\.appLanguage) private var appLanguage
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var index: LibraryIndex
    let top: Bool
    let actions: LibraryActions
    /// "Anzeigen": the documents concerned, through a quick filter.
    let show: (LibraryHome.Filter) -> Void
    /// The other library whose notice was put away (on this iPad only).
    @AppStorage("libraryHiddenOtherLibrary") private var hiddenOther = ""
    @State private var expanded = false

    var body: some View {
        let problems = index.problems
        let other = model.config?.otherLibrary
        var input = LibraryHome.NoticeInput()
        input.signedIn = model.signedIn
        input.hasDocuments = !index.docs.isEmpty
        input.saveFailure = index.saveFailure
        input.conflicts = problems.conflicts
        input.failed = problems.failed
        input.otherLibrary = other.map { ($0.id, $0.missing) }
        input.hiddenOtherLibrary = hiddenOther.isEmpty ? nil : hiddenOther
        input.importNotice = model.importNotice
        input.recoveryNotice = model.recoveryNotice
        input.syncError = model.syncError
        let notices = LibraryHome.notices(input, top: top)
        let shown = expanded ? notices : Array(notices.prefix(1))
        return Group {
            if !notices.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { offset, notice in
                        if offset > 0 { Divider().padding(.leading, 40) }
                        row(notice)
                    }
                    if notices.count > 1 {
                        Divider().padding(.leading, 40)
                        Button {
                            expanded.toggle()
                        } label: {
                            HStack {
                                Text(expanded ? tr("Weniger") : LibraryHome.moreText(notices.count) ?? "")
                                Spacer()
                                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            }
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .padding(.leading, 28)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.top, 8)
            }
        }
    }

    private func row(_ notice: LibraryHome.Notice) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: notice.symbol)
                .foregroundStyle(color(notice.level))
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(notice.text)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                if !notice.actions.isEmpty {
                    HStack(spacing: 18) {
                        ForEach(notice.actions, id: \.title) { action in
                            Button(action.title) { perform(action, of: notice) }
                                .font(.footnote.weight(.semibold))
                                .buttonStyle(.borderless)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func color(_ level: LibraryHome.Notice.Level) -> Color {
        switch level {
        case .error: return .red
        case .warning: return .orange
        case .info: return .secondary
        }
    }

    private func perform(_ action: LibraryHome.Notice.Action, of notice: LibraryHome.Notice) {
        switch action {
        case .signIn, .details: actions.settings()
        case let .show(filter): show(filter)
        case .retry: actions.syncNow()
        case let .seen(id):
            model.library.update(id) { $0.notesConflict?.seen = true }
            if model.notesConflictNotice == id { model.notesConflictNotice = nil }
        case .dismiss:
            switch notice.kind {
            case .syncError: model.syncError = nil
            case .importNotice: model.importNotice = nil
            case .recovery: model.recoveryNotice = nil
            case .otherLibrary: if let other = model.config?.otherLibrary { hiddenOther = other.id }
            case .saveFailure, .conflict, .failedUploads, .signedOut: break
            }
        }
    }
}

/// No document yet: the first steps, each a button.
private struct LibraryEmptyState: View {
    @Environment(\.appLanguage) private var appLanguage
    @EnvironmentObject private var model: AppModel
    let actions: LibraryActions
    let clipboardHasPDF: Bool

    private struct Step: Identifiable {
        var id: String
        var title: String
        var subtitle: String
        var symbol: String
        var action: () -> Void
    }

    private var steps: [Step] {
        var steps: [Step] = []
        if !model.signedIn {
            steps.append(Step(id: "signin", title: tr("Bei Google anmelden"), subtitle: tr("Damit deine Notizen als PDF in Google Drive gesichert werden."),
                              symbol: "person.crop.circle.badge.plus", action: actions.settings))
        }
        for entry in [LibraryCreateAction.importDrive, .importFiles, .scan, .photos, .newDocument] where entry.isAvailable {
            steps.append(Step(id: entry.rawValue, title: entry.title, subtitle: entry.subtitle, symbol: entry.symbol,
                              action: { actions.create(entry, []) }))
        }
        return steps
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "books.vertical")
                    .font(.system(size: 52))
                    .foregroundStyle(AnyShapeStyle.accent())
                    .accessibilityHidden(true)
                Text(tr("Noch keine Dokumente")).font(.title2.weight(.bold))
                Text(tr("Deine Notizen landen als zweites PDF im Drive-Ordner „PenPDF“; das Original bleibt unverändert."))
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                VStack(spacing: 10) {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { number, step in
                        Button(action: step.action) {
                            HStack(spacing: 14) {
                                Text("\(number + 1)")
                                    .font(.headline.monospacedDigit())
                                    .frame(width: 30, height: 30)
                                    .background(AnyShapeStyle.accent(0.15), in: Circle())
                                    .foregroundStyle(AnyShapeStyle.accent())
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(step.title).font(.body.weight(.semibold)).foregroundStyle(.primary)
                                    Text(step.subtitle).font(.footnote).foregroundStyle(.secondary)
                                }
                                .multilineTextAlignment(.leading)
                                Spacer(minLength: 8)
                                Image(systemName: step.symbol).font(.title3).foregroundStyle(AnyShapeStyle.accent())
                                    .accessibilityHidden(true)
                            }
                            .padding(14)
                            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                    if clipboardHasPDF {
                        PasteButton(supportedContentTypes: [.pdf]) { actions.paste($0) }
                    }
                }
                Text(tr("Tipp: PDFs lassen sich auch aus anderen Apps mit „Teilen“ an PenPDF schicken oder auf die Bibliothek ziehen."))
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: 520)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: Building blocks

/// The scrolling area of a page: the grid for its width, pull to refresh, a document scrolled to when asked.
private struct LibraryScroll<Content: View>: View {
    @Environment(\.appLanguage) private var appLanguage
    var reveal: UUID? = nil
    let refresh: @Sendable () async -> Void
    @ViewBuilder let content: (LibraryGrid) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    content(LibraryGrid(width: Double(geometry.size.width)))
                        .padding(.top, 4)
                        .padding(.bottom, 32)
                }
                .refreshable { await refresh() }
                .task(id: reveal) {
                    guard let reveal else { return }
                    // Once the page has come in.
                    try? await Task.sleep(nanoseconds: 450_000_000)
                    withAnimation(reduceMotion ? nil : .easeInOut) { proxy.scrollTo(reveal, anchor: .center) }
                }
            }
        }
    }
}

/// The buttons at the top of every page: the settings at the top of the library; paste (while a PDF lies in the
/// clipboard), sync, "Mehr" (choosing several, sorting with Claude, the trash) and "+" (everything new).
private struct LibraryToolbar: ToolbarContent {
    let atTop: Bool
    /// The folder the page shows: where what is new goes.
    let folder: [String]
    let actions: LibraryActions
    let selecting: Bool
    let canSelect: Bool
    let trashCount: Int
    let clipboardHasPDF: Bool
    let startSelecting: () -> Void
    let stopSelecting: () -> Void

    var body: some ToolbarContent {
        if atTop {
            ToolbarItem(placement: .topBarLeading) { SettingsButton(action: actions.settings) }
        }
        if selecting {
            ToolbarItem(placement: .topBarTrailing) {
                Button(tr("Fertig"), action: stopSelecting).fontWeight(.semibold)
            }
        } else {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if clipboardHasPDF {
                    PasteButton(supportedContentTypes: [.pdf]) { actions.paste($0) }
                        .labelStyle(.iconOnly)
                        .buttonBorderShape(.circle)
                }
                SyncButton()
                Menu {
                    if canSelect {
                        Button(action: startSelecting) { Label(tr("Auswählen"), systemImage: "checkmark.circle") }
                    }
                    if let sortWithAI = actions.sortWithAI {
                        Section(tr("Ordnen")) {
                            if AIRoutes.current.offersAPI {
                                Button(action: sortWithAI) { Label(tr("Mit KI sortieren"), systemImage: "sparkles") }
                            }
                            if AIRoutes.current.offersChat, let sortByPaste = actions.sortByPaste {
                                Button(action: sortByPaste) { Label(tr("Sortieren per Copy-and-paste"), systemImage: "doc.on.clipboard") }
                            }
                            if let undoSorting = actions.undoSorting {
                                Button(action: undoSorting) { Label(tr("Sortierung rückgängig"), systemImage: "arrow.uturn.backward") }
                            }
                        }
                    }
                    Section {
                        Button(action: actions.showTrash) {
                            Label(trashCount > 0 ? tr("Papierkorb (\(trashCount))") : tr("Papierkorb"), systemImage: "trash")
                        }
                    }
                } label: {
                    Label(tr("Mehr"), systemImage: "ellipsis.circle")
                }
                Menu {
                    ForEach(LibraryCreateAction.menu, id: \.self) { part in
                        Section {
                            ForEach(part) { entry in
                                Button { actions.create(entry, folder) } label: { Label(entry.title, systemImage: entry.symbol) }
                            }
                        }
                    }
                } label: {
                    Label(tr("Hinzufügen"), systemImage: "plus")
                }
            }
        }
    }
}

/// The account's state on the button that opens the settings.
private struct SettingsButton: View {
    @Environment(\.appLanguage) private var appLanguage
    @EnvironmentObject private var model: AppModel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: model.signedIn ? "person.crop.circle.badge.checkmark" : "person.crop.circle.badge.exclamationmark")
        }
        .accessibilityLabel(model.signedIn ? tr("Einstellungen") : tr("Einstellungen, nicht bei Google angemeldet"))
    }
}

/// "Bibliothek › Uni › Mathe": each step back is a button and takes documents dropped on it; long paths scroll, the
/// end in view.
private struct PathBar: View {
    @Environment(\.appLanguage) private var appLanguage
    let crumbs: [LibraryTree.Crumb]
    let margin: Double
    let go: ([String]) -> Void
    let drop: ([UUID], [String]) -> Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(crumbs.enumerated()), id: \.offset) { index, crumb in
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        Group {
                            if crumb.here {
                                Text(crumb.name).fontWeight(.semibold)
                            } else {
                                CrumbButton(crumb: crumb, go: go, drop: drop)
                            }
                        }
                        .lineLimit(1)
                        .id(index)
                    }
                }
                .font(.subheadline)
                .frame(minHeight: 36)
                .padding(.horizontal, margin)
                .padding(.vertical, 2)
            }
            .onAppear {
                let last = crumbs.count - 1
                DispatchQueue.main.async { proxy.scrollTo(last, anchor: .trailing) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("Pfad"))
    }
}

/// A step back in the path bar; a document dropped on it moves into that folder.
private struct CrumbButton: View {
    @Environment(\.appLanguage) private var appLanguage
    let crumb: LibraryTree.Crumb
    let go: ([String]) -> Void
    let drop: ([UUID], [String]) -> Bool
    @State private var targeted = false

    var body: some View {
        // Taller than the text, so that a finger finds it.
        Button { go(crumb.keys) } label: {
            Text(crumb.name)
                .padding(.vertical, 8)
                .padding(.horizontal, 4)
                .background(targeted ? AnyShapeStyle.accent(0.15) : AnyShapeStyle(Color.clear), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .dropDestination(for: String.self) { items, _ in
            drop(DocumentDrag.ids(items), crumb.keys)
        } isTargeted: { targeted = $0 }
    }
}

// MARK: Choosing a folder

/// Where to move documents or a folder: the library's folders as a tree, the one chosen ticked, "Verschieben" to
/// take it; a new folder is made inside the one chosen.
struct FolderPicker: View {
    @Environment(\.appLanguage) private var appLanguage
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    let title: String
    /// Where it lies now; nil for documents from several folders.
    let current: [String]?
    /// A folder being moved: it and what lies in it are no target.
    var moving: [String]?
    /// More folders moved at once (a choice on the start page): none of them, nor what lies in them, is a target.
    var movingAlso: [[String]] = []
    /// The folder chosen; may throw a problem to tell (FolderName.Problem).
    let pick: ([String]) throws -> Void
    @State private var chosen: [String]?
    @State private var naming = false
    @State private var newName = ""
    @State private var problem: String?

    init(title: String, current: [String]?, moving: [String]? = nil, movingAlso: [[String]] = [], pick: @escaping ([String]) throws -> Void) {
        self.title = title
        self.current = current
        self.moving = moving
        self.movingAlso = movingAlso
        self.pick = pick
        _chosen = State(initialValue: current)
    }

    var body: some View {
        NavigationStack {
            List {
                row([], name: LibraryTree.topName, icon: "books.vertical")
                ForEach(library.folders, id: \.self) { path in
                    row(path, name: path.last ?? "", icon: "folder")
                }
            }
            .listStyle(.plain)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Abbrechen")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Verschieben")) {
                        guard let chosen else { return }
                        do {
                            try pick(chosen)
                            dismiss()
                        } catch let failure as FolderName.Problem {
                            problem = failure.message
                        } catch {
                            problem = error.localizedDescription
                        }
                    }
                    .disabled(chosen == nil || chosen.map(FolderName.keys) == current.map(FolderName.keys))
                }
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        newName = ""
                        naming = true
                    } label: {
                        Label(tr("Neuer Ordner"), systemImage: "folder.badge.plus").labelStyle(.titleAndIcon)
                    }
                }
            }
            .alert(tr("Neuer Ordner"), isPresented: $naming) {
                TextField(tr("Name"), text: $newName)
                Button(tr("Abbrechen"), role: .cancel) {}
                Button(tr("Anlegen")) {
                    do {
                        chosen = try library.createFolder(named: newName, in: chosen ?? [])
                    } catch let failure as FolderName.Problem {
                        tell(failure.message)
                    } catch {
                        tell(error.localizedDescription)
                    }
                }
            } message: {
                Text(tr("In „\(chosen?.last ?? LibraryTree.topName)“"))
            }
            .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK") {}
            }
        }
    }

    /// One folder of the tree, indented by its depth.
    private func row(_ path: [String], name: String, icon: String) -> some View {
        let blocked = (moving.map { OwnFolders.path(path, isIn: $0) } ?? false) || movingAlso.contains { OwnFolders.path(path, isIn: $0) }
        let isChosen = chosen.map(FolderName.keys) == FolderName.keys(path)
        return Button { chosen = path } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(blocked ? AnyShapeStyle(Color.secondary) : AnyShapeStyle.accent())
                Text(name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                if current.map(FolderName.keys) == FolderName.keys(path) {
                    Text(tr("Jetzt hier")).font(.caption).foregroundStyle(.secondary)
                }
                if isChosen {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(AnyShapeStyle.accent())
                }
            }
            .padding(.leading, CGFloat(min(path.count, 8)) * 18)
            .contentShape(Rectangle())
        }
        .foregroundStyle(blocked ? Color.secondary : Color.primary)
        .disabled(blocked)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    /// After the naming alert has gone.
    private func tell(_ message: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { problem = message }
    }
}

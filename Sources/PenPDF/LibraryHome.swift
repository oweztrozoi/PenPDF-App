import Foundation

//  What the library screen shows, worked out without UIKit so that the tests check it: "Weitermachen" (the three
//  documents opened last), the folders by when they were last used, the documents of a page as grid or list in the
//  order chosen, the search and the quick filters, and the notices gathered into one bar at the top. The views
//  (LibraryPages.swift, LibraryTiles.swift) only draw what this says; LibraryIndex works it out once per change of
//  the library, never in a view's body for every document. Foundation only.

enum LibraryHome {
    /// "Weitermachen": this many documents, no more.
    static let resumeCount = 3

    // MARK: Weitermachen

    /// The documents opened last, newest first: at most `limit`.
    static func resume(_ docs: [Doc], limit: Int = resumeCount) -> [Doc] {
        LibraryTree.recent(docs, limit: limit)
    }

    /// Worth a section of its own unless the documents are so few that the page shows them all anyway.
    static func showsResume(documents: Int, topFolders: Int) -> Bool {
        documents > 0 && (documents > resumeCount || topFolders > 0)
    }

    /// The page the reader opens on, counted from 1, and how many there are (0: not known yet, never opened here).
    static func page(of doc: Doc) -> (page: Int, count: Int) {
        let count = max(0, doc.pageCount)
        let page = max(0, doc.lastPage) + 1
        return (count > 0 ? min(page, count) : page, count)
    }

    /// "Seite 12 von 80"; "Seite 3" while the count is not known; nil for a document never read past its start.
    static func pageText(_ doc: Doc) -> String? {
        let (page, count) = page(of: doc)
        if count == 0 { return page > 1 ? tr("Seite \(page)") : nil }
        return tr("Seite \(page) von \(count)")
    }

    /// How far into the document the last page lies, 0…1; nil while the count is not known.
    static func progress(_ doc: Doc) -> Double? {
        let (page, count) = page(of: doc)
        return count > 0 ? Double(page) / Double(count) : nil
    }

    /// "1 Seite", "80 Seiten"; nil while not known.
    static func pagesText(_ doc: Doc) -> String? {
        let count = max(0, doc.pageCount)
        if count == 0 { return nil }
        return count == 1 ? tr("1 Seite") : tr("\(count) Seiten")
    }

    /// The date a list row shows, the one the order goes by: "Geöffnet", "Hinzugefügt", "Geändert".
    static func dateLine(_ doc: Doc, order: LibraryTree.Order) -> (label: String, date: Date) {
        switch order {
        case .lastOpened, .name: return (tr("Geöffnet"), doc.lastOpened)
        case .added: return (tr("Hinzugefügt"), doc.added)
        case .lastChanged: return (tr("Geändert"), doc.changedDate)
        }
    }

    // MARK: Grid or list

    enum Style: String, CaseIterable, Sendable {
        case grid, list

        /// Where the library keeps the style chosen (on this iPad only).
        static let key = "libraryStyle"

        static func stored(_ value: Any?) -> Self { (value as? String).flatMap(Self.init(rawValue:)) ?? .grid }

        var title: String { self == .grid ? tr("Raster") : tr("Liste") }
        var symbol: String { self == .grid ? "square.grid.2x2" : "list.bullet" }
        var other: Self { self == .grid ? .list : .grid }
    }

    // MARK: Quick filters

    /// The chips under the search: each shows the documents of the whole library that match.
    enum Filter: String, CaseIterable, Sendable {
        case conflicts, failed, onlyHere, waiting, notes

        var title: String {
            switch self {
            case .conflicts: return tr("Konflikte")
            case .failed: return tr("Upload fehlgeschlagen")
            case .onlyHere: return tr("Nur auf diesem iPad")
            case .waiting: return tr("Wartet auf Upload")
            case .notes: return tr("Mit Notizen")
            }
        }

        var symbol: String {
            switch self {
            case .conflicts: return "exclamationmark.2"
            case .failed: return "exclamationmark.icloud"
            case .onlyHere: return "ipad"
            case .waiting: return "arrow.triangle.2.circlepath"
            case .notes: return "pencil.tip"
            }
        }

        /// What the results of the filter are called: "3 Dokumente mit Notizen".
        var heading: String {
            switch self {
            case .conflicts: return tr("mit Notizen-Konflikt")
            case .failed: return tr("mit fehlgeschlagenem Upload")
            case .onlyHere: return tr("nur auf diesem iPad")
            case .waiting: return tr("warten auf den Upload")
            case .notes: return tr("mit Notizen")
            }
        }

        func matches(_ doc: Doc) -> Bool {
            switch self {
            case .conflicts: return doc.notesConflict.map { $0.seen != true } ?? false
            case .failed: return doc.lastError != nil
            case .onlyHere: return doc.onlyOnThisDevice
            case .waiting: return doc.needsSync
            case .notes: return LibraryHome.hasNotes(doc)
            }
        }

        static let key = "libraryFilter"
    }

    /// Written on here, or notes of its copy in Drive.
    static func hasNotes(_ doc: Doc) -> Bool {
        doc.annotatedFileID != nil || doc.lastChanged != nil || doc.changeCounter > 0
    }

    /// How many documents each filter finds, in one pass.
    static func counts(_ docs: [Doc]) -> [Filter: Int] {
        var counts: [Filter: Int] = [:]
        for doc in docs {
            for filter in Filter.allCases where filter.matches(doc) { counts[filter, default: 0] += 1 }
        }
        return counts
    }

    /// The chips to show: those that find something, and the one chosen even when it finds nothing now.
    static func chips(_ counts: [Filter: Int], chosen: Filter?) -> [Filter] {
        Filter.allCases.filter { (counts[$0] ?? 0) > 0 || $0 == chosen }
    }

    // MARK: Search and filters

    /// The documents in the folder at `scope` and below ([] the whole library) that the filter takes and, with a query,
    /// that the search finds (LibraryTree.search: by name first, then by folder, then by origin), in `order`.
    static func found(_ docs: [Doc], query: String, filter: Filter?, in scope: [String] = [], order: LibraryTree.Order) -> [Doc] {
        let scoped = scope.isEmpty ? docs : docs.filter { OwnFolders.path(LibraryTree.folder(of: $0), isIn: scope) }
        let filtered = filter.map { filter in scoped.filter(filter.matches) } ?? scoped
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? LibraryTree.sorted(filtered, by: order) : LibraryTree.search(words, in: filtered, order: order)
    }

    /// The folders below `scope` whose name holds every word of the query; none without a query.
    static func foundFolders(_ docs: [Doc], folders: [[String]], query: String, in scope: [String] = []) -> [LibraryTree.Folder] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return [] }
        return LibraryTree.searchFolders(words, in: docs, folders: folders)
            .filter { scope.isEmpty || ($0.keys.count > scope.count && OwnFolders.path($0.keys, isIn: scope)) }
    }

    // MARK: Folders

    /// The folders of a page as chips: the one used last first (its newest document opened last), empty ones last.
    static func folderChips(_ folders: [LibraryTree.Folder]) -> [LibraryTree.Folder] {
        LibraryTree.sorted(folders, by: .lastOpened)
    }

    /// How many chips show while the folders are folded: `rows` rows of `columns`; with more folders than that, one
    /// place goes to "Alle Ordner".
    static func foldedCount(_ count: Int, columns: Int, rows: Int = 2) -> Int {
        let room = max(1, columns) * max(1, rows)
        return count <= room ? count : max(1, room - 1)
    }

    // MARK: Layout

    /// How the parts of the page are laid out at one width.
    struct Layout: Equatable, Sendable {
        /// "Weitermachen": three cards side by side, or one below the other on a narrow window.
        var resumeColumns: Int
        /// The folder chips per row.
        var chipColumns: Int
        /// The cards one below the other are lower, with a smaller picture.
        var compactCards: Bool

        static let chipMinimum = 170.0
        static let largeChipMinimum = 260.0
        /// From this width on, the three cards stand side by side.
        static let wideResume = 660.0

        init(width: Double, largeText: Bool = false) {
            let width = width.isFinite ? max(width, 0) : 0
            let room = width - 2 * LibraryGrid.gap
            resumeColumns = !largeText && width >= Self.wideResume ? LibraryHome.resumeCount : 1
            let minimum = largeText ? Self.largeChipMinimum : Self.chipMinimum
            let spacing = LibraryGrid.gap / 2
            chipColumns = max(1, min(8, Int(((room + spacing) / (minimum + spacing)).rounded(.down))))
            compactCards = resumeColumns == 1
        }
    }

    // MARK: Selection

    /// Several documents chosen at once, to move or to put into the trash together.
    /// Documents and folders chosen ("Auswählen"): folders by their keys (LibraryTree.Folder.keys).
    struct Selection: Equatable, Sendable {
        private(set) var ids: Set<UUID> = []
        private(set) var folders: Set<[String]> = []

        var isEmpty: Bool { ids.isEmpty && folders.isEmpty }
        var count: Int { ids.count + folders.count }

        func contains(_ id: UUID) -> Bool { ids.contains(id) }
        func contains(folder keys: [String]) -> Bool { folders.contains(FolderName.keys(keys)) }

        mutating func toggle(_ id: UUID) {
            if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
        }

        mutating func toggle(folder keys: [String]) {
            let key = FolderName.keys(keys)
            if folders.contains(key) { folders.remove(key) } else { folders.insert(key) }
        }

        /// All of `shown`, or none when all of them are chosen already.
        mutating func toggleAll(_ shown: [UUID]) { toggleAll(shown, folders: []) }

        /// All the documents and folders shown, or none of them when all are chosen already.
        mutating func toggleAll(_ shown: [UUID], folders shownFolders: [[String]]) {
            let all = Set(shown), allFolders = Set(shownFolders.map(FolderName.keys))
            guard !all.isEmpty || !allFolders.isEmpty else { return }
            if all.isSubset(of: ids) && allFolders.isSubset(of: folders) {
                ids.subtract(all)
                folders.subtract(allFolders)
            } else {
                ids.formUnion(all)
                folders.formUnion(allFolders)
            }
        }

        /// Without those no longer in the library (put into the trash elsewhere, say).
        mutating func keep(_ existing: [UUID]) { ids.formIntersection(existing) }

        /// Without the folders no longer there (renamed, moved, deleted elsewhere).
        mutating func keep(folders existing: [[String]]) { folders.formIntersection(existing.map(FolderName.keys)) }

        mutating func clear() {
            ids = []
            folders = []
        }

        /// The chosen documents, in the order given.
        func chosen(_ docs: [Doc]) -> [Doc] { docs.filter { ids.contains($0.id) } }

        /// The chosen folders, in the order given; none inside another chosen one (it goes with that one anyway).
        func chosen(folders all: [[String]]) -> [[String]] {
            let picked = all.filter { folders.contains(FolderName.keys($0)) }
            return picked.filter { path in !picked.contains { $0.count < path.count && OwnFolders.path(path, isIn: $0) } }
        }
    }

    /// The documents chosen and those inside the chosen folders (and below), each once, in the order of `docs`: what
    /// "Exportieren" takes for a choice with folders in it.
    static func documents(_ docs: [Doc], chosen ids: Set<UUID>, inFolders folders: [[String]]) -> [Doc] {
        docs.filter { doc in
            ids.contains(doc.id) || folders.contains { OwnFolders.path(LibraryTree.folder(of: doc), isIn: $0) }
        }
    }

    // MARK: Notices

    /// What the notice bar at the top is made of: the state of the account, the sync and the library.
    struct NoticeInput: Equatable, Sendable {
        struct Conflict: Equatable, Sendable {
            var id: UUID
            var name: String
            var otherName: String
            var ownName: String
        }

        var signedIn = true
        var hasDocuments = true
        var saveFailure: String?
        /// The documents with a notes conflict not looked at yet.
        var conflicts: [Conflict] = []
        /// Documents whose last upload failed.
        var failed: [String] = []
        /// Another library synchronised before this one (ConfigStore.otherLibrary): its ID, how many documents were missing.
        var otherLibrary: (id: String, missing: Int)?
        /// The other library whose notice the user put away.
        var hiddenOtherLibrary: String?
        var importNotice: String?
        var recoveryNotice: String?
        var syncError: String?

        static func == (a: Self, b: Self) -> Bool {
            a.signedIn == b.signedIn && a.hasDocuments == b.hasDocuments && a.saveFailure == b.saveFailure
                && a.conflicts == b.conflicts && a.failed == b.failed && a.otherLibrary?.id == b.otherLibrary?.id
                && a.otherLibrary?.missing == b.otherLibrary?.missing && a.hiddenOtherLibrary == b.hiddenOtherLibrary
                && a.importNotice == b.importNotice && a.recoveryNotice == b.recoveryNotice && a.syncError == b.syncError
        }
    }

    struct Notice: Identifiable, Equatable, Sendable {
        enum Kind: String, Sendable {
            case saveFailure, conflict, failedUploads, signedOut, syncError, otherLibrary, importNotice, recovery
        }

        enum Level: Int, Comparable, Sendable {
            case info, warning, error

            static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
        }

        enum Action: Equatable, Sendable {
            case signIn
            /// The documents with a conflict, through the filter.
            case show(Filter)
            case retry
            /// The settings, where the storage tells more.
            case details
            /// The notice of this document's conflict closed (`NotesConflict.seen`).
            case seen(UUID)
            /// Put away until it comes again.
            case dismiss

            var title: String {
                switch self {
                case .signIn: return tr("Anmelden")
                case .show: return tr("Anzeigen")
                case .retry: return tr("Erneut versuchen")
                case .details: return tr("Details")
                case .seen: return "OK"
                case .dismiss: return tr("Ausblenden")
                }
            }
        }

        var kind: Kind
        var level: Level
        var text: String
        var actions: [Action] = []

        var id: String { kind.rawValue }

        var symbol: String {
            switch kind {
            case .saveFailure: return "exclamationmark.triangle.fill"
            case .conflict: return "exclamationmark.2"
            case .failedUploads: return "exclamationmark.icloud"
            case .signedOut: return "person.crop.circle.badge.exclamationmark"
            case .syncError: return "exclamationmark.triangle"
            case .otherLibrary: return "externaldrive.badge.questionmark"
            case .importNotice: return "icloud.slash"
            case .recovery: return "arrow.clockwise.icloud"
            }
        }
    }

    /// Every notice that holds now, the most pressing first. On a folder's page (`top` false) only what cannot wait.
    static func notices(_ input: NoticeInput, top: Bool = true) -> [Notice] {
        var notices: [Notice] = []
        if let failure = input.saveFailure {
            notices.append(Notice(kind: .saveFailure, level: .error, text: failure))
        }
        if input.conflicts.count == 1, let conflict = input.conflicts.first {
            notices.append(Notice(kind: .conflict, level: .warning,
                                  text: tr("„\(conflict.name)“ wurde auch auf einem anderen Gerät beschrieben. Beide Fassungen bleiben in Drive: die andere als „\(conflict.otherName)“, deine als „\(conflict.ownName)“."),
                                  actions: [.seen(conflict.id)]))
        } else if input.conflicts.count > 1 {
            notices.append(Notice(kind: .conflict, level: .warning,
                                  text: tr("\(input.conflicts.count) Dokumente wurden auch auf einem anderen Gerät beschrieben. Beide Fassungen bleiben jeweils in Drive."),
                                  actions: [.show(.conflicts)]))
        }
        if input.signedIn, !input.failed.isEmpty {
            let text = input.failed.count == 1 ? tr("„\(input.failed[0])“ konnte nicht hochgeladen werden.")
                : tr("\(input.failed.count) Dokumente konnten nicht hochgeladen werden.")
            notices.append(Notice(kind: .failedUploads, level: .warning, text: text,
                                  actions: input.failed.count == 1 ? [.retry] : [.retry, .show(.failed)]))
        }
        if !input.signedIn, input.hasDocuments {
            notices.append(Notice(kind: .signedOut, level: .warning, text: tr("Nicht bei Google angemeldet: Notizen werden nicht hochgeladen."),
                                  actions: [.signIn]))
        }
        if let error = input.syncError {
            notices.append(Notice(kind: .syncError, level: .warning, text: error, actions: [.dismiss]))
        }
        if let other = input.otherLibrary, other.id != input.hiddenOtherLibrary {
            let missing = other.missing == 1 ? tr("1 Dokument") : tr("\(other.missing) Dokumente")
            notices.append(Notice(kind: .otherLibrary, level: .info,
                                  text: tr("Diese Installation hat eine andere Ablage als die, die zuvor synchronisiert hat. Beim ersten Abgleich fehlten hier \(missing); was in Drive liegt, wird von dort geholt."),
                                  actions: [.details, .dismiss]))
        }
        if let notice = input.importNotice {
            notices.append(Notice(kind: .importNotice, level: .info, text: notice, actions: [.dismiss]))
        }
        if let notice = input.recoveryNotice {
            notices.append(Notice(kind: .recovery, level: .info, text: notice, actions: [.dismiss]))
        }
        let shown = top ? notices : notices.filter { $0.level == .error }
        // Stable: within a level, in the order above.
        return shown.enumerated().sorted { a, b in
            a.element.level != b.element.level ? a.element.level > b.element.level : a.offset < b.offset
        }.map(\.element)
    }

    /// The line under the first notice while the others are folded: "und 2 weitere Hinweise".
    static func moreText(_ count: Int) -> String? {
        let more = count - 1
        if more <= 0 { return nil }
        return more == 1 ? tr("1 weiterer Hinweis") : tr("\(more) weitere Hinweise")
    }
}

import Foundation
import SwiftUI

/// One imported PDF. The original stays untouched on disk; the ink lives beside it (LibraryStore.swift).
struct Doc: Codable, Identifiable, Hashable {
    var id = UUID()
    /// Name without the ".pdf" ending.
    var name: String
    var driveFileID: String
    /// Folder the original lies in; nil when Drive does not tell (e.g. a file shared without its folder).
    var driveParentID: String?
    /// The uploaded copy with the ink, once there is one.
    var annotatedFileID: String?
    var added = Date()
    var lastOpened = Date()
    var lastPage = 0
    var pageCount = 0
    /// Counts up with every ink change; the copy on Drive is current when both counters agree.
    var changeCounter = 0
    var syncedCounter = 0
    var lastSynced: Date?
    var lastError: String?

    /// Set for a PDF pasted from the clipboard until it has been put into Drive once, untouched.
    var originalPending: Bool?

    /// True once the copy with notes is known to lie in the app's folder.
    var copyInAppFolder: Bool?

    /// What goes to Claude with every review of this document: chosen ready-made wishes and own text.
    /// Zoom last used in the reader (1 = the sheet fills the width).
    var zoom: Double?
    var reviewPresets: [String]?
    var reviewPrompt: String?

    /// When the notes last changed; for documents from before 0.7 the date of their notes files.
    var lastChanged: Date?
    /// Since when the document lies in the trash; nil while it is in the library.
    var trashedAt: Date?
    /// Where the original lies in Drive, as last looked up (DriveFolders.swift); nil until then. Its origin only: the
    /// library shows the document in its own folder.
    var location: DriveLocation?
    /// The document's own folder in the library, by names from the top ([] the top; LibraryFolders.swift). Nil until
    /// it has one: then it is worked out once from `location` (LibraryTree.defaultFolder) and is its own from then on.
    var folder: [String]?
    /// When it was last moved by the user (here, or on the device whose configuration file brought the move); nil
    /// while it lies where the default rule put it. A file older than this does not move it back.
    var folderChanged: Date?
    /// Size and SHA-256 of original.pdf, to recognise the same PDF on import; nil until needed.
    var originalSize: Int64?
    var originalHash: String?
    /// Its MD5 (Drive's md5Checksum), to recognise it among the app's files in Drive; nil until needed.
    var originalMD5: String?
    /// The app's own copy of the original in its Drive folder (DriveTree.swift); for a PDF pasted or imported from
    /// outside Drive the original the app uploaded, `driveFileID` itself. Nil until there is one.
    var originalCopyID: String?
    /// The start of the text of page 1, white space as single spaces (LibrarySorting.swift); "" when the page has
    /// none, nil until it was read. Kept apart from the entry (page-texts.json), so that the index stays small.
    var firstPageText: String?
    /// Drive's md5Checksum of the copy with notes as this library last uploaded or downloaded it (NotesSync.swift): a
    /// different one in Drive was written elsewhere since (another iPad, another data container) and is never
    /// overwritten. Nil until known (documents from before 0.9.3: worked out at their next upload).
    var notesMD5: String?
    /// Set when another device's notes were found in Drive at an upload: these notes went into a copy of their own.
    var notesConflict: NotesConflict?
    /// The library (LibraryIdentity.id) the document came into; for telling data containers apart afterwards.
    var addedIn: String?
    /// When the user last brought it in by hand (imported, made, taken back from the trash or a lost directory): a
    /// deletion in another library before that no longer keeps it out of new ones (DocumentTombstone). Nil for one only
    /// brought back by the sync.
    var revivedAt: Date?

    private enum CodingKeys: String, CodingKey {
        case id, name, driveFileID, driveParentID, annotatedFileID, added, lastOpened, lastPage, pageCount, changeCounter, syncedCounter,
             lastSynced, lastError, originalPending, copyInAppFolder, zoom, reviewPresets, reviewPrompt, lastChanged, trashedAt,
             location, folder, folderChanged, originalSize, originalHash, originalCopyID, originalMD5, notesMD5, notesConflict, addedIn,
             revivedAt
    }

    var reviewInstructions: String { ReviewPresets.instructions(selected: reviewPresets ?? [], custom: reviewPrompt) }

    var needsSync: Bool { changeCounter != syncedCounter || originalPending == true }

    var isTrashed: Bool { trashedAt != nil }

    /// For sorting by "zuletzt geändert": the last change of the notes, else when the document came.
    var changedDate: Date { lastChanged ?? added }
}

/// The files of one document.
struct DocFiles {
    let dir: URL

    var original: URL { dir.appendingPathComponent("original.pdf") }
    var thumbnail: URL { dir.appendingPathComponent("thumb.png") }
    /// The copy with notes as last uploaded; the Files app shows a clone of it.
    var annotated: URL { dir.appendingPathComponent("annotated.pdf") }
    var meta: URL { dir.appendingPathComponent(LibraryStore.metaName) }
}

/// The documents, the trash and the open tabs. Disk layout, start-up checks and deleting for good:
/// LibraryStore.swift.
@MainActor
final class Library: ObservableObject {
    /// The documents in the library, in the order they came; not those in the trash.
    @Published private(set) var docs: [Doc] = []
    /// Documents in the trash, in the order they went there. Deleted for good 30 days later.
    @Published private(set) var trash: [Doc] = []
    /// Documents kept open side by side in the reader, in the order they were opened.
    @Published private(set) var tabs: [UUID] = []
    /// Directories that belong to no document (found at the start), with notes, an original or neither; left as
    /// they are until taken back (`recover`) or, holding neither, removed (`removeEmptyOrphans`).
    @Published private(set) var orphans: [LibraryStore.Orphan] = []
    /// What the last check of the directories found and did.
    @Published private(set) var report = LibraryStore.Report()
    /// The index or a document's meta.json could not be written (the disk full, say): told in the library, tried again.
    @Published private(set) var saveFailure: String?
    /// The index or the documents' folder was there but could not be read at the start (LibraryStore.Opened.unreadable):
    /// nothing is written, so that what is on disk is not replaced by an empty library. Until a start (or `rebuild`)
    /// reads it.
    @Published private(set) var readOnly = false
    private var retryTask: Task<Void, Never>?
    /// The library's own folders, each by its path of names from the top, the folders above included, empty ones too;
    /// parents before what lies in them (LibraryFolders.swift). The documents' `folder` says where each lies.
    @Published private(set) var folders: [[String]] = []
    /// Folders removed lately by the user, here or on another device (FolderTombstone): the configuration file tells
    /// them on, and only these go when a newer file no longer lists them.
    private(set) var removedFolders: [FolderTombstone] = []
    /// Called after every change to the own folders: a document moved or given its first folder, a folder made,
    /// renamed, moved or deleted (AppModel.foldersDidChange). Not called for what the start itself worked out.
    var foldersDidChange: ((FolderChange) -> Void)?
    /// Called for every document that comes into the library (`add`), with where it came from: the one place that
    /// learns of new documents (the automatic filing, LibrarySorting.swift).
    var documentAdded: ((Doc, AddOrigin) -> Void)?

    enum AddOrigin: Equatable, Sendable {
        /// Brought in by the user: from Drive, the Files app, another app, a drop, the clipboard.
        case imported
        /// Brought back: named in the configuration file (a new installation, another iPad).
        case restored
        /// Taken back from a directory nobody knew.
        case recovered
        /// Made in the app: a new document from a template, put where the user asked (TemplateViews.swift).
        case created
    }
    private static let tabsKey = "openTabs"

    let store: LibraryStore
    /// The clock; the tests move it by hand.
    let now: () -> Date
    private let defaults: UserDefaults
    /// Drive file IDs of documents deleted for good here.
    private var deleted: [String: Date] = [:]
    /// Writes the index and the documents' entries off the main thread, in order (LibraryStore.swift).
    private let writer: LibraryWriter
    private var saveTask: Task<Void, Never>?
    /// This library's ID (LibraryIdentity), read once.
    private lazy var identityID: String = store.identity(now: now()).id

    init(root: URL = LibraryStore.defaultRoot, defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        store = LibraryStore(root: root)
        writer = LibraryWriter(store: store)
        self.defaults = defaults
        self.now = now
        writer.onResult = { [weak self] complete in
            Task { @MainActor in self?.saved(complete) }
        }
        load(store.open(now: now()))
        let stored = defaults.stringArray(forKey: Self.tabsKey) ?? []
        tabs = stored.compactMap(UUID.init(uuidString:)).filter { id in docs.contains { $0.id == id } }
    }

    private func load(_ opened: LibraryStore.Opened) {
        readOnly = opened.unreadable
        if readOnly {
            saveFailure = tr("Die Bibliothek auf dem iPad konnte nicht gelesen werden. Bitte PenPDF ganz beenden und neu starten; bis dahin wird nichts gespeichert oder abgeglichen.")
        }
        // The text of page 1 is kept apart from the entries.
        let texts = store.readPageTexts()
        var all = opened.docs
        for i in all.indices { all[i].firstPageText = texts[all[i].id] }
        docs = all.filter { $0.trashedAt == nil }
        trash = all.filter { $0.trashedAt != nil }
        deleted = opened.deleted
        orphans = opened.orphans
        report = opened.report
        let empty = store.readFolders()
        writer.reset(docs: all, texts: texts, folders: empty)
        // The list as kept, then the documents' folders; a folder spelt two ways (another iPad, an older file) is one.
        let tree = OwnFolders(paths: empty, documents: placements())
        folders = tree.paths
        removedFolders = store.readRemovedFolders()
        if takeOver(tree) { saveNow() }
    }

    func openTab(_ id: UUID) {
        guard !tabs.contains(id), doc(id) != nil else { return }
        tabs.append(id)
        saveTabs()
    }

    /// Closes a tab and names the one to show instead: its right neighbour, else the left one.
    @discardableResult
    func closeTab(_ id: UUID) -> UUID? {
        guard let index = tabs.firstIndex(of: id) else { return tabs.last }
        tabs.remove(at: index)
        saveTabs()
        return index < tabs.count ? tabs[index] : tabs.last
    }

    func setTabs(_ ids: [UUID]) {
        let valid = ids.filter { doc($0) != nil }
        guard valid != tabs else { return }
        tabs = valid
        saveTabs()
    }

    /// Takes over what the configuration file says about a document, its own folder too (when the file names one and
    /// it was not moved here since: `fileDate` is the file's time, for a file that does not tell when the document
    /// was moved). The app's copy of the original another iPad names is taken by `ConfigStore` once Drive confirmed it.
    func applyState(_ state: ConfigDocument, to id: UUID, fileDate: Date? = nil) {
        update(id) {
            $0.lastPage = state.page
            if let zoom = state.zoom { $0.zoom = zoom }
            if let opened = state.lastOpened { $0.lastOpened = opened }
            $0.reviewPresets = state.reviewPrompts.isEmpty ? nil : state.reviewPrompts
            $0.reviewPrompt = state.reviewPrompt
        }
        guard let folder = state.folder, let doc = doc(id) ?? trashed(id), Self.takesFolder(state, over: doc, fileDate: fileDate) else { return }
        let stamp = state.folderChanged ?? fileDate
        changeFolders(.configuration, stamps: stamp.map { [id: $0] } ?? [:]) { $0.place(id, in: folder) }
    }

    /// Whether the folder a file names for a document is taken: unless the document was moved here at or after the
    /// time the file's device moved it (or, when the file does not tell, wrote the file).
    static func takesFolder(_ state: ConfigDocument, over doc: Doc, fileDate: Date?) -> Bool {
        guard let mine = doc.folderChanged else { return true }
        guard let theirs = state.folderChanged ?? fileDate else { return false }
        return theirs > mine
    }

    private func saveTabs() {
        defaults.set(tabs.map(\.uuidString), forKey: Self.tabsKey)
    }

    var sorted: [Doc] { docs.sorted { $0.lastOpened > $1.lastOpened } }

    func files(for id: UUID) -> DocFiles { DocFiles(dir: store.directory(for: id)) }

    /// A document in the library (not one in the trash).
    func doc(_ id: UUID) -> Doc? { docs.first { $0.id == id } }

    func doc(driveFileID: String) -> Doc? { docs.first { $0.driveFileID == driveFileID } }

    func trashed(_ id: UUID) -> Doc? { trash.first { $0.id == id } }

    func trashed(driveFileID: String) -> Doc? { trash.first { $0.driveFileID == driveFileID } }

    /// The document one of whose files in Drive this is: its original, its copy with notes, the app's copy of its
    /// original. In the library first, then in the trash (`inTrash`).
    func doc(anyFileID id: String) -> (doc: Doc, inTrash: Bool)? {
        func owns(_ doc: Doc) -> Bool { doc.driveFileID == id || doc.annotatedFileID == id || doc.originalCopyID == id }
        if let doc = docs.first(where: owns) { return (doc, false) }
        return trash.first(where: owns).map { ($0, true) }
    }

    /// In the trash here, or deleted for good here: another device's list does not bring it back.
    func isGone(driveFileID: String) -> Bool { trashed(driveFileID: driveFileID) != nil || deleted[driveFileID] != nil }

    /// The documents the user deleted here, for the configuration file (DocumentTombstone): those in the trash, since
    /// they went there, and those deleted for good. Not one that never reached Drive.
    var removedDocuments: [DocumentTombstone] {
        var dates = deleted
        for doc in trash where !doc.driveFileID.hasPrefix("local-") {
            let date = doc.trashedAt ?? now()
            dates[doc.driveFileID] = max(dates[doc.driveFileID] ?? date, date)
        }
        return dates.filter { !$0.key.hasPrefix("local-") }.map { DocumentTombstone(driveFileID: $0.key, date: $0.value) }
    }

    /// When the documents of the library were last brought in by hand (`Doc.revivedAt`), by Drive file ID.
    var revivedDocuments: [String: Date] {
        var dates: [String: Date] = [:]
        for doc in docs { if let date = doc.revivedAt { dates[doc.driveFileID] = max(dates[doc.driveFileID] ?? date, date) } }
        return dates
    }

    /// A document taken in anew from Drive is no longer one deleted here.
    func forgetDeletion(driveFileID: String) {
        guard deleted[driveFileID] != nil else { return }
        deleted[driveFileID] = nil
        store.writeDeleted(deleted)
    }

    /// The original is on disk (an entry whose directory was lost has none until it is fetched again).
    func hasOriginal(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: files(for: id).original.path) }

    /// A place to download into before the document exists.
    func prepareFiles(for id: UUID) throws -> DocFiles {
        let f = files(for: id)
        try FileManager.default.createDirectory(at: f.dir, withIntermediateDirectories: true)
        return f
    }

    /// Takes a document into the library; returns it as it lies there (with its first folder, when its place is known).
    @discardableResult
    func add(_ doc: Doc, origin: AddOrigin = .imported) -> Doc {
        var doc = doc
        doc.trashedAt = nil
        // Which library (data container) it came into: tells containers apart afterwards (LaunchJournal.swift).
        if doc.addedIn == nil { doc.addedIn = identityID }
        // Brought in by hand: a deletion elsewhere before now no longer counts. Not for one the sync brings back.
        if origin != .restored { doc.revivedAt = now() }
        docs.append(doc)
        forgetDeletion(driveFileID: doc.driveFileID)
        settleFolder(of: doc.id)
        saveNow()
        let added = self.doc(doc.id) ?? doc
        documentAdded?(added, origin)
        return added
    }

    /// Changes a document in the library or in the trash. Whether it lies in the trash is not changed here.
    func update(_ id: UUID, _ change: (inout Doc) -> Void) {
        if let i = docs.firstIndex(where: { $0.id == id }) {
            change(&docs[i])
            docs[i].trashedAt = nil
            if docs[i].folder == nil, docs[i].location != nil { settleFolder(of: id) }
        } else if let i = trash.firstIndex(where: { $0.id == id }) {
            let trashed = trash[i].trashedAt
            change(&trash[i])
            trash[i].trashedAt = trashed
            if trash[i].folder == nil, trash[i].location != nil { settleFolder(of: id) }
        } else {
            return
        }
        scheduleSave()
    }

    // MARK: Trash

    /// Out of the library into the trash: its tab closes, it is no longer uploaded, nothing changes in Drive.
    /// Everything stays where it is on disk.
    func moveToTrash(_ id: UUID) {
        guard let index = docs.firstIndex(where: { $0.id == id }) else { return }
        var doc = docs.remove(at: index)
        doc.trashedAt = now()
        trash.append(doc)
        closeTab(id)
        saveNow()
    }

    func restoreFromTrash(_ id: UUID) {
        guard let index = trash.firstIndex(where: { $0.id == id }) else { return }
        var doc = trash.remove(at: index)
        doc.trashedAt = nil
        // Back by the user's hand: its deletion no longer counts anywhere (ConfigStore, DocumentTombstone).
        doc.revivedAt = now()
        docs.append(doc)
        forgetDeletion(driveFileID: doc.driveFileID)
        // Back into its folder, made again if it was deleted meanwhile.
        if let folder = doc.folder, OwnFolders(paths: folders).existing(folder) == nil { changeFolders { $0.place(id, in: folder) } }
        saveNow()
    }

    /// Deletes documents in the trash for good (LibraryStore.purge). Drive is not touched here.
    func deleteForGood(_ ids: [UUID]) {
        guard !readOnly else { return }
        let ids = ids.filter { trashed($0) != nil }
        guard !ids.isEmpty else { return }
        saveNow()
        guard let rest = store.purge(ids, from: docs + trash, deleted: &deleted, now: now()) else { return }
        docs = rest.filter { $0.trashedAt == nil }
        trash = rest.filter { $0.trashedAt != nil }
        // The index was written by the purge: the writer reads it again.
        writer.forgetIndex(keeping: Set(rest.map(\.id)))
        saveNow()
    }

    /// Deletes what lay in the trash for 30 days; returns those deleted.
    @discardableResult
    func purgeExpired() -> [UUID] {
        let expired = trash.filter { LibraryStore.isExpired($0, now: now()) }.map(\.id)
        deleteForGood(expired)
        return expired.filter { trashed($0) == nil }
    }

    func emptyTrash() { deleteForGood(trash.map(\.id)) }

    /// Days the document has left in the trash, begun days counted.
    func daysLeft(_ doc: Doc) -> Int { LibraryStore.daysLeft(doc, now: now()) }

    // MARK: Own folders

    /// A new folder named `name` in `parent` ([] the top); refuses a name that is no folder name or is taken there.
    @discardableResult
    func createFolder(named name: String, in parent: [String]) throws -> [String] {
        var made: [String] = []
        try changeFolders { tree in
            let result = try tree.create(name, in: parent)
            made = result.path
            return result.change
        }
        return made
    }

    /// Documents (in the library or the trash) into `folder`, made when it is missing.
    @discardableResult
    func moveDocuments(_ ids: [UUID], to folder: [String]) -> FolderChange {
        changeFolders { $0.move(documents: ids, to: folder) }
    }

    /// Many documents, each into its folder (made when missing), as one change: the sorting (LibrarySorting.swift).
    @discardableResult
    func moveDocuments(_ moves: [UUID: [String]]) -> FolderChange {
        changeFolders { tree in
            var change = FolderChange()
            for (id, folder) in moves.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
                let one = tree.move(documents: [id], to: folder)
                change.documents.merge(one.documents) { _, new in new }
                change.created += one.created
            }
            return change
        }
    }

    /// Renames a folder; what lies in it follows. A folder of that name beside it takes in what it held.
    @discardableResult
    func renameFolder(_ path: [String], to name: String) throws -> FolderChange {
        try changeFolders { try $0.rename(path, to: name) }
    }

    /// Moves a folder into `parent` ([] the top); what lies in it follows. A folder of its name there takes it in.
    @discardableResult
    func moveFolder(_ path: [String], into parent: [String]) throws -> FolderChange {
        try changeFolders { try $0.move(folder: path, into: parent) }
    }

    /// Deletes a folder. Nothing is lost: what lay in it moves up into the folder above.
    @discardableResult
    func deleteFolder(_ path: [String]) -> FolderChange {
        changeFolders { $0.delete(path) }
    }

    /// The folders of another iPad's configuration (newer than this one's): its list (nil: the file has none, the
    /// list here stays), the folder of each document it names (`documents`, those the file may move: ConfigStore
    /// leaves out what was moved here since; `stamps` when the file's device moved them) and the folders removed
    /// there (`removed`). Documents it does not name stay where they are. A folder here the file does not list goes
    /// only when it was removed there (or on a device before it) and nothing lies in it any more: a list without it
    /// may simply be older than the folder.
    @discardableResult
    func adoptFolders(_ paths: [[String]]?, documents: [UUID: [String]], stamps: [UUID: Date] = [:],
                      removed: [FolderTombstone] = []) -> FolderChange {
        let tombstones = FolderTombstone.merged(removedFolders, removed, existing: [], now: now())
        return changeFolders(.configuration, stamps: stamps, removed: removed) { tree in
            var change = FolderChange()
            // Where every document lies afterwards: as here, unless the file says otherwise.
            var final = tree.documents
            for (id, folder) in documents { final[id] = folder }
            let next: OwnFolders
            if let paths {
                let wanted = OwnFolders(paths: paths)
                let gone = tree.paths.filter { path in
                    wanted.existing(path) == nil && !final.values.contains { OwnFolders.path($0, isIn: path) }
                        && tombstones.contains { $0.covers(path) }
                }
                // Only the uppermost of what goes is told; what lay in it went along.
                change.folders = gone.filter { path in !gone.contains { $0.count < path.count && OwnFolders.path(path, isIn: $0) } }
                    .map { FolderChange.FolderMove(from: $0, to: nil) }
                let goneKeys = Set(gone.map(FolderName.keys))
                // The file's spelling first: where both have a folder spelt differently, the file's wins.
                next = OwnFolders(paths: paths + tree.paths.filter { !goneKeys.contains(FolderName.keys($0)) }, documents: final)
            } else {
                next = OwnFolders(paths: tree.paths, documents: final)
            }
            for (id, now) in next.documents where tree.documents[id] != now {
                change.documents[id] = FolderChange.DocumentMove(from: tree.documents[id], to: now)
            }
            change.created = next.paths.filter { tree.existing($0) == nil }
            tree = next
            return change
        }
    }

    /// Where every document that has a folder lies, the trash included.
    private func placements() -> [UUID: [String]] {
        var result: [UUID: [String]] = [:]
        for doc in docs + trash { if let folder = doc.folder { result[doc.id] = folder } }
        return result
    }

    /// Runs one operation on the own folders and takes its result over: the list, the documents' folders and when
    /// they were moved (now, by the user; `stamps`, from another device's file), the folders removed (FolderTombstone:
    /// the user's here, `removed` from a file; one made again is no longer removed), the disk (at once, or with the
    /// next save when `saveAtOnce` is false), and the one call that tells of it (`foldersDidChange`).
    @discardableResult
    func changeFolders(_ cause: FolderChange.Cause = .user, saveAtOnce: Bool = true, stamps: [UUID: Date] = [:],
                               removed: [FolderTombstone] = [],
                               _ operation: (inout OwnFolders) throws -> FolderChange) rethrows -> FolderChange {
        var tree = OwnFolders(paths: folders, documents: placements())
        var change = try operation(&tree)
        change.cause = cause
        let listChanged = tree.paths != folders
        if listChanged { folders = tree.paths }
        var docsChanged = takeOver(tree)
        var when = stamps
        if cause == .user { for id in change.documents.keys { when[id] = now() } }
        if stampFolders(when) { docsChanged = true }
        let gone = (cause == .user ? change.folders.map { FolderTombstone(path: $0.from, date: now()) } : []) + removed
        let tombstones = FolderTombstone.merged(removedFolders, gone, existing: folders, now: now())
        if tombstones != removedFolders {
            removedFolders = tombstones
            store.writeRemovedFolders(tombstones)
        }
        if listChanged || docsChanged {
            if saveAtOnce { saveNow() } else { scheduleSave() }
        }
        if !change.isEmpty { foldersDidChange?(change) }
        return change
    }

    /// Notes when documents were moved; true when one changed.
    private func stampFolders(_ when: [UUID: Date]) -> Bool {
        guard !when.isEmpty else { return false }
        var changed = false
        for i in docs.indices {
            if let date = when[docs[i].id], docs[i].folderChanged != date {
                docs[i].folderChanged = date
                changed = true
            }
        }
        for i in trash.indices {
            if let date = when[trash[i].id], trash[i].folderChanged != date {
                trash[i].folderChanged = date
                changed = true
            }
        }
        return changed
    }

    /// The documents' folders as `tree` has them; true when one changed.
    @discardableResult
    private func takeOver(_ tree: OwnFolders) -> Bool {
        var changed = false
        for i in docs.indices {
            if let folder = tree.documents[docs[i].id], folder != docs[i].folder {
                docs[i].folder = folder
                changed = true
            }
        }
        for i in trash.indices {
            if let folder = tree.documents[trash[i].id], folder != trash[i].folder {
                trash[i].folder = folder
                changed = true
            }
        }
        return changed
    }

    /// A document without a folder whose place in Drive is known gets its first folder from there, once; a folder a
    /// document names that is not listed (an entry taken back) is listed. Saved with the next save: whoever calls
    /// this saves (add at once, update within a second), and a start cut short works the same folder out again.
    private func settleFolder(of id: UUID) {
        guard let doc = doc(id) ?? trashed(id) else { return }
        if let folder = doc.folder {
            if OwnFolders(paths: folders).existing(folder) == nil { changeFolders(saveAtOnce: false) { $0.place(id, in: folder) } }
        } else if let location = doc.location {
            changeFolders(.defaultFolder, saveAtOnce: false) { $0.place(id, in: LibraryTree.defaultFolder(for: location)) }
        }
    }

    // MARK: Repairs

    /// Checks the library against its directories again, as every start does: takes back entries lost from the
    /// index, writes missing meta.json files, lists directories nobody knows. Deletes nothing but what lay in the
    /// trash for 30 days.
    @discardableResult
    func rebuild() -> LibraryStore.Report {
        saveNow()
        load(store.open(now: now()))
        let valid = tabs.filter { doc($0) != nil }
        if valid != tabs {
            tabs = valid
            saveTabs()
        }
        return report
    }

    /// Takes a directory nobody knew back as a document: under the name and Drive file its damaged meta.json still
    /// tells, else as "Wiederhergestellt …", waiting like a pasted PDF to be put into the app's Drive folder once.
    /// Nil when it has no original to show.
    @discardableResult
    func recover(_ orphan: LibraryStore.Orphan) -> Doc? {
        guard orphans.contains(where: { $0.id == orphan.id }), doc(orphan.id) == nil, trashed(orphan.id) == nil,
              hasOriginal(orphan.id) else { return nil }
        let dir = files(for: orphan.id).dir
        let known = orphan.driveFileID.flatMap { id -> String? in
            id.hasPrefix("local-") || doc(driveFileID: id) != nil || trashed(driveFileID: id) != nil ? nil : id
        }
        let date = orphan.modified ?? now()
        let stamp = date.formatted(.dateTime.day().month().year().locale(AppLanguage.locale))
        var doc = Doc(name: orphan.name ?? tr("Wiederhergestellt \(stamp)"), driveFileID: known ?? "local-\(orphan.id.uuidString)", driveParentID: nil)
        doc.id = orphan.id
        doc.added = date
        doc.lastOpened = date
        doc.lastChanged = LibraryStore.notesDate(in: dir)
        if known == nil {
            doc.originalPending = true
            doc.location = .imported
        }
        // Notes kept only as copies (no layout.json: the reader and the export would see none) come back first, from
        // the newest copy; ink without its layout is kept aside, not overwritten.
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: dir.appendingPathComponent("layout.json").path), let newest = NotesBackup.entries(in: dir).last {
            let ink = dir.appendingPathComponent("ink.drawing")
            if fileManager.fileExists(atPath: ink.path) {
                try? fileManager.copyItem(at: ink, to: dir.appendingPathComponent("ink.kept-\(UUID().uuidString.prefix(8)).drawing"))
            }
            try? NotesBackup.restore(newest, in: dir, now: now())
        }
        // Notes found go up with the next sync; incomplete ones never (NotesSync.incompleteNotes) until put back
        // (AppModel.recover, from the copy with notes beside them).
        if store.hasNotes(dir), !NotesSync.incompleteNotes(in: dir) { doc.changeCounter = 1 }
        orphans.removeAll { $0.id == orphan.id }
        return add(doc, origin: .recovered)
    }

    /// Removes the directories nobody knows that hold neither notes nor an original (a download cut short);
    /// returns the bytes freed.
    @discardableResult
    func removeEmptyOrphans() -> Int64 {
        let candidates = orphans.filter { !$0.hasNotes && !$0.hasOriginal }.map(\.id)
        let freed = store.removeEmptyOrphans(candidates, now: now())
        orphans.removeAll { candidates.contains($0.id) && !store.isDirectory(store.directory(for: $0.id)) }
        return freed
    }

    // MARK: Storage

    /// What the library takes on disk, worked out off the main thread.
    func storageReport() async -> LibraryStore.StorageReport {
        let store = store, active = docs.map(\.id), trashed = trash.map(\.id), orphans = orphans.map(\.id)
        return await Task.detached(priority: .utility) {
            store.storageReport(active: active, trashed: trashed, orphans: orphans)
        }.value
    }

    /// Removes the pictures in the library and what imports and uploads left behind; returns the bytes freed.
    /// The pictures are drawn anew by whoever shows them (AppModel.redrawThumbnails).
    func removeThumbnailsAndCaches(temporary: URL = FileManager.default.temporaryDirectory) async -> Int64 {
        let store = store, ids = (docs + trash).map(\.id), now = now()
        return await Task.detached(priority: .utility) {
            store.removeThumbnails(of: ids) + store.removeTemporaryFiles(now: now, temporary: temporary)
        }.value
    }

    /// Thins out the copies of the notes of documents not opened for 90 days whose notes are all in Drive:
    /// the newest three and the fullest stay (LibraryStore.backupsToThin). Returns the bytes freed.
    func thinBackups() async -> Int64 {
        let store = store, docs = docs, now = now()
        return await Task.detached(priority: .utility) { store.thinBackups(of: docs, now: now) }.value
    }

    // MARK: Saving

    /// Ink changes come in quick succession while writing; the index is written at most once a second, off the main
    /// thread (LibraryWriter: in order, after what was handed over before).
    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            self?.save(wait: false)
        }
    }

    /// Writes the index, the meta.json of every document whose entry changed, the texts of the first pages and the
    /// folders no document lies in; returns once they are on disk.
    func saveNow() { save(wait: true) }

    /// Waits until what was handed over to be written is on disk (the app going to the background).
    func flush() { writer.flush() }

    /// After every write: a failed one is told and tried again a few seconds later (the writer writes what differs from
    /// what reached the disk).
    private func saved(_ complete: Bool) {
        guard !complete else {
            if !readOnly { saveFailure = nil }
            return
        }
        saveFailure = tr("Die Bibliothek konnte nicht auf dem iPad gespeichert werden (Speicher voll?). Es wird weiter versucht; bitte Platz schaffen.")
        guard retryTask == nil else { return }
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            self?.retryTask = nil
            self?.save(wait: false)
        }
    }

    private func save(wait: Bool) {
        saveTask?.cancel()
        saveTask = nil
        guard !readOnly else { return }
        let all = docs + trash
        let used = Set(all.compactMap(\.folder).flatMap { path in path.indices.map { FolderName.keys(Array(path[...$0])) } })
        writer.write(all, emptyFolders: folders.filter { !used.contains(FolderName.keys($0)) }, wait: wait)
    }
}

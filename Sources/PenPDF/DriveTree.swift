import Foundation

//  The library's own folders in Drive. Under the app's folder "PenPDF" the app keeps the same tree as the library
//  (LibraryFolders.swift) and lays its own files of each document into the document's folder: the copy with notes
//  "<Name> (Notizen).pdf" and its own copy of the original "<Name>.pdf" (uploaded once per document, lazily, from the
//  original on the iPad; for a PDF pasted or imported from outside Drive the original the app uploaded is that copy).
//  The user's originals elsewhere in Drive are never moved, renamed, changed or deleted: every change goes through
//  `write`, which refuses whatever Drive did not say the app made (isAppAuthorized) and the app did not make itself.
//
//  What the user does in Drive is respected: a file of the app's the user moved out of "PenPDF", or put into the
//  trash (by itself or with a folder; the app knows what it trashed itself), is left where it is and no longer
//  looked after (not moved back, not restored, its copy of the original not made anew). A folder the user trashed or
//  moved away is made anew only when a file needs it. A "PenPDF" that went to the trash is left there with all in it;
//  a new one comes only when something new must go up (a copy with notes, the configuration), and the settings say so.
//
//  Only the renames wait in a queue: every run compares what the library wants (its folders, the folder of each
//  document) with what the app last saw in Drive (drive-tree.json) and does what differs, saving after every step.
//  A run cut short anywhere (killed, offline, the requests of a run used up) goes on with the next one and makes
//  nothing twice: a folder is looked for by name before one is made, a copy by the original it stems from
//  (appProperties) before one is uploaded. A folder renamed or moved in the library is renamed or moved in Drive in
//  one step (`note`), with everything in it; one renamed, moved or deleted on another iPad (its configuration) is that
//  iPad's to change in Drive, this one only finds it again. A step that fails for one item (a folder, a file, a
//  rename) is noted and the run goes on with the rest; after three failures the item waits for the next check. On
//  the first run, once a day and when asked ("Drive-Ordner jetzt abgleichen") the whole tree is checked: a folder
//  renamed in Drive gets the library's name back, same-named folders made at once by two devices become one (the
//  older stays; the other is emptied and trashed). Folders the app made that the library no longer has are trashed
//  once empty; anything the app did not make keeps them. The copies of the originals go up only with room to spare in
//  Drive (`reserve`), over Wi-Fi unless allowed otherwise, a large one failed not again before a day.
//  Foundation only; the tests run it against the stand-in Drive.

/// What Drive tells about an item of the app's folder tree (`DriveClient.treeFields`).
struct DriveTreeItem: Equatable, Sendable {
    var id: String
    var name: String
    var mimeType: String
    var parents: [String] = []
    var trashed = false
    /// Trashed by itself, not only along with a folder above it.
    var explicitlyTrashed = false
    /// Drive's isAppAuthorized: made (or opened) by this app.
    var own = false
    var created: Date?
    var size: Int64?
    /// The original an app's copy of an original stems from (appProperties), nil for anything else.
    var source: String?
    /// Drive's md5Checksum of the content, and when it last changed.
    var md5: String?
    var modified: Date?

    var isFolder: Bool { mimeType == DriveFile.folderMimeType }
}

/// How much the user's Drive holds and may hold, in bytes; no `limit` for unlimited storage.
struct DriveQuota: Equatable, Sendable {
    var limit: Int64?
    var usage: Int64
}

/// What the tree needs of Drive: the Drive client, in the tests against the stand-in.
protocol DriveTreeRemote: AnyObject {
    /// The app's folder "PenPDF" at the top of My Drive (made when there is none).
    func appFolderID() async throws -> String
    /// The app's folder "PenPDF" at the top of My Drive, not in the trash; nil when there is none (nothing is made).
    func treeAppFolder() async throws -> String?
    /// The items directly in a folder, not trashed, oldest first.
    func treeChildren(of folderID: String) async throws -> [DriveTreeItem]
    /// Nil when Drive does not show it (404).
    func treeItem(_ id: String) async throws -> DriveTreeItem?
    func treeCreateFolder(named name: String, in parentID: String) async throws -> DriveTreeItem
    /// Renames and/or moves an item in one request; `restore` takes it out of the trash at the same time.
    func treeUpdate(_ id: String, name: String?, addParent: String?, removeParents: [String], restore: Bool) async throws -> DriveTreeItem
    func treeTrash(_ id: String) async throws
    /// The app's copies of the original `source`, wherever they lie, oldest first.
    func treeCopies(of source: String) async throws -> [DriveTreeItem]
    /// A resumable upload; `resume` goes on with a session begun earlier, `began` keeps a new one for later.
    func treeUpload(name: String, copyOf source: String, in parentID: String, from file: URL, resume: UploadSession?,
                    began: @escaping @Sendable (UploadSession) async -> Void) async throws -> DriveTreeItem
    /// How much Drive holds and may hold.
    func treeQuota() async throws -> DriveQuota
    /// The PDFs of exactly this name anywhere in My Drive, not trashed (DriveRecovery: a PDF imported again).
    func treeOwnPDFs(named name: String) async throws -> [DriveTreeItem]
    func treeDownload(_ id: String, to destination: URL) async throws
}

/// What the app last saw of its folder tree in Drive, and the renames still to make; kept as drive-tree.json. What
/// later versions added is optional, so that the file of an earlier one is read as it is.
struct DriveTreeState: Codable, Equatable {
    struct Folder: Codable, Equatable {
        var id: String
        /// As spelt in Drive.
        var name: String
        var parent: String
    }

    struct File: Codable, Equatable {
        /// The folder it was last seen in; nil when that is not known.
        var parent: String?
        /// The app's own (made here, or Drive said so).
        var own: Bool
        /// Gone (deleted, or trashed by the user) or not the app's: not looked at again before the next check.
        var gone: Bool?
        /// Left to the user (moved out of the app's folder, or into the trash): never moved, restored or made anew.
        var released: Bool?
        /// Failed steps in a row; from `DriveTreeSync.maxFailures` on it waits for the next check.
        var failures: Int?
    }

    /// A folder renamed, moved or deleted in the library, to be done in Drive in one step.
    struct Hint: Codable, Equatable {
        var from: [String]
        /// Nil: deleted; what lay in it moved up a level.
        var to: [String]?
        var failures: Int?
    }

    struct Counts: Codable, Equatable {
        var created = 0, renamed = 0, moved = 0, trashed = 0, merged = 0, copies = 0, foreign = 0
    }

    /// Why the copies of the originals wait.
    enum CopiesPause: String, Codable, Equatable {
        /// Drive would keep less than the reserve free (`DriveTreeSync.reserve`), or refused for a full storage.
        case quota
        /// Only mobile data (or Low Data Mode) at hand, and copies go over Wi-Fi only.
        case wifi

        var text: String {
            switch self {
            case .quota: return tr("Kopien pausiert: zu wenig Platz in Google Drive")
            case .wifi: return tr("Kopien pausiert: wartet auf WLAN")
            }
        }
    }

    /// The app's folder "PenPDF".
    var root: String?
    /// The library's folders in Drive, by their key (`DriveTreeSync.key`).
    var folders: [String: Folder] = [:]
    /// Folders the app made that no library folder uses any more (ID → the folder above): trashed once empty.
    var stale: [String: String] = [:]
    /// The app's own files of the documents, by Drive ID.
    var files: [String: File] = [:]
    var hints: [Hint] = []
    /// The last check of the whole tree.
    var checked: Date?
    var lastRun: Date?
    /// What the last run could not do; nil when it went through (or only stopped at its requests' limit).
    var lastError: String?
    /// The last run stopped at its requests' limit: the next one goes on.
    var unfinished: Bool?
    var lastCounts = Counts()
    /// Keys of library folders whose folder in Drive the user trashed or moved away: made anew only for a file.
    var released: [String: Date]?
    /// Keys of library folders another device removed (renamed, moved, deleted; its configuration told): that
    /// device changes their folders in Drive, this one never trashes them.
    var leftToOthers: [String: Date]?
    /// What the app put into the trash itself (ID → when): what else lies there, the user put there.
    var appTrashed: [String: Date]?
    /// Failures in a row of making a library folder, by key.
    var folderFailures: [String: Int]?
    /// Copies of originals whose upload failed (original's ID → when): not tried again before a day.
    var copyFailures: [String: Date]?
    /// Uploads of copies broken off (original's ID → its session): the next try goes on where it broke off.
    var uploads: [String: UploadSession]?
    var copiesPaused: CopiesPause?
    /// What became of the app's folder "PenPDF" when the user trashed it or moved it away, for the settings.
    var rootNote: String?
}

/// What the app's folder in Drive should hold (`Library.driveTreePlan`).
struct DriveTreePlan: Equatable {
    enum Kind: String, Equatable {
        case notes, original
    }

    struct File: Equatable {
        var id: String
        var doc: UUID
        var kind: Kind
        var folder: [String]
    }

    /// A document without a copy of its original in the app's folder.
    struct Copy: Equatable {
        var doc: UUID
        /// "<Name>.pdf".
        var name: String
        /// The original in Drive; the copy is found again by it.
        var source: String
        var folder: [String]
        var original: URL
        /// The original may be the app's own upload (a PDF from outside Drive): then it is the copy.
        var maybeOwn: Bool
        /// A copy may be uploaded (the switch is on).
        var upload: Bool
    }

    /// The library's folders, parents first.
    var folders: [[String]]
    var files: [File] = []
    var copies: [Copy] = []
}

@MainActor
final class DriveTreeSync {
    enum Stop: Error, Equatable {
        /// The requests of this run are used up; the next run goes on.
        case budget
        /// The tests' stand-in for the app being killed right after Drive did something.
        case crash
    }

    /// Refused before any request: not the app's.
    struct NotOwn: Error {}

    struct Options {
        /// Check the whole tree now, not only once a day.
        var check = false
        /// Copies of originals to upload at most (0: none).
        var copies = 0
        /// Bytes of copies per run; the first copy goes up whatever its size (if Drive has room for it).
        var copyBytes: Int64 = 150_000_000
        /// Requests per run (a check of the tree gets one more per folder).
        var budget = 300
        /// What uploads the copies: a connection that waits for Wi-Fi (DriveClient.unmetered); nil: `remote`.
        var uploads: DriveTreeRemote?
    }

    static let checkInterval: TimeInterval = 86_400
    /// Failures in a row after which a step waits for the next check of the tree.
    static let maxFailures = 3
    /// How long a copy whose upload failed waits.
    static let copyRetry: TimeInterval = 86_400
    /// How long what the app trashed is remembered (Drive empties its trash after 30 days).
    static let trashMemory: TimeInterval = 60 * 86_400
    /// The app's own folders directly in "PenPDF", which no library folder may take over.
    nonisolated static let reserved: Set<String> = [FolderName.key(ScreenshotLogic.folderName), FolderName.key(StickerCloud.folderName)]

    /// What must stay free in Drive after a copy of an original: the copies with notes always need room.
    nonisolated static func reserve(limit: Int64) -> Int64 { max(1_000_000_000, limit / 10) }

    let url: URL
    private(set) var state: DriveTreeState
    var now: () -> Date
    /// Asked right after each change in Drive, before the app notes it: true stops there (tests only).
    var crash: ((String) -> Bool)?
    private(set) var running = false

    // One run.
    private var remote: DriveTreeRemote?
    private var spent = 0
    private var budget = 0
    private var listed: [String: [DriveTreeItem]] = [:]
    private var made: Set<String> = []
    private var seenOwn: Set<String> = []
    private var spelled: [String: [String]] = [:]
    private var counts = DriveTreeState.Counts()
    /// Files noted in this run that no document lists yet (copies just made or taken).
    private var keepFiles: Set<String> = []
    /// Folders found to lie in the app's folder, or not, in this run.
    private var inTree: [String: Bool] = [:]
    /// What failed for one item in this run.
    private var failed: [Error] = []

    init(url: URL, now: @escaping () -> Date = Date.init) {
        self.url = url
        self.now = now
        state = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(DriveTreeState.self, from: $0) } ?? DriveTreeState()
    }

    // MARK: Keys

    /// A library folder's path as the key of its entry: its names without case, "/" between (no name has one).
    nonisolated static func key(_ path: [String]) -> String { FolderName.keys(path).joined(separator: "/") }

    nonisolated static func parentKey(_ key: String) -> String {
        key.range(of: "/", options: .backwards).map { String(key[..<$0.lowerBound]) } ?? ""
    }

    nonisolated static func lastKey(_ key: String) -> String {
        key.range(of: "/", options: .backwards).map { String(key[$0.upperBound...]) } ?? key
    }

    nonisolated static func join(_ parent: String, _ name: String) -> String { parent.isEmpty ? name : parent + "/" + name }

    /// Whether `key` is `ancestor` or lies in it.
    nonisolated static func isAt(_ key: String, orBelow ancestor: String) -> Bool { key == ancestor || key.hasPrefix(ancestor + "/") }

    /// The name of a library folder in Drive: its own, unless the app uses that name itself at the top.
    nonisolated static func driveName(_ path: [String]) -> String {
        guard let name = path.last else { return "" }
        return path.count == 1 && reserved.contains(FolderName.key(name)) ? name + " (Ordner)" : name
    }

    /// The oldest of same-named items: the one two devices both keep.
    nonisolated static func oldest(_ items: [DriveTreeItem]) -> DriveTreeItem? {
        items.min { ($0.created ?? .distantFuture, $0.id) < ($1.created ?? .distantFuture, $1.id) }
    }

    // MARK: What the app tells

    /// A change to the library's folders: a folder renamed, moved, merged or deleted by the user here is done in Drive
    /// in one step at the next run (kept on disk until then); everything else the run works out by itself. One that
    /// came with another device's configuration is that device's to do in Drive: here its folders are only found
    /// again, never trashed (`leftToOthers`).
    func note(_ change: FolderChange) {
        guard !change.folders.isEmpty else { return }
        guard change.cause == .user else {
            var left = state.leftToOthers ?? [:]
            for move in change.folders { left[Self.key(move.from)] = now() }
            state.leftToOthers = left
            save()
            return
        }
        for move in change.folders {
            if let last = state.hints.last, let to = last.to, Self.key(to) == Self.key(move.from) {
                // Renamed again before the run: one step from where it was.
                state.hints[state.hints.count - 1].to = move.to
            } else {
                state.hints.append(.init(from: move.from, to: move.to))
            }
        }
        save()
    }

    /// A file the app just made in Drive (a copy with notes, a pasted original).
    func noteCreated(_ id: String, in parent: String?) {
        state.files[id] = .init(parent: parent, own: true)
        save()
    }

    /// The folder in Drive the app last saw for a library folder ([] the app's folder); nil when it has none yet.
    func knownFolderID(for path: [String]) -> String? {
        path.isEmpty ? state.root : state.folders[Self.key(path)]?.id
    }

    /// The app's folder or one of the library's folders in it, as last seen.
    func isAppFolder(_ id: String) -> Bool { id == state.root || state.folders.values.contains { $0.id == id } }

    /// The whole tree is checked at the next run (a file of the app's went missing: maybe with a folder trashed in Drive).
    func requestCheck() {
        state.checked = nil
        save()
    }

    /// A library folder's folder in Drive was not there when something went into it (Sync.swift): forgotten with
    /// what lies in it, the tree is checked at the next run.
    func forgetFolder(_ path: [String]) {
        guard !path.isEmpty else { return }
        forget(Self.key(path))
        requestCheck()
    }

    // MARK: A run

    var isCheckDue: Bool {
        guard let checked = state.checked else { return true }
        let age = now().timeIntervalSince(checked)
        return age < 0 || age >= Self.checkInterval
    }

    /// Makes Drive match `plan`. Stops where nothing more can be done (offline, signed out, Drive busy or broken,
    /// the requests of the run used up) and returns why; a step that fails for one item only is noted and the run
    /// goes on (that failure is returned). What was done is kept and the next run goes on from there.
    @discardableResult
    func run(_ plan: DriveTreePlan, remote: DriveTreeRemote, library: Library, options: Options = Options()) async -> Error? {
        guard !running else { return nil }
        running = true
        let check = options.check || isCheckDue
        self.remote = remote
        spent = 0
        budget = options.budget + (check ? plan.folders.count + 1 : 0)
        listed = [:]
        made = []
        seenOwn = []
        keepFiles = []
        inTree = [:]
        failed = []
        counts = .init()
        spelled = [:]
        for path in plan.folders where spelled[Self.key(path)] == nil { spelled[Self.key(path)] = path }
        defer {
            running = false
            self.remote = nil
        }
        forgetOld()
        var stop: Error?
        let noteBefore = state.rootNote
        do {
            if try await settleRoot() {
                // Asked for in the settings, where the note on the app's folder was read before: it has been said.
                if options.check, noteBefore != nil, state.rootNote == noteBefore { state.rootNote = nil }
                let wanted = Set(spelled.keys)
                try await followHints(wanted: wanted, library: library)
                if check {
                    try await checkTree(files: Set(plan.files.map(\.id)))
                    state.checked = now()
                    state.folderFailures = nil
                    save()
                }
                for path in plan.folders where !isReleased(Self.key(path)) && !folderParked(Self.key(path)) {
                    try await attempt { _ = try await self.folderID(for: path) } failed: { self.folderFailed(Self.key(path)) }
                }
                for file in Self.unique(plan.files) {
                    try await attempt { try await self.place(file, library: library) } failed: { self.fileFailed(file.id) }
                }
                try await copies(plan, options: options, library: library)
                try await cleanup(wanted: wanted)
                // Files no document has any more are forgotten, so are uploads no document waits for.
                let kept = Set(plan.files.map(\.id)).union(keepFiles)
                state.files = state.files.filter { kept.contains($0.key) }
                let waiting = Set(plan.copies.map(\.source))
                state.uploads = state.uploads?.filter { waiting.contains($0.key) }
            }
        } catch {
            stop = error
            if let halt = error as? Stop, halt == .crash { return error }
        }
        state.lastRun = now()
        let atLimit = (stop as? Stop) == .budget
        let failure = atLimit ? failed.first : stop ?? failed.first
        state.lastError = failure.map { Self.describe($0) + (failed.count > 1 ? tr(" (und \(failed.count - 1) weitere)") : "") }
        state.unfinished = atLimit ? true : nil
        state.lastCounts = counts
        save()
        return stop ?? failed.first
    }

    /// The failure of a run as the settings tell it.
    nonisolated static func describe(_ error: Error) -> String {
        switch error {
        case DriveError.network: return tr("Keine Verbindung zu Google Drive.")
        default: return error.localizedDescription
        }
    }

    /// Errors after which nothing more can be done in this run: the requests used up, offline, signed out, Drive
    /// busy or broken, the account's Drive apps switched off. Anything else concerns one item only.
    nonisolated static func stopsRun(_ error: Error) -> Bool {
        if error is Stop { return true }
        guard let drive = error as? DriveError else { return false }
        switch drive {
        case .network, .authExpired, .notSignedIn, .cancelled: return true
        case .notFound, .invalidResponse: return false
        case let .http(status, _, reason): return drive.isRateLimit || status >= 500 || status == 401 || reason == "domainPolicy"
        }
    }

    /// One step for one item: what stops the run is thrown on; anything else is noted (`onFailure`) and the run goes on.
    private func attempt(_ step: () async throws -> Void, failed onFailure: () -> Void) async throws {
        do {
            try await step()
        } catch let error where !Self.stopsRun(error) {
            failed.append(error)
            onFailure()
            save()
        }
    }

    private func spend() throws {
        guard spent < budget else { throw Stop.budget }
        spent += 1
    }

    /// What the app remembers only for a while: what it trashed, the folders another device removed.
    private func forgetOld() {
        let now = now()
        state.appTrashed = state.appTrashed?.filter { now.timeIntervalSince($0.value) < Self.trashMemory }
        state.leftToOthers = state.leftToOthers?.filter { now.timeIntervalSince($0.value) < Self.trashMemory }
        state.copyFailures = state.copyFailures?.filter { now.timeIntervalSince($0.value) < Self.copyRetry }
        // Drive's own time, as the client checks it.
        state.uploads = state.uploads?.filter { Date().timeIntervalSince($0.value.started) < UploadSession.lifetime }
    }

    /// The app's folder "PenPDF": the one there is; on the very first run one is made. One that went to the trash
    /// (or away) is not made anew here: it is left with all in it, and false says there is nothing to do. A new one
    /// (made by the next upload of notes or the configuration) is taken; what lay in the old one stays left to the user.
    private func settleRoot() async throws -> Bool {
        try spend()
        var root = try await remote!.treeAppFolder()
        if root == nil, let old = state.root, let item = try await item(old), !item.trashed, item.name == Config.appFolderName {
            // Not found by its name just now, but there as before.
            root = old
        }
        if root == nil, state.root == nil {
            try spend()
            root = try await remote!.appFolderID()
        }
        guard let root else {
            if state.rootNote == nil {
                state.rootNote = tr("Der Ordner „PenPDF“ liegt im Papierkorb von Google Drive oder ist weg. Was darin lag, bleibt dort; neue Notizen legt PenPDF in einem neuen Ordner „PenPDF“ ab.")
            }
            for id in state.files.keys { state.files[id]?.released = true }
            save()
            return false
        }
        if let old = state.root, old != root {
            // A new "PenPDF": its folders are looked for anew; the files that lay in the old one are left there.
            state.folders = [:]
            state.stale = [:]
            state.released = nil
            state.checked = nil
            for id in state.files.keys where state.files[id]?.parent != root {
                state.files[id]?.released = true
                state.files[id]?.parent = nil
            }
            state.rootNote = tr("Neuer Ordner „PenPDF“ angelegt, weil der alte im Papierkorb lag oder verschoben war. Was darin lag, ist dort geblieben.")
        }
        state.root = root
        save()
        return true
    }

    private func children(_ id: String) async throws -> [DriveTreeItem] {
        if let known = listed[id] { return known }
        try spend()
        let items = try await remote!.treeChildren(of: id)
        listed[id] = items
        for item in items where item.own { seenOwn.insert(item.id) }
        return items
    }

    private func item(_ id: String) async throws -> DriveTreeItem? {
        try spend()
        let item = try await remote!.treeItem(id)
        if let item, item.own { seenOwn.insert(item.id) }
        return item
    }

    /// The app's own: Drive said so in this run, the app made it, or it is one of the folders it keeps.
    private func isOwn(_ id: String) -> Bool {
        seenOwn.contains(id) || state.files[id]?.own == true || state.stale[id] != nil
            || state.folders.values.contains { $0.id == id }
    }

    /// Every change to something in Drive goes through here, and only for what is the app's own: anything else is
    /// refused before a request is made.
    private func write(_ id: String, _ step: String, _ change: (DriveTreeRemote) async throws -> Void) async throws {
        guard isOwn(id) else { throw NotOwn() }
        try spend()
        try await change(remote!)
        if crash?(step) == true { throw Stop.crash }
    }

    /// Puts something of the app's own into the trash, and remembers that the app did.
    private func trash(_ id: String, _ step: String) async throws {
        try await write(id, step) { try await $0.treeTrash(id) }
        var trashed = state.appTrashed ?? [:]
        trashed[id] = now()
        state.appTrashed = trashed
        counts.trashed += 1
    }

    /// Not the app's to change: refused here, or by Drive for want of permission (by its reason; developers.google.com/
    /// workspace/drive/api/guides/handle-errors). A rate limit, a full storage or a parent that cannot be added is no
    /// sign of a file of someone else's.
    nonisolated private static func refused(_ error: Error) -> Bool {
        error is NotOwn || DriveError.isPermission(error)
    }

    // MARK: Failures

    private func folderParked(_ key: String) -> Bool { (state.folderFailures?[key] ?? 0) >= Self.maxFailures }

    private func folderFailed(_ key: String) {
        var failures = state.folderFailures ?? [:]
        failures[key, default: 0] += 1
        state.folderFailures = failures
    }

    private func fileFailed(_ id: String) {
        guard var file = state.files[id] else { return }
        file.failures = (file.failures ?? 0) + 1
        state.files[id] = file
    }

    // MARK: Folders

    private func isReleased(_ key: String) -> Bool {
        state.released?.keys.contains { Self.isAt(key, orBelow: $0) } ?? false
    }

    private func isLeftToOthers(_ key: String) -> Bool {
        state.leftToOthers?.keys.contains { Self.isAt(key, orBelow: $0) } ?? false
    }

    /// A library folder whose folder in Drive the user trashed or moved away: forgotten with what lies in it, made
    /// anew only when a file needs it.
    private func release(folder key: String) {
        forget(key)
        var released = state.released ?? [:]
        released[key] = now()
        state.released = released
        save()
    }

    /// The Drive folder of a library folder: the one last seen, else the app's folder of that name there (several:
    /// the oldest, the others merged into it), else a new one. Its name is the library's. A folder the user removed
    /// in Drive is made anew here only for a file (`needed`). A folder last seen that is gone when something is made
    /// in it is looked for anew, once.
    @discardableResult
    private func folderID(for path: [String], needed: Bool = false, again: Bool = false) async throws -> String {
        guard let root = state.root else { throw DriveError.invalidResponse }
        guard !path.isEmpty else { return root }
        let key = Self.key(path), name = Self.driveName(path)
        if needed, isReleased(key) {
            // Needed by a file after all: the folders above it and it are made anew.
            state.released = state.released?.filter { !Self.isAt(key, orBelow: $0.key) }
        }
        if let folder = state.folders[key] {
            if folder.name != name {
                // Spelt anew in the library, or renamed in Drive: Drive gets the library's spelling.
                do {
                    try await write(folder.id, "respell") { _ = try await $0.treeUpdate(folder.id, name: name, addParent: nil, removeParents: [], restore: false) }
                } catch DriveError.notFound {
                    // Gone in Drive meanwhile: found or made anew.
                    forget(key)
                    listed[folder.parent] = nil
                    return try await folderID(for: path, needed: needed, again: again)
                } catch let error where Self.refused(error) {
                    // Drive keeps its spelling; it is the folder all the same.
                    return folder.id
                } catch let error where !Self.stopsRun(error) {
                    // Refused for this one folder: it keeps its spelling until a later run; it is the folder all the same.
                    failed.append(error)
                    return folder.id
                }
                state.folders[key]?.name = name
                listed[folder.parent] = nil
                counts.renamed += 1
                save()
            }
            return folder.id
        }
        let parent = try await folderID(for: Array(path.dropLast()), needed: needed, again: again)
        if !made.contains(parent) {
            let same = try await children(parent).filter { $0.isFolder && $0.own && FolderName.key($0.name) == FolderName.key(name) }
            if let keep = Self.oldest(same) {
                state.folders[key] = .init(id: keep.id, name: keep.name, parent: parent)
                state.stale[keep.id] = nil
                save()
                for other in same where other.id != keep.id { try await merge(other, into: keep.id) }
                return try await folderID(for: path, needed: needed, again: again)
            }
        }
        try spend()
        let folder: DriveTreeItem
        do {
            folder = try await remote!.treeCreateFolder(named: name, in: parent)
        } catch DriveError.notFound where !again && parent != root {
            // The folder above, as last seen, is gone in Drive (deleted there): looked for anew, once.
            try await parentGone(parent, below: path)
            return try await folderID(for: path, needed: needed, again: true)
        }
        if crash?("create") == true { throw Stop.crash }
        made.insert(folder.id)
        seenOwn.insert(folder.id)
        listed[parent] = nil
        if folder.trashed, !again, parent != root {
            // Made in a folder that lies in the trash: that one is gone for the app, looked for anew.
            try await parentGone(parent, below: path)
            return try await folderID(for: path, needed: needed, again: true)
        }
        state.folders[key] = .init(id: folder.id, name: folder.name, parent: parent)
        counts.created += 1
        save()
        return folder.id
    }

    /// The folder `id` (above `path`) is no longer where the app saw it: forgotten with what lies in it, the whole
    /// tree checked at the next run.
    private func parentGone(_ id: String, below path: [String]) async throws {
        for (key, folder) in state.folders where folder.id == id { forget(key) }
        listed[id] = nil
        state.checked = nil
        save()
    }

    /// A folder Drive no longer has (or no longer lets the app change): forgotten with what lay in it, found or made
    /// anew by the run.
    private func forget(_ key: String) {
        for gone in state.folders.keys where Self.isAt(gone, orBelow: key) { state.folders[gone] = nil }
        save()
    }

    /// Gone from Drive, or refused there.
    nonisolated private static func vanished(_ error: Error) -> Bool {
        if case DriveError.notFound = error { return true }
        return refused(error)
    }

    /// A library folder no longer wanted: its Drive folder is trashed once empty. Not when another key still uses that
    /// folder (it was renamed or moved elsewhere and found again), nor when another device removed it (its to do).
    private func retire(_ key: String) {
        guard let folder = state.folders.removeValue(forKey: key) else { return }
        guard !state.folders.values.contains(where: { $0.id == folder.id }), !isLeftToOthers(key) else { return }
        state.stale[folder.id] = folder.parent
    }

    /// Works off the folders renamed, moved or deleted in the library, one after the other, each in one step. One that
    /// fails waits (the run goes on with the rest); after three failures it is dropped and the tree checked instead.
    private func followHints(wanted: Set<String>, library: Library) async throws {
        while let hint = state.hints.first {
            if let to = hint.to, !wanted.contains(Self.key(to)), library.folders.contains(where: { Self.key($0) == Self.key(to) }) {
                // Wanted only since this run began (the library changed meanwhile): the next run does it, with it.
                return
            }
            do {
                try await relocate(Self.key(hint.from), to: hint.to.map(Self.key), wanted: wanted)
            } catch let error where !Self.stopsRun(error) {
                failed.append(error)
                let failures = (hint.failures ?? 0) + 1
                if failures >= Self.maxFailures {
                    finish(hint)
                    state.checked = nil
                } else if state.hints.first == hint {
                    state.hints[0].failures = failures
                }
                save()
                return
            }
            finish(hint)
            save()
        }
    }

    /// A step done: it goes from the queue, unless it was changed while it was under way (renamed again meanwhile:
    /// what is left is the step from where it is now).
    private func finish(_ hint: DriveTreeState.Hint) {
        guard let first = state.hints.first else { return }
        if first == hint {
            state.hints.removeFirst()
        } else if first.from == hint.from, let done = hint.to {
            state.hints[0].from = done
            state.hints[0].failures = nil
        }
    }

    /// A folder renamed or moved in the library (`to` its key now; nil: deleted, what lay in it moved up a level).
    /// While its new place is wanted and has no folder in Drive, the Drive folder is renamed or moved with all that
    /// lies in it, in one step; else the folders in it are relocated the same way, one by one, and the rest (the
    /// files, the folder itself) is left to the run.
    private func relocate(_ from: String, to: String?, wanted: Set<String>) async throws {
        guard let folder = state.folders[from] else { return }
        let below = state.folders.keys.filter { Self.parentKey($0) == from }.sorted()
        guard let to else {
            let up = Self.parentKey(from)
            for child in below { try await relocate(child, to: Self.join(up, Self.lastKey(child)), wanted: wanted) }
            // What did not go up (no longer wanted there) goes with the folder.
            for key in state.folders.keys.filter({ Self.isAt($0, orBelow: from) }).sorted(by: { $0.count > $1.count }) { retire(key) }
            save()
            return
        }
        guard to != from, !to.hasPrefix(from + "/"), wanted.contains(to), let path = spelled[to] else { return }
        if let there = state.folders[to], there.id != folder.id {
            // Merged into a folder Drive has already.
            for child in below { try await relocate(child, to: Self.join(to, Self.lastKey(child)), wanted: wanted) }
            retire(from)
            save()
            return
        }
        let parent = try await folderID(for: Array(path.dropLast()), needed: true)
        let name = Self.driveName(path)
        let moving = parent != folder.parent
        if moving || name != folder.name {
            do {
                try await write(folder.id, "relocate") {
                    _ = try await $0.treeUpdate(folder.id, name: name == folder.name ? nil : name, addParent: moving ? parent : nil,
                                                removeParents: moving ? [folder.parent] : [], restore: false)
                }
            } catch let error where Self.vanished(error) {
                // Gone in Drive meanwhile: the run makes what is wanted anew.
                forget(from)
                listed[folder.parent] = nil
                return
            }
            listed[parent] = nil
            listed[folder.parent] = nil
            counts.renamed += 1
        }
        // The entries of the folder and of what lies in it go along.
        for key in state.folders.keys.filter({ Self.isAt($0, orBelow: from) }) {
            guard let entry = state.folders.removeValue(forKey: key) else { continue }
            let moved = to + key.dropFirst(from.count)
            if let old = state.folders[moved], old.id != entry.id { state.stale[old.id] = old.parent }
            state.folders[moved] = entry
        }
        state.folders[to]?.name = name
        state.folders[to]?.parent = parent
        save()
    }

    /// Two of the app's folders of one name side by side (made at once on two devices): what lies in `other` moves
    /// into `keep` (folders of one name inside them become one the same way) and `other` goes to the trash once
    /// empty. What the app did not make stays where it is, and keeps the folder.
    private func merge(_ other: DriveTreeItem, into keep: String) async throws {
        state.folders = state.folders.filter { $0.value.id != other.id }
        let inside = try await children(other.id)
        for item in inside {
            if item.isFolder, item.own, let same = Self.oldest(try await children(keep).filter {
                $0.isFolder && $0.own && $0.id != item.id && FolderName.key($0.name) == FolderName.key(item.name)
            }) {
                try await merge(item, into: same.id)
                continue
            }
            do {
                try await write(item.id, "merge") { _ = try await $0.treeUpdate(item.id, name: nil, addParent: keep, removeParents: [other.id], restore: false) }
            } catch let error where Self.vanished(error) {
                continue
            } catch let error where !Self.stopsRun(error) {
                // Refused for this one item: it stays (and with it the folder) until a later check.
                failed.append(error)
                continue
            }
            if state.files[item.id] != nil { state.files[item.id]?.parent = keep }
            for (key, folder) in state.folders where folder.id == item.id { state.folders[key]?.parent = keep }
            listed[keep] = nil
            save()
        }
        listed[other.id] = nil
        if try await children(other.id).isEmpty {
            do {
                try await trash(other.id, "merged")
                state.stale[other.id] = nil
            } catch let error where Self.vanished(error) {
                state.stale[other.id] = nil
            } catch let error where !Self.stopsRun(error) {
                // Refused: it goes with the cleanup of a later run.
                failed.append(error)
                state.stale[other.id] = state.root
            }
        }
        counts.merged += 1
        save()
    }

    /// The whole tree as Drive has it now, from the top down. Each wanted folder: the one last seen if it is still
    /// there (its name given back if it was renamed in Drive), else the app's folder of that name; same-named ones of
    /// the app side by side become the oldest. One the user trashed, deleted or moved away is left so, with what lay in
    /// it, and made anew only when a file needs it. Where the app's files lie is noted on the way.
    private func checkTree(files: Set<String>) async throws {
        guard let root = state.root else { return }
        for id in state.files.keys {
            state.files[id]?.parent = nil
            state.files[id]?.gone = nil
            state.files[id]?.failures = nil
        }
        var queue: [(key: String, id: String)] = [("", root)]
        var index = 0
        while index < queue.count {
            let (key, id) = queue[index]
            index += 1
            let items = try await children(id)
            // A file found in the app's folder is looked after (again: one the user put back there, too).
            for item in items where !item.isFolder && (state.files[item.id] != nil || files.contains(item.id)) {
                state.files[item.id] = .init(parent: id, own: (state.files[item.id]?.own ?? false) || item.own)
            }
            for childKey in spelled.keys.filter({ Self.parentKey($0) == key }).sorted() {
                guard let path = spelled[childKey], !isReleased(childKey) else { continue }
                let name = Self.driveName(path)
                var candidates = items.filter { $0.isFolder && $0.own && FolderName.key($0.name) == FolderName.key(name) }
                var gone = false
                if let cached = state.folders[childKey] {
                    if let item = items.first(where: { $0.id == cached.id }) {
                        if !candidates.contains(where: { $0.id == item.id }) { candidates.append(item) }
                    } else {
                        gone = true
                    }
                }
                guard let keep = Self.oldest(candidates.filter { FolderName.key($0.name) == FolderName.key(name) })
                        ?? Self.oldest(candidates) else {
                    // Trashed, deleted or moved away by the user, and none of that name there instead: left so.
                    if gone { release(folder: childKey) }
                    continue
                }
                if gone { forget(childKey) }
                state.folders[childKey] = .init(id: keep.id, name: keep.name, parent: id)
                state.stale[keep.id] = nil
                save()
                for other in candidates where other.id != keep.id { try await merge(other, into: keep.id) }
                try await folderID(for: path)
                if let folder = state.folders[childKey] { queue.append((childKey, folder.id)) }
            }
        }
    }

    // MARK: Files

    /// Whether a folder lies in the app's folder in Drive: it, one of the folders the app keeps there (the check of the
    /// tree looks after those), or one of the app's folders in one of them all the way up (asked once per run).
    private func isInTree(_ id: String?, depth: Int = 0) async throws -> Bool {
        guard let id, depth < 24 else { return false }
        if id == state.root || state.stale[id] != nil || state.folders.values.contains(where: { $0.id == id }) { return true }
        if let known = inTree[id] { return known }
        let folder = try await item(id)
        var inside = false
        if let folder, folder.isFolder, !folder.trashed, folder.own || isOwn(id) {
            inside = try await isInTree(folder.parents.first, depth: depth + 1)
        }
        inTree[id] = inside
        return inside
    }

    /// A file of the app's left to the user (moved out of the app's folder, trashed, deleted for good): no longer
    /// looked after, and the document keeps it as it is (its copy of the original is not made anew).
    private func release(_ file: DriveTreePlan.File, parent: String?) {
        let own = state.files[file.id]?.own ?? false
        state.files[file.id] = .init(parent: parent, own: own, released: true)
        save()
    }

    /// One of the app's files into its document's folder: unless the user moved it out of the app's folder or put it
    /// into the trash (then it is left there), and never one that lies outside the app's folder (a PDF the app
    /// uploaded as the original of a pasted one, too).
    private func place(_ file: DriveTreePlan.File, library: Library) async throws {
        let known = state.files[file.id]
        if known?.gone == true || known?.released == true || (known?.failures ?? 0) >= Self.maxFailures { return }
        if let parent = known?.parent, parent == knownFolderID(for: file.folder), !isReleased(Self.key(file.folder)) { return }
        guard let item = try await item(file.id) else {
            // Not there for the app any more (deleted for good): left so.
            release(file, parent: nil)
            return
        }
        state.files[file.id] = .init(parent: item.parents.first, own: (known?.own ?? false) || item.own, failures: known?.failures)
        if item.trashed {
            // In the trash: put there by the user (by itself or with a folder), unless the app trashed what holds it.
            let byApp = state.appTrashed?.keys.contains { $0 == file.id || item.parents.contains($0) } ?? false
            guard byApp, !item.explicitlyTrashed || state.appTrashed?[file.id] != nil else {
                release(file, parent: item.parents.first)
                return
            }
        } else {
            let inside = try await isInTree(item.parents.first)
            guard inside else {
                // Moved out of the app's folder by the user: it stays where it is.
                release(file, parent: item.parents.first)
                return
            }
        }
        try await move(file, item, library: library, again: false)
    }

    /// Moves a file into its document's folder (out of the trash when the app put it there). A 404 may mean the file
    /// is gone or the folder the app knew is: the file is asked for again before it counts as gone, and a folder that
    /// is gone is looked for anew, once.
    private func move(_ file: DriveTreePlan.File, _ item: DriveTreeItem, library: Library, again: Bool) async throws {
        let target = try await folderID(for: file.folder, needed: true)
        if item.parents == [target], !item.trashed {
            save()
            return
        }
        var moved: DriveTreeItem?
        do {
            try await write(file.id, "move") {
                moved = try await $0.treeUpdate(file.id, name: nil, addParent: target, removeParents: item.parents.filter { $0 != target },
                                                restore: item.trashed)
            }
        } catch let error where Self.refused(error) {
            state.files[file.id] = .init(parent: item.parents.first, own: false, gone: true)
            counts.foreign += 1
            foreign(file, library: library)
            save()
            return
        } catch DriveError.notFound {
            guard let still = try await self.item(file.id), !still.trashed else {
                release(file, parent: nil)
                return
            }
            guard !again, !file.folder.isEmpty else { throw DriveError.notFound }
            // The file is there: the folder it was to go into is not (deleted in Drive). Found or made anew, once.
            try await parentGone(target, below: file.folder)
            try await move(file, still, library: library, again: true)
            return
        }
        if moved?.trashed == true, !again, !file.folder.isEmpty {
            // Into a folder that lies in the trash: that one is gone for the app, looked for anew.
            try await parentGone(target, below: file.folder)
            try await move(file, moved ?? item, library: library, again: true)
            return
        }
        state.files[file.id] = .init(parent: target, own: true)
        listed[target] = nil
        for parent in item.parents { listed[parent] = nil }
        counts.moved += 1
        save()
    }

    /// A file the document took for the app's that is not: never touched; the app makes its own instead.
    private func foreign(_ file: DriveTreePlan.File, library: Library) {
        library.update(file.doc) {
            switch file.kind {
            case .original: if $0.originalCopyID == file.id { $0.originalCopyID = nil }
            case .notes: if $0.annotatedFileID == file.id { $0.copyInAppFolder = false }
            }
        }
    }

    /// The app's own copies of the originals, a few per run, newest documents first: the original the app uploaded
    /// itself where there is one, else a copy found from an earlier run or another device (by its mark), else one
    /// uploaded from the iPad: only while Drive keeps more than the reserve free after it, over `options.uploads`
    /// (Wi-Fi only, unless allowed otherwise), one that failed not again before a day. A full Drive or no Wi-Fi ends
    /// this step only, quietly, with a word for the settings (`copiesPaused`).
    private func copies(_ plan: DriveTreePlan, options: Options, library: Library) async throws {
        var count = 0
        var bytes: Int64 = 0
        var quota: DriveQuota?
        var paused: DriveTreeState.CopiesPause?
        let uploads = options.uploads ?? remote!
        for job in plan.copies {
            guard let doc = library.doc(job.doc), doc.originalCopyID == nil, doc.driveFileID == job.source else { continue }
            if job.maybeOwn, state.files[job.source]?.gone != true {
                if let item = try await item(job.source), item.own, !item.trashed {
                    state.files[item.id] = .init(parent: item.parents.first, own: true)
                    keepFiles.insert(item.id)
                    library.update(job.doc) { $0.originalCopyID = item.id }
                    save()
                    try await attempt { try await self.place(.init(id: item.id, doc: job.doc, kind: .original, folder: job.folder), library: library) }
                        failed: { self.fileFailed(item.id) }
                    continue
                }
                state.files[job.source] = .init(parent: nil, own: false, gone: true)
                keepFiles.insert(job.source)
            }
            guard job.upload, count < options.copies, paused == nil else { continue }
            if let failedAt = state.copyFailures?[job.source], now().timeIntervalSince(failedAt) < Self.copyRetry { continue }
            try spend()
            let found = try await remote!.treeCopies(of: job.source).filter { $0.own && !$0.trashed && $0.source == job.source }
            for item in found { seenOwn.insert(item.id) }
            let copyID: String
            if let first = Self.oldest(found) {
                // Uploaded by a run cut short, or by another device: taken, the others go.
                copyID = first.id
                state.files[first.id] = .init(parent: first.parents.first, own: true)
                for extra in found where extra.id != first.id {
                    do {
                        try await trash(extra.id, "duplicate")
                    } catch let error where Self.vanished(error) {
                    }
                }
            } else {
                let size = LibraryStore.fileSize(job.original) ?? 0
                if count > 0, bytes + size > options.copyBytes { break }
                if quota == nil {
                    try spend()
                    quota = try await remote!.treeQuota()
                }
                if let limit = quota?.limit, let usage = quota?.usage, limit - usage - size < Self.reserve(limit: limit) {
                    paused = .quota
                    break
                }
                let made: DriveTreeItem
                do {
                    made = try await upload(job, via: uploads)
                } catch let error where DriveError.isQuotaFull(error) {
                    paused = .quota
                    break
                } catch let error where Self.waitsForWiFi(error, via: uploads, remote: remote!) {
                    paused = .wifi
                    break
                } catch let error where !Self.stopsRun(error) || error is DriveError {
                    // This copy failed (cut off, refused): not again before a day; the next run goes on with others.
                    var failures = state.copyFailures ?? [:]
                    failures[job.source] = now()
                    state.copyFailures = failures
                    save()
                    if Self.stopsRun(error) { throw error }
                    failed.append(error)
                    continue
                }
                if crash?("upload") == true { throw Stop.crash }
                copyID = made.id
                state.files[made.id] = .init(parent: made.parents.first, own: true)
                listed[made.parents.first ?? ""] = nil
                quota?.usage += size
                count += 1
                bytes += size
                counts.copies += 1
            }
            keepFiles.insert(copyID)
            library.update(job.doc) { $0.originalCopyID = copyID }
            save()
            // Where it belongs (a copy found may lie elsewhere).
            try await attempt { try await self.place(.init(id: copyID, doc: job.doc, kind: .original, folder: job.folder), library: library) }
                failed: { self.fileFailed(copyID) }
        }
        state.copiesPaused = paused
        save()
    }

    /// One copy of an original up into its document's folder; a folder that is gone is looked for anew, once. One
    /// broken off before goes on where it broke off (its session is kept until it is through).
    private func upload(_ job: DriveTreePlan.Copy, via uploads: DriveTreeRemote) async throws -> DriveTreeItem {
        var folder = try await folderID(for: job.folder, needed: true)
        let source = job.source
        let began: @Sendable (UploadSession) async -> Void = { [weak self] session in await self?.keep(session, for: source) }
        let made: DriveTreeItem
        do {
            try spend()
            made = try await uploads.treeUpload(name: job.name, copyOf: source, in: folder, from: job.original,
                                                resume: state.uploads?[source], began: began)
        } catch DriveError.notFound where !job.folder.isEmpty {
            state.uploads?[source] = nil
            try await parentGone(folder, below: job.folder)
            folder = try await folderID(for: job.folder, needed: true, again: true)
            try spend()
            made = try await uploads.treeUpload(name: job.name, copyOf: source, in: folder, from: job.original, resume: nil, began: began)
        }
        state.uploads?[source] = nil
        if state.uploads?.isEmpty == true { state.uploads = nil }
        save()
        return made
    }

    private func keep(_ session: UploadSession, for source: String) {
        var uploads = state.uploads ?? [:]
        uploads[source] = session
        state.uploads = uploads
        save()
    }

    /// Whether an upload of a copy failed only because the connection it may use is not there: the uploads go on a
    /// connection that never uses mobile data, while the run's other requests went through on the ordinary one.
    nonisolated static func waitsForWiFi(_ error: Error, via uploads: DriveTreeRemote, remote: DriveTreeRemote) -> Bool {
        guard uploads !== remote, case let DriveError.network(underlying) = error else { return false }
#if os(iOS)
        if let reason = (underlying as? URLError)?.networkUnavailableReason { return reason == .expensive || reason == .constrained }
#endif
        _ = underlying
        return true
    }

    /// Folders the app made that the library no longer has go to the trash once empty, those inside first; one that
    /// holds something the app does not keep track of stays (and is no longer looked at). Never one a wanted library
    /// folder still uses, nor one another device removed (`retire`).
    private func cleanup(wanted: Set<String>) async throws {
        for key in state.folders.keys where !wanted.contains(key) { retire(key) }
        state.released = state.released?.filter { wanted.contains($0.key) }
        var progress = true
        var refused: Set<String> = []
        while progress {
            progress = false
            for (id, parent) in state.stale.sorted(by: { $0.key < $1.key }) where !refused.contains(id) {
                if state.folders.values.contains(where: { $0.id == id }) {
                    state.stale[id] = nil
                    progress = true
                    continue
                }
                let inside = try await children(id)
                if inside.isEmpty {
                    do {
                        try await trash(id, "cleanup")
                    } catch let error where Self.vanished(error) {
                    } catch let error where !Self.stopsRun(error) {
                        // Refused for this one folder: tried again at the next run, the others go on.
                        failed.append(error)
                        refused.insert(id)
                        continue
                    }
                    state.stale[id] = nil
                    listed[parent] = nil
                    progress = true
                    save()
                } else if !inside.allSatisfy({ $0.isFolder && state.stale[$0.id] != nil }) {
                    state.stale[id] = nil
                    progress = true
                    save()
                }
            }
        }
    }

    /// Puts one of the app's files into the Drive trash (a document deleted for good with its copies); nothing that
    /// is not the app's (`isOwn`), and with `source` only the app's copy of that original (by its mark). False when it
    /// was not the app's, or gone already.
    @discardableResult
    func trashOwn(_ id: String, source: String? = nil, remote: DriveTreeRemote) async throws -> Bool {
        guard let item = try await remote.treeItem(id), !item.trashed else {
            state.files[id] = nil
            save()
            return false
        }
        if let source, item.source != source { return false }
        if item.own { seenOwn.insert(id) }
        guard isOwn(id) else { return false }
        do {
            try await remote.treeTrash(id)
        } catch DriveError.notFound {
        } catch let error where Self.refused(error) {
            return false
        }
        var trashed = state.appTrashed ?? [:]
        trashed[id] = now()
        state.appTrashed = trashed
        state.files[id] = nil
        save()
        return true
    }

    /// Whether the original `id` is still there in Drive for the user (not deleted, not in the trash).
    func originalThere(_ id: String, remote: DriveTreeRemote) async throws -> Bool {
        guard let item = try await remote.treeItem(id) else { return false }
        return !item.trashed
    }

    /// Each file once: a Drive file two documents take for theirs is sorted for the first only (never back and forth).
    nonisolated static func unique(_ files: [DriveTreePlan.File]) -> [DriveTreePlan.File] {
        var seen = Set<String>()
        return files.filter { seen.insert($0.id).inserted }
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(state) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - The library's side

extension Library {
    /// What the app's folder in Drive should hold: the library's folders, and the app's own files of every document
    /// (the trash included: its documents keep their folder) in that document's folder, each file once. Copies of
    /// originals are sorted and made only with `ownCopies`; an original the app uploaded itself (a PDF from outside
    /// Drive) is sorted always: it is no copy.
    func driveTreePlan(ownCopies: Bool) -> DriveTreePlan {
        var plan = DriveTreePlan(folders: folders)
        var seen = Set<String>()
        for doc in docs + trash {
            let folder = LibraryTree.folder(of: doc)
            if let notes = doc.annotatedFileID, doc.copyInAppFolder == true, seen.insert(notes).inserted {
                plan.files.append(.init(id: notes, doc: doc.id, kind: .notes, folder: folder))
            }
            if let copy = doc.originalCopyID, ownCopies || copy == doc.driveFileID, seen.insert(copy).inserted {
                plan.files.append(.init(id: copy, doc: doc.id, kind: .original, folder: folder))
            }
        }
        for doc in docs.sorted(by: { $0.lastOpened > $1.lastOpened }) {
            guard doc.originalCopyID == nil, doc.originalPending != true, !doc.driveFileID.hasPrefix("local-"),
                  doc.folder != nil || doc.location != nil, hasOriginal(doc.id) else { continue }
            let maybeOwn = doc.location?.root == .imported
            guard ownCopies || maybeOwn else { continue }
            plan.copies.append(.init(doc: doc.id, name: "\(doc.name).pdf", source: doc.driveFileID, folder: LibraryTree.folder(of: doc),
                                     original: files(for: doc.id).original, maybeOwn: maybeOwn, upload: ownCopies))
        }
        return plan
    }

    /// What the app keeps in Drive for the library, from the files on the iPad (the copy with notes as last
    /// uploaded, the original): copies with notes, own copies of originals, originals the app uploaded itself; and
    /// the copies of originals still to come, with their size, before they are made.
    struct DriveUsage: Equatable, Sendable {
        var notes = 0
        var notesBytes: Int64 = 0
        var copies = 0
        var copiesBytes: Int64 = 0
        var uploads = 0
        var uploadsBytes: Int64 = 0
        /// Copies of originals not made yet (the switch on), and their bytes.
        var pending = 0
        var pendingBytes: Int64 = 0
    }

    func driveUsage(ownCopies: Bool = true) async -> DriveUsage {
        let entries = (docs + trash).map { doc in (doc, files(for: doc.id)) }
        let waiting = ownCopies ? driveTreePlan(ownCopies: true).copies.filter(\.upload).map(\.original) : []
        return await Task.detached(priority: .utility) {
            var usage = DriveUsage()
            for (doc, files) in entries {
                if doc.annotatedFileID != nil {
                    usage.notes += 1
                    usage.notesBytes += LibraryStore.fileSize(files.annotated) ?? 0
                }
                guard let copy = doc.originalCopyID else { continue }
                let size = doc.originalSize ?? LibraryStore.fileSize(files.original) ?? 0
                if copy == doc.driveFileID {
                    usage.uploads += 1
                    usage.uploadsBytes += size
                } else {
                    usage.copies += 1
                    usage.copiesBytes += size
                }
            }
            for original in waiting {
                usage.pending += 1
                usage.pendingBytes += LibraryStore.fileSize(original) ?? 0
            }
            return usage
        }.value
    }

    /// Deletes documents in the trash for good. With `alsoDrive` the app's own files of each go to the Drive trash
    /// first: the copy with notes and the app's own copy of the original (only one marked as the copy of that
    /// original) — never the original, never a PDF the app uploaded as the original (it is the only one), and never
    /// the app's copy when the original is no longer there (then it is the only copy: it stays, and the answer says
    /// so). One whose files cannot be removed stays in the trash. Returns what to tell, if anything.
    func deleteForGood(_ ids: [UUID], alsoDrive: Bool, tree: DriveTreeSync?, remote: DriveTreeRemote?) async -> String? {
        var doomed: [UUID] = []
        var failure: String?
        var kept: [String] = []
        for id in ids {
            guard let doc = trashed(id) else { continue }
            if alsoDrive, let tree, let remote {
                do {
                    if let notes = doc.annotatedFileID { try await tree.trashOwn(notes, remote: remote) }
                    if let copy = doc.originalCopyID, copy != doc.driveFileID {
                        if try await tree.originalThere(doc.driveFileID, remote: remote) {
                            try await tree.trashOwn(copy, source: doc.driveFileID, remote: remote)
                        } else {
                            kept.append(doc.name)
                        }
                    }
                } catch {
                    failure = tr("„\(doc.name)“: Die Kopien in Drive konnten nicht gelöscht werden: \(error.localizedDescription)")
                    continue
                }
            }
            doomed.append(id)
        }
        deleteForGood(doomed)
        if failure == nil, !kept.isEmpty {
            let names = kept.map { tr("„\($0)“") }.joined(separator: ", ")
            return tr("Die eigene Kopie des Originals von \(names) bleibt im Ordner „PenPDF“: Das Original ist in Drive nicht mehr da, sie ist die einzige.")
        }
        return failure
    }
}

extension DriveTreeSync {
    /// Where a document named in the configuration is fetched from on a new installation or another iPad: its
    /// original first (it is the document's identity, and its newest version), the app's own copy when the original
    /// is gone (deleted, trashed) or can no longer be read for want of permission, and only a file Drive marks as
    /// the app's copy of that original. Nil when neither is there. Anything else (offline, a rate limit) is thrown:
    /// the document stays waiting for a later run.
    nonisolated static func restoreSource(_ document: ConfigDocument, drive: DriveClient) async throws -> (file: DriveFile, ownCopy: Bool)? {
        do {
            return (try await drive.metadata(fileID: document.driveFileID), document.originalCopyID == document.driveFileID)
        } catch DriveError.notFound {
        } catch let error as DriveError where error.isPermission {
        }
        guard let copy = document.originalCopyID, copy != document.driveFileID else { return nil }
        do {
            guard let item = try await drive.treeItem(copy), !item.trashed, item.source == document.driveFileID else { return nil }
            return (try await drive.metadata(fileID: copy), true)
        } catch DriveError.notFound {
            return nil
        } catch let error as DriveError where error.isPermission {
            return nil
        }
    }
}

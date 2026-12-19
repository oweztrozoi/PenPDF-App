import Foundation

//  Where the originals lie in Drive: the folders from the top of My Drive, of a shared drive or of what was
//  shared with the user down to the folder of the file, looked up with files.get (name, parents) and kept in
//  a cache on disk, so that the library shows its folders offline. A folder is asked for again a day after it
//  was last asked for (renamed and moved folders show up then), or at once when the library is pulled down.
//  Foundation only; the tests run it against the stand-in Drive.

/// One folder on the way to a document.
struct DriveFolderRef: Codable, Hashable, Sendable {
    var id: String
    var name: String
}

/// Where a document's original lies in Drive.
struct DriveLocation: Codable, Hashable, Sendable {
    enum Root: String, Codable, Sendable {
        case myDrive
        case sharedDrive
        /// Shared with the user by someone else: its folder, or the folder above, cannot be seen.
        case sharedWithMe
        /// Brought in from the clipboard, the Files app or another app: the original lies in the app's own folder.
        case imported
        /// The folders above go on further than makes sense (or in a circle).
        case other
    }

    var root: Root
    var driveID: String?
    var driveName: String?
    /// From the top down to the folder the original lies in.
    var folders: [DriveFolderRef] = []

    static let imported = DriveLocation(root: .imported)

    static var rootNames: [Root: String] { [.myDrive: tr("Meine Ablage"), .sharedWithMe: tr("Für mich freigegeben"),
                                            .imported: tr("Importiert"), .other: tr("Google Drive")] }
    static var sharedDrivesName: String { tr("Geteilte Ablagen") }

    /// The names from the top, as the library and the Files app show them:
    /// "Meine Ablage › Uni › Mathe", "Geteilte Ablagen › Fachschaft › Skripten", "Importiert".
    var names: [String] { LibraryTree.components(of: self).map(\.name) }
    var pathText: String { names.joined(separator: " › ") }
}

/// What Drive tells about a folder or file (files.get).
struct DriveItemInfo: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var mimeType: String?
    var parents: [String]?
    var driveId: String?
    var ownedByMe: Bool?
}

/// Where the lookups go: the Drive client, a stand-in in the tests.
protocol DriveFolderSource: AnyObject {
    /// Nil when the user may not see it (Drive answers 404 or 403).
    func folderItem(id: String) async throws -> DriveItemInfo?
    func sharedDriveName(id: String) async throws -> String?
    /// The real ID of "root", the top of My Drive.
    func myDriveRootID() async throws -> String
    /// The app's own folder at the top of My Drive (made when there is none).
    func appFolderID() async throws -> String
}

/// Folders and files as Drive last told about them; kept as folders.json.
struct DriveFolderCache: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Sendable {
        var name: String
        var parent: String?
        var driveID: String?
        var ownedByMe: Bool?
        /// False when Drive does not let the user see it.
        var readable: Bool
        var fetched: Date
    }

    struct Known: Codable, Equatable, Sendable {
        var value: String
        var fetched: Date
    }

    var items: [String: Item] = [:]
    /// Names of shared drives by ID.
    var drives: [String: Known] = [:]
    var myDriveRoot: String?
    var appFolder: Known?

    static func load(from url: URL) -> DriveFolderCache {
        guard let data = try? Data(contentsOf: url) else { return DriveFolderCache() }
        return (try? JSONDecoder().decode(DriveFolderCache.self, from: data)) ?? DriveFolderCache()
    }

    func save(to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(self) { try? data.write(to: url, options: .atomic) }
    }
}

/// Works out where files lie, asking Drive only for what the cache does not know or knows for longer than
/// `maxAge`; at most `budget` requests per run (the rest waits for the next one).
final class DriveFolderResolver {
    enum Stop: Error, Equatable {
        /// The requests of this run are used up.
        case budget
    }

    struct Found: Equatable {
        var location: DriveLocation
        /// The folder the file lies in now.
        var parent: String?
    }

    private(set) var cache: DriveFolderCache
    let source: DriveFolderSource
    let now: Date
    let maxAge: TimeInterval
    /// Asks again for everything once in this run, however fresh.
    let force: Bool
    let budget: Int
    let maxDepth: Int
    private(set) var requests = 0
    private var askedThisRun: Set<String> = []

    init(cache: DriveFolderCache, source: DriveFolderSource, now: Date, maxAge: TimeInterval = 86_400, force: Bool = false,
         budget: Int = 80, maxDepth: Int = 40) {
        self.cache = cache
        self.source = source
        self.now = now
        self.maxAge = maxAge
        self.force = force
        self.budget = budget
        self.maxDepth = maxDepth
    }

    /// Where the file lies. Nil when Drive does not show the file now (deleted, or no longer shared): its last
    /// known place stays. Throws on network errors and `Stop.budget`.
    func locate(fileID: String) async throws -> Found? {
        guard let file = try await item(fileID), file.readable else { return nil }
        guard let parent = file.parent else {
            // A file without a folder the user can see: shared with them, or their own (cut off from its folder).
            return Found(location: DriveLocation(root: file.ownedByMe == true ? .myDrive : .sharedWithMe), parent: nil)
        }
        let app = try await appFolder()
        if parent == app { return Found(location: .imported, parent: parent) }
        let top = try await myDriveRoot()
        var chain: [DriveFolderRef] = []
        var id = parent
        var visited: Set<String> = [fileID]
        while true {
            // Within the app's folder (a PDF from outside Drive, sorted into the library's folders there).
            if id == app { return Found(location: .imported, parent: parent) }
            if id == top { return Found(location: DriveLocation(root: .myDrive, folders: chain.reversed()), parent: parent) }
            if !visited.insert(id).inserted || chain.count >= maxDepth {
                return Found(location: DriveLocation(root: .other, folders: chain.reversed()), parent: parent)
            }
            guard let folder = try await item(id), folder.readable else {
                // The folder above cannot be seen: what is visible was shared with the user.
                return Found(location: DriveLocation(root: .sharedWithMe, folders: chain.reversed()), parent: parent)
            }
            if let drive = folder.driveID, drive == id || folder.parent == nil {
                // The top of a shared drive: Drive calls it "Drive" here; its name comes from drives.get.
                let name = try await driveName(drive) ?? folder.name
                return Found(location: DriveLocation(root: .sharedDrive, driveID: drive, driveName: name, folders: chain.reversed()),
                             parent: parent)
            }
            chain.append(DriveFolderRef(id: id, name: folder.name))
            guard let next = folder.parent else {
                return Found(location: DriveLocation(root: folder.ownedByMe == true ? .myDrive : .sharedWithMe, folders: chain.reversed()),
                             parent: parent)
            }
            id = next
        }
    }

    private func fresh(_ date: Date) -> Bool { date <= now && now.timeIntervalSince(date) < maxAge }

    private func spend() throws {
        guard requests < budget else { throw Stop.budget }
        requests += 1
    }

    private func item(_ id: String) async throws -> DriveFolderCache.Item? {
        if let cached = cache.items[id], askedThisRun.contains(id) || (!force && fresh(cached.fetched)) { return cached }
        try spend()
        askedThisRun.insert(id)
        let info = try await source.folderItem(id: id)
        let item = info.map { DriveFolderCache.Item(name: $0.name, parent: $0.parents?.first, driveID: $0.driveId,
                                                     ownedByMe: $0.ownedByMe, readable: true, fetched: now) }
            ?? DriveFolderCache.Item(name: cache.items[id]?.name ?? "", parent: nil, driveID: nil, ownedByMe: nil, readable: false, fetched: now)
        cache.items[id] = item
        return item
    }

    private func driveName(_ id: String) async throws -> String? {
        let key = "drive:" + id
        if let cached = cache.drives[id], askedThisRun.contains(key) || (!force && fresh(cached.fetched)) { return cached.value }
        try spend()
        askedThisRun.insert(key)
        guard let name = try await source.sharedDriveName(id: id) else { return cache.drives[id]?.value }
        cache.drives[id] = DriveFolderCache.Known(value: name, fetched: now)
        return name
    }

    private func myDriveRoot() async throws -> String {
        if let root = cache.myDriveRoot { return root }
        try spend()
        let root = try await source.myDriveRootID()
        cache.myDriveRoot = root
        return root
    }

    private func appFolder() async throws -> String {
        if let known = cache.appFolder, askedThisRun.contains("app") || fresh(known.fetched) { return known.value }
        try spend()
        askedThisRun.insert("app")
        let id = try await source.appFolderID()
        cache.appFolder = DriveFolderCache.Known(value: id, fetched: now)
        return id
    }
}

extension Library {
    /// Looks up the places of the documents in the library and keeps those that changed (with the folder the
    /// original lies in now). Documents without a place come first, then the ones opened last; a document brought
    /// in from outside Drive lies in "Importiert"; one Drive no longer shows keeps its last place. Stops at the
    /// first failure (offline, signed out, the requests of the run used up) and returns it; the rest waits for
    /// the next run.
    @discardableResult
    func refreshLocations(with resolver: DriveFolderResolver) async -> Error? {
        let order = docs.sorted { a, b in
            if (a.location == nil) != (b.location == nil) { return a.location == nil }
            return a.lastOpened > b.lastOpened
        }
        var changed = false
        defer { if changed { saveNow() } }
        for doc in order {
            if doc.originalPending == true || doc.driveFileID.hasPrefix("local-") {
                if doc.location != .imported {
                    update(doc.id) { $0.location = .imported }
                    changed = true
                }
                continue
            }
            do {
                guard let found = try await resolver.locate(fileID: doc.driveFileID) else { continue }
                guard let current = self.doc(doc.id) else { continue }
                if found.location != current.location || found.parent != current.driveParentID {
                    update(doc.id) {
                        $0.location = found.location
                        $0.driveParentID = found.parent
                    }
                    changed = true
                }
            } catch {
                return error
            }
        }
        return nil
    }
}

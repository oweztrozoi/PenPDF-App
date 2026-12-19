import Foundation

/// The library as folders: its own folders (LibraryFolders.swift), as pure functions over the documents and the list
/// of folders, for the library screen and the Files app. Pass `library.docs` (the trash is no part of it) and
/// `library.folders`.
///
/// A document lies in its own folder (`Doc.folder`); until it has one, in the folder worked out from where its
/// original lies in Drive (`defaultFolder`), and while that is not known either, at the top. Where the original lies
/// in Drive (`Doc.location`, DriveFolders.swift) stays known as its origin: "Herkunft: Meine Ablage › Uni › Mathe".
enum LibraryTree {
    /// One step of a path: `key` tells folders apart, `name` is shown. For the own folders both are the folder's name
    /// (names are unique among siblings, case aside); for a Drive origin the key is the folder's ID.
    struct Component: Hashable, Codable, Sendable {
        var key: String
        var name: String
    }

    /// A folder in a listing.
    struct Folder: Identifiable, Hashable, Sendable {
        /// From the top down to this folder.
        var path: [Component]
        /// Documents in it and in the folders below.
        var documentCount: Int
        /// Folders directly in it.
        var folderCount: Int
        /// The newest of the documents in it and below, by each order; long ago for an empty folder.
        var lastOpened: Date
        var added: Date
        var lastChanged: Date

        var id: String { keys.joined(separator: "/") }
        /// What `contents(of:folders:at:)` takes to open it: the folder's path of names.
        var keys: [String] { path.map(\.key) }
        var name: String { path.last?.name ?? "" }
    }

    /// What one folder holds.
    struct Contents: Equatable, Sendable {
        /// The folder itself, from the top (for the path bar); empty at the top.
        var path: [Component]
        var folders: [Folder]
        var documents: [Doc]
        /// False for a folder that is not there (any more): renamed or deleted elsewhere.
        var exists = true
    }

    enum Order: String, CaseIterable, Codable, Sendable {
        case lastOpened, name, added, lastChanged

        var title: String {
            switch self {
            case .lastOpened: return tr("Zuletzt geöffnet")
            case .name: return tr("Name")
            case .added: return tr("Hinzugefügt")
            case .lastChanged: return tr("Zuletzt geändert")
            }
        }
    }

    /// The first step of the path bar, the top.
    static var topName: String { tr("Bibliothek") }

    // MARK: Own folders

    /// The folder a document lies in: its own, else the one worked out from Drive, else the top.
    static func folder(of doc: Doc) -> [String] { doc.folder ?? doc.location.map(defaultFolder(for:)) ?? [] }

    /// The steps of a document's own folder.
    static func components(of doc: Doc) -> [Component] { steps(folder(of: doc)) }

    static func steps(_ path: [String]) -> [Component] { path.map { Component(key: $0, name: $0) } }

    /// A document's first folder, from where its original lies in Drive, so that a library starts out as Drive shows
    /// it: My Drive's folders at the top ("Meine Ablage" itself is left out: most documents come from there), each
    /// shared drive by its name, "Für mich freigegeben", "Importiert" for PDFs from outside Drive.
    static func defaultFolder(for location: DriveLocation) -> [String] {
        let below = location.folders.map(\.name)
        let names: [String]
        switch location.root {
        case .myDrive: names = below
        case .sharedDrive:
            let name = (location.driveName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            names = [name.isEmpty ? tr("Geteilte Ablage") : name] + below
        case .sharedWithMe: names = [DriveLocation.rootNames[.sharedWithMe]!] + below
        case .imported: names = [DriveLocation.rootNames[.imported]!]
        case .other: names = [DriveLocation.rootNames[.other]!] + below
        }
        return names.map(FolderName.clean)
    }

    // MARK: Drive origin

    /// Where the original lies in Drive, as steps from the top of Drive: "Meine Ablage", "Uni", "Mathe".
    static func components(of location: DriveLocation?) -> [Component] {
        guard let location else { return [] }
        var steps: [Component]
        switch location.root {
        case .myDrive: steps = [Component(key: "my", name: DriveLocation.rootNames[.myDrive]!)]
        case .sharedWithMe: steps = [Component(key: "with-me", name: DriveLocation.rootNames[.sharedWithMe]!)]
        case .imported: steps = [Component(key: "imported", name: DriveLocation.rootNames[.imported]!)]
        case .other: steps = [Component(key: "other", name: DriveLocation.rootNames[.other]!)]
        case .sharedDrive:
            let name = (location.driveName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            steps = [Component(key: "shared", name: DriveLocation.sharedDrivesName),
                     Component(key: "drive:" + (location.driveID ?? ""), name: name.isEmpty ? tr("Geteilte Ablage") : name)]
        }
        return steps + location.folders.map { Component(key: "f:" + $0.id, name: $0.name) }
    }

    // MARK: Folders

    /// Every folder: the list, and those the documents lie in with the folders above them (case aside one folder).
    private static func everyFolder(_ docs: [Doc], _ folders: [[String]]) -> [[String]: [String]] {
        var all: [[String]: [String]] = [:]
        for path in folders + docs.map(folder(of:)) {
            for depth in path.indices {
                let steps = Array(path[...depth])
                let keys = FolderName.keys(steps)
                if all[keys] == nil { all[keys] = steps }
            }
        }
        return all
    }

    /// The folders and documents directly in the folder at `path` ([] for the top). Documents sorted by `order`,
    /// folders by name or by their newest document (empty ones last, by name).
    static func contents(of docs: [Doc], folders: [[String]] = [], at path: [String], order: Order = .name) -> Contents {
        let keys = FolderName.keys(path)
        let all = everyFolder(docs, folders)
        var here: [Doc] = []
        var inside: [String: [Doc]] = [:]
        for doc in docs {
            let steps = FolderName.keys(folder(of: doc))
            guard steps.count >= keys.count, Array(steps.prefix(keys.count)) == keys else { continue }
            if steps.count == keys.count { here.append(doc) } else { inside[steps[keys.count], default: []].append(doc) }
        }
        var children: [Folder] = []
        for (childKeys, spelt) in all where childKeys.count == keys.count + 1 && Array(childKeys.prefix(keys.count)) == keys {
            children.append(folder(spelt, documents: inside[childKeys[keys.count]] ?? [], all: all))
        }
        let shown = path.isEmpty ? [] : (all[keys] ?? path)
        return Contents(path: steps(shown), folders: sorted(children, by: order), documents: sorted(here, by: order),
                        exists: path.isEmpty || all[keys] != nil)
    }

    /// Every folder, parents before what lies in them, each level by name.
    static func allFolders(of docs: [Doc], folders: [[String]] = []) -> [Folder] {
        let all = everyFolder(docs, folders)
        let placed = docs.map { (doc: $0, keys: FolderName.keys(folder(of: $0))) }
        let result = all.map { keys, spelt in
            folder(spelt, documents: placed.filter { $0.keys.count >= keys.count && Array($0.keys.prefix(keys.count)) == keys }.map(\.doc), all: all)
        }
        return result.sorted { a, b in
            for (x, y) in zip(a.path, b.path) where FolderName.key(x.name) != FolderName.key(y.name) {
                let order = x.name.localizedStandardCompare(y.name)
                return order == .orderedSame ? x.name < y.name : order == .orderedAscending
            }
            return a.path.count < b.path.count
        }
    }

    private static func folder(_ path: [String], documents: [Doc], all: [[String]: [String]]) -> Folder {
        let keys = FolderName.keys(path)
        let folders = all.keys.filter { $0.count == keys.count + 1 && Array($0.prefix(keys.count)) == keys }.count
        return Folder(path: steps(path), documentCount: documents.count, folderCount: folders,
                      lastOpened: documents.map(\.lastOpened).max() ?? .distantPast,
                      added: documents.map(\.added).max() ?? .distantPast,
                      lastChanged: documents.map(\.changedDate).max() ?? .distantPast)
    }

    // MARK: Lists

    /// The documents opened last, newest first ("Zuletzt geöffnet").
    static func recent(_ docs: [Doc], limit: Int = 10) -> [Doc] {
        Array(sorted(docs, by: .lastOpened).prefix(max(0, limit)))
    }

    /// By name (as the Files app sorts: numbers by value, case and accents aside), else newest first.
    static func sorted(_ docs: [Doc], by order: Order) -> [Doc] {
        docs.sorted { a, b in
            switch order {
            case .name: break
            case .lastOpened: if a.lastOpened != b.lastOpened { return a.lastOpened > b.lastOpened }
            case .added: if a.added != b.added { return a.added > b.added }
            case .lastChanged: if a.changedDate != b.changedDate { return a.changedDate > b.changedDate }
            }
            let byName = a.name.localizedStandardCompare(b.name)
            if byName != .orderedSame { return byName == .orderedAscending }
            return a.id.uuidString < b.id.uuidString
        }
    }

    static func sorted(_ folders: [Folder], by order: Order) -> [Folder] {
        folders.sorted { a, b in
            switch order {
            case .name: break
            case .lastOpened: if a.lastOpened != b.lastOpened { return a.lastOpened > b.lastOpened }
            case .added: if a.added != b.added { return a.added > b.added }
            case .lastChanged: if a.lastChanged != b.lastChanged { return a.lastChanged > b.lastChanged }
            }
            let byName = a.name.localizedStandardCompare(b.name)
            if byName != .orderedSame { return byName == .orderedAscending }
            return a.id < b.id
        }
    }

    // MARK: Search

    /// The documents in which every word of `query` occurs in the name, in a folder of its own path or in its origin
    /// in Drive (case and accents aside): those whose name holds every word first, then those found by their folders,
    /// then by their origin, each group sorted by `order`. An empty query finds nothing.
    static func search(_ query: String, in docs: [Doc], order: Order = .lastOpened) -> [Doc] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        var byName: [Doc] = [], byFolder: [Doc] = [], byOrigin: [Doc] = []
        for doc in docs {
            let folders = folder(of: doc), origin = components(of: doc.location).map(\.name)
            var inName = true, inFolders = true, anywhere = true
            for word in words {
                let name = matches(doc.name, word), own = folders.contains { matches($0, word) }
                if !name { inName = false }
                if !name && !own { inFolders = false }
                if !name && !own && !origin.contains(where: { matches($0, word) }) { anywhere = false; break }
            }
            if inName { byName.append(doc) } else if inFolders { byFolder.append(doc) } else if anywhere { byOrigin.append(doc) }
        }
        return sorted(byName, by: order) + sorted(byFolder, by: order) + sorted(byOrigin, by: order)
    }

    /// The folders whose name holds every word of `query`, parents first.
    static func searchFolders(_ query: String, in docs: [Doc], folders: [[String]] = []) -> [Folder] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        return allFolders(of: docs, folders: folders).filter { folder in words.allSatisfy { matches(folder.name, $0) } }
    }

    static func matches(_ text: String, _ word: String) -> Bool {
        text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    // MARK: The library screen

    /// One step of the path bar.
    struct Crumb: Equatable, Sendable {
        var name: String
        /// Where it leads: the path of a folder; [] for the top.
        var keys: [String]
        /// The page shown: no button.
        var here: Bool
    }

    /// The path bar of the folder at `path`: "Bibliothek", then each folder from the top; the last is the page itself.
    static func crumbs(at path: [String]) -> [Crumb] {
        [Crumb(name: topName, keys: [], here: path.isEmpty)]
            + path.indices.map { Crumb(name: path[$0], keys: Array(path[...$0]), here: $0 == path.count - 1) }
    }

    /// Where a step of the path bar leads from the folders open one above the other (`stack`, each by its path): how
    /// many of them stay open, and the folder to open after those, if it is not among them (a step the way there
    /// skipped, e.g. after a search). The top closes them all.
    static func jump(to target: [String], from stack: [[String]]) -> (keep: Int, open: [String]?) {
        if target.isEmpty { return (0, nil) }
        if let index = stack.lastIndex(where: { FolderName.keys($0) == FolderName.keys(target) }) { return (index + 1, nil) }
        let keep = stack.prefix { target.count > $0.count && OwnFolders.path(target, isIn: $0) }.count
        return (keep, target)
    }

    /// Where something lies, under its name in a search or in "Zuletzt geöffnet": "Uni › Mathe"; "Bibliothek" at the top.
    static func placeText(_ path: [String]) -> String {
        path.isEmpty ? topName : path.joined(separator: " › ")
    }
}

extension LibraryTree.Order {
    /// Where the library keeps the order chosen (on this iPad only).
    static let key = "libraryOrder"

    /// The order as stored; nothing or anything unknown is "Zuletzt geöffnet".
    static func stored(_ value: Any?) -> Self {
        (value as? String).flatMap(Self.init(rawValue:)) ?? .lastOpened
    }
}

extension LibraryTree.Folder {
    /// "1 Dokument", "8 Dokumente · 2 Ordner", "Leer".
    var summary: String {
        if documentCount == 0 && folderCount == 0 { return tr("Leer") }
        let documents = documentCount == 1 ? tr("1 Dokument") : tr("\(documentCount) Dokumente")
        return folderCount == 0 ? documents : folderCount == 1 ? tr("\(documents) · 1 Ordner") : tr("\(documents) · \(folderCount) Ordner")
    }
}

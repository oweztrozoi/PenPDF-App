import Foundation

//  The library's own folders: where each document lies in PenPDF, by a path of folder names from the top ([] is
//  the top). A document's path starts out as the folders its original lies in in Drive (`LibraryTree.defaultFolder`),
//  worked out once; from then on it is the document's own: the user (and later an AI) moves documents and folders,
//  Drive does not. Folders may be empty, so the library keeps their list beside the documents. Names are told apart
//  without case and Unicode normalisation ("Mathe" and "mathe" are one folder, spelt as it was first). Pure rules
//  here; Library applies them, keeps the list and tells AppModel.foldersDidChange. Foundation only.

/// The rules for a folder's name.
enum FolderName {
    /// Characters, after trimming.
    static let maxLength = 80

    enum Problem: Error, Equatable {
        case empty
        case slash
        case tooLong
        /// Only dots ("." or "..").
        case dots
        /// A folder of this name (case aside) lies there already.
        case exists(String)
        /// The folder is not there (any more).
        case missing
        /// A folder cannot go into itself or into a folder below it.
        case intoItself

        var message: String {
            switch self {
            case .empty: return tr("Der Name darf nicht leer sein.")
            case .slash: return tr("Ein Ordnername darf keinen „/“ enthalten.")
            case .tooLong: return tr("Ein Ordnername hat höchstens \(FolderName.maxLength) Zeichen.")
            case .dots: return tr("„.“ und „..“ gehen als Ordnername nicht.")
            case let .exists(name): return tr("Hier gibt es schon einen Ordner „\(name)“.")
            case .missing: return tr("Diesen Ordner gibt es nicht mehr.")
            case .intoItself: return tr("Ein Ordner kann nicht in sich selbst oder in einen Ordner darin.")
            }
        }
    }

    /// The same folder: case, Unicode normalisation and invisible format characters aside.
    static func key(_ name: String) -> String { visible(name).precomposedStringWithCanonicalMapping.lowercased() }

    static func keys(_ path: [String]) -> [String] { path.map(key) }

    /// White space, line breaks and control characters as one space, invisible format characters (zero-width
    /// spaces and joiners, direction overrides and marks: Unicode's Cf) left out, trimmed. So two names that only
    /// look alike are one name.
    private static func tidy(_ raw: String) -> String {
        visible(raw).precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// `raw` without format characters (Cf), control characters and line or paragraph separators as spaces.
    static func visible(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .format: continue
            case .control, .lineSeparator, .paragraphSeparator: scalars.append(" ")
            default: scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// A name as typed, made tidy or refused. `siblings` are the names beside it; `current` is the folder's own
    /// name when it is renamed (it may take another spelling of itself).
    static func validate(_ raw: String, among siblings: [String] = [], except current: String? = nil) -> Result<String, Problem> {
        let name = tidy(raw)
        if name.isEmpty { return .failure(.empty) }
        if name.contains("/") { return .failure(.slash) }
        if name.count > maxLength { return .failure(.tooLong) }
        if name.allSatisfy({ $0 == "." }) { return .failure(.dots) }
        let own = current.map(key)
        if let taken = siblings.first(where: { key($0) == key(name) && key($0) != own }) { return .failure(.exists(taken)) }
        return .success(name)
    }

    /// A name from elsewhere (Drive, another iPad), made valid without asking: "/" becomes "-", white space tidy,
    /// cut to `maxLength`, "Ohne Namen" for nothing or only dots. A valid name stays as it is.
    static func clean(_ raw: String) -> String {
        var name = tidy(raw.replacingOccurrences(of: "/", with: "-"))
        if name.count > maxLength { name = String(name.prefix(maxLength)).trimmingCharacters(in: .whitespaces) }
        return name.isEmpty || name.allSatisfy({ $0 == "." }) ? tr("Ohne Namen") : name
    }

    static func isValid(_ name: String) -> Bool { (try? validate(name).get()) == name }
}

/// What one change did to the own folders: told to AppModel.foldersDidChange, for the Files app and, later, for the
/// folders in Drive.
struct FolderChange: Equatable, Sendable {
    enum Cause: String, Sendable {
        /// Moved, made, renamed or deleted in the library.
        case user
        /// A document's first folder, worked out from where its original lies in Drive.
        case defaultFolder
        /// Taken from the configuration file of another iPad (newer than this one's) or on a new installation.
        case configuration
    }

    struct DocumentMove: Equatable, Sendable {
        /// Nil: the document had no folder yet.
        var from: [String]?
        var to: [String]
    }

    struct FolderMove: Equatable, Sendable {
        var from: [String]
        /// Where the folder lies now, with all that was in it (renamed, moved, or merged into one of that name there);
        /// nil: it is gone (deleted, what lay in it moved up a level; or no longer listed in a configuration taken over).
        var to: [String]?
    }

    var cause = Cause.user
    /// Documents whose folder changed, in the library and in the trash.
    var documents: [UUID: DocumentMove] = [:]
    /// Folders renamed, moved, merged or gone: the one the change was made to (those below it went along).
    var folders: [FolderMove] = []
    /// Folders made.
    var created: [[String]] = []

    var isEmpty: Bool { documents.isEmpty && folders.isEmpty && created.isEmpty }
}

/// A folder the user removed on one device (renamed, moved or merged away, deleted), told to the others through
/// the configuration file: there it goes too, once nothing lies in it. A folder that is only missing from another
/// device's list is no reason to remove one (that list may be older than the folder).
struct FolderTombstone: Codable, Equatable, Sendable {
    var path: [String]
    var date: Date

    static let lifetime: TimeInterval = 90 * 86_400

    /// Whether it stands for `path`: the folder removed, or one that lay in it.
    func covers(_ path: [String]) -> Bool { OwnFolders.path(path, isIn: self.path) }

    /// `list` and `more` as one: one per folder (the newest), none older than `lifetime`, none for a folder that is
    /// there (made again), the newest `ConfigLogic.maxTombstones`.
    static func merged(_ list: [FolderTombstone], _ more: [FolderTombstone] = [], existing: [[String]], now: Date) -> [FolderTombstone] {
        var newest: [[String]: FolderTombstone] = [:]
        for stone in list + more where now.timeIntervalSince(stone.date) < lifetime {
            let keys = FolderName.keys(stone.path)
            if let known = newest[keys], known.date >= stone.date { continue }
            newest[keys] = stone
        }
        let there = Set(existing.map(FolderName.keys))
        return Array(newest.filter { !there.contains($0.key) }.values
            .sorted { ($0.date, $0.path.joined(separator: "/")) > ($1.date, $1.path.joined(separator: "/")) }
            .prefix(ConfigLogic.maxTombstones))
    }
}

/// The own folders and the folder of each document, with the operations on them. Every path is kept in the spelling
/// of the folder already there; the folders above a folder are always listed too.
struct OwnFolders: Equatable, Sendable {
    /// Every folder by its path from the top; a folder after the one it lies in, each level by name.
    private(set) var paths: [[String]] = []
    /// The folder of each document that has one.
    private(set) var documents: [UUID: [String]] = [:]
    /// Keys of a path (FolderName.keys) → the path as spelt.
    private var index: [[String]: [String]] = [:]

    /// `paths` first, then the documents' folders; where two differ only in case, the first spelling stays. Names
    /// that are no valid folder names (from an older file, say) are made valid.
    init(paths: [[String]], documents: [UUID: [String]] = [:]) {
        for path in paths { add(path.map(FolderName.clean)) }
        for (id, path) in documents.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            self.documents[id] = add(path.map(FolderName.clean))
        }
        sort()
    }

    /// The folder as spelt here; nil when there is none ([] is the top, always there).
    func existing(_ path: [String]) -> [String]? { path.isEmpty ? [] : index[FolderName.keys(path)] }

    /// The folders directly in `path`.
    func children(of path: [String]) -> [[String]] {
        let keys = FolderName.keys(path)
        return paths.filter { $0.count == path.count + 1 && FolderName.keys(Array($0.dropLast())) == keys }
    }

    /// Whether `path` lies in `folder` or is it.
    static func path(_ path: [String], isIn folder: [String]) -> Bool {
        path.count >= folder.count && FolderName.keys(Array(path.prefix(folder.count))) == FolderName.keys(folder)
    }

    // MARK: Operations

    /// A new folder named `name` in `parent` (made too when it is missing). Refuses a name taken there.
    mutating func create(_ name: String, in parent: [String]) throws -> (path: [String], change: FolderChange) {
        let siblings = existing(parent).map { children(of: $0).compactMap(\.last) } ?? []
        let valid = try FolderName.validate(name, among: siblings).get()
        var change = FolderChange()
        let path = add(parent.map(FolderName.clean) + [valid], made: &change.created)
        sort()
        return (path, change)
    }

    /// The folder at `path`, made where missing (names made valid); returns it as spelt.
    mutating func ensure(_ path: [String]) -> (path: [String], change: FolderChange) {
        var change = FolderChange()
        let spelt = add(path.map(FolderName.clean), made: &change.created)
        sort()
        return (spelt, change)
    }

    /// Documents into the folder at `folder` (made when missing).
    mutating func move(documents ids: [UUID], to folder: [String]) -> FolderChange {
        var change = FolderChange()
        let target = add(folder.map(FolderName.clean), made: &change.created)
        for id in ids where documents[id] != target {
            change.documents[id] = FolderChange.DocumentMove(from: documents[id], to: target)
            documents[id] = target
        }
        sort()
        return change
    }

    /// The folder at `path` named `name`; what lies in it goes along. When a folder of that name lies beside it, the
    /// two become one (the one there keeps its name; folders of one name inside them become one, too).
    mutating func rename(_ path: [String], to name: String) throws -> FolderChange {
        guard let path = existing(path), let old = path.last else { throw FolderName.Problem.missing }
        let valid = try FolderName.validate(name).get()
        if valid == old { return FolderChange() }
        let parent = Array(path.dropLast())
        // Another spelling of itself: a new spelling, no merge. Anything else of that name there: merged into it.
        let target = FolderName.key(valid) == FolderName.key(old) ? parent + [valid] : (existing(parent + [valid]) ?? parent + [valid])
        return relocate(path, to: target, respell: FolderName.key(valid) == FolderName.key(old))
    }

    /// The folder at `path` into `parent`; what lies in it goes along. A folder of its name there takes it in.
    mutating func move(folder path: [String], into parent: [String]) throws -> FolderChange {
        guard let path = existing(path), let name = path.last else { throw FolderName.Problem.missing }
        guard let parent = existing(parent) else { throw FolderName.Problem.missing }
        if Self.path(parent, isIn: path) { throw FolderName.Problem.intoItself }
        if FolderName.keys(parent) == FolderName.keys(Array(path.dropLast())) { return FolderChange() }
        return relocate(path, to: existing(parent + [name]) ?? parent + [name], respell: false)
    }

    /// Deletes the folder at `path`. Nothing is lost: what lay in it (documents and folders) moves up into the folder
    /// above, where folders of one name become one.
    mutating func delete(_ path: [String]) -> FolderChange {
        guard let path = existing(path), !path.isEmpty else { return FolderChange() }
        return relocate(path, to: nil, respell: false)
    }

    /// Where a document lies now, as spelt here (made when missing); for one document taken from elsewhere.
    @discardableResult
    mutating func place(_ id: UUID, in folder: [String]) -> FolderChange {
        move(documents: [id], to: folder)
    }

    /// Forgets a document (deleted for good). Its folders stay.
    mutating func remove(document id: UUID) { documents[id] = nil }

    // MARK: Inside

    /// Adds `path` and the folders above it, each in the spelling already there; returns the path as spelt and
    /// notes the folders that were not there.
    @discardableResult
    private mutating func add(_ path: [String], made: inout [[String]]) -> [String] {
        var spelt: [String] = []
        for name in path {
            let next = spelt + [name]
            let keys = FolderName.keys(next)
            if let known = index[keys] {
                spelt = known
            } else {
                spelt = next
                index[keys] = next
                paths.append(next)
                made.append(next)
            }
        }
        return spelt
    }

    @discardableResult
    private mutating func add(_ path: [String]) -> [String] {
        var ignored: [[String]] = []
        return add(path, made: &ignored)
    }

    /// Everything at and below `root` moved so that `root` becomes `target`; with `target` nil, `root` goes and what
    /// lay in it moves into its parent. With `respell`, `target` is another spelling of `root` itself.
    private mutating func relocate(_ root: [String], to target: [String]?, respell: Bool) -> FolderChange {
        var change = FolderChange()
        let base = target ?? Array(root.dropLast())
        // Take the subtree out, then put it back at its new place: what meets a folder there merges into it.
        let moving = paths.filter { Self.path($0, isIn: root) }
        paths.removeAll { Self.path($0, isIn: root) }
        for path in moving { index[FolderName.keys(path)] = nil }
        var ignored: [[String]] = []
        let landed = target.map { add($0, made: &ignored) }
        for path in moving.sorted(by: { $0.count < $1.count }) where path.count > root.count {
            add(base + path.dropFirst(root.count), made: &ignored)
        }
        for (id, folder) in documents.sorted(by: { $0.key.uuidString < $1.key.uuidString }) where Self.path(folder, isIn: root) {
            let now = add(base + folder.dropFirst(root.count), made: &ignored)
            if now != folder { change.documents[id] = FolderChange.DocumentMove(from: folder, to: now) }
            documents[id] = now
        }
        sort()
        if landed != root || target == nil || respell { change.folders.append(FolderChange.FolderMove(from: root, to: landed)) }
        return change
    }

    /// Parents before what lies in them, each level by name (numbers by value, case aside).
    private mutating func sort() {
        paths.sort { a, b in
            for (x, y) in zip(a, b) where x != y {
                let order = x.localizedStandardCompare(y)
                if order != .orderedSame { return order == .orderedAscending }
                return x < y
            }
            return a.count < b.count
        }
    }
}

/// A document dragged within the library: its ID as text, with a prefix of its own, so that text dragged in from
/// elsewhere is never taken for a document.
enum DocumentDrag {
    static let prefix = "penpdf-document:"

    static func text(_ id: UUID) -> String { prefix + id.uuidString }

    /// The documents among dropped texts.
    static func ids(_ items: [String]) -> [UUID] {
        items.compactMap { $0.hasPrefix(prefix) ? UUID(uuidString: String($0.dropFirst(prefix.count))) : nil }
    }
}

import Foundation

//  The library on disk, in Application Support/PenPDF. Everything of a document lives in its own directory,
//  `docs/<uuid>/`, and stays there for its whole life (also while it lies in the trash):
//
//    original.pdf       the PDF as it came, never changed
//    meta.json          the document's entry (Doc), written whenever the entry changes
//    layout.json, ink.drawing, review.json, feedback.json, backups/, ink/ (oldest format)   the notes
//    thumb.png          the picture in the library
//    annotated.pdf      the copy with notes as last uploaded (the Files app shows a clone of it)
//
//  `library.json` lists all entries, those in the trash too, and is written atomically; the readable version
//  before each write stays as `library.previous.json`. Every start checks the directories against it: an index
//  that cannot be read is put aside (`library.unreadable.json`) and taken from the version before, else built
//  anew from the meta.json files; a directory with a meta.json but no entry is taken back; a directory without
//  either but with notes is left exactly as it is and listed as found (`Orphan`). Nothing is ever deleted here
//  but a document deleted for good: its directory is first renamed to `.purge-<uuid>`, so that a deletion cut
//  short is finished at the next start and never leaves half a document behind. `deleted.json` remembers the
//  Drive files of documents deleted for good, so that another device's list does not bring them back.
//  `library-folders.json` lists the library's own folders no document lies in (LibraryFolders.swift); the others
//  follow from the documents' entries.
//
//  Foundation only: the tests build it on Linux against directory trees made like a real installation.

struct LibraryStore: Sendable {
    /// How long a document stays in the trash.
    static let retention: TimeInterval = 30 * 86_400
    static let metaName = "meta.json"
    static let purgePrefix = ".purge-"

    let root: URL

    var docsURL: URL { root.appendingPathComponent("docs", isDirectory: true) }
    var indexURL: URL { root.appendingPathComponent("library.json") }
    var previousURL: URL { root.appendingPathComponent("library.previous.json") }
    var unreadableURL: URL { root.appendingPathComponent("library.unreadable.json") }
    var deletedURL: URL { root.appendingPathComponent("deleted.json") }
    /// The library's own folders that no document lies in (the others follow from the documents).
    var foldersURL: URL { root.appendingPathComponent("library-folders.json") }
    /// Folders removed lately, here or on another device (FolderTombstone), for the configuration file.
    var removedFoldersURL: URL { root.appendingPathComponent("library-folders-removed.json") }
    /// The start of page 1 of each document (Doc.firstPageText), apart from the index, which it would make large.
    var pageTextsURL: URL { root.appendingPathComponent("page-texts.json") }
    /// Where files from outside are copied before they become a document (same volume: moved in at once).
    var incomingURL: URL { root.appendingPathComponent("incoming", isDirectory: true) }

    static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PenPDF", isDirectory: true)
    }

    func directory(for id: UUID) -> URL { docsURL.appendingPathComponent(id.uuidString, isDirectory: true) }
    func metaURL(for id: UUID) -> URL { directory(for: id).appendingPathComponent(Self.metaName) }

    // MARK: Encoding

    static func encode(_ docs: [Doc]) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(docs)
    }

    static func encode(_ doc: Doc) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(doc)
    }

    static func decodeIndex(_ data: Data) -> [Doc]? { try? JSONDecoder().decode([Doc].self, from: data) }

    /// Entry by entry: one entry that cannot be read (written by a newer version, damaged) does not take the others
    /// with it. Nil when it is no list at all; `failed` counts the entries left out.
    static func decodeIndexLeniently(_ data: Data) -> (docs: [Doc], failed: Int)? {
        struct Entry: Decodable {
            var doc: Doc?
            init(from decoder: Decoder) throws { doc = try? Doc(from: decoder) }
        }
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return nil }
        return (entries.compactMap(\.doc), entries.filter { $0.doc == nil }.count)
    }

    /// The bytes of a file; nil when there is none. Throws when it is there and cannot be read (no permission, the
    /// device locked, a read error): that is no reason to take the library for empty.
    static func readIfPresent(_ url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            let fileManager = FileManager.default
            if !fileManager.fileExists(atPath: url.path), fileManager.isReadableFile(atPath: url.deletingLastPathComponent().path) { return nil }
            throw error
        }
    }
    static func decodeDoc(_ data: Data) -> Doc? { try? JSONDecoder().decode(Doc.self, from: data) }

    // MARK: Opening

    /// A directory in `docs/` that belongs to no entry and has no readable meta.json. Left as it is.
    struct Orphan: Identifiable, Equatable, Sendable {
        let id: UUID
        var hasOriginal: Bool
        /// Ink, layout, corrections or copies of them.
        var hasNotes: Bool
        var size: Int64
        var modified: Date?
        /// What a damaged meta.json still tells.
        var name: String?
        var driveFileID: String?
    }

    /// What a start found and did.
    struct Report: Equatable, Sendable {
        enum Source: String, Sendable {
            /// library.json as it was.
            case index
            /// library.json could not be read; the version before it was.
            case previous
            /// Neither could be read: the entries came from the meta.json files.
            case rebuilt
            /// A new installation.
            case new
        }
        var source: Source = .new
        /// Directories with a meta.json but no entry, taken back into the library.
        var recovered: [UUID] = []
        /// Entries whose directory was gone: made anew (empty; the original can be fetched from Drive again).
        var recreated: [UUID] = []
        var metaWritten = 0
        /// The unreadable library.json was kept as library.unreadable.json.
        var keptUnreadable = false
        /// Deletions cut short before, finished now.
        var finished: [UUID] = []
        /// Out of the trash after 30 days.
        var expired: [UUID] = []
        /// Entries of the index that could not be read (taken from their meta.json or the version before).
        var unreadableEntries = 0
        /// Documents that shared a copy in Drive with an older one: the younger let go of it (it makes its own).
        var detached: [UUID] = []
    }

    struct Opened {
        /// In the order of the index (the trash included), recovered ones behind.
        var docs: [Doc]
        /// Drive file IDs of documents deleted for good here.
        var deleted: [String: Date]
        var orphans: [Orphan]
        var report: Report
        /// False when `crash` stopped it.
        var completed: Bool
        /// The index or the documents' folder is there but could not be read: nothing was written, and nothing may be
        /// until a start reads them (Library.readOnly).
        var unreadable = false
    }

    /// Reads the library and puts right whatever a crash, an older version or a damaged file left: see the top of
    /// this file. Every step is idempotent and writes atomically, so it may be cut short anywhere and run again;
    /// it never deletes notes. `crash` stands in for the app being killed in the tests: it is asked before every
    /// step that writes, and true stops right there.
    func open(now: Date, crash: ((String) -> Bool)? = nil) -> Opened {
        let fileManager = FileManager.default
        var report = Report()
        func stop(_ step: String) -> Bool { crash?(step) == true }
        func interrupted() -> Opened { Opened(docs: [], deleted: [:], orphans: [], report: report, completed: false) }

        if stop("mkdir") { return interrupted() }
        try? fileManager.createDirectory(at: docsURL, withIntermediateDirectories: true)
        var deleted = readDeleted()

        // 1. The index. When it cannot be read, the meta.json files are the entries (they are written with every
        // change, as the index is) and the version before the index fills in where one cannot be read. An index that is
        // there but cannot be read at all (the device locked, no permission) is no empty library: nothing is written.
        let indexData: Data?
        do {
            indexData = try Self.readIfPresent(indexURL)
        } catch {
            var opened = interrupted()
            opened.unreadable = true
            return opened
        }
        var docs: [Doc] = []
        var before: [Doc] = []
        if let indexData, let decoded = Self.decodeIndexLeniently(indexData) {
            docs = decoded.docs
            report.source = .index
            if decoded.failed > 0 {
                // Kept aside as it is; the entries left out come from their meta.json, else the version before.
                report.unreadableEntries = decoded.failed
                if (try? Data(contentsOf: unreadableURL)) != indexData {
                    if stop("keep-unreadable") { return interrupted() }
                    try? indexData.write(to: unreadableURL, options: .atomic)
                }
                report.keptUnreadable = true
                if let data = try? Data(contentsOf: previousURL), let decoded = Self.decodeIndex(data) { before = decoded }
            }
        } else {
            if let indexData {
                // Put aside before the index is written anew: nothing that was there gets lost.
                if (try? Data(contentsOf: unreadableURL)) != indexData {
                    if stop("keep-unreadable") { return interrupted() }
                    try? indexData.write(to: unreadableURL, options: .atomic)
                }
                report.keptUnreadable = true
            }
            if let data = try? Data(contentsOf: previousURL), let decoded = Self.decodeIndex(data) {
                before = decoded
                report.source = .previous
            } else {
                report.source = indexData == nil && documentDirectories().isEmpty ? .new : .rebuilt
            }
        }
        var seen = Set<UUID>()
        docs = docs.filter { seen.insert($0.id).inserted }
        var earlier: [UUID: Doc] = [:]
        for doc in before where earlier[doc.id] == nil { earlier[doc.id] = doc }

        // 2. The directories: deletions cut short, entries the index lacks, directories nobody knows.
        var orphans: [Orphan] = []
        var found: [UUID: Doc] = [:]
        var purged: Set<UUID> = []
        let names: [String]
        do {
            names = try fileManager.contentsOfDirectory(atPath: docsURL.path)
        } catch {
            var opened = interrupted()
            opened.unreadable = true
            return opened
        }
        for name in names.sorted() {
            if name.hasPrefix(Self.purgePrefix) {
                if let id = UUID(uuidString: String(name.dropFirst(Self.purgePrefix.count))) {
                    purged.insert(id)
                    if seen.contains(id) || earlier[id] != nil { report.finished.append(id) }
                    docs.removeAll { $0.id == id }
                    seen.remove(id)
                }
                continue
            }
            guard let id = UUID(uuidString: name), id.uuidString == name, isDirectory(directory(for: id)), !seen.contains(id) else { continue }
            if let data = try? Data(contentsOf: metaURL(for: id)), let doc = Self.decodeDoc(data), doc.id == id {
                found[id] = doc
            } else if let doc = earlier[id] {
                found[id] = doc
            } else {
                orphans.append(orphan(id))
            }
        }
        // An entry of the version before whose directory is gone stays an entry (its original can be fetched from
        // Drive again), unless it was deleted for good here.
        for doc in before where found[doc.id] == nil && !purged.contains(doc.id) && !isDirectory(directory(for: doc.id))
            && deleted[doc.driveFileID] == nil {
            found[doc.id] = doc
        }
        // In the order of the version before, then as they came.
        var recovered = before.compactMap { doc in found.removeValue(forKey: doc.id) }
        recovered += found.values.sorted { ($0.added, $0.id.uuidString) < ($1.added, $1.id.uuidString) }
        report.recovered = recovered.filter { earlier[$0.id] == nil }.map(\.id)
        docs += recovered

        // Two documents on one copy in Drive (an entry taken back twice, an older bug) would overwrite each other's
        // notes: the one that came later lets go of it and makes its own; the copy in Drive stays as it is.
        report.detached = detachSharedCopies(&docs)

        // 3. Every entry: its directory, the date of its notes (documents from before 0.7), its meta.json.
        for index in docs.indices {
            let id = docs[index].id
            let dir = directory(for: id)
            if !isDirectory(dir) {
                if stop("mkdir:\(id)") { return interrupted() }
                try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
                report.recreated.append(id)
            }
            if docs[index].lastChanged == nil, let date = Self.notesDate(in: dir) {
                docs[index].lastChanged = date
            }
            // A PDF from outside Drive lies in "Importiert" (DriveFolders.swift); that needs no Drive to know.
            if docs[index].location == nil, docs[index].originalPending == true || docs[index].driveFileID.hasPrefix("local-") {
                docs[index].location = .imported
            }
            // Its own folder, once its place in Drive is known (LibraryFolders.swift).
            if docs[index].folder == nil, let location = docs[index].location {
                docs[index].folder = LibraryTree.defaultFolder(for: location)
            }
            guard let data = Self.encode(docs[index]) else { continue }
            if (try? Data(contentsOf: metaURL(for: id))) != data {
                if stop("meta:\(id)") { return interrupted() }
                if (try? data.write(to: metaURL(for: id), options: .atomic)) != nil { report.metaWritten += 1 }
            }
        }

        // 4. The index, when anything changed.
        if let data = Self.encode(docs), data != indexData {
            if stop("index") { return interrupted() }
            writeIndex(data)
        }

        // 5. What lay in the trash for 30 days goes for good; deletions cut short are finished.
        let expired = docs.filter { Self.isExpired($0, now: now) }.map(\.id)
        if !expired.isEmpty {
            guard let rest = purge(expired, from: docs, deleted: &deleted, now: now, crash: crash) else { return interrupted() }
            docs = rest
            report.expired = expired.filter { id in !docs.contains { $0.id == id } }
        }
        if stop("leftovers") { return interrupted() }
        removePurgeLeftovers()
        return Opened(docs: docs, deleted: deleted, orphans: orphans, report: report, completed: true)
    }

    /// Of documents sharing a copy with notes, or an own copy of the original, the one added first keeps it; the others
    /// let go of it (they make their own at their next upload). Returns those that let go.
    func detachSharedCopies(_ docs: inout [Doc]) -> [UUID] {
        var detached: [UUID] = []
        let order = docs.indices.sorted { (docs[$0].added, docs[$0].id.uuidString) < (docs[$1].added, docs[$1].id.uuidString) }
        var notes = Set<String>(), copies = Set<String>()
        for index in order {
            if let id = docs[index].annotatedFileID, !notes.insert(id).inserted {
                docs[index].annotatedFileID = nil
                docs[index].notesMD5 = nil
                docs[index].copyInAppFolder = nil
                // Its notes go up again, into a copy of its own.
                let layout = directory(for: docs[index].id).appendingPathComponent("layout.json")
                if docs[index].changeCounter == docs[index].syncedCounter, FileManager.default.fileExists(atPath: layout.path) {
                    docs[index].changeCounter += 1
                }
                detached.append(docs[index].id)
            }
            if let id = docs[index].originalCopyID, id != docs[index].driveFileID, !copies.insert(id).inserted {
                docs[index].originalCopyID = nil
                if !detached.contains(docs[index].id) { detached.append(docs[index].id) }
            }
        }
        return detached
    }

    // MARK: Index and meta.json

    /// Writes the index atomically; the readable version before it stays as library.previous.json.
    @discardableResult
    func writeIndex(_ docs: [Doc]) -> Bool {
        guard let data = Self.encode(docs) else { return false }
        return writeIndex(data)
    }

    @discardableResult
    private func writeIndex(_ data: Data) -> Bool {
        if let current = try? Data(contentsOf: indexURL), current != data, Self.decodeIndex(current) != nil {
            try? current.write(to: previousURL, options: .atomic)
        }
        return (try? data.write(to: indexURL, options: .atomic)) != nil
    }

    /// Writes the meta.json of every entry whose content differs from what was written last (`written`); returns
    /// what is written now. A directory that is gone is not made here (the next start does that).
    func writeMeta(_ docs: [Doc], written: [UUID: Data]) -> [UUID: Data] {
        var result: [UUID: Data] = [:]
        for doc in docs {
            guard let data = Self.encode(doc) else { continue }
            if written[doc.id] == data {
                result[doc.id] = data
            } else if isDirectory(directory(for: doc.id)), (try? data.write(to: metaURL(for: doc.id), options: .atomic)) != nil {
                result[doc.id] = data
            }
        }
        return result
    }

    // MARK: Deleting for good

    static func isExpired(_ doc: Doc, now: Date) -> Bool {
        guard let trashed = doc.trashedAt else { return false }
        return now.timeIntervalSince(trashed) >= retention
    }

    /// Days a document in the trash has left, begun days counted: 30 right after it went there, 1 on its last day.
    static func daysLeft(_ doc: Doc, now: Date) -> Int {
        guard let trashed = doc.trashedAt else { return Int(retention / 86_400) }
        return max(0, Int(((retention - now.timeIntervalSince(trashed)) / 86_400).rounded(.up)))
    }

    /// Deletes documents for good: their Drive files are remembered first, then each directory is renamed to
    /// `.purge-<uuid>` (from here on the deletion is finished at the next start, whatever happens), then the
    /// entries leave the index, then the directories go. Returns the index without the ones deleted (a directory
    /// that cannot be renamed keeps its entry); nil when `crash` stopped it.
    func purge(_ ids: [UUID], from docs: [Doc], deleted: inout [String: Date], now: Date,
               crash: ((String) -> Bool)? = nil) -> [Doc]? {
        let fileManager = FileManager.default
        let doomed = docs.filter { ids.contains($0.id) }
        guard !doomed.isEmpty else { return docs }
        var tombstones = deleted
        for doc in doomed where !doc.driveFileID.hasPrefix("local-") { tombstones[doc.driveFileID] = now }
        if tombstones != deleted {
            if crash?("purge-deleted") == true { return nil }
            writeDeleted(tombstones)
            deleted = tombstones
        }
        var gone: Set<UUID> = []
        for doc in doomed {
            let dir = directory(for: doc.id)
            let target = docsURL.appendingPathComponent(Self.purgePrefix + doc.id.uuidString, isDirectory: true)
            if isDirectory(dir) {
                if crash?("purge-rename:\(doc.id)") == true { return nil }
                if fileManager.fileExists(atPath: target.path) { try? fileManager.removeItem(at: target) }
                guard (try? fileManager.moveItem(at: dir, to: target)) != nil else { continue }
            }
            gone.insert(doc.id)
        }
        let rest = docs.filter { !gone.contains($0.id) }
        if crash?("purge-index") == true { return nil }
        writeIndex(rest)
        if crash?("purge-remove") == true { return nil }
        removePurgeLeftovers()
        return rest
    }

    /// Removes the directories of deletions decided before (renamed to `.purge-…`).
    func removePurgeLeftovers() {
        let fileManager = FileManager.default
        for name in (try? fileManager.contentsOfDirectory(atPath: docsURL.path)) ?? [] where name.hasPrefix(Self.purgePrefix) {
            try? fileManager.removeItem(at: docsURL.appendingPathComponent(name, isDirectory: true))
        }
    }

    /// The own folders kept apart from the documents (empty ones); [] when there is no file or it cannot be read.
    func readFolders() -> [[String]] {
        guard let data = try? Data(contentsOf: foldersURL) else { return [] }
        return (try? JSONDecoder().decode([[String]].self, from: data)) ?? []
    }

    /// Writes them atomically; no file for none.
    func writeFolders(_ folders: [[String]]) {
        if folders.isEmpty {
            try? FileManager.default.removeItem(at: foldersURL)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(folders) { try? data.write(to: foldersURL, options: .atomic) }
    }

    func readPageTexts() -> [UUID: String] {
        guard let data = try? Data(contentsOf: pageTextsURL),
              let texts = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        var result: [UUID: String] = [:]
        for (key, text) in texts { if let id = UUID(uuidString: key) { result[id] = text } }
        return result
    }

    func writePageTexts(_ texts: [UUID: String]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let plain = Dictionary(texts.map { ($0.key.uuidString, $0.value) }, uniquingKeysWith: { a, _ in a })
        if let data = try? encoder.encode(plain) { try? data.write(to: pageTextsURL, options: .atomic) }
    }

    func readRemovedFolders() -> [FolderTombstone] {
        guard let data = try? Data(contentsOf: removedFoldersURL) else { return [] }
        return (try? JSONDecoder().decode([FolderTombstone].self, from: data)) ?? []
    }

    func writeRemovedFolders(_ list: [FolderTombstone]) {
        if list.isEmpty {
            try? FileManager.default.removeItem(at: removedFoldersURL)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(list) { try? data.write(to: removedFoldersURL, options: .atomic) }
    }

    func readDeleted() -> [String: Date] {
        guard let data = try? Data(contentsOf: deletedURL) else { return [:] }
        return (try? JSONDecoder().decode([String: Date].self, from: data)) ?? [:]
    }

    func writeDeleted(_ deleted: [String: Date]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(deleted) { try? data.write(to: deletedURL, options: .atomic) }
    }

    // MARK: Directories

    func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    /// The document directories there are (named by a UUID), whatever the index says.
    func documentDirectories() -> [UUID] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: docsURL.path)) ?? []
        return names.compactMap { name in
            guard let id = UUID(uuidString: name), id.uuidString == name, isDirectory(directory(for: id)) else { return nil }
            return id
        }
    }

    /// The files of the notes, as the reader and its copies write them (ReaderStorage, NotesBackup, ReviewHistory).
    static let notesNames: Set<String> = ["layout.json", "ink.drawing", "ink.rescue.drawing", "review.json", "feedback.json", "save-error.txt", "ink",
                                          ReaderStickerFiles.folderName, OutlineStore.fileName]

    /// PDFs that carry the notes inside (PDFPayload): the copy as last uploaded, one fetched from Drive.
    static let notesPDFNames: Set<String> = ["annotated.pdf", "copy.pdf"]

    func hasNotes(_ dir: URL) -> Bool {
        let fileManager = FileManager.default
        let names = (try? fileManager.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.contains { name in
            if Self.notesNames.contains(name) || Self.notesPDFNames.contains(name) || name.hasPrefix("ink-v1") { return true }
            if name == "backups" {
                let copies = (try? fileManager.contentsOfDirectory(atPath: dir.appendingPathComponent(name).path)) ?? []
                return copies.contains { !$0.hasPrefix(".") }
            }
            return false
        }
    }

    func orphan(_ id: UUID) -> Orphan {
        let dir = directory(for: id)
        var found = Orphan(id: id, hasOriginal: FileManager.default.fileExists(atPath: dir.appendingPathComponent("original.pdf").path),
                           hasNotes: hasNotes(dir), size: Self.size(of: dir), modified: Self.newest(in: dir))
        if let data = try? Data(contentsOf: metaURL(for: id)) {
            found.name = Self.lenientField("name", in: data)
            found.driveFileID = Self.lenientField("driveFileID", in: data)
        }
        return found
    }

    /// A string field of a JSON object that may be cut off or damaged elsewhere.
    static func lenientField(_ key: String, in data: Data) -> String? {
        let text = String(decoding: data, as: UTF8.self)
        guard let range = text.range(of: "\"\(key)\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"", options: .regularExpression) else { return nil }
        let match = String(text[range])
        guard let colon = match.firstIndex(of: ":") else { return nil }
        let literal = match[match.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard let value = try? JSONDecoder().decode(String.self, from: Data(literal.utf8)), !value.isEmpty else { return nil }
        return value
    }

    /// When the notes in `dir` last changed, from their files.
    static func notesDate(in dir: URL) -> Date? {
        ["ink.drawing", "layout.json"].compactMap { modified(dir.appendingPathComponent($0)) }.max()
    }

    static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    static func fileSize(_ url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        switch attributes[.size] {
        case let size as NSNumber: return size.int64Value
        case let size as Int64: return size
        case let size as UInt64: return Int64(size)
        case let size as Int: return Int64(size)
        default: return nil
        }
    }

    /// Bytes of all files in `url` and below (or of the file itself).
    static func size(of url: URL) -> Int64 {
        let fileManager = FileManager.default
        var directory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &directory) else { return 0 }
        guard directory.boolValue else { return fileSize(url) ?? 0 }
        var total: Int64 = 0
        for path in (try? fileManager.subpathsOfDirectory(atPath: url.path)) ?? [] {
            let item = url.appendingPathComponent(path)
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: item.path, isDirectory: &isDir), !isDir.boolValue { total += fileSize(item) ?? 0 }
        }
        return total
    }

    static func newest(in url: URL) -> Date? {
        let fileManager = FileManager.default
        let paths = (try? fileManager.subpathsOfDirectory(atPath: url.path)) ?? []
        return paths.compactMap { modified(url.appendingPathComponent($0)) }.max()
    }

    // MARK: Copies beside the notes

    /// Puts a copy of `source` at `target`, replacing what is there in one step. On the iPad a clone: the two
    /// share their blocks until one is changed (APFS), so the copy costs no space of its own. Such a copy can
    /// always be made again, so it stays out of the iCloud backup (where a clone would count in full). With
    /// `cloneOnly` nothing is placed where the system cannot clone (another volume, no APFS): false then, rather
    /// than a full copy taking the space twice. (Off the device, in the tests, a copy stands in for the clone.)
    @discardableResult
    static func placeCopy(of source: URL, at target: URL, cloneOnly: Bool = false) throws -> Bool {
        let fileManager = FileManager.default
        let temp = target.deletingLastPathComponent().appendingPathComponent(".penpdf-\(UUID().uuidString).tmp")
        defer { try? fileManager.removeItem(at: temp) }
#if canImport(Darwin)
        if clonefile(source.path, temp.path, 0) != 0 {
            if cloneOnly { return false }
            try fileManager.copyItem(at: source, to: temp)
        }
#else
        try fileManager.copyItem(at: source, to: temp)
#endif
        guard rename(temp.path, target.path) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target.path])
        }
#if canImport(Darwin)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var placed = target
        try? placed.setResourceValues(values)
#endif
        return true
    }

    // MARK: Storage

    /// The bytes of one document, by kind.
    struct Usage: Equatable, Sendable {
        var original: Int64 = 0
        var notes: Int64 = 0
        var backups: Int64 = 0
        var thumbnail: Int64 = 0
        /// The copy with notes as last uploaded (annotated.pdf).
        var export: Int64 = 0
        /// meta.json and whatever else lies there (downloads cut short, say).
        var other: Int64 = 0

        var total: Int64 { original + notes + backups + thumbnail + export + other }

        static func + (a: Usage, b: Usage) -> Usage {
            Usage(original: a.original + b.original, notes: a.notes + b.notes, backups: a.backups + b.backups,
                  thumbnail: a.thumbnail + b.thumbnail, export: a.export + b.export, other: a.other + b.other)
        }
    }

    func usage(of id: UUID) -> Usage {
        let dir = directory(for: id)
        var usage = Usage()
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
            let size = Self.size(of: dir.appendingPathComponent(name))
            switch name {
            case "original.pdf": usage.original += size
            case "thumb.png": usage.thumbnail += size
            case "annotated.pdf": usage.export += size
            case "backups": usage.backups += size
            case _ where Self.notesNames.contains(name) || name.hasPrefix("ink-v1"): usage.notes += size
            default: usage.other += size
            }
        }
        return usage
    }

    /// Everything the library takes, worked out file by file: call it off the main thread.
    struct StorageReport: Equatable, Sendable {
        var documents: [UUID: Usage] = [:]
        /// The documents in the library and those in the trash.
        var library = Usage()
        var trash = Usage()
        /// Directories nobody knows (with notes or without).
        var orphans: Int64 = 0
        /// Index, its earlier version, the folder cache, the library's ID, the start journal and the like.
        var index: Int64 = 0
        /// Copies being imported, deletions not finished.
        var leftovers: Int64 = 0

        var total: Int64 { library.total + trash.total + orphans + index + leftovers }
    }

    func storageReport(active: [UUID], trashed: [UUID], orphans: [UUID]) -> StorageReport {
        var report = StorageReport()
        for id in active {
            let usage = usage(of: id)
            report.documents[id] = usage
            report.library = report.library + usage
        }
        for id in trashed {
            let usage = usage(of: id)
            report.documents[id] = usage
            report.trash = report.trash + usage
        }
        report.orphans = orphans.reduce(0) { $0 + Self.size(of: directory(for: $1)) }
        let fileManager = FileManager.default
        // The index and the files beside it (the library's ID, the start journal) count as the index.
        for name in (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? []
        where name.hasSuffix(".json") || name == Self.identityName || name == "launch-log.txt" {
            report.index += Self.size(of: root.appendingPathComponent(name))
        }
        report.leftovers = Self.size(of: incomingURL)
        for name in (try? fileManager.contentsOfDirectory(atPath: docsURL.path)) ?? [] where name.hasPrefix(Self.purgePrefix) {
            report.leftovers += Self.size(of: docsURL.appendingPathComponent(name))
        }
        return report
    }

    // MARK: Tidying up

    /// Removes the pictures in the library (they are drawn again); returns the bytes freed.
    func removeThumbnails(of ids: [UUID]) -> Int64 {
        var freed: Int64 = 0
        for id in ids {
            let url = directory(for: id).appendingPathComponent("thumb.png")
            let size = Self.fileSize(url) ?? 0
            if (try? FileManager.default.removeItem(at: url)) != nil { freed += size }
        }
        return freed
    }

    /// Removes what imports, downloads and uploads left behind and nobody uses any more: files older than an
    /// hour (younger ones may belong to one under way). Returns the bytes freed.
    func removeTemporaryFiles(now: Date, temporary: URL = FileManager.default.temporaryDirectory) -> Int64 {
        let fileManager = FileManager.default
        var freed: Int64 = 0
        func remove(_ url: URL) {
            guard let date = Self.modified(url), now.timeIntervalSince(date) > 3600 else { return }
            let size = Self.size(of: url)
            if (try? fileManager.removeItem(at: url)) != nil { freed += size }
        }
        for name in (try? fileManager.contentsOfDirectory(atPath: incomingURL.path)) ?? [] {
            remove(incomingURL.appendingPathComponent(name))
        }
        for id in documentDirectories() {
            let dir = directory(for: id)
            for name in (try? fileManager.contentsOfDirectory(atPath: dir.path)) ?? []
            where name.hasPrefix(".drive-download-") || name.hasPrefix(".penpdf-") || name == "copy.pdf" {
                remove(dir.appendingPathComponent(name))
            }
        }
        // Copies with notes on their way to Drive or to the clipboard (Sync.swift, ReaderScreen.swift).
        for name in (try? fileManager.contentsOfDirectory(atPath: temporary.path)) ?? [] {
            let stem = name.hasPrefix("copy-") ? String(name.dropFirst(5)) : name
            if (name.hasSuffix(".pdf") && UUID(uuidString: String(stem.dropLast(4))) != nil)
                || (name.hasPrefix("drive-upload-") && name.hasSuffix(".part")) {
                remove(temporary.appendingPathComponent(name))
            }
        }
        return freed
    }

    /// Copies of the notes that can go: for a document not opened for `idle` whose notes are all in Drive, all
    /// copies but the newest `keep` and the one with the most strokes. A copy whose stroke count is unknown stays.
    static func backupsToThin(_ entries: [NotesBackup.Entry], keep: Int = 3) -> [NotesBackup.Entry] {
        guard entries.count > keep else { return [] }
        let newest = Set(entries.sorted { ($0.date, $0.id) > ($1.date, $1.id) }.prefix(keep).map(\.id))
        let fullest = entries.filter { $0.strokes != nil }.max { ($0.strokes ?? 0, $0.date) < ($1.strokes ?? 0, $1.date) }?.id
        return entries.filter { !newest.contains($0.id) && $0.id != fullest && $0.strokes != nil }
    }

    static let thinningIdle: TimeInterval = 90 * 86_400

    /// Whether the copies of a document's notes may be thinned out: not opened for 90 days, everything uploaded.
    static func mayThinBackups(of doc: Doc, now: Date) -> Bool {
        doc.trashedAt == nil && !doc.needsSync && doc.annotatedFileID != nil && doc.lastSynced != nil
            && now.timeIntervalSince(doc.lastOpened) >= thinningIdle
    }

    /// Thins out the copies of the notes of the documents that qualify; returns the bytes freed.
    func thinBackups(of docs: [Doc], now: Date) -> Int64 {
        var freed: Int64 = 0
        for doc in docs where Self.mayThinBackups(of: doc, now: now) {
            for entry in Self.backupsToThin(NotesBackup.entries(in: directory(for: doc.id))) {
                let size = Self.size(of: entry.url)
                if (try? FileManager.default.removeItem(at: entry.url)) != nil { freed += size }
            }
        }
        return freed
    }

    /// Removes directories nobody knows that hold neither notes nor an original (a download cut short); returns
    /// the bytes freed. Each is looked at again right before: one with notes, a meta.json or any PDF (an original,
    /// the copy with notes and its payload), one that cannot be read through, or with anything younger than an hour
    /// (an import under way), is never removed. (One with an original may be the only copy of a pasted PDF: it can be
    /// taken back as a document instead.)
    func removeEmptyOrphans(_ ids: [UUID], now: Date) -> Int64 {
        var freed: Int64 = 0
        for id in ids {
            let dir = directory(for: id)
            guard isDirectory(dir), !hasNotes(dir), !FileManager.default.fileExists(atPath: metaURL(for: id).path),
                  let inside = try? FileManager.default.subpathsOfDirectory(atPath: dir.path),
                  !inside.contains(where: { $0.lowercased().hasSuffix(".pdf") }) else { continue }
            let newest = [Self.modified(dir), Self.newest(in: dir)].compactMap { $0 }.max() ?? .distantPast
            guard now.timeIntervalSince(newest) > 3600 else { continue }
            let size = Self.size(of: dir)
            if (try? FileManager.default.removeItem(at: dir)) != nil { freed += size }
        }
        return freed
    }
}

/// Writes the index, the meta.json files, the texts of the first pages and the empty folders from snapshots of the
/// library, in the order they come, on a queue of its own: the main thread only hands them over (`write` with `wait`
/// returns once it is on disk, as Library.saveNow does; the saves while writing do not wait). It remembers what it
/// wrote: an entry that did not change is not encoded again, and the index before is kept as library.previous.json
/// without being read back and decoded each time.
final class LibraryWriter: @unchecked Sendable {
    private let store: LibraryStore
    private let queue = DispatchQueue(label: "PenPDF.library.save", qos: .utility)
    // On the queue only.
    private var index: Data?
    private var written: [UUID: Doc] = [:]
    private var texts: [UUID: String] = [:]
    private var folders: [[String]] = []
    /// Told after every write, on the writer's queue: whether the index and every meta.json reached the disk.
    var onResult: ((Bool) -> Void)?

    init(store: LibraryStore) {
        self.store = store
    }

    /// What lies on disk now (the start, or a rebuild, wrote it): the index is read once at the next write.
    func reset(docs: [Doc], texts: [UUID: String], folders: [[String]]) {
        queue.sync {
            index = nil
            written = Dictionary(docs.map { ($0.id, Self.entry($0)) }, uniquingKeysWith: { a, _ in a })
            self.texts = texts
            self.folders = folders
        }
    }

    /// The index was written by someone else (a deletion for good): read again at the next write.
    func forgetIndex(keeping ids: Set<UUID>) {
        queue.sync {
            index = nil
            written = written.filter { ids.contains($0.key) }
        }
    }

    func write(_ docs: [Doc], emptyFolders: [[String]], wait: Bool) {
        if wait {
            queue.sync { perform(docs, emptyFolders) }
        } else {
            queue.async { self.perform(docs, emptyFolders) }
        }
    }

    /// Waits for what was handed over.
    func flush() { queue.sync {} }

    /// The entry as it goes into the index and meta.json (without the text of page 1, kept apart).
    private static func entry(_ doc: Doc) -> Doc {
        var entry = doc
        entry.firstPageText = nil
        return entry
    }

    private func perform(_ docs: [Doc], _ empty: [[String]]) {
        let fileManager = FileManager.default
        var complete = true
        defer { onResult?(complete) }
        // The index, when it changed; the readable one before it stays as library.previous.json.
        if let data = LibraryStore.encode(docs), data != index {
            let before = index ?? (try? Data(contentsOf: store.indexURL)).flatMap { LibraryStore.decodeIndex($0) != nil ? $0 : nil }
            if let before, before != data { try? before.write(to: store.previousURL, options: .atomic) }
            if (try? data.write(to: store.indexURL, options: .atomic)) != nil { index = data } else { complete = false }
        }
        // meta.json of every entry that changed; a directory that is gone is not made here (the next start does that).
        var now: [UUID: Doc] = [:]
        for doc in docs {
            let entry = Self.entry(doc)
            if written[doc.id] == entry {
                now[doc.id] = entry
                continue
            }
            var directory: ObjCBool = false
            guard fileManager.fileExists(atPath: store.directory(for: doc.id).path, isDirectory: &directory), directory.boolValue else { continue }
            guard let data = LibraryStore.encode(entry), (try? data.write(to: store.metaURL(for: doc.id), options: .atomic)) != nil else {
                complete = false
                continue
            }
            now[doc.id] = entry
        }
        written = now
        let pageTexts = Dictionary(docs.compactMap { doc in doc.firstPageText.map { (doc.id, $0) } }, uniquingKeysWith: { a, _ in a })
        if pageTexts != texts {
            store.writePageTexts(pageTexts)
            texts = pageTexts
        }
        if empty != folders {
            store.writeFolders(empty)
            folders = empty
        }
    }
}

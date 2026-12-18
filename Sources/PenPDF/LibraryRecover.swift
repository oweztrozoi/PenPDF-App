import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

//  Nothing the app put into Drive is lost to the library: documents come back from the app's own files in its Drive
//  folder "PenPDF" (DriveRecovery), whatever became of the library on the iPad (a new or reset data container, another
//  installation), and a PDF imported again takes the file already in Drive instead of uploading a second one.
//  Identity is the content and the relation, never the name: the same md5 is the same original, a copy with notes
//  belongs to the original its payload (PDFPayload) names. Off the device too (the tests run it on Linux).

// MARK: The library's identity

/// A random ID made once per library (`library-id` in its root): tells one data container from another.
struct LibraryIdentity: Equatable, Sendable {
    var id: String
    var created: Date
    /// The first 8 characters, as shown in the settings.
    var short: String { String(id.prefix(8)) }
}

extension LibraryStore {
    static let identityName = "library-id"

    /// The library's ID, made at the first call: the ID, then when the library began (its index's date, else now).
    func identity(now: Date = Date()) -> LibraryIdentity {
        let url = root.appendingPathComponent(Self.identityName)
        if let text = try? String(contentsOf: url, encoding: .utf8) {
            let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            if let id = lines.first, UUID(uuidString: id) != nil {
                let created = lines.count > 1 ? ISO8601DateFormatter().date(from: lines[1]) : nil
                return LibraryIdentity(id: id, created: created ?? now)
            }
        }
        let attributes = (try? FileManager.default.attributesOfItem(atPath: indexURL.path))
            ?? (try? FileManager.default.attributesOfItem(atPath: root.path))
        let began = attributes?[.creationDate] as? Date ?? attributes?[.modificationDate] as? Date ?? now
        let identity = LibraryIdentity(id: UUID().uuidString, created: min(began, now))
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? "\(identity.id)\n\(ISO8601DateFormatter().string(from: identity.created))\n".write(to: url, atomically: true, encoding: .utf8)
        return identity
    }
}

// MARK: MD5 (Drive's md5Checksum)

extension ImportLogic {
    /// The MD5 of a file (hex), as Drive tells it in md5Checksum.
    static func md5(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
#if canImport(CryptoKit)
        var hasher = Insecure.MD5()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
#else
        var hasher = PortableMD5()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
#endif
    }
}

/// MD5 (RFC 1321) for where CryptoKit is missing (the tests on Linux).
struct PortableMD5 {
    private var state: [UInt32] = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476]
    private var pending: [UInt8] = []
    private var length: UInt64 = 0
    private static let shifts: [UInt32] = [7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
                                           5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
                                           4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
                                           6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21]
    private static let k: [UInt32] = (0..<64).map { UInt32(truncatingIfNeeded: Int64(abs(sin(Double($0 + 1))) * 4_294_967_296.0)) }

    mutating func update(_ data: Data) {
        length &+= UInt64(data.count)
        pending.append(contentsOf: data)
        var offset = 0
        while pending.count - offset >= 64 {
            process(pending[offset..<(offset + 64)])
            offset += 64
        }
        pending.removeFirst(offset)
    }

    mutating func finalize() -> [UInt8] {
        var tail = pending
        tail.append(0x80)
        while tail.count % 64 != 56 { tail.append(0) }
        let bits = length &* 8
        for shift in stride(from: 0, through: 56, by: 8) { tail.append(UInt8(truncatingIfNeeded: bits >> UInt64(shift))) }
        for start in stride(from: 0, to: tail.count, by: 64) { process(tail[start..<(start + 64)]) }
        pending = []
        return state.flatMap { word in [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: word >> UInt32($0)) } }
    }

    private mutating func process(_ block: ArraySlice<UInt8>) {
        let base = block.startIndex
        var m = [UInt32](repeating: 0, count: 16)
        for i in 0..<16 {
            m[i] = UInt32(block[base + 4 * i]) | UInt32(block[base + 4 * i + 1]) << 8
                | UInt32(block[base + 4 * i + 2]) << 16 | UInt32(block[base + 4 * i + 3]) << 24
        }
        var a = state[0], b = state[1], c = state[2], d = state[3]
        for i in 0..<64 {
            var f: UInt32, g: Int
            switch i {
            case 0..<16: f = (b & c) | (~b & d); g = i
            case 16..<32: f = (d & b) | (~d & c); g = (5 * i + 1) % 16
            case 32..<48: f = b ^ c ^ d; g = (3 * i + 5) % 16
            default: f = c ^ (b | ~d); g = (7 * i) % 16
            }
            f = f &+ a &+ Self.k[i] &+ m[g]
            a = d; d = c; c = b
            b = b &+ (f << Self.shifts[i] | f >> (32 - Self.shifts[i]))
        }
        state[0] &+= a; state[1] &+= b; state[2] &+= c; state[3] &+= d
    }
}

// MARK: Looking into the app's Drive folder

/// What the last look into the app's Drive folder found, kept in the library's root (`drive-recovery.json`): the
/// library and this file go together, so a new data container looks at once.
struct DriveRecoveryState: Codable, Equatable {
    var lastRun: Date?
    /// Stopped at a limit: goes on at the next sync rather than a day later.
    var unfinished: Bool?
    /// Documents the last run brought back, and how many it found missing.
    var lastRestored: Int?
    var lastFound: Int?
    /// Copies with notes read so far (Drive ID → what their payload names), not downloaded again.
    var notes: [String: DriveNotesInfo] = [:]
    /// Several files in the app's folder for one PDF or of one name (Einstellungen › Ablage).
    var groups: [DuplicateGroup] = []
}

/// What a copy with notes carries: the original its notes were written on ("" when it carries none) and how much.
struct DriveNotesInfo: Codable, Equatable {
    var original: String
    var name: String
    var amount: Int
    /// The notes it carries (NotesSync.digest): two copies of one digest hold the same notes. Nil when not read for it.
    var digest: String? = nil
    /// The strokes its layout counts; nil when unknown.
    var strokes: Int? = nil
    /// Whether it carries sticker pictures (scanned pages among them) or a table of contents; nil when unknown (read by
    /// an earlier version).
    var extras: Bool? = nil

    /// What a copy with notes carries, read from its payload (nil: none readable).
    static func read(_ payload: PDFPayload?) -> DriveNotesInfo {
        DriveNotesInfo(original: payload?.originalFileID ?? "", name: payload?.originalName ?? "",
                       amount: payload.map { ($0.ink?.count ?? 0) + $0.layout.count } ?? 0,
                       digest: payload.map(NotesSync.digest), strokes: payload.flatMap { DriveRecovery.strokes(in: $0.layout) },
                       extras: payload.map { !($0.stickers ?? [:]).isEmpty || $0.outline != nil })
    }

    /// Without notes of any kind: no strokes, no pictures, no table of contents (all known).
    var isEmpty: Bool { digest != nil && strokes == 0 && extras == false }
}

/// Files of the app's folder that are one PDF (same md5, or one's notes) or bear one name.
struct DuplicateGroup: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var files: [DuplicateFile]

    var trashable: [DuplicateFile] { files.filter(\.trashable) }
    var choosable: [DuplicateFile] { files.filter(\.choosable) }
}

struct DuplicateFile: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case original, ownCopy, notes }
    var id: String
    var name: String
    var kind: Kind
    var folder: [String]
    var created: Date?
    var modified: Date?
    var size: Int64?
    /// Made by the app (only these may go to the Drive trash).
    var own: Bool
    /// A document of the library (or one the configuration file names) uses it.
    var used: Bool
    /// Kept anyway: the newest notes of its PDF, the original those notes were written on, the one original left.
    var keep: Bool
    /// For a copy with notes: how much it carries (0: no notes in it).
    var notes: Int?
    /// A copy with notes whose notes the kept copy of its PDF does not hold (or that could not be compared): it may
    /// hold notes that are nowhere else (another iPad's, another data container's). Never trashed with the others; only
    /// by the user's own choice for this very file.
    var uniqueNotes: Bool? = nil

    var trashable: Bool { own && !used && !keep && uniqueNotes != true }
    /// May go to the Drive trash only when the user picks it, with a warning.
    var choosable: Bool { own && !used && !keep && uniqueNotes == true }
}

@MainActor
final class DriveRecovery {
    /// At most once a day on its own; at signing in, "Jetzt synchronisieren", the library pulled down and the button
    /// in the settings it looks at once.
    static let interval: TimeInterval = 86_400

    struct Limits {
        /// Folders listed (one request each, more for a folder of over 1000 files).
        var folders = 60
        /// Copies with notes downloaded to read what they carry.
        var downloads = 8
        /// Documents queued for restoring.
        var restores = 25
    }

    let url: URL
    private(set) var state: DriveRecoveryState
    private(set) var running = false

    init(url: URL) {
        self.url = url
        state = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(DriveRecoveryState.self, from: $0) } ?? DriveRecoveryState()
    }

    func due(force: Bool, now: Date = Date()) -> Bool {
        guard !running else { return false }
        if force || state.unfinished == true { return true }
        guard let last = state.lastRun else { return true }
        return now.timeIntervalSince(last) >= Self.interval || now < last
    }

    private func save() {
        if let data = try? JSONEncoder().encode(state) { try? data.write(to: url, options: .atomic) }
    }

    func noteRestored(_ count: Int) {
        state.lastRestored = count
        save()
    }

    /// Drops trashed files from the overview (after "Übrige in den Drive-Papierkorb").
    func forget(_ ids: Set<String>) {
        state.groups = state.groups.compactMap { group in
            var group = group
            group.files.removeAll { ids.contains($0.id) }
            return group.files.count > 1 ? group : nil
        }
        for id in ids { state.notes[id] = nil }
        save()
    }

    /// One PDF in the app's folder, with the folder it lies in (names below "PenPDF").
    struct Entry {
        var item: DriveTreeItem
        var folder: [String]
    }

    /// Lists the app's folder tree (not `_aktuell`, not `_sticker`), reads the copies with notes not yet known, and works out the
    /// documents the library lacks (at most `limits.restores`) and the overview of duplicates. `removed`: Drive file IDs
    /// of documents the user deleted in some library (ConfigStore.removedDocumentIDs): their files left in Drive are no
    /// document the library lacks. Throws when Drive fails.
    func scan(drive: DriveTreeRemote, library: Library, listed: [ConfigDocument], removed: Set<String> = [], limits: Limits = Limits(),
              scratch: URL = FileManager.default.temporaryDirectory, now: Date = Date()) async throws -> [ConfigDocument] {
        running = true
        defer { running = false }
        var unfinished = false
        guard let root = try await drive.treeAppFolder() else {
            state.lastRun = now
            state.unfinished = nil
            state.groups = []
            save()
            return []
        }
        var entries: [Entry] = []
        var queue: [(id: String, path: [String])] = [(root, [])]
        var listedFolders = 0
        while !queue.isEmpty {
            guard listedFolders < limits.folders else {
                unfinished = true
                break
            }
            let folder = queue.removeFirst()
            listedFolders += 1
            for item in try await drive.treeChildren(of: folder.id) where !item.trashed {
                if item.isFolder {
                    // The screenshots are no documents.
                    // The screenshots and the sticker packs are no documents.
                    if folder.path.isEmpty && (item.name == ScreenshotLogic.folderName || item.name == StickerCloud.folderName) { continue }
                    queue.append((item.id, folder.path + [item.name]))
                } else if item.mimeType == DriveFile.pdfMimeType && item.own {
                    entries.append(Entry(item: item, folder: folder.path))
                }
            }
        }

        // What the copies with notes carry: known from the library, read before, or downloaded now (a few per run).
        var downloads = 0
        for entry in entries where Self.isNotesName(entry.item.name) && state.notes[entry.item.id] == nil {
            if let doc = library.doc(anyFileID: entry.item.id)?.doc, doc.annotatedFileID == entry.item.id {
                state.notes[entry.item.id] = DriveNotesInfo(original: doc.driveFileID, name: doc.name, amount: 1)
                continue
            }
            guard downloads < limits.downloads else {
                unfinished = true
                continue
            }
            downloads += 1
            let temp = scratch.appendingPathComponent(".recover-\(UUID().uuidString).pdf")
            defer { try? FileManager.default.removeItem(at: temp) }
            try await drive.treeDownload(entry.item.id, to: temp)
            let payload = PDFPayload.read(from: temp)
            state.notes[entry.item.id] = DriveNotesInfo.read(payload)
        }
        let present = Set(entries.map(\.item.id))
        state.notes = state.notes.filter { present.contains($0.key) }

        // A copy with notes not read yet is left for the next run: it must not count as a PDF of its own.
        let readable = entries.filter { !Self.isNotesName($0.item.name) || state.notes[$0.item.id] != nil }
        var plan = Self.plan(readable, notes: state.notes, library: library, listed: listed, removed: removed)
        if plan.found.count > limits.restores {
            plan.found = Array(plan.found.prefix(limits.restores))
            unfinished = true
        }
        state.lastRun = now
        state.unfinished = unfinished ? true : nil
        state.groups = plan.groups
        state.lastFound = plan.found.count
        save()
        return plan.found
    }

    /// "Blatt (Notizen).pdf", and a copy made at a conflict, "Blatt (Notizen, 3f2a9c1b).pdf" (NotesSync.swift).
    static func isNotesName(_ name: String) -> Bool { NotesSync.notesBase(of: name) != nil }

    /// The name a file stands for: "Blatt" for "Blatt.pdf", "Blatt (Notizen).pdf" and "Blatt (Notizen, 3f2a9c1b).pdf".
    static func baseName(_ name: String) -> String {
        if let base = NotesSync.notesBase(of: name) { return base }
        return name.lowercased().hasSuffix(".pdf") ? String(name.dropLast(4)) : name
    }

    /// The strokes a layout.json counts (its "strokeCount").
    nonisolated static func strokes(in layout: Data) -> Int? {
        guard let json = try? JSONSerialization.jsonObject(with: layout) as? [String: Any] else { return nil }
        return (json["strokeCount"] as? NSNumber)?.intValue
    }

    /// The order among copies with notes of one PDF: the newest first, then the one that carries more, then by ID.
    static func newer(_ a: (DriveTreeItem, DriveNotesInfo), than b: (DriveTreeItem, DriveNotesInfo)) -> Bool {
        let left = a.0.modified ?? a.0.created ?? .distantPast, right = b.0.modified ?? b.0.created ?? .distantPast
        if left != right { return left > right }
        if a.1.amount != b.1.amount { return a.1.amount > b.1.amount }
        return a.0.id > b.0.id
    }

    /// Works out from the app's PDFs in Drive (`entries`) and what the copies with notes carry: one document per PDF
    /// (originals of the same md5, the app's copies of an original, the copies with notes written on any of them)
    /// that the library does not have by any of its files, by md5 (a document whose original has the same content),
    /// nor lies in its trash or was deleted here, nor was deleted by the user in another library (`removed`: the files
    /// of a deleted document stay in Drive, the app's own upload of an original from outside Drive above all); and the
    /// groups of files that are one PDF or bear one name.
    static func plan(_ entries: [Entry], notes: [String: DriveNotesInfo], library: Library, listed: [ConfigDocument], removed: Set<String> = [])
        -> (found: [ConfigDocument], groups: [DuplicateGroup]) {
        // Union-find over keys: "o:<original ID>", "m:<md5>", "f:<file ID>".
        var parent: [String: String] = [:]
        func find(_ key: String) -> String {
            var key = key
            while let up = parent[key], up != key { key = up }
            return key
        }
        func union(_ a: String, _ b: String) {
            let ra = find(a), rb = find(b)
            parent[ra] = ra
            parent[rb] = rb
            if ra != rb { parent[max(ra, rb)] = min(ra, rb) }
        }
        func kind(_ entry: Entry) -> DuplicateFile.Kind {
            if let info = notes[entry.item.id], !info.original.isEmpty { return .notes }
            return entry.item.source == nil ? .original : .ownCopy
        }
        for entry in entries {
            let file = "f:\(entry.item.id)"
            union(file, file)
            switch kind(entry) {
            case .notes:
                union(file, "o:\(notes[entry.item.id]!.original)")
            case .ownCopy:
                union(file, "o:\(entry.item.source!)")
                if let md5 = entry.item.md5 { union(file, "m:\(md5)") }
            case .original:
                union(file, "o:\(entry.item.id)")
                if let md5 = entry.item.md5 { union(file, "m:\(md5)") }
            }
        }
        var clusters: [String: [Entry]] = [:]
        for entry in entries { clusters[find("f:\(entry.item.id)"), default: []].append(entry) }

        // What is in use: the library's documents (trash too) and those the configuration file names.
        var used = Set<String>()
        for doc in library.docs + library.trash {
            used.insert(doc.driveFileID)
            if let id = doc.annotatedFileID { used.insert(id) }
            if let id = doc.originalCopyID { used.insert(id) }
        }
        for document in listed {
            used.insert(document.driveFileID)
            if let id = document.notesFileID { used.insert(id) }
            if let id = document.originalCopyID { used.insert(id) }
        }
        // The library's originals by md5, worked out only for those of a size some PDF in Drive has.
        let sizes = Set(entries.compactMap { $0.item.md5 == nil ? nil : $0.item.size })
        var localMD5 = Set<String>()
        for doc in library.docs + library.trash {
            if let md5 = doc.originalMD5 {
                localMD5.insert(md5)
                continue
            }
            let original = library.files(for: doc.id).original
            guard let size = LibraryStore.fileSize(original), sizes.contains(size), let md5 = try? ImportLogic.md5(of: original) else { continue }
            library.update(doc.id) { $0.originalMD5 = md5 }
            localMD5.insert(md5)
        }

        var found: [ConfigDocument] = []
        var keep = Set<String>()
        // Per copy with notes: whether the copy kept for its PDF holds the same notes.
        var unique: [String: Bool] = [:]
        for (_, cluster) in clusters.sorted(by: { $0.key < $1.key }) {
            let originals = cluster.filter { kind($0) != .notes }
                .sorted { ($0.item.created ?? .distantPast, $0.item.id) < ($1.item.created ?? .distantPast, $1.item.id) }
            let copies = cluster.filter { kind($0) == .notes }
                .sorted { newer(($0.item, notes[$0.item.id]!), than: ($1.item, notes[$1.item.id]!)) }
            // Every file and original this PDF is known by.
            var ids = Set(cluster.map(\.item.id))
            for entry in cluster {
                if let source = entry.item.source { ids.insert(source) }
                if let info = notes[entry.item.id], !info.original.isEmpty { ids.insert(info.original) }
            }
            let best = copies.first
            if let best { keep.insert(best.item.id) }
            for entry in cluster where isNotesName(entry.item.name) && entry.item.id != best?.item.id {
                let info = notes[entry.item.id]
                let empty = info?.isEmpty == true
                let sameFile = entry.item.md5 != nil && entry.item.md5 == best?.item.md5
                let sameNotes = info?.digest != nil && info?.digest == best.flatMap { notes[$0.item.id]?.digest }
                unique[entry.item.id] = !(empty || sameFile || sameNotes)
            }
            let original = best.map { notes[$0.item.id]!.original }
            if let original {
                keep.insert(original)
                for entry in originals where entry.item.source == original { keep.insert(entry.item.id) }
            }
            if !originals.contains(where: { used.contains($0.item.id) || keep.contains($0.item.id) }), let first = originals.first {
                keep.insert(first.item.id)
            }

            let known = ids.contains { library.doc(anyFileID: $0) != nil || library.isGone(driveFileID: $0) || removed.contains($0) }
                || cluster.contains { $0.item.md5.map(localMD5.contains) ?? false }
            guard !known else { continue }
            if let best, let original {
                let info = notes[best.item.id]!
                let ownCopy = originals.first { $0.item.source == original }?.item.id
                    ?? originals.first { $0.item.id == original && $0.item.source == nil }?.item.id
                found.append(ConfigDocument(driveFileID: original, name: info.name.isEmpty ? baseName(best.item.name) : info.name,
                                            notesFileID: best.item.id, folder: best.folder, originalCopyID: ownCopy))
            } else if let first = originals.first {
                found.append(ConfigDocument(driveFileID: first.item.source ?? first.item.id, name: baseName(first.item.name),
                                            folder: first.folder, originalCopyID: first.item.id))
            }
        }

        // The overview: one PDF, or one name (several imports of one PDF that differ, a copy with notes beside them).
        for entry in entries { union("f:\(entry.item.id)", "n:\(baseName(entry.item.name).precomposedStringWithCanonicalMapping.lowercased())") }
        var named: [String: [Entry]] = [:]
        for entry in entries { named[find("f:\(entry.item.id)"), default: []].append(entry) }
        var groups: [DuplicateGroup] = []
        for (key, members) in named {
            let originals = members.filter { kind($0) != .notes }.count, copies = members.count - originals
            guard originals > 1 || copies > 1 else { continue }
            let files = members.map { entry in
                DuplicateFile(id: entry.item.id, name: entry.item.name, kind: kind(entry), folder: entry.folder, created: entry.item.created,
                              modified: entry.item.modified, size: entry.item.size, own: entry.item.own,
                              used: used.contains(entry.item.id), keep: keep.contains(entry.item.id),
                              notes: kind(entry) == .notes ? notes[entry.item.id]?.amount : nil,
                              uniqueNotes: isNotesName(entry.item.name) ? unique[entry.item.id] ?? !keep.contains(entry.item.id) : nil)
            }.sorted { ($0.kind.rawValue, $0.created ?? .distantPast, $0.id) < ($1.kind.rawValue, $1.created ?? .distantPast, $1.id) }
            groups.append(DuplicateGroup(id: key, name: baseName(members[0].item.name), files: files))
        }
        groups.sort { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
        return (found, groups)
    }

    // MARK: A PDF imported again

    /// The same PDF the app put into Drive before: made by the app, called `name`.pdf, of this size and md5 (one query);
    /// with the newest copy with notes written on it or on a file of the same content (one more query, at most
    /// `downloads` downloads into `scratch`; the caller removes `payload`).
    struct Adoption {
        var driveFileID: String
        var originalCopyID: String
        var parent: String?
        var notes: DriveTreeItem?
        var payload: URL?
    }

    nonisolated static func existing(name: String, size: Int64, md5: String, drive: DriveTreeRemote, scratch: URL,
                                     downloads: Int = 5) async throws -> Adoption? {
        let same = try await drive.treeOwnPDFs(named: "\(name).pdf")
            .filter { $0.own && !$0.trashed && $0.size == size && $0.md5 == md5 }
            .sorted { ($0.created ?? .distantPast, $0.id) < ($1.created ?? .distantPast, $1.id) }
        guard let first = same.first else { return nil }
        var originals: [String: DriveTreeItem] = [:]
        for item in same { originals[item.source ?? item.id] = originals[item.source ?? item.id] ?? item }
        let copies = try await drive.treeOwnPDFs(named: Config.annotatedName(for: name)).filter { $0.own && !$0.trashed }
            .sorted { ($0.modified ?? .distantPast, $0.id) > ($1.modified ?? .distantPast, $1.id) }
        for copy in copies.prefix(downloads) {
            let temp = scratch.appendingPathComponent(".adopt-\(UUID().uuidString).pdf")
            guard (try? await drive.treeDownload(copy.id, to: temp)) != nil else { continue }
            if let original = PDFPayload.read(from: temp)?.originalFileID, let item = originals[original] {
                return Adoption(driveFileID: original, originalCopyID: item.id, parent: item.parents.first, notes: copy, payload: temp)
            }
            try? FileManager.default.removeItem(at: temp)
        }
        return Adoption(driveFileID: first.source ?? first.id, originalCopyID: first.id, parent: first.parents.first)
    }
}

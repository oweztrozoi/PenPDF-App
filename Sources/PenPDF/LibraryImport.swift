import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

//  PDFs from outside Drive: the Files app, "Öffnen mit"/"Teilen" from other apps, dropped on the library, pasted.
//  One way for all (AppModel.importLocal): copied into `incoming/` (never read as a whole into memory), checked
//  (a PDF at all, not empty; on the iPad also PDFKit: opens, has pages, no password), identified by size and
//  SHA-256, then either the same PDF already in the library opens (out of the trash if it lay there), or it
//  becomes a document under a name no other imported document has, waiting to be put once into the app's Drive
//  folder "PenPDF" like a pasted PDF (`originalPending`). This file is the part without PDFKit and Drive, so the
//  tests run it on Linux.

enum ImportProblem: LocalizedError, Equatable {
    case empty(String)
    case notAPDF(String)
    case locked(String)
    /// PDFKit cannot open it, or it has no pages.
    case damaged(String)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case let .empty(name): return tr("„\(name)“ ist leer.")
        case let .notAPDF(name): return tr("„\(name)“ ist kein PDF.")
        case let .locked(name):
            return tr("„\(name)“ ist mit einem Passwort geschützt. Entferne den Schutz (etwa beim Ersteller oder in einer anderen App) und importiere es erneut.")
        case let .damaged(name): return tr("„\(name)“ lässt sich nicht öffnen: Die Datei ist beschädigt oder hat keine Seiten.")
        case let .unreadable(name): return tr("„\(name)“ konnte nicht gelesen werden.")
        }
    }
}

enum ImportLogic {
    /// What identifies an original: its size and the SHA-256 of its bytes (hex).
    struct Content: Equatable, Sendable {
        var size: Int64
        var hash: String
    }

    /// A file copied in and checked.
    struct Prepared: Sendable {
        var staged: URL
        /// From the file name; nil when it had none worth showing.
        var name: String?
        var content: Content
        /// The Drive file a copy with notes from PenPDF was written on (PDFPayload), when it is one.
        var notesOf: String?
    }

    /// An original already in the library, as far as its size and content are known.
    struct Known: Sendable {
        var id: UUID
        var original: URL
        var content: Content?
    }

    /// Whether a file can be a PDF at all: not empty, "%PDF-" within its first 1024 bytes (some carry a little
    /// before it).
    static func check(header: Data, size: Int64, name: String) -> ImportProblem? {
        if size == 0 { return .empty(name) }
        if header.prefix(1024).range(of: Data("%PDF-".utf8)) == nil { return .notAPDF(name) }
        return nil
    }

    /// The name of a document from a file name: without ".pdf", trimmed; nil when nothing is left.
    static func baseName(_ fileName: String?) -> String? {
        guard var name = fileName?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if name.lowercased().hasSuffix(".pdf") { name = String(name.dropLast(4)) }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// `name`, or "name (2)", "name (3)" … when another document has it already (case and normalisation aside).
    static func uniqueName(_ name: String, among names: [String]) -> String {
        func key(_ text: String) -> String { text.precomposedStringWithCanonicalMapping.lowercased() }
        let taken = Set(names.map(key))
        var candidate = name, counter = 2
        while taken.contains(key(candidate)) {
            candidate = "\(name) (\(counter))"
            counter += 1
        }
        return candidate
    }

    /// "25.11.2026, 14.03": a name for a PDF that came without one.
    static func stamp(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.twoDigits).year().hour().minute().locale(AppLanguage.locale))
            .replacingOccurrences(of: ":", with: ".").replacingOccurrences(of: "/", with: "-")
    }

    /// Copies `source` into `folder`, a megabyte at a time.
    static func stage(_ source: URL, in folder: URL) throws -> URL {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(UUID().uuidString + ".pdf")
        guard fileManager.createFile(atPath: target.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target.path])
        }
        do {
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            let output = try FileHandle(forWritingTo: target)
            defer { try? output.close() }
            while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
                try output.write(contentsOf: chunk)
            }
        } catch {
            try? fileManager.removeItem(at: target)
            throw error
        }
        return target
    }

    /// Checks a staged file and works out what identifies it. `validate` opens it as a PDF (PDFKit on the iPad;
    /// nil when it is fine). The staged file is removed when it is no PDF to take.
    static func prepare(staged: URL, name: String?, validate: (URL) -> ImportProblem?) throws -> Prepared {
        let shown = name ?? tr("Das PDF")
        do {
            guard let size = LibraryStore.fileSize(staged), let handle = try? FileHandle(forReadingFrom: staged) else {
                throw ImportProblem.unreadable(shown)
            }
            let header = (try? handle.read(upToCount: 1024)) ?? Data()
            try? handle.close()
            if let problem = check(header: header, size: size, name: shown) { throw problem }
            if let problem = validate(staged) { throw problem }
            let content = Content(size: size, hash: try sha256(of: staged))
            return Prepared(staged: staged, name: baseName(name), content: content, notesOf: PDFPayload.read(from: staged)?.originalFileID)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
    }

    /// The document whose original is the same PDF (same size, then same SHA-256), and the contents worked out on
    /// the way (to be kept with the documents, so they are not worked out again).
    static func duplicate(of content: Content, among known: [Known]) -> (id: UUID?, learned: [UUID: Content]) {
        var learned: [UUID: Content] = [:]
        for item in known {
            if let known = item.content {
                if known == content { return (item.id, learned) }
                continue
            }
            guard let size = LibraryStore.fileSize(item.original), size == content.size,
                  let hash = try? sha256(of: item.original) else { continue }
            learned[item.id] = Content(size: size, hash: hash)
            if hash == content.hash { return (item.id, learned) }
        }
        return (nil, learned)
    }

    // MARK: SHA-256

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
#if canImport(CryptoKit)
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
#else
        var hasher = PortableSHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
#endif
    }
}

/// SHA-256 (FIPS 180-4) for where CryptoKit is missing (the tests on Linux).
struct PortableSHA256 {
    private var state: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
    private var pending: [UInt8] = []
    private var length: UInt64 = 0

    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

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
        for shift in stride(from: 56, through: 0, by: -8) { tail.append(UInt8(truncatingIfNeeded: bits >> UInt64(shift))) }
        for start in stride(from: 0, to: tail.count, by: 64) { process(tail[start..<(start + 64)]) }
        pending = []
        return state.flatMap { word in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: word >> UInt32($0)) } }
    }

    private mutating func process(_ block: ArraySlice<UInt8>) {
        var w = [UInt32](repeating: 0, count: 64)
        let base = block.startIndex
        for i in 0..<16 {
            w[i] = UInt32(block[base + 4 * i]) << 24 | UInt32(block[base + 4 * i + 1]) << 16
                | UInt32(block[base + 4 * i + 2]) << 8 | UInt32(block[base + 4 * i + 3])
        }
        func rotate(_ x: UInt32, _ n: UInt32) -> UInt32 { x >> n | x << (32 - n) }
        for i in 16..<64 {
            let s0 = rotate(w[i - 15], 7) ^ rotate(w[i - 15], 18) ^ (w[i - 15] >> 3)
            let s1 = rotate(w[i - 2], 17) ^ rotate(w[i - 2], 19) ^ (w[i - 2] >> 10)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        }
        var a = state[0], b = state[1], c = state[2], d = state[3], e = state[4], f = state[5], g = state[6], h = state[7]
        for i in 0..<64 {
            let s1 = rotate(e, 6) ^ rotate(e, 11) ^ rotate(e, 25)
            let choice = (e & f) ^ (~e & g)
            let t1 = h &+ s1 &+ choice &+ Self.k[i] &+ w[i]
            let s0 = rotate(a, 2) ^ rotate(a, 13) ^ rotate(a, 22)
            let majority = (a & b) ^ (a & c) ^ (b & c)
            let t2 = s0 &+ majority
            h = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
        }
        state[0] &+= a; state[1] &+= b; state[2] &+= c; state[3] &+= d
        state[4] &+= e; state[5] &+= f; state[6] &+= g; state[7] &+= h
    }
}

extension Library {
    /// The originals in the library and in the trash, for `ImportLogic.duplicate`.
    func knownOriginals() -> [ImportLogic.Known] {
        (docs + trash).map { doc in
            ImportLogic.Known(id: doc.id, original: files(for: doc.id).original,
                              content: doc.originalSize.flatMap { size in doc.originalHash.map { ImportLogic.Content(size: size, hash: $0) } })
        }
    }

    /// Keeps contents of originals worked out on the way.
    func remember(_ learned: [UUID: ImportLogic.Content]) {
        for (id, content) in learned {
            update(id) {
                $0.originalSize = content.size
                $0.originalHash = content.hash
            }
        }
    }

    enum ImportResult: Equatable {
        /// A new document.
        case added(Doc)
        /// The same PDF was in the library already.
        case existing(Doc)
        /// The same PDF lay in the trash and is back.
        case restored(Doc)

        var doc: Doc {
            switch self {
            case let .added(doc), let .existing(doc), let .restored(doc): return doc
            }
        }
    }

    /// Takes a prepared PDF in. When `duplicate` names a document (ImportLogic.duplicate), that one opens instead,
    /// taken out of the trash if it lay there. Else the PDF becomes a document under its name (`fallback` when it
    /// had none; "Name (2)" when another imported document has it), waiting to be put into the app's Drive folder
    /// once (`originalPending`). The staged file is moved in, or removed once the document it duplicates is
    /// confirmed (one deleted for good while its hash was worked out: the PDF becomes a document after all).
    func adopt(_ prepared: ImportLogic.Prepared, duplicate: UUID?, fallback: String, origin: AddOrigin = .imported) throws -> ImportResult {
        if let duplicate {
            if let doc = doc(duplicate) {
                // Its original lost (the entry made anew at a start): these very bytes take its place, not thrown away.
                if !hasOriginal(duplicate) {
                    try FileManager.default.createDirectory(at: files(for: duplicate).dir, withIntermediateDirectories: true)
                    try FileManager.default.moveItem(at: prepared.staged, to: files(for: duplicate).original)
                    return .existing(doc)
                }
                try? FileManager.default.removeItem(at: prepared.staged)
                return .existing(doc)
            }
            if trashed(duplicate) != nil {
                restoreFromTrash(duplicate)
                if let doc = doc(duplicate) {
                    if !hasOriginal(duplicate) {
                        try FileManager.default.createDirectory(at: files(for: duplicate).dir, withIntermediateDirectories: true)
                        try FileManager.default.moveItem(at: prepared.staged, to: files(for: duplicate).original)
                        return .restored(doc)
                    }
                    try? FileManager.default.removeItem(at: prepared.staged)
                    return .restored(doc)
                }
            }
        }
        let imported = (docs + trash).filter { $0.location?.root == .imported || $0.originalPending == true || $0.driveFileID.hasPrefix("local-") }
        let name = ImportLogic.uniqueName(prepared.name ?? fallback, among: imported.map(\.name))
        let id = UUID()
        let files: DocFiles
        do {
            files = try prepareFiles(for: id)
            try FileManager.default.moveItem(at: prepared.staged, to: files.original)
        } catch {
            try? FileManager.default.removeItem(at: store.directory(for: id))
            try? FileManager.default.removeItem(at: prepared.staged)
            throw error
        }
        var doc = Doc(name: name, driveFileID: "local-\(id.uuidString)", driveParentID: nil)
        doc.id = id
        doc.added = now()
        doc.lastOpened = doc.added
        doc.originalPending = true
        doc.location = .imported
        doc.originalSize = prepared.content.size
        doc.originalHash = prepared.content.hash
        return .added(add(doc, origin: origin))
    }
}

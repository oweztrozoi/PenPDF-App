import Foundation

//  Directory trees for the phases of the library's storage: an installation as 0.6.0 left it, documents with
//  their files as opaque bytes, and ways to compare whole trees byte by byte.

/// A directory of its own for one test library.
func scratch(_ name: String) -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Every file below `root` with its bytes, by path from `root`.
func snapshot(_ root: URL) -> [String: Data] {
    var result: [String: Data] = [:]
    let fileManager = FileManager.default
    for path in (try? fileManager.subpathsOfDirectory(atPath: root.path)) ?? [] {
        var directory: ObjCBool = false
        let url = root.appendingPathComponent(path)
        if fileManager.fileExists(atPath: url.path, isDirectory: &directory), !directory.boolValue {
            result[path] = try? Data(contentsOf: url)
        }
    }
    return result
}

/// The paths whose bytes differ between two snapshots (or that one of them lacks), among `paths`.
func differences(_ a: [String: Data], _ b: [String: Data], in paths: Set<String>? = nil) -> [String] {
    (paths ?? Set(a.keys).union(b.keys)).filter { a[$0] != b[$0] }.sorted()
}

/// Bytes that look like a PDF (and are not one): `%PDF-1.7`, then `count` pseudo-random bytes from `seed`.
func fakePDF(_ count: Int, seed: UInt64) -> Data {
    var data = Data("%PDF-1.7\n".utf8)
    var state = seed &* 6364136223846793005 &+ 1442695040888963407
    data.reserveCapacity(count + 40)
    for _ in 0..<count {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        data.append(UInt8(truncatingIfNeeded: state >> 33))
    }
    data.append(Data("\nstartxref\n9\n%%EOF\n".utf8))
    return data
}

func opaque(_ count: Int, seed: UInt64) -> Data { fakePDF(count, seed: seed).dropFirst(9).prefix(count) }

func write(_ data: Data, to url: URL, modified: Date? = nil) {
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! data.write(to: url)
    if let modified { try! FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
}

/// The entry as 0.6.0 wrote it (Library.swift of that version), field for field.
struct Doc060: Codable, Equatable {
    var id = UUID()
    var name: String
    var driveFileID: String
    var driveParentID: String?
    var annotatedFileID: String?
    var added = Date()
    var lastOpened = Date()
    var lastPage = 0
    var pageCount = 0
    var changeCounter = 0
    var syncedCounter = 0
    var lastSynced: Date?
    var lastError: String?
    var originalPending: Bool?
    var copyInAppFolder: Bool?
    var zoom: Double?
    var reviewPresets: [String]?
    var reviewPrompt: String?
}

struct Fixture060 {
    var docs: [Doc060]
    /// A directory with notes but without an entry (left by an older bug, say).
    var orphanWithNotes: UUID
    /// The directory of an import cut short: a download, no notes.
    var orphanEmpty: UUID
    /// When the notes of the first document were last written.
    var notesDate: Date
}

/// Application Support/PenPDF as 0.6.0 leaves it, at `root`: four documents (in sync with Drive, with ink not yet
/// uploaded, pasted and waiting for its first upload, one with the oldest ink format), every file of theirs as
/// opaque bytes, the files 0.6.0 keeps beside them, a directory with notes nobody lists and one of an import
/// cut short. Always the same bytes.
func fixture060(at root: URL) -> Fixture060 {
    let base = Date(timeIntervalSince1970: 1_790_000_000)
    func dir(_ id: UUID) -> URL { root.appendingPathComponent("docs").appendingPathComponent(id.uuidString) }
    let ids = ["0A1B2C3D-0000-4000-8000-000000000001", "0A1B2C3D-0000-4000-8000-000000000002",
               "0A1B2C3D-0000-4000-8000-000000000003", "0A1B2C3D-0000-4000-8000-000000000004",
               "0A1B2C3D-0000-4000-8000-0000000000AA", "0A1B2C3D-0000-4000-8000-0000000000BB"].map { UUID(uuidString: $0)! }

    var synced = Doc060(id: ids[0], name: "Mathe Übung 3", driveFileID: "DRIVE-MATHE", driveParentID: "FOLDER-MATHE",
                        annotatedFileID: "COPY-MATHE", added: base, lastOpened: base.addingTimeInterval(5000))
    synced.lastPage = 4; synced.pageCount = 12; synced.changeCounter = 12; synced.syncedCounter = 12
    synced.lastSynced = base.addingTimeInterval(4000); synced.copyInAppFolder = true; synced.zoom = 1.5
    synced.reviewPresets = ["p1"]; synced.reviewPrompt = "Blatt 4"

    var unsent = Doc060(id: ids[1], name: "Mechanik Blatt 2", driveFileID: "DRIVE-MECH", driveParentID: nil,
                        annotatedFileID: "COPY-MECH", added: base.addingTimeInterval(100), lastOpened: base.addingTimeInterval(9000))
    unsent.lastPage = 1; unsent.pageCount = 3; unsent.changeCounter = 7; unsent.syncedCounter = 5
    unsent.lastSynced = base.addingTimeInterval(200); unsent.lastError = "Keine Verbindung zu Google Drive"

    var pasted = Doc060(id: ids[2], name: "Eingefügt 12.11.2026, 14.03", driveFileID: "local-\(ids[2].uuidString)", driveParentID: nil,
                        added: base.addingTimeInterval(300), lastOpened: base.addingTimeInterval(300))
    pasted.originalPending = true

    var legacy = Doc060(id: ids[3], name: "Physik alt", driveFileID: "DRIVE-PHYSIK", driveParentID: "FOLDER-PHYSIK",
                        added: base.addingTimeInterval(400), lastOpened: base.addingTimeInterval(400))
    legacy.changeCounter = 2; legacy.syncedCounter = 2; legacy.pageCount = 5

    let docs = [synced, unsent, pasted, legacy]
    let notesDate = base.addingTimeInterval(4500)

    // The documents' files.
    write(fakePDF(60_000, seed: 1), to: dir(ids[0]).appendingPathComponent("original.pdf"))
    write(opaque(9_000, seed: 2), to: dir(ids[0]).appendingPathComponent("thumb.png"))
    write(Data(#"{"inkDigest":"x","modified":false,"sheets":[],"strokeCount":40,"version":2}"#.utf8),
          to: dir(ids[0]).appendingPathComponent("layout.json"), modified: notesDate.addingTimeInterval(-10))
    write(opaque(30_000, seed: 3), to: dir(ids[0]).appendingPathComponent("ink.drawing"), modified: notesDate)
    write(opaque(700, seed: 4), to: dir(ids[0]).appendingPathComponent("review.json"))
    write(opaque(1_200, seed: 5), to: dir(ids[0]).appendingPathComponent("feedback.json"))
    for (n, stamp) in ["20261101-101010", "20261102-111111"].enumerated() {
        let copy = dir(ids[0]).appendingPathComponent("backups").appendingPathComponent(stamp)
        write(Data(#"{"strokeCount":\#(10 + n)}"#.utf8), to: copy.appendingPathComponent("layout.json"))
        write(opaque(20_000 + n, seed: 10 + UInt64(n)), to: copy.appendingPathComponent("ink.drawing"))
    }
    write(fakePDF(20_000, seed: 20), to: dir(ids[1]).appendingPathComponent("original.pdf"))
    write(Data(#"{"strokeCount":3}"#.utf8), to: dir(ids[1]).appendingPathComponent("layout.json"), modified: base.addingTimeInterval(8000))
    write(opaque(4_000, seed: 21), to: dir(ids[1]).appendingPathComponent("ink.drawing"), modified: base.addingTimeInterval(8000))
    write(opaque(4_100, seed: 22), to: dir(ids[1]).appendingPathComponent("ink.rescue.drawing"))
    write(Data("disk full".utf8), to: dir(ids[1]).appendingPathComponent("save-error.txt"))
    write(fakePDF(8_000, seed: 30), to: dir(ids[2]).appendingPathComponent("original.pdf"))
    write(opaque(5_000, seed: 31), to: dir(ids[2]).appendingPathComponent("thumb.png"))
    write(fakePDF(12_000, seed: 40), to: dir(ids[3]).appendingPathComponent("original.pdf"))
    write(opaque(3_000, seed: 41), to: dir(ids[3]).appendingPathComponent("ink/0.drawing"))
    write(opaque(3_100, seed: 42), to: dir(ids[3]).appendingPathComponent("ink/3.drawing"))
    write(opaque(1_000, seed: 43), to: dir(ids[3]).appendingPathComponent("ink-v1/1.drawing"))

    // A directory with notes nobody lists, and the rest of an import cut short.
    write(Data(#"{"strokeCount":9}"#.utf8), to: dir(ids[4]).appendingPathComponent("layout.json"))
    write(opaque(2_000, seed: 50), to: dir(ids[4]).appendingPathComponent("ink.drawing"))
    write(fakePDF(1_000, seed: 51), to: dir(ids[4]).appendingPathComponent("original.pdf"))
    write(opaque(700, seed: 52), to: dir(ids[4]).appendingPathComponent("backups/20261001-080000/ink.drawing"))
    write(opaque(4_096, seed: 60), to: dir(ids[5]).appendingPathComponent(".drive-download-5F1E"),
          modified: base)

    // What 0.6.0 keeps beside the documents.
    write(Data(#"{"schema_version":2,"updated_at":"2026-11-20T10:00:00Z"}"#.utf8), to: root.appendingPathComponent("penpdf-config.json"))
    write(Data(#"{"accessToken":"x"}"#.utf8), to: root.appendingPathComponent("google-tokens.json"))
    write(opaque(300, seed: 70), to: root.appendingPathComponent("screenshot-queue/1234.json"))

    // The index as 0.6.0 encodes it (its keys sorted here, so that every fixture has the same bytes).
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    write(try! encoder.encode(docs), to: root.appendingPathComponent("library.json"))
    return Fixture060(docs: docs, orphanWithNotes: ids[4], orphanEmpty: ids[5], notesDate: notesDate)
}

/// A fresh set of user defaults for a test library.
func suite(_ name: String) -> UserDefaults {
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

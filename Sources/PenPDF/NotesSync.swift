import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

//  The copy with notes in Drive is written by whoever uploads last. Two writers on one copy (two iPads, or two data
//  containers of one iPad holding the same document) would replace each other's notes, so an upload first asks Drive
//  for the copy's md5Checksum and compares it with the one this library last uploaded or downloaded (Doc.notesMD5).
//  The same: the copy is overwritten. Different: someone else wrote it since; it stays exactly as it is, these notes
//  go into a new copy of their own ("Name (Notizen, 3f2a9c1b).pdf", the library's short ID), and the document shows
//  the conflict until the user closes the notice. Neither side is lost.
//
//  Documents from before 0.9.3 have no remembered md5 yet. Their first upload adopts the copy in Drive as their own
//  when it is byte for byte the copy last uploaded from here (annotated.pdf), or when Drive last changed it no later
//  than this library's last upload (the reference time, a minute's grace for clocks); else it is a conflict.
//
//  Foundation only: the tests run it against the stand-in Drive.

/// Another device's notes were found in Drive at an upload; these notes went into a copy of their own.
struct NotesConflict: Codable, Hashable, Sendable {
    /// The copy in Drive someone else wrote: left as it is.
    var otherFileID: String
    var otherName: String
    /// The copy these notes went into (the document continues there).
    var ownName: String
    var date: Date
    /// The user closed the notice.
    var seen: Bool?
}

enum NotesSync {
    /// A copy changed in Drive this long after the reference time still counts as this library's own upload.
    static let skew: TimeInterval = 60

    enum Decision: Equatable, Sendable {
        /// Drive holds what this library last uploaded or saw: replace it.
        case overwrite
        /// Drive already holds exactly these bytes.
        case unchanged
        /// Someone else wrote it since: never overwrite.
        case conflict
    }

    /// What to do with the copy in Drive (`remoteMD5`, `remoteModified`) before `export` goes up. `known`: the md5 this
    /// library last uploaded or downloaded; `previousExport`: the md5 of annotated.pdf as it lay here before this export;
    /// `reference`: when this library last uploaded (else when the document came).
    static func decide(remoteMD5: String?, remoteModified: Date?, known: String?, previousExport: String?, reference: Date?,
                       export: String) -> Decision {
        if let remoteMD5, remoteMD5 == export { return .unchanged }
        if let known, let remoteMD5 { return remoteMD5 == known ? .overwrite : .conflict }
        // Nothing remembered yet (the first upload after the update).
        if let remoteMD5, let previousExport, remoteMD5 == previousExport { return .overwrite }
        guard let remoteModified, let reference else { return .conflict }
        return remoteModified <= reference.addingTimeInterval(skew) ? .overwrite : .conflict
    }

    /// The name of a copy with notes made because of a conflict: "Blatt (Notizen, 3f2a9c1b).pdf".
    static func conflictName(for name: String, tag: String) -> String { "\(name) (Notizen, \(tag)).pdf" }

    /// "Blatt" for "Blatt (Notizen).pdf" and for "Blatt (Notizen, 3f2a9c1b).pdf"; nil for any other name.
    static func notesBase(of fileName: String) -> String? {
        let plain = " (Notizen).pdf"
        if fileName.hasSuffix(plain) { return String(fileName.dropLast(plain.count)) }
        guard fileName.hasSuffix(").pdf"), let open = fileName.range(of: " (Notizen, ", options: .backwards) else { return nil }
        let tag = fileName[open.upperBound..<fileName.index(fileName.endIndex, offsetBy: -5)]
        guard !tag.isEmpty, tag.count <= 40, !tag.contains(")"), !tag.contains("(") else { return nil }
        return String(fileName[..<open.lowerBound])
    }

    enum Outcome: Equatable, Sendable {
        /// Overwritten; the file as Drive now has it.
        case updated(DriveFile)
        /// Drive held these bytes already; nothing was written.
        case unchanged(DriveFile)
        /// Written elsewhere since: left untouched (the copy as Drive has it).
        case conflict(DriveFile)
        /// Gone (deleted, in the trash).
        case vanished
        /// Not the app's to write (a copy duplicated in Drive by hand, another account's).
        case notWritable
    }

    /// Puts `output` (md5 `export`) into the copy `fileID`, unless someone else wrote that copy since (`decide`).
    static func push(_ output: URL, to fileID: String, export: String, known: String?, previousExport: String?, reference: Date?,
                     drive: DriveClient) async throws -> Outcome {
        let remote: DriveFile
        do {
            remote = try await drive.metadata(fileID: fileID)
        } catch DriveError.notFound {
            return .vanished
        } catch let error as DriveError where error.isPermission {
            return .notWritable
        }
        switch decide(remoteMD5: remote.md5Checksum, remoteModified: remote.modifiedTime, known: known, previousExport: previousExport,
                      reference: reference, export: export) {
        case .unchanged: return .unchanged(remote)
        case .conflict: return .conflict(remote)
        case .overwrite:
            do {
                return .updated(try await drive.updatePDF(fileID: fileID, from: output))
            } catch DriveError.notFound {
                return .vanished
            } catch let error as DriveError where error.isPermission {
                return .notWritable
            }
        }
    }

    // MARK: Notes on disk

    /// The upload refused because the notes on the iPad are incomplete (`incompleteNotes`).
    struct IncompleteNotes: LocalizedError {
        var errorDescription: String? {
            tr("Die Notizen auf dem iPad sind unvollständig; sie werden nicht hochgeladen, damit die Notizen in Drive erhalten bleiben. Einstellungen › Ablage › Speicher.")
        }
    }

    /// Notes lie in `dir` that the reader would read as none: no layout.json, but ink, a copy with notes or copies of
    /// the notes (an entry taken back, a write cut short). Exporting then would upload an empty state over real notes.
    /// The oldest format (ink/, ink-v1) is read without a layout.json and does not count.
    static func incompleteNotes(in dir: URL) -> Bool {
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: dir.appendingPathComponent("layout.json").path) else { return false }
        let names = (try? fileManager.contentsOfDirectory(atPath: dir.path)) ?? []
        if names.contains(where: { $0 == "ink" || $0.hasPrefix("ink-v1") }) { return false }
        if names.contains("ink.drawing") || names.contains("annotated.pdf") { return true }
        return !NotesBackup.entries(in: dir).isEmpty
    }

    // MARK: Digests

    static func md5(of data: Data) -> String {
#if canImport(CryptoKit)
        return Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
#else
        var hasher = PortableMD5()
        hasher.update(data)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
#endif
    }

    /// The notes a copy carries (layout, ink, corrections), whatever PDF they were exported into: two copies of equal
    /// digest hold the same notes.
    static func digest(of payload: PDFPayload) -> String {
        var data = Data()
        for part in [payload.layout, payload.ink ?? Data(), payload.review ?? Data()] {
            data.append(Data("\(part.count):".utf8))
            data.append(part)
        }
        return md5(of: data)
    }
}

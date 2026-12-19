import Foundation

//  The library as the Files app shows it: "Auf meinem iPad › PenPDF" is the app's Documents folder
//  (UIFileSharingEnabled, LSSupportsOpeningDocumentsInPlace). In it each document lies in its own folder in the
//  library (LibraryTree, LibraryFolders.swift), as "Name.pdf" (a clone of the original) and "Name (Notizen).pdf" (a
//  clone of the copy with notes as last uploaded). It is an export: the documents stay in Application Support,
//  and what the user deletes, renames or changes here never reaches them. The mirror only ever deletes or
//  replaces files it placed itself and that nobody changed since (mirror.json remembers them, with size and
//  date): a file of its own the user changed is renamed "… (bearbeitet).pdf" and left to the user; files the
//  user put here are never touched, and their names are not used. Foundation only.

enum MirrorNames {
    static let notesSuffix = " (Notizen)"
    static let readmeName = "Über diesen Ordner.txt"
    /// UTF-8 bytes of one name (APFS).
    static let maxBytes = 255
    /// Room left for " (12)" and " (Notizen).pdf" behind a document's name, and for " (12)" behind a folder's.
    static let fileStemBytes = 230
    static let folderBytes = 240

    /// Two names the mirror keeps apart: case and Unicode normalisation do not count (other systems, iCloud,
    /// a Mac or a USB stick would take them for the same).
    static func key(_ name: String) -> String { name.precomposedStringWithCanonicalMapping.lowercased() }

    /// Names at the top the mirror never uses: the system's inbox for files from other apps, its own note.
    static let reservedAtTop: Set<String> = [key("Inbox"), key(readmeName)]

    /// A name the Files app can show: "/" and ":" become "-", control characters and runs of white space one
    /// space, invisible format characters (direction overrides and the like) left out, no dot in front (a hidden
    /// file), never empty, at most `limit` bytes (cut between characters).
    static func clean(_ name: String, limit: Int = maxBytes) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in FolderName.visible(name).precomposedStringWithCanonicalMapping.unicodeScalars {
            if scalar == "/" || scalar == ":" {
                scalars.append("-")
            } else if scalar.properties.generalCategory == .control || scalar == "\u{2028}" || scalar == "\u{2029}" {
                scalars.append(" ")
            } else {
                scalars.append(scalar)
            }
        }
        var text = String(scalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while text.hasPrefix(".") { text.removeFirst() }
        text = text.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { text = tr("Ohne Namen") }
        return truncate(text, bytes: limit)
    }

    /// At most `limit` bytes of UTF-8, cut between characters.
    static func truncate(_ text: String, bytes limit: Int) -> String {
        guard text.utf8.count > limit else { return text }
        var result = ""
        var count = 0
        for character in text {
            let size = String(character).utf8.count
            if count + size > limit { break }
            result.append(character)
            count += size
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    /// One document to place.
    struct Entry: Sendable {
        var id: UUID
        var name: String
        var folders: [LibraryTree.Component]
        /// The older document keeps the plain name when two share one.
        var added: Date
    }

    /// Where a document goes.
    struct Placement: Equatable, Sendable {
        var id: UUID
        /// Folders from the top of the mirror.
        var directory: [String]
        var original: String
        var notes: String

        var originalPath: String { (directory + [original]).joined(separator: "/") }
        var notesPath: String { (directory + [notes]).joined(separator: "/") }
    }

    /// What lies in a directory of the mirror that is not the mirror's own.
    struct Present: Sendable {
        /// Keys of files: such a name is never used, whatever its case.
        var files: Set<String> = []
        /// Folders, key → name as it is: a folder of the same name is used as it is.
        var folders: [String: String] = [:]
    }

    /// Where every document goes: its folders, then "Name.pdf" and "Name (Notizen).pdf". In each directory no two
    /// names are the same but for case or normalisation: the later document gets "Name (2).pdf" and
    /// "Name (2) (Notizen).pdf", the later of two folders "Name (2)". `present` tells, per directory (path
    /// joined with "/", "" for the top), what lies there that is not the mirror's.
    static func plan(_ entries: [Entry], present: [String: Present] = [:]) -> [Placement] {
        final class Node {
            let path: [String]
            var used: Set<String>
            let present: Present
            var children: [String: Node] = [:]
            init(path: [String], used: Set<String>, present: Present) {
                self.path = path
                self.used = used
                self.present = present
            }
        }
        func blocked(_ node: Node, _ name: String) -> Bool {
            node.used.contains(key(name)) || node.present.files.contains(key(name))
        }
        let top = Node(path: [], used: reservedAtTop, present: present[""] ?? Present())
        var result: [Placement] = []
        for entry in entries.sorted(by: { ($0.added, $0.id.uuidString) < ($1.added, $1.id.uuidString) }) {
            var node = top
            for step in entry.folders {
                if let child = node.children[step.key] {
                    node = child
                    continue
                }
                let base = clean(step.name, limit: folderBytes)
                var name = base, counter = 2
                while blocked(node, name) {
                    name = "\(base) (\(counter))"
                    counter += 1
                }
                // A folder that is there already (made earlier, or by the user) is used with its own spelling.
                name = node.present.folders[key(name)] ?? name
                node.used.insert(key(name))
                let path = node.path + [name]
                let child = Node(path: path, used: [], present: present[path.joined(separator: "/")] ?? Present())
                node.children[step.key] = child
                node = child
            }
            let base = clean(entry.name, limit: fileStemBytes)
            var stem = base, counter = 2
            while blocked(node, stem + ".pdf") || blocked(node, stem + notesSuffix + ".pdf")
                    || node.present.folders[key(stem + ".pdf")] != nil || node.present.folders[key(stem + notesSuffix + ".pdf")] != nil {
                stem = "\(base) (\(counter))"
                counter += 1
            }
            node.used.insert(key(stem + ".pdf"))
            node.used.insert(key(stem + notesSuffix + ".pdf"))
            result.append(Placement(id: entry.id, directory: node.path, original: stem + ".pdf", notes: stem + notesSuffix + ".pdf"))
        }
        return result
    }
}

/// Keeps the Documents folder in line with the library. `sync` does the disk work: call it off the main thread
/// (calls wait for each other).
final class FilesMirror: @unchecked Sendable {
    /// One document as the mirror needs it.
    struct Source: Sendable {
        var id: UUID
        var name: String
        var folders: [LibraryTree.Component]
        var added: Date
        var original: URL
        /// The copy with notes, when there is one on disk.
        var notes: URL?
    }

    struct Report: Equatable, Sendable {
        /// Files placed anew or replaced.
        var written = 0
        var unchanged = 0
        /// Files of its own no longer wanted (a document renamed, moved, in the trash).
        var removed = 0
        /// Files of its own the user changed, renamed "… (bearbeitet)" and left to the user.
        var keptAside = 0
        /// Files found in place with exactly the right content (after mirror.json was lost).
        var adopted = 0
        /// Files left out: the system could not clone them, and a full copy would take their space twice.
        var notCloned = 0
    }

    struct Record: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case original, notes }
        var id: UUID
        var kind: Kind
        var size: Int64
        var modified: Double
        var sourceSize: Int64
        var sourceModified: Double
    }

    struct Manifest: Codable, Equatable, Sendable {
        /// The files the mirror placed, by path from the top of Documents.
        var files: [String: Record] = [:]
        /// Folders it made; removed again when empty and no longer needed.
        var folders: Set<String> = []
        var readmeWritten = false
        /// What the last run left out because it could not be cloned (path → bytes), for "Speicher".
        var notCloned: [String: Int64]?
    }

    static var readme: String { tr("""
    Hier zeigt PenPDF deine Dokumente, in den Ordnern deiner Bibliothek: das Original als „Name.pdf“, \
    die Kopie mit deinen Notizen als „Name (Notizen).pdf“, sobald sie einmal hochgeladen wurde.

    Das ist eine Kopie zum Ansehen, Teilen und Exportieren. Deine Notizen bleiben in PenPDF: Was du hier löschst, umbenennst oder \
    änderst, kommt in PenPDF nicht an, und PenPDF legt seine Dateien beim nächsten Abgleich wieder hin. Eine Datei von PenPDF, die du \
    hier geändert hast, bleibt als „… (bearbeitet).pdf“ erhalten.

    PDFs, die du in diesen Ordner legst, werden nicht importiert. Zum Importieren in PenPDF auf „+“ › „Aus Dateien importieren“ tippen, \
    das PDF auf die Bibliothek ziehen oder es über „Teilen“ an PenPDF schicken.

    """) }

    let documents: URL
    let manifestURL: URL
    private let lock = NSLock()
    /// Places one file: a clone, or nothing (false) where the system cannot clone. The tests put a stand-in here.
    var place: @Sendable (_ source: URL, _ target: URL) throws -> Bool = { try LibraryStore.placeCopy(of: $0, at: $1, cloneOnly: true) }

    init(documents: URL, manifestURL: URL) {
        self.documents = documents
        self.manifestURL = manifestURL
    }

    /// The files the last run left out because they could not be cloned, and their bytes.
    func notCloned() -> (files: Int, bytes: Int64) {
        let skipped = loadManifest().notCloned ?? [:]
        return (skipped.count, skipped.values.reduce(0, +))
    }

    static var defaultDocuments: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    struct Stat: Equatable {
        var size: Int64
        var modified: Double
    }

    static func stat(_ url: URL) -> Stat? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = LibraryStore.fileSize(url), let date = attributes[.modificationDate] as? Date else { return nil }
        return Stat(size: size, modified: date.timeIntervalSince1970)
    }

    func loadManifest() -> Manifest {
        guard let data = try? Data(contentsOf: manifestURL) else { return Manifest() }
        return (try? JSONDecoder().decode(Manifest.self, from: data)) ?? Manifest()
    }

    private func save(_ manifest: Manifest) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(manifest) { try? data.write(to: manifestURL, options: .atomic) }
    }

    private func url(_ path: String) -> URL { documents.appendingPathComponent(path) }

    /// Files and folders in Documents by path; hidden ones and the system's Inbox are left out.
    private func scan() -> (files: [String: Stat], folders: Set<String>) {
        let fileManager = FileManager.default
        var files: [String: Stat] = [:], folders: Set<String> = []
        func walk(_ relative: String) {
            let base = relative.isEmpty ? documents : url(relative)
            for name in (try? fileManager.contentsOfDirectory(atPath: base.path)) ?? [] {
                if name.hasPrefix(".") || (relative.isEmpty && name == "Inbox") { continue }
                let path = relative.isEmpty ? name : relative + "/" + name
                var directory: ObjCBool = false
                guard fileManager.fileExists(atPath: url(path).path, isDirectory: &directory) else { continue }
                if directory.boolValue {
                    folders.insert(path)
                    walk(path)
                } else if let stat = Self.stat(url(path)) {
                    files[path] = stat
                }
            }
        }
        walk("")
        return (files, folders)
    }

    private static func split(_ path: String) -> (parent: String, name: String) {
        guard let slash = path.lastIndex(of: "/") else { return ("", path) }
        return (String(path[..<slash]), String(path[path.index(after: slash)...]))
    }

    static func sameContent(_ a: URL, _ b: URL) -> Bool {
        guard let sizeA = LibraryStore.fileSize(a), sizeA == LibraryStore.fileSize(b),
              let one = try? FileHandle(forReadingFrom: a), let two = try? FileHandle(forReadingFrom: b) else { return false }
        defer { try? one.close(); try? two.close() }
        while true {
            let x = (try? one.read(upToCount: 1 << 20)) ?? nil, y = (try? two.read(upToCount: 1 << 20)) ?? nil
            if x != y { return false }
            if x == nil || x?.isEmpty == true { return true }
        }
    }

    /// Brings Documents in line with `sources` (the documents in the library, not those in the trash).
    @discardableResult
    func sync(_ sources: [Source]) -> Report {
        lock.lock()
        defer { lock.unlock() }
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: documents, withIntermediateDirectories: true)
        var report = Report()
        var manifest = loadManifest()
        let (existing, folders) = scan()
        let byID = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let entries = sources.map { MirrorNames.Entry(id: $0.id, name: $0.name, folders: $0.folders, added: $0.added) }
        func files(of placement: MirrorNames.Placement) -> [(Record.Kind, String, URL)] {
            guard let source = byID[placement.id] else { return [] }
            var result: [(Record.Kind, String, URL)] = [(.original, placement.originalPath, source.original)]
            if let notes = source.notes { result.append((.notes, placement.notesPath, notes)) }
            return result.filter { fileManager.fileExists(atPath: $0.2.path) }
        }
        func record(_ kind: Record.Kind, _ id: UUID, at path: String, from source: URL) -> Record? {
            guard let stat = Self.stat(url(path)), let origin = Self.stat(source) else { return nil }
            return Record(id: id, kind: kind, size: stat.size, modified: stat.modified, sourceSize: origin.size, sourceModified: origin.modified)
        }

        // 1. Files of its own that are gone (the user deleted them: placed again below) or were changed by the user.
        var changed: Set<String> = []
        for (path, record) in manifest.files {
            guard let stat = existing[path] else {
                manifest.files[path] = nil
                continue
            }
            if stat.size != record.size || abs(stat.modified - record.modified) > 0.001 { changed.insert(path) }
        }

        // 2. Files not its own with exactly the bytes of a document's original or copy with notes: most likely its own
        // from before mirror.json was lost. They are not in the way, and where the plan puts that very file, it is
        // taken over instead of written a second time.
        var presentFolders: [String: MirrorNames.Present] = [:]
        for folder in folders {
            let (parent, name) = Self.split(folder)
            presentFolders[parent, default: MirrorNames.Present()].folders[MirrorNames.key(name)] = name
        }
        var bySize: [Int64: [(UUID, Record.Kind, URL)]] = [:]
        for source in sources {
            for (kind, file) in [(Record.Kind.original, Optional(source.original)), (.notes, source.notes)] {
                if let file, let size = LibraryStore.fileSize(file) { bySize[size, default: []].append((source.id, kind, file)) }
            }
        }
        var lookalikes: [String: [(UUID, Record.Kind)]] = [:]
        for (path, stat) in existing where manifest.files[path] == nil {
            for (id, kind, file) in bySize[stat.size] ?? [] where Self.sameContent(url(path), file) {
                lookalikes[path, default: []].append((id, kind))
            }
        }

        // 3. Where everything goes, around what is not its own.
        var present = presentFolders
        for path in existing.keys where manifest.files[path] == nil && lookalikes[path] == nil {
            let (parent, name) = Self.split(path)
            present[parent, default: MirrorNames.Present()].files.insert(MirrorNames.key(name))
        }
        let plan = MirrorNames.plan(entries, present: present)
        for placement in plan {
            for (kind, path, source) in files(of: placement) where manifest.files[path] == nil
                && lookalikes[path]?.contains(where: { $0.0 == placement.id && $0.1 == kind }) == true {
                manifest.files[path] = record(kind, placement.id, at: path, from: source)
                report.adopted += 1
            }
        }

        // 4. Every file where it belongs.
        var wanted: Set<String> = []
        var notCloned: [String: Int64] = [:]
        for placement in plan {
            for (kind, path, source) in files(of: placement) {
                wanted.insert(path)
                guard let origin = Self.stat(source) else { continue }
                if let known = manifest.files[path], !changed.contains(path), known.id == placement.id, known.kind == kind,
                   known.sourceSize == origin.size, abs(known.sourceModified - origin.modified) <= 0.001 {
                    report.unchanged += 1
                    continue
                }
                if changed.contains(path) {
                    // The user changed a file of the mirror's: it stays, under a name of its own.
                    if moveAside(path) { report.keptAside += 1 } else { continue }
                    changed.remove(path)
                    manifest.files[path] = nil
                } else if manifest.files[path] == nil, fileManager.fileExists(atPath: url(path).path) {
                    continue  // appeared meanwhile and is not the mirror's: never overwritten
                }
                let (parent, _) = Self.split(path)
                if !parent.isEmpty { makeFolders(parent, manifest: &manifest) }
                guard let placed = try? place(source, url(path)) else { continue }
                guard placed else {
                    // No clone here: left out rather than copied in full (it would take its space twice).
                    notCloned[path] = origin.size
                    report.notCloned += 1
                    continue
                }
                manifest.files[path] = record(kind, placement.id, at: path, from: source)
                report.written += 1
            }
        }
        manifest.notCloned = notCloned.isEmpty ? nil : notCloned

        // 5. Its own files nobody wants any more; those the user changed are left to the user.
        for path in manifest.files.keys where !wanted.contains(path) {
            if !changed.contains(path), (try? fileManager.removeItem(at: url(path))) != nil { report.removed += 1 }
            manifest.files[path] = nil
        }

        // 6. Folders it made that are empty now: only one listed and found empty, and removed only while it is
        // (rmdir refuses one that is not). One that cannot be listed stays; one that is no folder any more is
        // the user's and no longer the mirror's.
        for folder in manifest.folders.sorted(by: { $0.split(separator: "/").count > $1.split(separator: "/").count }) {
            var directory: ObjCBool = false
            guard fileManager.fileExists(atPath: url(folder).path, isDirectory: &directory), directory.boolValue else {
                manifest.folders.remove(folder)
                continue
            }
            guard let contents = try? fileManager.contentsOfDirectory(atPath: url(folder).path), contents.isEmpty else { continue }
            if rmdir(url(folder).path) == 0 { manifest.folders.remove(folder) }
        }

        // 7. The note about the folder, once.
        if !manifest.readmeWritten {
            let note = url(MirrorNames.readmeName)
            if !fileManager.fileExists(atPath: note.path) { try? Data(Self.readme.utf8).write(to: note, options: .atomic) }
            manifest.readmeWritten = true
        }
        save(manifest)
        return report
    }

    private func makeFolders(_ path: String, manifest: inout Manifest) {
        var current = ""
        for name in path.split(separator: "/") {
            current = current.isEmpty ? String(name) : current + "/" + name
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url(current).path, isDirectory: &directory) { continue }
            if (try? FileManager.default.createDirectory(at: url(current), withIntermediateDirectories: false)) != nil {
                manifest.folders.insert(current)
            }
        }
    }

    /// Renames a file to "… (bearbeitet).pdf" (or "(bearbeitet 2)" …) beside it.
    private func moveAside(_ path: String) -> Bool {
        let source = url(path)
        let ext = source.pathExtension
        let stem = source.deletingPathExtension().lastPathComponent
        let dir = source.deletingLastPathComponent()
        var counter = 1
        while counter < 1000 {
            let suffix = counter == 1 ? " (bearbeitet)" : " (bearbeitet \(counter))"
            let room = MirrorNames.maxBytes - suffix.utf8.count - (ext.isEmpty ? 0 : ext.utf8.count + 1)
            let name = MirrorNames.truncate(stem, bytes: room) + suffix + (ext.isEmpty ? "" : "." + ext)
            let target = dir.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: target.path) {
                return (try? FileManager.default.moveItem(at: source, to: target)) != nil
            }
            counter += 1
        }
        return false
    }
}

extension Library {
    /// The documents as the Files app shows them: those in the library with an original on disk, each in its own folder.
    func mirrorSources() -> [FilesMirror.Source] {
        docs.compactMap { doc in
            let files = files(for: doc.id)
            guard FileManager.default.fileExists(atPath: files.original.path) else { return nil }
            let notes = FileManager.default.fileExists(atPath: files.annotated.path) ? files.annotated : nil
            return FilesMirror.Source(id: doc.id, name: doc.name, folders: LibraryTree.components(of: doc), added: doc.added,
                                      original: files.original, notes: notes)
        }
    }
}

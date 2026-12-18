import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  The library's storage: the start after 0.6.0, crashes, a lost index, the trash, the space it takes.
//  Each phase is a function of its own, called from main.swift (one phase per process).

// MARK: The library's storage: an installation of 0.6.0 meets the new start
@MainActor
func phaseStoreMigrate() async throws {
    let root = scratch("migrate").appendingPathComponent("PenPDF")
    let fixture = fixture060(at: root)
    let before = snapshot(root)
    let defaults = suite("store-migrate")
    defaults.set([fixture.docs[1].id.uuidString, fixture.docs[0].id.uuidString], forKey: "openTabs")
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    let first = Library(root: root, defaults: defaults, now: { clock.now })
    let after = snapshot(root)
    let changed = differences(before, after, in: Set(before.keys).subtracting(["library.json"]))
    check(changed.isEmpty, "every file 0.6.0 left is still there, byte for byte \(changed)")
    check(after["library.previous.json"] == before["library.json"], "the index as 0.6.0 wrote it stays as library.previous.json")
    let metas = Set(fixture.docs.map { "docs/\($0.id.uuidString)/meta.json" })
    check(Set(after.keys).subtracting(before.keys) == metas.union(["library.previous.json"]),
          "new are only a meta.json per document and the index before (\(Set(after.keys).subtracting(before.keys).sorted()))")
    let reread = (try? JSONDecoder().decode([Doc060].self, from: after["library.json"] ?? Data())) ?? []
    check(reread == fixture.docs, "the new index holds every field of every entry as before, and 0.6.0 can still read it")
    check(first.docs.count == 4 && first.docs.allSatisfy { after["docs/\($0.id.uuidString)/meta.json"].flatMap(LibraryStore.decodeDoc) == $0 },
          "each meta.json is its entry")
    check(first.docs.map(\.id) == fixture.docs.map(\.id) && first.trash.isEmpty, "the documents in their order, none in the trash")
    check(first.tabs == [fixture.docs[1].id, fixture.docs[0].id], "the open tabs as before")
    check(first.docs.filter(\.needsSync).map(\.name) == ["Mechanik Blatt 2", "Eingefügt 12.11.2026, 14.03"]
          && first.doc(fixture.docs[1].id)?.changeCounter == 7 && first.doc(fixture.docs[1].id)?.syncedCounter == 5,
          "what waits for Drive still waits, with its counters")
    check(first.doc(fixture.docs[0].id)?.lastChanged == fixture.notesDate && first.doc(fixture.docs[2].id)?.lastChanged == nil
          && first.doc(fixture.docs[3].id)?.lastChanged == nil, "the date of the notes comes from their files; none without them")
    check(first.doc(fixture.docs[2].id)?.location == .imported && first.docs.filter { $0.location != nil }.count == 1,
          "the pasted PDF lies in Importiert at once; the others wait for Drive to tell their place")
    check(first.report.source == .index && first.report.metaWritten == 4 && first.report.recovered.isEmpty && first.report.recreated.isEmpty,
          "the report: read from the index, four meta.json written")
    let orphans = Dictionary(uniqueKeysWithValues: first.orphans.map { ($0.id, $0) })
    check(orphans.count == 2 && orphans[fixture.orphanWithNotes]?.hasNotes == true && orphans[fixture.orphanWithNotes]?.hasOriginal == true
          && orphans[fixture.orphanEmpty]?.hasNotes == false && orphans[fixture.orphanEmpty]?.hasOriginal == false,
          "directories nobody lists are found, with and without notes, and left as they are")
    let second = Library(root: root, defaults: defaults, now: { clock.now })
    check(snapshot(root) == after, "a second start changes nothing on disk")
    check(second.report.metaWritten == 0 && second.docs == first.docs && second.tabs == first.tabs && second.orphans == first.orphans,
          "and finds everything as the first left it")
}

// MARK: The first start cut short at every step
@MainActor
func phaseStoreCrash() async throws {
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    var steps: [String] = []
    let probe = scratch("probe").appendingPathComponent("PenPDF")
    _ = fixture060(at: probe)
    let whole = LibraryStore(root: probe).open(now: t, crash: { steps.append($0); return false })
    check(whole.completed && steps.count == 7 && steps.first == "mkdir" && steps.last == "leftovers"
          && steps.filter { $0.hasPrefix("meta:") }.count == 4 && steps.contains("index"), "a first start after 0.6.0 has seven steps (\(steps))")
    let expected = snapshot(probe)
    var stopped = true, lost: [String] = [], unlike: [String] = [], unsettled: [String] = []
    for step in steps {
        let root = scratch("crash").appendingPathComponent("PenPDF")
        let fixture = fixture060(at: root)
        let before = snapshot(root)
        if LibraryStore(root: root).open(now: t, crash: { $0 == step }).completed { stopped = false }
        let library = Library(root: root, defaults: suite("store-crash"), now: { t })
        let after = snapshot(root)
        if !differences(before, after, in: Set(before.keys).subtracting(["library.json"])).isEmpty
            || library.docs.map(\.id) != fixture.docs.map(\.id) { lost.append(step) }
        if after != expected { unlike.append(step) }
        _ = Library(root: root, defaults: suite("store-crash"), now: { t })
        if snapshot(root) != after { unsettled.append(step) }
    }
    check(stopped, "every step can be cut short")
    check(lost.isEmpty, "after a crash at any step the next start loses nothing \(lost)")
    check(unlike.isEmpty, "… and ends exactly where an uninterrupted start ends \(unlike)")
    check(unsettled.isEmpty, "… and a start after that changes nothing \(unsettled)")

    // Deleting for good, cut short at each of its steps: the next start finishes it, the other documents stay.
    func trashedLibrary() -> (root: URL, gone: Doc, kept: Doc) {
        let root = scratch("purge").appendingPathComponent("PenPDF")
        _ = fixture060(at: root)
        let library = Library(root: root, defaults: suite("store-crash"), now: { t })
        let gone = library.docs[0], kept = library.docs[1]
        library.moveToTrash(gone.id)
        return (root, gone, kept)
    }
    let later = t.addingTimeInterval(31 * 86_400)
    var purgeSteps: [String] = []
    let (probeRoot, probeGone, _) = trashedLibrary()
    _ = LibraryStore(root: probeRoot).open(now: later, crash: { step in
        if step.hasPrefix("purge") { purgeSteps.append(step) }
        return false
    })
    check(purgeSteps == ["purge-deleted", "purge-rename:\(probeGone.id)", "purge-index", "purge-remove"], "deleting for good has four steps (\(purgeSteps))")
    var finished = true
    for step in purgeSteps {
        let (root, gone, kept) = trashedLibrary()
        let keptFiles = snapshot(root.appendingPathComponent("docs/\(kept.id.uuidString)"))
        _ = LibraryStore(root: root).open(now: later, crash: { $0 == step })
        let library = Library(root: root, defaults: suite("store-crash"), now: { later })
        let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("docs").path)) ?? []).filter { $0.hasPrefix(".") }
        let ok = library.doc(gone.id) == nil && library.trashed(gone.id) == nil && leftovers.isEmpty
            && !FileManager.default.fileExists(atPath: root.appendingPathComponent("docs/\(gone.id.uuidString)").path)
            && library.isGone(driveFileID: gone.driveFileID) && library.docs.count == 3
            && snapshot(root.appendingPathComponent("docs/\(kept.id.uuidString)")) == keptFiles
        if !ok { finished = false; print("    cut short at \(step): not finished") }
    }
    check(finished, "a deletion cut short at any step is finished at the next start; the other documents stay as they were")

    // The same by hand, before the 30 days are over: cut short before the directory was renamed, the document is
    // still whole in the trash; after that the next start finishes the deletion. Never half of it.
    var intact = true
    for step in purgeSteps {
        let (root, gone, _) = trashedLibrary()
        let store = LibraryStore(root: root)
        let dir = root.appendingPathComponent("docs/\(gone.id.uuidString)")
        let files = snapshot(dir).filter { $0.key != "meta.json" }
        var deleted = store.readDeleted()
        _ = store.purge([gone.id], from: LibraryStore.decodeIndex(try Data(contentsOf: store.indexURL)) ?? [], deleted: &deleted, now: t,
                        crash: { $0 == step })
        let library = Library(root: root, defaults: suite("store-crash"), now: { t })
        let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("docs").path)) ?? []).filter { $0.hasPrefix(".") }
        let stillThere = library.trashed(gone.id) != nil && snapshot(dir).filter { $0.key != "meta.json" } == files
        let gotten = library.trashed(gone.id) == nil && library.doc(gone.id) == nil && !FileManager.default.fileExists(atPath: dir.path)
        let renamed = !step.hasPrefix("purge-deleted") && !step.hasPrefix("purge-rename")
        if !leftovers.isEmpty || !(renamed ? gotten : stillThere) { intact = false; print("    by hand, cut short at \(step): half done") }
    }
    check(intact, "a deletion by hand cut short: still whole in the trash, or (once its directory was renamed) gone at the next start")
}

// MARK: An index lost or damaged, entries without directory, directories without entry
@MainActor
func phaseStoreRebuild() async throws {
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    let defaults = suite("store-rebuild")
    func make() -> (root: URL, docs: [Doc]) {
        let root = scratch("rebuild").appendingPathComponent("PenPDF")
        let library = Library(root: root, defaults: defaults, now: { t })
        for (n, name) in ["Analysis", "Statik", "Chemie"].enumerated() {
            var doc = Doc(name: name, driveFileID: "DRIVE-\(n)", driveParentID: "P\(n)")
            doc.added = t.addingTimeInterval(Double(n))
            doc.lastOpened = t.addingTimeInterval(Double(100 - n))
            doc.changeCounter = 5 + n
            doc.syncedCounter = 4
            doc.annotatedFileID = "COPY-\(n)"
            doc.lastPage = n + 2
            doc.zoom = 1.25
            doc.lastSynced = t
            doc.lastChanged = t.addingTimeInterval(50)
            doc.location = DriveLocation(root: .myDrive, folders: [DriveFolderRef(id: "F\(n)", name: "Ordner \(n)")])
            write(fakePDF(1_000 + n, seed: UInt64(n)), to: library.files(for: doc.id).original)
            write(opaque(500, seed: UInt64(10 + n)), to: library.files(for: doc.id).dir.appendingPathComponent("ink.drawing"))
            library.add(doc)
        }
        library.update(library.docs[1].id) { $0.syncedCounter = $0.changeCounter }
        library.moveToTrash(library.docs[2].id)
        library.saveNow()
        return (root, library.docs + library.trash)
    }
    func open(_ root: URL) -> Library { Library(root: root, defaults: defaults, now: { t }) }
    func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }

    // The index and the version before it deleted: every entry from its meta.json.
    var made = make()
    remove(made.root.appendingPathComponent("library.json"))
    remove(made.root.appendingPathComponent("library.previous.json"))
    var library = open(made.root)
    check(library.report.source == .rebuilt && Set(library.docs + library.trash) == Set(made.docs) && library.docs.count == 2 && library.trash.count == 1,
          "index deleted: every document back from its meta.json, with sync state, page, place and trash")
    check(library.docs.map(\.name) == ["Analysis", "Statik"], "in the order they came")
    check(library.docs.filter(\.needsSync).map(\.name) == ["Analysis"] && library.trash.first?.trashedAt == made.docs[2].trashedAt,
          "what waits for Drive still waits; the trash keeps its date")
    check((try? Data(contentsOf: made.root.appendingPathComponent("library.json"))).flatMap(LibraryStore.decodeIndex).map(Set.init) == Set(made.docs),
          "and the index is written anew")

    // Garbage in the index: kept aside; the entries from the meta.json files, not from the older version before.
    made = make()
    let garbage = Data("{ \"kaputt\": [".utf8)
    write(garbage, to: made.root.appendingPathComponent("library.json"))
    library = open(made.root)
    check(library.report.source == .previous && library.report.keptUnreadable
          && (try? Data(contentsOf: made.root.appendingPathComponent("library.unreadable.json"))) == garbage,
          "a damaged index is kept as library.unreadable.json")
    check(Set(library.docs + library.trash) == Set(made.docs) && library.trashed(made.docs[2].id) != nil,
          "the entries as their meta.json files have them (the version before still had Chemie outside the trash)")

    // Cut off in the middle, nothing before it.
    made = make()
    let whole = try! Data(contentsOf: made.root.appendingPathComponent("library.json"))
    write(whole.prefix(whole.count / 2), to: made.root.appendingPathComponent("library.json"))
    remove(made.root.appendingPathComponent("library.previous.json"))
    library = open(made.root)
    check(library.report.source == .rebuilt && Set(library.docs + library.trash) == Set(made.docs), "a truncated index: rebuilt from the meta.json files")
    // An empty file.
    made = make()
    write(Data(), to: made.root.appendingPathComponent("library.json"))
    library = open(made.root)
    check(Set(library.docs + library.trash) == Set(made.docs), "an empty index: the same")

    // A readable index that lacks an entry: taken back from its meta.json.
    made = make()
    write(LibraryStore.encode(Array(made.docs.dropFirst()))!, to: made.root.appendingPathComponent("library.json"))
    library = open(made.root)
    check(library.report.source == .index && library.report.recovered == [made.docs[0].id] && library.doc(made.docs[0].id) == made.docs[0],
          "an entry missing from the index comes back from its meta.json")

    // A meta.json that cannot be read, the index fine: nothing changes but the meta.json, written anew.
    made = make()
    write(Data("{".utf8), to: made.root.appendingPathComponent("docs/\(made.docs[1].id.uuidString)/meta.json"))
    library = open(made.root)
    check(library.doc(made.docs[1].id) == made.docs[1]
          && (try? Data(contentsOf: library.files(for: made.docs[1].id).meta)).flatMap(LibraryStore.decodeDoc) == made.docs[1],
          "a damaged meta.json is written anew from the index")

    // A directory gone: the entry stays, an empty directory is made, the original can be fetched again.
    made = make()
    remove(made.root.appendingPathComponent("docs/\(made.docs[0].id.uuidString)"))
    library = open(made.root)
    check(library.doc(made.docs[0].id) == made.docs[0] && library.report.recreated == [made.docs[0].id] && !library.hasOriginal(made.docs[0].id)
          && (try? Data(contentsOf: library.files(for: made.docs[0].id).meta)).flatMap(LibraryStore.decodeDoc) == made.docs[0],
          "an entry whose directory is gone stays, with a meta.json in a new directory, and no original")

    // Directories nobody knows.
    made = make()
    let notes = UUID(), damaged = UUID(), empty = UUID(), young = UUID(), lone = UUID(), carrier = UUID(), scan = UUID()
    let docsDir = made.root.appendingPathComponent("docs")
    // The copy with notes alone (it carries the notes), and a PDF of another name: neither is ever removed.
    write(fakePDF(500, seed: 97), to: docsDir.appendingPathComponent("\(carrier.uuidString)/annotated.pdf"), modified: t.addingTimeInterval(-7200))
    write(fakePDF(400, seed: 98), to: docsDir.appendingPathComponent("\(scan.uuidString)/Scan.PDF"), modified: t.addingTimeInterval(-7200))
    write(fakePDF(800, seed: 90), to: docsDir.appendingPathComponent("\(notes.uuidString)/original.pdf"))
    write(opaque(300, seed: 91), to: docsDir.appendingPathComponent("\(notes.uuidString)/ink.drawing"), modified: t.addingTimeInterval(-500))
    write(Data(#"{"strokeCount":4}"#.utf8), to: docsDir.appendingPathComponent("\(notes.uuidString)/layout.json"), modified: t.addingTimeInterval(-600))
    write(fakePDF(700, seed: 92), to: docsDir.appendingPathComponent("\(damaged.uuidString)/original.pdf"))
    write(opaque(200, seed: 93), to: docsDir.appendingPathComponent("\(damaged.uuidString)/review.json"))
    write(Data(#"{"added":1,"changeCounter":3,"driveFileID":"DRIVE-LOST","name":"Thermo \"Blatt\" 5","syncedCo"#.utf8),
          to: docsDir.appendingPathComponent("\(damaged.uuidString)/meta.json"))
    write(opaque(100, seed: 94), to: docsDir.appendingPathComponent("\(empty.uuidString)/.drive-download-1"), modified: t.addingTimeInterval(-7200))
    write(opaque(100, seed: 95), to: docsDir.appendingPathComponent("\(young.uuidString)/.drive-download-2"), modified: t.addingTimeInterval(-60))
    write(fakePDF(600, seed: 96), to: docsDir.appendingPathComponent("\(lone.uuidString)/original.pdf"), modified: t.addingTimeInterval(-7200))
    write(Data("nicht von PenPDF".utf8), to: docsDir.appendingPathComponent("notiz.txt"))
    let untouched = snapshot(docsDir)
    let strays = Set(untouched.keys.filter { path in path == "notiz.txt" || [notes, damaged, empty, young, lone, carrier, scan].contains { path.hasPrefix($0.uuidString) } })
    library = open(made.root)
    check(differences(untouched, snapshot(docsDir), in: strays).isEmpty, "directories nobody knows (and a stray file) are left exactly as they are")
    let byID = Dictionary(uniqueKeysWithValues: library.orphans.map { ($0.id, $0) })
    check(byID.count == 7 && byID[lone]?.hasOriginal == true && byID[lone]?.hasNotes == false && byID[notes]?.hasNotes == true && byID[damaged]?.hasNotes == true && byID[damaged]?.name == "Thermo \"Blatt\" 5"
          && byID[damaged]?.driveFileID == "DRIVE-LOST" && byID[empty]?.hasNotes == false && byID[young]?.hasNotes == false,
          "they are listed, with what a damaged meta.json still tells")
    check(byID[carrier]?.hasNotes == true && byID[scan]?.hasNotes == false && byID[scan]?.hasOriginal == false,
          "the copy with notes alone counts as notes (it carries them)")
    let revived = library.recover(byID[notes]!)
    check(revived?.originalPending == true && revived?.driveFileID == "local-\(notes.uuidString)" && revived?.location == .imported
          && revived?.changeCounter == 1 && revived?.name.hasPrefix("Wiederhergestellt") == true && revived?.lastChanged == t.addingTimeInterval(-500),
          "a directory with notes comes back as a document that goes into Drive once, like a pasted PDF")
    let named = library.recover(byID[damaged]!)
    check(named?.name == "Thermo \"Blatt\" 5" && named?.driveFileID == "DRIVE-LOST" && named?.originalPending == nil,
          "… under the name and Drive file its damaged meta.json still told")
    check(library.recover(byID[empty]!) == nil, "one without an original does not")
    let notesFiles = Set(strays.filter { $0.hasPrefix(notes.uuidString) })
    check(differences(untouched, snapshot(docsDir), in: notesFiles).isEmpty && notesFiles.count == 3, "its files stay as they were")
    let freed = library.removeEmptyOrphans()
    check(freed == 100 && !FileManager.default.fileExists(atPath: docsDir.appendingPathComponent(empty.uuidString).path)
          && FileManager.default.fileExists(atPath: docsDir.appendingPathComponent(young.uuidString).path)
          && FileManager.default.fileExists(atPath: docsDir.appendingPathComponent("notiz.txt").path)
          && FileManager.default.fileExists(atPath: docsDir.appendingPathComponent("\(lone.uuidString)/original.pdf").path),
          "only the rest of a download cut short more than an hour ago is removed; a lone PDF (perhaps an unsent paste) stays")
    check(FileManager.default.fileExists(atPath: docsDir.appendingPathComponent("\(carrier.uuidString)/annotated.pdf").path)
          && FileManager.default.fileExists(atPath: docsDir.appendingPathComponent("\(scan.uuidString)/Scan.PDF").path),
          "a directory with any PDF in it is never removed: the copy with notes alone, a PDF of another name")
    let reopened = open(made.root)
    check(reopened.doc(notes) != nil && reopened.doc(damaged) != nil && Set(reopened.orphans.map(\.id)) == [young, lone, carrier, scan], "the documents taken back stay")

    // The button "Ablage neu aufbauen" does the same while the app runs.
    let ghost = make()
    library = open(ghost.root)
    var stray = Doc(name: "Von außen", driveFileID: "DRIVE-STRAY", driveParentID: nil)
    stray.added = t
    stray.lastOpened = t
    write(fakePDF(500, seed: 99), to: library.files(for: stray.id).original)
    write(LibraryStore.encode(stray)!, to: library.files(for: stray.id).meta)
    let report = library.rebuild()
    check(report.recovered == [stray.id] && library.doc(stray.id) == stray && library.docs.count == 3 && library.trash.count == 1,
          "rebuilding while the app runs takes in a directory with a meta.json the library did not list")
}

// MARK: The trash
@MainActor
func phaseTrash() async throws {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let clock = TestClock(t0)
    let defaults = suite("trash")
    let root = scratch("trash").appendingPathComponent("PenPDF")
    var library = Library(root: root, defaults: defaults, now: { clock.now })
    func add(_ name: String, seed: UInt64, unsent: Bool = false) -> Doc {
        var doc = Doc(name: name, driveFileID: "DRIVE-\(name)", driveParentID: "P")
        doc.added = t0
        doc.lastOpened = t0
        doc.changeCounter = unsent ? 3 : 1
        doc.syncedCounter = 1
        doc.annotatedFileID = "COPY-\(name)"
        doc.lastChanged = t0
        doc.location = DriveLocation(root: .myDrive, folders: [DriveFolderRef(id: "F", name: "Uni")])
        let dir = library.files(for: doc.id).dir
        write(fakePDF(2_000, seed: seed), to: dir.appendingPathComponent("original.pdf"))
        write(opaque(900, seed: seed + 1), to: dir.appendingPathComponent("ink.drawing"))
        write(Data(#"{"strokeCount":5}"#.utf8), to: dir.appendingPathComponent("layout.json"))
        write(opaque(400, seed: seed + 2), to: dir.appendingPathComponent("backups/20261120-100000/ink.drawing"))
        write(opaque(300, seed: seed + 3), to: dir.appendingPathComponent("thumb.png"))
        write(fakePDF(2_500, seed: seed + 4), to: dir.appendingPathComponent("annotated.pdf"))
        library.add(doc)
        return library.doc(doc.id)!
    }
    let a = add("Analysis", seed: 1, unsent: true), b = add("Statik", seed: 10), c = add("Chemie", seed: 20)
    library.openTab(a.id)
    library.openTab(b.id)
    let dirA = library.files(for: a.id).dir
    let before = snapshot(dirA)

    library.moveToTrash(a.id)
    check(library.doc(a.id) == nil && library.trashed(a.id)?.trashedAt == t0 && library.docs.map(\.id) == [b.id, c.id] && library.tabs == [b.id],
          "in the trash: out of the library, its tab closed")
    check(library.isGone(driveFileID: a.driveFileID) && library.doc(driveFileID: a.driveFileID) == nil, "another device's list does not bring it back")
    check(differences(before, snapshot(dirA)) == ["meta.json"], "its files stay where they are; only meta.json says it lies in the trash")
    check((try? Data(contentsOf: library.files(for: a.id).meta)).flatMap(LibraryStore.decodeDoc)?.trashedAt == t0, "… with the date")
    check(!library.docs.contains(where: \.needsSync) && !library.mirrorSources().contains { $0.id == a.id }
          && Set(LibraryTree.contents(of: library.docs, folders: library.folders, at: ["Uni"]).documents.map(\.id)) == [b.id, c.id]
          && LibraryTree.search("Analysis", in: library.docs).isEmpty,
          "not uploaded (its unsent notes wait), not in the Files app, not in the folders or the search")
    library = Library(root: root, defaults: defaults, now: { clock.now })
    check(library.trashed(a.id)?.trashedAt == t0 && library.doc(a.id) == nil, "still in the trash after a restart")

    library.restoreFromTrash(a.id)
    check(library.doc(a.id) == a && snapshot(dirA) == before && !library.isGone(driveFileID: a.driveFileID),
          "back: the same entry, every byte as before (meta.json included)")
    check(library.docs.filter(\.needsSync).map(\.id) == [a.id], "its notes wait for Drive again")

    // Expiry after 30 days.
    library.moveToTrash(a.id)
    check(library.daysLeft(library.trashed(a.id)!) == 30, "30 days left at first")
    clock.advance(minutes: 29 * 1440)
    check(library.purgeExpired().isEmpty && library.trashed(a.id) != nil && library.daysLeft(library.trashed(a.id)!) == 1,
          "after 29 days it stays, one day left")
    clock.advance(minutes: 1439)
    check(library.purgeExpired().isEmpty && library.trashed(a.id) != nil, "a minute before the 30 days are full: still there")
    clock.advance(minutes: 1)
    check(library.purgeExpired() == [a.id] && library.trashed(a.id) == nil && !FileManager.default.fileExists(atPath: dirA.path),
          "after 30 days: deleted for good")
    check(library.isGone(driveFileID: a.driveFileID) && LibraryStore(root: root).readDeleted()[a.driveFileID] == clock.now,
          "its Drive file is remembered as deleted here")
    check(((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("docs").path)) ?? []).filter { $0.hasPrefix(".") }.isEmpty,
          "nothing of it is left behind")

    // 31 days: found at a start.
    library.moveToTrash(b.id)
    clock.advance(minutes: 31 * 1440)
    library = Library(root: root, defaults: defaults, now: { clock.now })
    check(library.trashed(b.id) == nil && library.report.expired == [b.id] && library.docs.map(\.id) == [c.id] && library.isGone(driveFileID: b.driveFileID),
          "after 31 days the start deletes it")

    // By hand; taken in anew from Drive it is no longer one deleted here.
    library.deleteForGood([c.id])
    check(library.doc(c.id) != nil, "only what lies in the trash can be deleted for good")
    library.moveToTrash(c.id)
    library.deleteForGood([c.id])
    check(library.trash.isEmpty && library.docs.isEmpty && library.isGone(driveFileID: c.driveFileID), "deleted by hand")
    var again = Doc(name: "Chemie", driveFileID: c.driveFileID, driveParentID: nil)
    again.added = clock.now
    library.add(again)
    check(!library.isGone(driveFileID: c.driveFileID) && LibraryStore(root: root).readDeleted()[c.driveFileID] == nil, "imported again: no longer gone")
}

// MARK: The trash and the configuration file, on this iPad, another one and a new installation
@MainActor
func phaseTrashConfig() async throws {
    var remote: [String: Remote] = [:]
    for name in ["Mathe", "Physik", "Chemie"] {
        remote[name] = await put(["name": "\(name).pdf", "mimeType": "application/pdf", "parents": ["root"], "text": "%PDF-\(name)"])
    }
    let mathe = addDoc("Mathe", fileID: remote["Mathe"]!.id, page: 2, zoom: nil)
    let physik = addDoc("Physik", fileID: remote["Physik"]!.id, page: 0, zoom: nil)
    let chemie = addDoc("Chemie", fileID: remote["Chemie"]!.id, page: 0, zoom: nil)
    let store = ConfigStore(library: library)
    store.drive = { drive }
    await store.reconcile()
    func listed() async -> [String] { ConfigLogic.values(from: (await remoteConfig())?.json ?? [:]).documents.map(\.name).sorted() }
    check(await listed() == ["Chemie", "Mathe", "Physik"], "all three listed")
    library.moveToTrash(mathe.id)
    store.collect()
    await store.push()
    check(await listed() == ["Chemie", "Physik"], "a document in the trash is not listed")
    check(install("trash-config-new"), "a new installation with this file fetches Physik and Chemie, not what lies in the trash here")

    /// Another device wrote a newer file listing `docs`.
    func newer(hours: Double, _ docs: [(Doc, Int)]) async {
        guard let current = await remoteConfig() else { return check(false, "a configuration in Drive") }
        var json = current.json
        json["files"] = docs.map { ["drive_file_id": $0.0.driveFileID, "name": $0.0.name, "page": $0.1] }
        json["updated_at"] = ConfigLogic.isoString(Date().addingTimeInterval(hours * 3600))
        await put(["id": current.file.id, "text": String(decoding: ConfigLogic.encode(json)!, as: UTF8.self)])
    }
    var fetched: [String] = []
    func reconcile() async -> ConfigStore {
        let next = ConfigStore(library: library)   // the next start of the app
        next.drive = { drive }
        next.restore = { document in
            fetched.append(document.name)
            return true
        }
        await next.reconcile()
        return next
    }
    func waiting() -> [String] { defaults.stringArray(forKey: ConfigStore.Key.pendingRestore) ?? [] }

    // Another device still has Mathe: it stays in the trash here, untouched, and is neither fetched nor doubled.
    await newer(hours: 1, [(mathe, 8), (physik, 4), (chemie, 1)])
    var next = await reconcile()
    check(fetched.isEmpty && !waiting().contains(mathe.driveFileID) && library.trashed(mathe.id)?.lastPage == 2 && library.docs.count == 2,
          "another device's newer file lists it: it stays in the trash here and is not fetched")
    check(library.doc(physik.id)?.lastPage == 3, "the other documents take the file's state as before")
    library.restoreFromTrash(mathe.id)
    next.collect()
    await next.push()
    check(await listed() == ["Chemie", "Mathe", "Physik"], "back from the trash: listed again")

    // Deleted for good here: another device's newer list does not bring it back, nor does a wait for it.
    library.moveToTrash(chemie.id)
    library.deleteForGood([chemie.id])
    next.collect()
    await next.push()
    check(await listed() == ["Mathe", "Physik"], "deleted for good: not listed")
    await newer(hours: 2, [(mathe, 1), (physik, 1), (chemie, 1)])
    next = await reconcile()
    check(fetched.isEmpty && library.doc(driveFileID: chemie.driveFileID) == nil && waiting().isEmpty, "another device's newer list with it: not fetched again")
    defaults.set([chemie.driveFileID], forKey: ConfigStore.Key.pendingRestore)
    await next.restoreDocuments()
    check(fetched.isEmpty && waiting().isEmpty, "one deleted here that still waited to be fetched is dropped, not fetched")

    // Another device dropped Physik from its list: it stays here, and this iPad lists it again.
    await newer(hours: 3, [(mathe, 1)])
    next = await reconcile()
    check(library.doc(physik.id) != nil && fetched.isEmpty, "a newer file without a document this iPad has: it stays here")
    library.update(physik.id) { $0.lastPage = 6 }
    next.collect()
    await next.push()
    check(await listed() == ["Mathe", "Physik"], "… and goes into the list again with the next change")

    // Waiting to be fetched (offline), meanwhile taken in by hand and put into the trash: the wait does not bring it back.
    let bio = await put(["name": "Bio.pdf", "mimeType": "application/pdf", "parents": ["root"], "text": "%PDF-Bio"])
    await newer(hours: 4, [(library.doc(mathe.id)!, 1), (library.doc(physik.id)!, 1), (Doc(name: "Bio", driveFileID: bio.id, driveParentID: nil), 1)])
    let offline = ConfigStore(library: library)
    offline.drive = { drive }
    offline.restore = { _ in throw DriveError.network(URLError(.notConnectedToInternet)) }
    await offline.reconcile()
    check(waiting() == [bio.id], "offline: Bio waits to be fetched")
    let taken = addDoc("Bio", fileID: bio.id, page: 0, zoom: nil)
    library.moveToTrash(taken.id)
    offline.restore = { document in
        fetched.append(document.name)
        return true
    }
    await offline.restoreDocuments()
    check(fetched.isEmpty && waiting().isEmpty && library.trashed(taken.id) != nil, "in the trash by then: not fetched, the wait dropped")
    offline.drive = { nil }
    next.drive = { nil }
    store.drive = { nil }
}

@MainActor
func phaseTrashConfigNew() async throws {
    check(library.docs.isEmpty, "a new installation")
    let store = ConfigStore(library: library)
    store.drive = { drive }
    var fetched: [String] = []
    store.restore = { document in
        fetched.append(document.name)
        let doc = addDoc(document.name, fileID: document.driveFileID, page: 0, zoom: nil)
        library.applyState(document, to: doc.id)
        return true
    }
    await store.reconcile()
    check(fetched.sorted() == ["Chemie", "Physik"], "fetched what the other installation has in its library, not what lies in its trash (\(fetched))")
    store.drive = { nil }
}

// MARK: What the library takes, and tidying up
@MainActor
func phaseStorage() async throws {
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    let clock = TestClock(t)
    let root = scratch("storage").appendingPathComponent("PenPDF")
    let lib = Library(root: root, defaults: suite("storage"), now: { clock.now })
    func doc(_ name: String, openedDaysAgo: Double, unsent: Bool = false) -> Doc {
        var doc = Doc(name: name, driveFileID: "DRIVE-\(name)", driveParentID: nil)
        doc.added = t.addingTimeInterval(-200 * 86_400)
        doc.lastOpened = t.addingTimeInterval(-openedDaysAgo * 86_400)
        doc.changeCounter = unsent ? 4 : 3
        doc.syncedCounter = 3
        doc.annotatedFileID = "COPY-\(name)"
        doc.lastSynced = t.addingTimeInterval(-150 * 86_400)
        return doc
    }
    func backups(_ doc: Doc, strokes: [Int?]) {
        for (n, count) in strokes.enumerated() {
            let copy = lib.files(for: doc.id).dir.appendingPathComponent("backups/202606\(String(format: "%02d", n + 1))-100000")
            write(Data((count.map { #"{"strokeCount":\#($0)}"# } ?? "{}").utf8), to: copy.appendingPathComponent("layout.json"))
            write(opaque(200, seed: UInt64(n)), to: copy.appendingPathComponent("ink.drawing"))
        }
    }
    let a = doc("Analysis", openedDaysAgo: 100)
    let dirA = lib.files(for: a.id).dir
    write(fakePDF(1_000, seed: 1), to: dirA.appendingPathComponent("original.pdf"))
    write(Data(repeating: 1, count: 100), to: dirA.appendingPathComponent("layout.json"))
    write(Data(repeating: 2, count: 500), to: dirA.appendingPathComponent("ink.drawing"))
    write(Data(repeating: 3, count: 50), to: dirA.appendingPathComponent("review.json"))
    write(Data(repeating: 4, count: 70), to: dirA.appendingPathComponent("feedback.json"))
    write(Data(repeating: 5, count: 300), to: dirA.appendingPathComponent("thumb.png"))
    write(Data(repeating: 6, count: 2_000), to: dirA.appendingPathComponent("annotated.pdf"))
    write(Data(repeating: 7, count: 77), to: dirA.appendingPathComponent(".drive-download-OLD"), modified: t.addingTimeInterval(-7200))
    write(Data(repeating: 8, count: 33), to: dirA.appendingPathComponent(".drive-download-NEW"), modified: t.addingTimeInterval(-60))
    backups(a, strokes: [10, 50, 30, 20, 25, 40])
    lib.add(a)
    let b = doc("Biologie", openedDaysAgo: 100)
    write(fakePDF(4_000, seed: 2), to: lib.files(for: b.id).original)
    lib.add(b)
    lib.moveToTrash(b.id)
    let c = doc("Chemie", openedDaysAgo: 10)
    write(fakePDF(500, seed: 3), to: lib.files(for: c.id).original)
    backups(c, strokes: [1, 2, 3, 4, 5])
    lib.add(c)
    let d = doc("Deutsch", openedDaysAgo: 100, unsent: true)
    write(fakePDF(500, seed: 4), to: lib.files(for: d.id).original)
    backups(d, strokes: [1, 2, 3, 4, 5])
    lib.add(d)
    let e = doc("Englisch", openedDaysAgo: 100)
    write(fakePDF(500, seed: 5), to: lib.files(for: e.id).original)
    backups(e, strokes: [9, nil, 1, 2, 3, 4])
    lib.add(e)
    write(Data(repeating: 9, count: 123), to: lib.store.incomingURL.appendingPathComponent("halb.pdf"), modified: t.addingTimeInterval(-7200))

    func size(_ url: URL) -> Int64 { LibraryStore.size(of: url) }
    let report = await lib.storageReport()
    let usage = report.documents[a.id]
    check(usage == LibraryStore.Usage(original: Int64(fakePDF(1_000, seed: 1).count), notes: 720, backups: size(dirA.appendingPathComponent("backups")),
                                      thumbnail: 300, export: 2_000, other: size(lib.files(for: a.id).meta) + 77 + 33),
          "one document by kind: original, notes, copies of them, picture, copy with notes, the rest (\(String(describing: usage)))")
    check(report.trash.total == size(lib.files(for: b.id).dir) && report.library == [a, c, d, e].reduce(LibraryStore.Usage()) { $0 + (report.documents[$1.id] ?? .init()) },
          "the trash on its own, the library as the sum of its documents")
    check(report.total == size(root) && report.leftovers == 123, "all of it adds up to what lies on disk (\(report.total) of \(size(root)))")

    // Copies of the notes: thinned only where it is clearly safe.
    let thinned = await lib.thinBackups()
    check(NotesBackup.entries(in: dirA).compactMap(\.strokes) == [50, 20, 25, 40], "not opened for 90 days, all in Drive: the newest three and the fullest stay")
    check(NotesBackup.entries(in: lib.files(for: c.id).dir).count == 5 && NotesBackup.entries(in: lib.files(for: d.id).dir).count == 5,
          "opened lately, or with notes not yet uploaded: untouched")
    check(NotesBackup.entries(in: lib.files(for: e.id).dir).map(\.strokes) == [9, nil, 2, 3, 4], "a copy of unknown size always stays")
    check(thinned == 3 * 200 + Int64(#"{"strokeCount":10}"#.utf8.count + #"{"strokeCount":30}"#.utf8.count + #"{"strokeCount":1}"#.utf8.count),
          "what it freed (\(thinned))")
    check(LibraryStore.backupsToThin(Array(NotesBackup.entries(in: dirA).prefix(3))).isEmpty, "three copies or fewer: nothing to thin")

    // Pictures and leftovers: the young download stays, the old ones go; in the temporary folder only the app's own
    // copies with notes on their way, older than an hour.
    let temporary = scratch("storage-tmp")
    let oldCopy = temporary.appendingPathComponent("\(UUID().uuidString).pdf"), youngCopy = temporary.appendingPathComponent("copy-\(UUID().uuidString).pdf")
    let foreign = temporary.appendingPathComponent("fremd.pdf"), oldPart = temporary.appendingPathComponent("drive-upload-\(UUID().uuidString).part")
    write(Data(repeating: 1, count: 11), to: oldCopy, modified: t.addingTimeInterval(-7200))
    write(Data(repeating: 2, count: 13), to: youngCopy, modified: t.addingTimeInterval(-60))
    write(Data(repeating: 3, count: 17), to: foreign, modified: t.addingTimeInterval(-7200))
    write(Data(repeating: 4, count: 19), to: oldPart, modified: t.addingTimeInterval(-7200))
    let cleared = await lib.removeThumbnailsAndCaches(temporary: temporary)
    check(cleared == 300 + 77 + 123 + 11 + 19 && !FileManager.default.fileExists(atPath: lib.files(for: a.id).thumbnail.path)
          && FileManager.default.fileExists(atPath: dirA.appendingPathComponent(".drive-download-NEW").path)
          && FileManager.default.fileExists(atPath: dirA.appendingPathComponent("ink.drawing").path)
          && !FileManager.default.fileExists(atPath: oldCopy.path) && !FileManager.default.fileExists(atPath: oldPart.path)
          && FileManager.default.fileExists(atPath: youngCopy.path) && FileManager.default.fileExists(atPath: foreign.path),
          "pictures and old leftovers go; notes, young downloads and files not the app's stay (\(cleared))")
    lib.emptyTrash()
    let emptied = await lib.storageReport()
    check(emptied.trash.total == 0 && lib.trash.isEmpty && lib.isGone(driveFileID: "DRIVE-Biologie") && emptied.total == size(root), "the trash emptied")
}

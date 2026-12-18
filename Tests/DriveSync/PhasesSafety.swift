import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  The safety of the notes and of the library (0.9.3): two writers of one copy with notes never overwrite each other
//  (NotesSync.swift), the copies with notes are found by their payload wherever they lie, the start journal, sticker
//  packs that merely went missing are not deleted everywhere, the copies of notes keep the fullest state, the index is
//  never replaced by an empty one it could not read, and two documents never share one copy in Drive.

/// A copy with notes as the app uploads it, `strokes` in its layout and `ink` as its ink.
func safetyNotesPDF(_ original: String, ink: String, strokes: Int, seed: UInt64) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("safety-\(UUID().uuidString).pdf")
    write(fakePDF(200, seed: seed), to: url)
    try PDFPayload(originalFileID: original, originalName: "Blatt", layout: Data("{\"strokeCount\":\(strokes)}".utf8),
                   ink: Data(ink.utf8)).append(to: url)
    return url
}

func safetyText(_ id: String) async -> String? {
    (await dump()).first { $0.id == id }.flatMap { $0.b64 }.flatMap { Data(base64Encoded: $0) }.flatMap { PDFPayload.read(fromData: $0) }
        .map { String(decoding: $0.ink ?? Data(), as: UTF8.self) }
}

extension PDFPayload {
    static func read(fromData data: Data) -> PDFPayload? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("payload-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try? data.write(to: url)
        return read(from: url)
    }
}

// MARK: notes-conflict: two writers of one copy with notes

@MainActor
func phaseNotesConflict() async throws {
    let folder = try await drive.ensureFolder(named: Config.appFolderName).id
    // The rule.
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    check(NotesSync.decide(remoteMD5: "a", remoteModified: t, known: "a", previousExport: nil, reference: nil, export: "b") == .overwrite,
          "Drive holds what was last uploaded here: overwritten")
    check(NotesSync.decide(remoteMD5: "c", remoteModified: t, known: "a", previousExport: "c", reference: t.addingTimeInterval(999), export: "b") == .conflict,
          "Drive holds something else than remembered: a conflict, whatever the times")
    check(NotesSync.decide(remoteMD5: "b", remoteModified: t, known: "a", previousExport: nil, reference: nil, export: "b") == .unchanged,
          "Drive holds these very bytes: nothing to write")
    check(NotesSync.decide(remoteMD5: "c", remoteModified: t, known: nil, previousExport: "c", reference: nil, export: "b") == .overwrite,
          "first upload after the update: the copy last uploaded from here is taken as seen")
    check(NotesSync.decide(remoteMD5: "c", remoteModified: t, known: nil, previousExport: "x", reference: t.addingTimeInterval(30), export: "b") == .overwrite,
          "… or one Drive changed no later than this library's last upload")
    check(NotesSync.decide(remoteMD5: "c", remoteModified: t.addingTimeInterval(600), known: nil, previousExport: "x", reference: t, export: "b") == .conflict,
          "… but one changed after it is someone else's: a conflict")
    check(NotesSync.decide(remoteMD5: "c", remoteModified: nil, known: nil, previousExport: nil, reference: nil, export: "b") == .conflict,
          "nothing known at all: a conflict rather than an overwrite")

    // Two devices on one copy, against the stand-in Drive.
    let first = try safetyNotesPDF("ORIG", ink: "A1", strokes: 3, seed: 1)
    let copy = try await drive.createPDF(name: Config.annotatedName(for: "Blatt"), parentID: folder, from: first)
    check(copy.md5Checksum == (try ImportLogic.md5(of: first)), "Drive tells the md5 of the copy as uploaded")
    var deviceA = copy.md5Checksum
    var deviceB = copy.md5Checksum
    // B writes and uploads: Drive held what B last saw.
    let fromB = try safetyNotesPDF("ORIG", ink: "B2", strokes: 5, seed: 2)
    let pushB = try await NotesSync.push(fromB, to: copy.id, export: try ImportLogic.md5(of: fromB), known: deviceB, previousExport: nil,
                                         reference: nil, drive: drive)
    guard case let .updated(afterB) = pushB else { check(false, "B overwrites its own last upload (\(pushB))"); return }
    deviceB = afterB.md5Checksum
    check(await safetyText(copy.id) == "B2", "B's notes in Drive")
    // A, with older notes, uploads later: never over B's.
    let writesBefore = await safetyWrites()
    let fromA = try safetyNotesPDF("ORIG", ink: "A3", strokes: 4, seed: 3)
    let pushA = try await NotesSync.push(fromA, to: copy.id, export: try ImportLogic.md5(of: fromA), known: deviceA, previousExport: nil,
                                         reference: nil, drive: drive)
    let writesAfter = await safetyWrites()
    if case let .conflict(remote) = pushA {
        check(remote.id == copy.id && remote.md5Checksum == afterB.md5Checksum, "A finds B's notes in Drive: a conflict")
    } else {
        check(false, "A finds B's notes in Drive: a conflict (\(pushA))")
    }
    let stillB = await safetyText(copy.id)
    check(stillB == "B2" && writesAfter == writesBefore, "B's notes stay exactly as they are, not one write")
    // What Sync.swift then does: A's notes into a copy of their own, both kept.
    let ownName = NotesSync.conflictName(for: "Blatt", tag: "3f2a9c1b")
    let own = try await drive.createPDF(name: ownName, parentID: folder, from: fromA)
    deviceA = own.md5Checksum
    let textA = await safetyText(own.id), textB = await safetyText(copy.id)
    check(textA == "A3" && textB == "B2", "both versions in Drive (\(textA ?? "-"), \(textB ?? "-"))")
    check(ownName == "Blatt (Notizen, 3f2a9c1b).pdf" && NotesSync.notesBase(of: ownName) == "Blatt" && DriveRecovery.isNotesName(ownName)
          && DriveRecovery.baseName(ownName) == "Blatt" && NotesSync.notesBase(of: "Blatt (Notizen).pdf") == "Blatt"
          && NotesSync.notesBase(of: "Blatt (2).pdf") == nil && NotesSync.notesBase(of: "Notizen (Notizen, ).pdf") == nil,
          "a conflict copy is known as a copy with notes of its document")
    // A goes on in its own copy, B in the first one: no more conflicts.
    let againA = try safetyNotesPDF("ORIG", ink: "A4", strokes: 6, seed: 4)
    let pushA2 = try await NotesSync.push(againA, to: own.id, export: try ImportLogic.md5(of: againA), known: deviceA, previousExport: nil,
                                          reference: nil, drive: drive)
    if case .updated = pushA2 {} else { check(false, "A continues in its own copy (\(pushA2))") }
    // The same bytes again: nothing written.
    let same = try await NotesSync.push(againA, to: own.id, export: try ImportLogic.md5(of: againA), known: nil, previousExport: nil,
                                        reference: nil, drive: drive)
    if case .unchanged = same {} else { check(false, "the same bytes are not uploaded again (\(same))") }
    _ = deviceB

    // First upload after the update (nothing remembered): annotated.pdf here is what Drive holds: taken, overwritten.
    let current = try ImportLogic.md5(of: againA)
    let fromA5 = try safetyNotesPDF("ORIG", ink: "A5", strokes: 7, seed: 5)
    let migrated = try await NotesSync.push(fromA5, to: own.id, export: try ImportLogic.md5(of: fromA5), known: nil, previousExport: current,
                                            reference: nil, drive: drive)
    if case .updated = migrated {} else { check(false, "after the update: the copy last uploaded from here is overwritten (\(migrated))") }
    // … but one another device wrote after this library's last upload is not.
    let fromA6 = try safetyNotesPDF("ORIG", ink: "A6", strokes: 8, seed: 6)
    let stale = try await NotesSync.push(fromA6, to: copy.id, export: try ImportLogic.md5(of: fromA6), known: nil, previousExport: "anderes",
                                         reference: Date(timeIntervalSince1970: 1_000_000), drive: drive)
    if case .conflict = stale {} else { check(false, "after the update: another device's newer upload is a conflict (\(stale))") }
    let stays = await safetyText(copy.id)
    check(stays == "B2", "… and stays")
    // A copy gone from Drive: told, not written.
    await put(["id": own.id, "trashed": true])
    let gone = try await NotesSync.push(fromA6, to: own.id, export: try ImportLogic.md5(of: fromA6), known: deviceA, previousExport: nil,
                                        reference: nil, drive: drive)
    check(gone == .vanished, "a copy in the Drive trash: vanished (\(gone))")

    // A copy with notes sorted into a folder of the app's folder, beside another of its name for another PDF: found
    // by its payload (M3).
    let sub = try await drive.ensureFolder(named: "Mathe", in: folder)
    let foreign = try safetyNotesPDF("ANDERES", ink: "x", strokes: 1, seed: 7)
    let mine = try safetyNotesPDF("ORIG-2", ink: "y", strokes: 1, seed: 8)
    _ = try await drive.createPDF(name: "Skript (Notizen).pdf", parentID: folder, from: foreign)
    let deep = try await drive.createPDF(name: "Skript (Notizen).pdf", parentID: sub.id, from: mine)
    let picked = await drive.notesCopy(named: "Skript (Notizen).pdf", of: "ORIG-2", scratch: scratch("safety-notes"))
    check(picked?.id == deep.id, "the copy with notes in a folder of the app's folder is found by its payload, past one of its name at the top")

    // What a copy carries, for the duplicates (M1): the same notes in another PDF have the same digest.
    let p1 = PDFPayload.read(from: try safetyNotesPDF("O", ink: "same", strokes: 2, seed: 9))!
    let p2 = PDFPayload.read(from: try safetyNotesPDF("O", ink: "same", strokes: 2, seed: 10))!
    let p3 = PDFPayload.read(from: try safetyNotesPDF("O", ink: "other", strokes: 2, seed: 11))!
    check(NotesSync.digest(of: p1) == NotesSync.digest(of: p2) && NotesSync.digest(of: p1) != NotesSync.digest(of: p3),
          "the digest tells the notes, not the PDF around them")
}

func safetyWrites() async -> Int {
    let (data, _) = try! await URLSession.shared.data(from: URL(string: base + "/_writes")!)
    return ((try? JSONSerialization.jsonObject(with: data)) as? [Any])?.count ?? 0
}

// MARK: launch-journal: one line per start, no secrets

@MainActor
func phaseLaunchJournal() async throws {
    let root = scratch("journal")
    let books = Library(root: root, defaults: suite("journal"))
    var report = LibraryStore.Report()
    report.source = .rebuilt
    report.recreated = [UUID()]
    let start = LaunchJournal.Start(date: Date(timeIntervalSince1970: 1_800_000_000), libraryID: books.store.identity().id,
                                    home: "/var/mobile/Containers/Data/Application/ABC", bundle: "/private/var/containers/Bundle/LC/PenPDF.app",
                                    environment: ["LC_HOME_PATH": "/x/y", "LC_HOME_UUID": "1234", "HOME": "/h", "GOOGLE_TOKEN": "geheim"],
                                    signedIn: false, documents: 3, localOnly: 2, trash: 1, orphans: 1, report: report)
    let line = LaunchJournal.line(start)
    check(line.contains(books.store.identity().id) && line.contains("LC_HOME_PATH=/x/y") && line.contains("LC_HOME_UUID=1234")
          && line.contains("nicht angemeldet") && line.contains("3 Dokumente") && line.contains("2 nur hier") && line.contains("rebuilt")
          && line.contains("1 ohne Ordner") && line.contains("/var/mobile/Containers/Data/Application/ABC") && line.contains("PenPDF.app"),
          "the start's line: library, folders, LC_ variables, sign-in, counts, the check (\(line))")
    check(!line.contains("geheim") && !line.contains("GOOGLE_TOKEN") && !line.contains("HOME=/h"), "nothing of the environment but LC_*")
    for n in 0..<(LaunchJournal.maxLines + 20) { LaunchJournal.append("Zeile \(n)\nzweite", in: root) }
    let lines = LaunchJournal.read(in: root).split(separator: "\n")
    check(lines.count == LaunchJournal.maxLines && lines.last == "Zeile \(LaunchJournal.maxLines + 19) zweite" && lines.first == "Zeile 20 zweite",
          "only the newest lines stay, one line each (\(lines.count))")

    // D2, D3: the library a document came into; what lies only here.
    let doc = books.add(Doc(name: "Neu", driveFileID: "local-x", driveParentID: nil))
    check(doc.addedIn == books.store.identity().id, "a document notes the library it came into")
    let reread = Library(root: root, defaults: suite("journal-2"))
    check(reread.doc(doc.id)?.addedIn == books.store.identity().id, "… in its entry and meta.json")
    var notes = Doc(name: "N", driveFileID: "D", driveParentID: nil)
    notes.changeCounter = 2
    check(notes.onlyOnThisDevice, "notes never uploaded: only here")
    notes.annotatedFileID = "C"
    check(!notes.onlyOnThisDevice, "once a copy with notes is in Drive: not only here")
    check(doc.onlyOnThisDevice, "an import not yet uploaded: only here")
}

// MARK: library-safety: index, entries, copies of notes

@MainActor
func phaseLibrarySafety() async throws {
    // L3: the fullest copy of the notes stays, however many lighter ones come after it.
    let dir = scratch("safety-backups")
    func state(_ strokes: Int) {
        write(Data("{\"strokeCount\":\(strokes)}".utf8), to: dir.appendingPathComponent("layout.json"))
        write(Data("ink \(strokes)".utf8), to: dir.appendingPathComponent("ink.drawing"))
    }
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    state(900)
    NotesBackup.keep(in: dir, now: t0)
    for step in 1...14 {
        state(step)
        NotesBackup.keep(in: dir, now: t0.addingTimeInterval(Double(step) * 3600))
    }
    let kept = NotesBackup.entries(in: dir).map(\.strokes)
    check(kept.first == 900 && kept.count == NotesBackup.limit + 1, "the fullest copy is never pushed out (\(kept))")

    // L4: notes the export would read as none.
    let bare = scratch("safety-incomplete")
    check(!NotesSync.incompleteNotes(in: bare), "no notes: nothing incomplete")
    write(Data("x".utf8), to: bare.appendingPathComponent("ink.drawing"))
    check(NotesSync.incompleteNotes(in: bare), "ink without its layout: incomplete")
    write(Data("{}".utf8), to: bare.appendingPathComponent("layout.json"))
    check(!NotesSync.incompleteNotes(in: bare), "with its layout: complete")
    let legacy = scratch("safety-legacy")
    write(Data("x".utf8), to: legacy.appendingPathComponent("ink/0.drawing"))
    check(!NotesSync.incompleteNotes(in: legacy), "the oldest format needs no layout")

    // L4: an entry taken back whose notes are only in its copies: put back first, then they go up.
    let root = scratch("safety-library")
    var books = Library(root: root, defaults: suite("safety-1"))
    let orphanID = UUID()
    let orphanDir = books.store.directory(for: orphanID)
    write(fakePDF(1_000, seed: 30), to: orphanDir.appendingPathComponent("original.pdf"))
    write(Data("{\"strokeCount\":77}".utf8), to: orphanDir.appendingPathComponent("backups/20261101-101010/layout.json"))
    write(Data("ink 77".utf8), to: orphanDir.appendingPathComponent("backups/20261101-101010/ink.drawing"))
    write(Data("lose ink".utf8), to: orphanDir.appendingPathComponent("ink.drawing"))
    books = Library(root: root, defaults: suite("safety-2"))
    let orphan = books.orphans.first { $0.id == orphanID }
    let recovered = orphan.flatMap { books.recover($0) }
    let layout = try? String(contentsOf: orphanDir.appendingPathComponent("layout.json"), encoding: .utf8)
    let keptInk = ((try? FileManager.default.contentsOfDirectory(atPath: orphanDir.path)) ?? []).filter { $0.hasPrefix("ink.kept-") }
    check(recovered?.changeCounter == 1 && layout?.contains("77") == true && !NotesSync.incompleteNotes(in: orphanDir),
          "taken back: its notes from the newest copy, then they go up")
    check(keptInk.count == 1, "ink without its layout is kept aside, not overwritten")

    // L5: the same PDF imported again for a document whose original was lost: its bytes take the original's place.
    let source = scratch("safety-in").appendingPathComponent("Skript.pdf")
    write(fakePDF(3_000, seed: 31), to: source)
    let prepared = try ImportLogic.prepare(staged: try ImportLogic.stage(source, in: books.store.incomingURL), name: "Skript.pdf", validate: { _ in nil })
    let first = try books.adopt(prepared, duplicate: nil, fallback: "x").doc
    try FileManager.default.removeItem(at: books.files(for: first.id).original)
    let again = try ImportLogic.prepare(staged: try ImportLogic.stage(source, in: books.store.incomingURL), name: "Skript.pdf", validate: { _ in nil })
    let found = ImportLogic.duplicate(of: again.content, among: books.knownOriginals())
    let result = try books.adopt(again, duplicate: found.id, fallback: "x")
    check(result == .existing(books.doc(first.id)!) && books.hasOriginal(first.id)
          && (try? Data(contentsOf: books.files(for: first.id).original)) == (try? Data(contentsOf: source)),
          "an import of a document whose original was lost puts the original back")

    // L6: two documents on one copy in Drive: the younger lets go of it.
    var older = Doc(name: "Alt", driveFileID: "O1", driveParentID: nil)
    older.added = t0
    older.annotatedFileID = "NOTES"
    older.originalCopyID = "COPY"
    var younger = Doc(name: "Jung", driveFileID: "O2", driveParentID: nil)
    younger.added = t0.addingTimeInterval(60)
    younger.annotatedFileID = "NOTES"
    younger.originalCopyID = "COPY"
    younger.notesMD5 = "m"
    books.add(older)
    books.add(younger)
    write(Data("{}".utf8), to: books.files(for: younger.id).dir.appendingPathComponent("layout.json"))
    books.saveNow()
    books = Library(root: root, defaults: suite("safety-3"))
    check(books.doc(older.id)?.annotatedFileID == "NOTES" && books.doc(older.id)?.originalCopyID == "COPY",
          "the older keeps its copies")
    check(books.doc(younger.id)?.annotatedFileID == nil && books.doc(younger.id)?.notesMD5 == nil && books.doc(younger.id)?.originalCopyID == nil
          && books.doc(younger.id)?.needsSync == true && books.report.detached == [younger.id],
          "the younger lets go of them and uploads its notes into a copy of its own")

    // L6: one entry of the index that cannot be read does not take the others with it.
    books.saveNow()
    let index = books.store.indexURL
    var entries = try JSONSerialization.jsonObject(with: Data(contentsOf: index)) as! [[String: Any]]
    let count = entries.count
    entries[0]["changeCounter"] = "kaputt"
    try JSONSerialization.data(withJSONObject: entries).write(to: index)
    books = Library(root: root, defaults: suite("safety-4"))
    check(books.docs.count + books.trash.count == count && books.report.unreadableEntries == 1 && books.report.keptUnreadable,
          "a damaged entry: the others read, it comes from its meta.json, the index kept aside (\(books.docs.count) of \(count))")

    // L6: an index that is there but cannot be read is no empty library: nothing written, nothing synced.
    let before = try Data(contentsOf: index)
    chmod(index.path, 0)
    let locked = Library(root: root, defaults: suite("safety-5"))
    chmod(index.path, 0o644)
    check(locked.readOnly && locked.docs.isEmpty && locked.saveFailure != nil, "unreadable index: read-only, told")
    locked.add(Doc(name: "Neu", driveFileID: "N", driveParentID: nil))
    locked.saveNow()
    check((try? Data(contentsOf: index)) == before, "… and nothing written over it")

    // L2: a write that fails is told, and tried again.
    books = Library(root: root, defaults: suite("safety-6"))
    let target = books.docs.first!
    chmod(books.store.directory(for: target.id).path, 0o555)
    books.update(target.id) { $0.lastPage = 42 }
    books.saveNow()
    try await Task.sleep(nanoseconds: 100_000_000)
    check(books.saveFailure != nil, "a meta.json that cannot be written: told in the library")
    chmod(books.store.directory(for: target.id).path, 0o755)
    try await Task.sleep(nanoseconds: 5_600_000_000)
    let meta = try? Data(contentsOf: books.store.metaURL(for: target.id))
    check(books.saveFailure == nil && meta.flatMap(LibraryStore.decodeDoc)?.lastPage == 42, "… and written once it can be")
}

// MARK: sticker-vanish: packs missing here are fetched again, not deleted everywhere

@MainActor
func phaseStickerVanish() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("vanish-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let defaults = UserDefaults(suiteName: "vanish-a")!
    defaults.removePersistentDomain(forName: "vanish-a")
    defer { defaults.removePersistentDomain(forName: "vanish-a") }
    let store = StickerStore(directory: root.appendingPathComponent("a"))
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let pack = try store.addPack(name: "Tiere", images: [extrasPNG(1), extrasPNG(2)], now: t0)!
    let picture = try store.add(extrasPNG(3), toPack: StickerStore.ownPack, name: "Eigene", now: t0)
    _ = try store.add(extrasPNG(4), toPack: StickerStore.ownPack, name: "Eigene", now: t0)
    var report = try await StickerCloud.sync(drive: drive, store: store, defaults: defaults, now: t0)
    check(report.uploaded == 2, "both packs up: \(report)")

    // The folder cannot be listed: the pass waits, nothing is deleted.
    chmod(store.directory.path, 0)
    report = try await StickerCloud.sync(drive: drive, store: store, defaults: defaults, now: t0.addingTimeInterval(60))
    chmod(store.directory.path, 0o755)
    var state = StickerCloud.load(defaults)
    check(report == StickerCloud.Report() && state.deleted.isEmpty, "a folder that cannot be listed: no pass, no tombstones")

    // The folder gone (another data container with these settings, a folder lost): fetched again, nothing deleted.
    try FileManager.default.removeItem(at: store.directory)
    report = try await StickerCloud.sync(drive: drive, store: store, defaults: defaults, now: t0.addingTimeInterval(120))
    state = StickerCloud.load(defaults)
    let files = await dump()
    check(state.deleted.isEmpty && report.trashed == 0 && !live("\(pack.id).zip", in: files).isEmpty, "packs missing here: no tombstone, Drive's zips stay (\(report))")
    check(report.downloaded == 2 && store.packs().count == 2
          && store.packs().first { $0.id == StickerStore.ownPack }?.stickers.contains(picture) == true,
          "… and they come back from Drive (\(store.packs().map(\.id)))")

    // A picture of "Eigene" missing without being deleted: joined in again, not deleted everywhere.
    try FileManager.default.removeItem(at: store.imageURL(pack: StickerStore.ownPack, name: picture))
    report = try await StickerCloud.sync(drive: drive, store: store, defaults: defaults, now: t0.addingTimeInterval(180))
    state = StickerCloud.load(defaults)
    check(state.deleted.isEmpty && store.packs().first { $0.id == StickerStore.ownPack }?.stickers.contains(picture) == true,
          "a picture missing here comes back, no tombstone (\(report))")

    // Deleted by the user: still deleted everywhere.
    store.deletePack(pack.id, now: t0.addingTimeInterval(200))
    store.deleteSticker(picture, inPack: StickerStore.ownPack, now: t0.addingTimeInterval(200))
    report = try await StickerCloud.sync(drive: drive, store: store, defaults: defaults, now: t0.addingTimeInterval(240))
    state = StickerCloud.load(defaults)
    check(state.deleted[pack.id] != nil && state.deleted[StickerCloud.pictureKey(StickerStore.ownPack, picture)] != nil && report.trashed == 1,
          "what the user deleted gets its tombstones and its zip goes to the trash (\(report))")
}

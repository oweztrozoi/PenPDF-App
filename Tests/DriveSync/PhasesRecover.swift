import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  Nothing the app put into Drive is lost to the library (LibraryRecover.swift, ConfigStore.swift): an imported PDF
//  survives a new start on the same library; a new data container (another installation, `recover-fresh`) gets every
//  document back with its notes, from the configuration file and from the app's own files in Drive, none doubled; the
//  documents of two configuration files are a union; one PDF uploaded several times is one document with its newest
//  notes; what lies in the trash or was deleted here does not come back; the look into Drive is bounded and not done
//  at every start.

/// The app's folder "PenPDF" in the stand-in's Drive, made when missing.
func recoverAppFolder() async throws -> String { try await drive.ensureFolder(named: Config.appFolderName).id }

/// A copy with notes as the app uploads it: a PDF with the payload naming `original`, `amount` bytes of ink.
func recoverNotesPDF(_ original: String, name: String, amount: Int, seed: UInt64) throws -> Data {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(UUID().uuidString).pdf")
    defer { try? FileManager.default.removeItem(at: url) }
    write(fakePDF(2_000, seed: seed), to: url)
    try PDFPayload(originalFileID: original, originalName: name, layout: Data("{}".utf8), ink: Data(repeating: 7, count: amount)).append(to: url)
    return try Data(contentsOf: url)
}

/// What AppModel.restore does, without PDFKit: the original (else the app's copy of it) downloaded, the document added
/// with the notes copy the configuration names.
@MainActor
func recoverRestore(_ document: ConfigDocument) async throws -> Bool {
    guard let source = try await DriveTreeSync.restoreSource(document, drive: drive) else { return false }
    let id = UUID()
    let files = try library.prepareFiles(for: id)
    try await drive.download(fileID: source.file.id, to: files.original, progress: nil)
    var doc = Doc(name: document.name, driveFileID: document.driveFileID, driveParentID: nil)
    doc.id = id
    doc.annotatedFileID = document.notesFileID
    doc.originalCopyID = document.originalCopyID
    library.add(doc, origin: .restored)
    library.applyState(document, to: id)
    return true
}

func recoverLog() async -> [String] {
    let (data, _) = try! await URLSession.shared.data(from: URL(string: base + "/_log")!)
    // The stand-in's own paths (the log asked for itself) are no requests of the app.
    return (((try? JSONSerialization.jsonObject(with: data)) as? [String]) ?? []).filter { !$0.contains(" /_") }
}

func recoverRequests() async -> Int { await recoverLog().count }

/// Imports a PDF from outside Drive as the app does (Library.adopt), then puts its original into the app's folder as
/// AppModel.upload does, and tells the configuration at once.
@MainActor
func recoverImport(_ name: String, seed: UInt64, store: ConfigStore, upload: Bool = true) async throws -> Doc {
    let source = scratch("recover-in").appendingPathComponent("\(name).pdf")
    write(fakePDF(4_000, seed: seed), to: source)
    let prepared = try ImportLogic.prepare(staged: try ImportLogic.stage(source, in: library.store.incomingURL), name: "\(name).pdf",
                                           validate: { _ in nil })
    let doc = try library.adopt(prepared, duplicate: nil, fallback: "Eingefügt").doc
    guard upload else { return doc }
    let folder = try await recoverAppFolder()
    let original = try await drive.createPDF(name: "\(doc.name).pdf", parentID: folder, from: library.files(for: doc.id).original)
    library.update(doc.id) {
        $0.driveFileID = original.id
        $0.originalCopyID = original.id
        $0.originalPending = nil
        $0.lastSynced = Date()
    }
    library.saveNow()
    await store.originalUploaded()
    return library.doc(doc.id)!
}

func recoverListed() async -> [String] {
    ConfigLogic.values(from: (await remoteConfig())?.json ?? [:]).documents.map(\.name).sorted()
}

// MARK: recover: an imported PDF survives a new start; a new data container gets everything back

@MainActor
func phaseRecover() async throws {
    let store = ConfigStore(library: library)
    store.drive = { drive }
    store.restore = { try await recoverRestore($0) }
    await store.reconcile()

    // Not uploaded yet: not listed (no place in Drive), shown as waiting.
    let waiting = try await recoverImport("Skript", seed: 1, store: store, upload: false)
    store.collect()
    await store.push()
    let before = await recoverListed()
    check(waiting.originalPending == true && !before.contains("Skript"), "an import not yet in Drive is not listed")
    library.moveToTrash(waiting.id)
    library.deleteForGood([waiting.id])

    // Uploaded: listed at once, before any timer (the push right after the upload).
    let plain = try await recoverImport("Vorlesung 1", seed: 2, store: store)
    let listedNow = await recoverListed()
    check(listedNow == ["Vorlesung 1"], "listed as soon as its original is in Drive, without waiting (\(listedNow))")
    let written = try await recoverImport("Übung 2", seed: 3, store: store)
    let notesFile = scratch("recover-in").appendingPathComponent("n.pdf")
    write(try recoverNotesPDF(written.driveFileID, name: written.name, amount: 300, seed: 4), to: notesFile)
    let notes = try await drive.createPDF(name: Config.annotatedName(for: written.name), parentID: try await recoverAppFolder(), from: notesFile)
    library.update(written.id) { $0.annotatedFileID = notes.id; $0.changeCounter = 3; $0.syncedCounter = 3 }
    library.saveNow()
    store.collect()
    await store.push()

    // Lost from the file (the app killed between upload and push in earlier versions): only in Drive.
    let folder = try await recoverAppFolder()
    let lost = await put(["name": "Altklausur.pdf", "mimeType": "application/pdf", "parents": [folder], "b64": fakePDF(3_000, seed: 5).base64EncodedString(),
                          "ownedByMe": true])
    await put(["name": "Altklausur (Notizen).pdf", "mimeType": "application/pdf", "parents": [folder], "ownedByMe": true,
               "b64": try recoverNotesPDF(lost.id, name: "Altklausur", amount: 500, seed: 6).base64EncodedString()])

    // The same library started anew: both there, the one with notes too.
    library.saveNow()
    let again = Library(root: library.store.root, defaults: suite("recover-again"))
    check(again.doc(plain.id)?.driveFileID == plain.driveFileID && again.doc(written.id)?.annotatedFileID == notes.id && again.docs.count == 2,
          "a new start on the same library: the imports are there, with and without notes")
    check(library.store.identity() == library.store.identity() && UUID(uuidString: library.store.identity().id) != nil,
          "the library has one ID, made once")
    check(await recoverListed() == ["Vorlesung 1", "Übung 2"].sorted(), "the file lists both imports")

    check(install("recover-fresh"), "a new data container with this Drive gets every document back, none doubled")
}

@MainActor
func phaseRecoverFresh() async throws {
    let store = ConfigStore(library: library)
    store.drive = { drive }
    store.restore = { try await recoverRestore($0) }
    await store.reconcile()
    check(library.docs.map(\.name).sorted() == ["Vorlesung 1", "Übung 2"].sorted(), "the documents the file lists are back (\(library.docs.map(\.name)))")
    check(store.otherLibrary?.missing == 2, "the file was written by another library that had documents this one lacked")

    let recovery = DriveRecovery(url: library.store.root.appendingPathComponent("drive-recovery.json"))
    check(recovery.due(force: false), "a new library looks into Drive at its first sync")
    let before = await recoverRequests()
    let found = try await recovery.scan(drive: drive, library: library, listed: store.listedDocuments)
    let cost = await recoverRequests() - before
    check(found.map(\.name) == ["Altklausur"], "the look into Drive finds the one the file lost (\(found.map(\.name)))")
    check(cost <= 4, "it costs a few requests: the folder, its list, one copy with notes read (\(cost))")
    let restored = await store.enqueueRestore(found)
    let back = library.docs.first { $0.name == "Altklausur" }
    check(restored == 1 && back?.annotatedFileID == found.first?.notesFileID && back?.annotatedFileID != nil, "brought back with its notes")
    check(library.docs.count == 3 && Set(library.docs.map(\.driveFileID)).count == 3, "every document once")
    check(!recovery.due(force: false), "not again at the next start of the day")
    store.collect()
    await store.push()
    try await Task.sleep(nanoseconds: 2_600_000_000)   // the file written after the restore, before counting
    let quiet = await recoverRequests()
    check(try await recovery.scan(drive: drive, library: library, listed: store.listedDocuments).isEmpty, "asked again: nothing more")
    let again = await recoverLog().dropFirst(quiet)
    check(again.count <= 2, "the copies with notes already read are not downloaded again (\(again))")
    check(await recoverListed() == ["Altklausur", "Vorlesung 1", "Übung 2"].sorted(), "the file lists all three again")
}

// MARK: recover-union: the documents of an older file and the library's are a union

@MainActor
func phaseRecoverUnion() async throws {
    var remote: [String: Remote] = [:]
    for name in ["A", "B", "C", "T"] {
        remote[name] = await put(["name": "\(name).pdf", "mimeType": "application/pdf", "parents": ["root"], "text": "%PDF-\(name)"])
    }
    let a = addDoc("A", fileID: remote["A"]!.id, page: 1, zoom: nil)
    let t = addDoc("T", fileID: remote["T"]!.id, page: 0, zoom: nil)
    let first = ConfigStore(library: library)
    first.drive = { drive }
    await first.reconcile()
    library.moveToTrash(t.id)

    // Another library wrote the file before this one's last change, listing B, C and T (in the trash here).
    guard let current = await remoteConfig() else { return check(false, "a configuration in Drive") }
    var json = current.json
    json["files"] = ["B", "C", "T"].map { ["drive_file_id": remote[$0]!.id, "name": $0, "page": 2] }
    json["updated_at"] = ConfigLogic.isoString(Date().addingTimeInterval(-3600))
    json["written_by"] = "ANDERE-ABLAGE"
    await put(["id": current.file.id, "text": String(decoding: ConfigLogic.encode(json)!, as: UTF8.self)])
    _ = addDoc("D", fileID: "LOCAL-D", page: 0, zoom: nil)   // a change here: this library is the newer one

    var fetched: [String] = []
    let next = ConfigStore(library: library)
    next.drive = { drive }
    next.restore = { document in
        fetched.append(document.name)
        _ = addDoc(document.name, fileID: document.driveFileID, page: document.page, zoom: nil)
        return true
    }
    await next.reconcile()
    check(fetched.sorted() == ["B", "C"], "local newer: what only the file lists comes back, not what lies in the trash here (\(fetched))")
    check(library.doc(a.id) != nil && library.trashed(t.id) != nil, "the library's own stay; the trashed one stays in the trash")
    next.collect()
    await next.push()
    var listed = await recoverListed()
    check(listed == ["A", "B", "C", "D"], "both lists end up in Drive (\(listed))")
    let writer = await remoteConfig()?.json["written_by"] as? String
    check(writer == library.store.identity().id, "the file names this library as its writer")

    // Drive newer, without D: D stays and goes into the file.
    guard let later = await remoteConfig() else { return check(false, "a configuration in Drive") }
    json = later.json
    json["files"] = ["A", "B", "C"].map { ["drive_file_id": remote[$0]!.id, "name": $0, "page": 4] }
    json["updated_at"] = ConfigLogic.isoString(Date().addingTimeInterval(3600))
    await put(["id": later.file.id, "text": String(decoding: ConfigLogic.encode(json)!, as: UTF8.self)])
    let third = ConfigStore(library: library)
    third.drive = { drive }
    third.restore = { _ in true }
    await third.reconcile()
    check(library.doc(driveFileID: "LOCAL-D") != nil && library.doc(a.id)?.lastPage == 3, "Drive newer: its state taken, the library's own kept (D \(library.doc(driveFileID: "LOCAL-D") != nil), page \(library.doc(a.id)?.lastPage ?? -1))")
    listed = await recoverListed()
    check(listed == ["A", "B", "C", "D"], "… and written back into the file (\(listed))")
}

// MARK: recover-dups: one PDF uploaded three times, two copies with notes

@MainActor
func phaseRecoverDups() async throws {
    // "Empty" (may go with the rest) only without strokes, sticker pictures (scanned pages) and a table of contents.
    let noStrokes = Data(#"{"strokeCount":0}"#.utf8)
    check(DriveNotesInfo.read(PDFPayload(originalFileID: "o", originalName: "n", layout: noStrokes, ink: nil)).isEmpty,
          "no strokes, nothing else: empty")
    check(!DriveNotesInfo.read(PDFPayload(originalFileID: "o", originalName: "n", layout: noStrokes, ink: nil,
                                          stickers: [String(repeating: "a", count: 32) + ".png": Data([1])])).isEmpty
          && !DriveNotesInfo.read(PDFPayload(originalFileID: "o", originalName: "n", layout: noStrokes, ink: nil, outline: Data("{}".utf8))).isEmpty
          && !DriveNotesInfo(original: "o", name: "n", amount: 1, digest: "d", strokes: 0).isEmpty && !DriveNotesInfo.read(nil).isEmpty,
          "scanned pages or a table of contents, or read by an older version: not empty")
    let folder = try await recoverAppFolder()
    let sub = await put(["name": "Mathe", "mimeType": DriveFile.folderMimeType, "parents": [folder]])
    let content = fakePDF(5_000, seed: 21)
    var originals: [Remote] = []
    for (n, parent) in [folder, folder, sub.id].enumerated() {
        originals.append(await put(["name": "Analysis.pdf", "mimeType": "application/pdf", "parents": [parent], "ownedByMe": true,
                                    "b64": content.base64EncodedString(), "createdTime": "2026-11-0\(n + 1)T10:00:00.000Z"]))
    }
    let older = await put(["name": "Analysis (Notizen).pdf", "mimeType": "application/pdf", "parents": [folder], "ownedByMe": true,
                           "modifiedTime": "2026-11-10T10:00:00.000Z",
                           "b64": try recoverNotesPDF(originals[0].id, name: "Analysis", amount: 900, seed: 22).base64EncodedString()])
    let newest = await put(["name": "Analysis (Notizen).pdf", "mimeType": "application/pdf", "parents": [sub.id], "ownedByMe": true,
                            "modifiedTime": "2026-11-20T10:00:00.000Z",
                            "b64": try recoverNotesPDF(originals[2].id, name: "Analysis", amount: 100, seed: 23).base64EncodedString()])
    // The same notes as the newest, in a PDF of its own (uploaded twice): nothing of its own, may go.
    let twin = await put(["name": "Analysis (Notizen).pdf", "mimeType": "application/pdf", "parents": [folder], "ownedByMe": true,
                          "modifiedTime": "2026-11-15T10:00:00.000Z",
                          "b64": try recoverNotesPDF(originals[2].id, name: "Analysis", amount: 100, seed: 26).base64EncodedString()])
    // A PDF deleted for good here, and one in the trash here: neither comes back.
    let deleted = await put(["name": "Weg.pdf", "mimeType": "application/pdf", "parents": [folder], "ownedByMe": true,
                             "b64": fakePDF(800, seed: 24).base64EncodedString()])
    let trashed = await put(["name": "Papierkorb.pdf", "mimeType": "application/pdf", "parents": [folder], "ownedByMe": true,
                             "b64": fakePDF(900, seed: 25).base64EncodedString()])
    let gone = addDoc("Weg", fileID: deleted.id, page: 0, zoom: nil)
    library.moveToTrash(gone.id)
    library.deleteForGood([gone.id])
    let binned = addDoc("Papierkorb", fileID: trashed.id, page: 0, zoom: nil)
    library.moveToTrash(binned.id)

    let recovery = DriveRecovery(url: library.store.root.appendingPathComponent("drive-recovery.json"))
    let found = try await recovery.scan(drive: drive, library: library, listed: [])
    check(found.count == 1, "three uploads of one PDF and two copies with notes: one document (\(found.map(\.name)))")
    check(found.first?.notesFileID == newest.id && found.first?.driveFileID == originals[2].id && found.first?.folder == ["Mathe"],
          "with the newest notes, on the original they were written on, in its folder")
    let group = recovery.state.groups.first { $0.name == "Analysis" }
    check(recovery.state.groups.count == 1 && group?.files.count == 6, "the overview: one group of six files")
    check(Set(group?.trashable.map(\.id) ?? []) == [originals[0].id, originals[1].id, twin.id],
          "the rest may go to the Drive trash, never the newest notes nor their original, a copy of the same notes may (\(group?.trashable.map(\.name) ?? []))")
    check(group?.choosable.map(\.id) == [older.id] && group?.files.first { $0.id == older.id }?.uniqueNotes == true,
          "older notes of their own (another device's, perhaps) never go with the rest: only by the user's own choice")

    // Brought back: then the PDF is known, also by md5 for a document holding the same content.
    var doc = Doc(name: "Analysis", driveFileID: found[0].driveFileID, driveParentID: nil)
    doc.annotatedFileID = found[0].notesFileID
    write(content, to: library.files(for: doc.id).original)
    library.add(doc)
    check(try await recovery.scan(drive: drive, library: library, listed: []).isEmpty, "once in the library: not found again")
    let used = recovery.state.groups.first?.files.filter(\.used).map(\.id).sorted()
    check(used == [newest.id, originals[2].id].sorted(), "the overview names the files the library uses")

    // Imported again from outside Drive: the file in Drive is taken, with its newest notes, nothing uploaded.
    let scratchDir = scratch("recover-adopt")
    let md5 = try ImportLogic.md5(of: library.files(for: doc.id).original)
    check(md5 == originals[2].md5Checksum, "the MD5 here is Drive's md5Checksum")
    let adoption = try await DriveRecovery.existing(name: "Analysis", size: Int64(content.count), md5: md5, drive: drive, scratch: scratchDir)
    check(adoption?.driveFileID == originals[2].id && adoption?.notes?.id == newest.id && adoption?.payload != nil,
          "a PDF imported again takes the upload its newest notes were written on")
    let other = try await DriveRecovery.existing(name: "Analysis", size: 9, md5: md5, drive: drive, scratch: scratchDir)
    check(other == nil,
          "another content of the name is not taken")

    // A file picked by its ID gets the notes written on it, not the newest of the name.
    let picked = await drive.notesCopy(named: "Analysis (Notizen).pdf", of: originals[0].id, scratch: scratchDir)
    check(picked?.id == older.id,
          "among copies of one name, the one whose payload names the picked file")
}

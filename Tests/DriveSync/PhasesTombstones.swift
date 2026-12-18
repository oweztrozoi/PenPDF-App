import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  A document the user deleted does not come back in another library (DocumentTombstone, ConfigStore.swift,
//  LibraryRecover.swift). Replays what happened in LiveContainer: library A has four documents and puts one into its
//  trash; a new library B, which never knew it, writes the configuration file; an older version (1.0.0) in yet another
//  library lists the document again, since it took it in from its files left in the app's Drive folder; a new library C
//  must still not have it. Taken back from the trash in A, a new library D has it again; deleted for good in A, a new
//  library E has it not. Nothing in Drive is touched. And what the line below a tile says (TileStatus).

let tombstoneDeleted = "Kariert 26.11.2026"

func tombstoneRemoved() async -> Set<String> {
    Set((DocumentTombstones.list(from: (await remoteConfig())?.json["files_removed"]) ?? []).map(\.driveFileID))
}

/// Another library writes the file: `change` on what lies in Drive now, an hour newer than anything here.
func tombstoneOtherWrites(_ writer: String, hours: Double = 1, _ change: (inout [String: Any]) -> Void) async {
    guard let current = await remoteConfig() else { return check(false, "a configuration in Drive") }
    var json = current.json
    change(&json)
    json["updated_at"] = ConfigLogic.isoString(Date().addingTimeInterval(hours * 3600))
    json["written_by"] = writer
    await put(["id": current.file.id, "text": String(decoding: ConfigLogic.encode(json)!, as: UTF8.self)])
}

@MainActor
func phaseTombstones() async throws {
    // The rules alone.
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    func stone(_ id: String, days: Double) -> DocumentTombstone { DocumentTombstone(driveFileID: id, date: t.addingTimeInterval(-days * 86_400)) }
    var merged = DocumentTombstones.merged([[stone("A", days: 5), stone("B", days: 400)], [stone("A", days: 2), stone("", days: 1)]], revived: [:], now: t)
    check(merged == [stone("A", days: 2)], "one per document, the latest; none older than a year, none without an ID (\(merged))")
    merged = DocumentTombstones.merged([[stone("A", days: 5), stone("C", days: 5)]], revived: ["A": t.addingTimeInterval(-4 * 86_400), "C": t.addingTimeInterval(-6 * 86_400)], now: t)
    check(merged == [stone("C", days: 5)], "brought back by hand after its deletion: no longer deleted; before it: still deleted")
    merged = DocumentTombstones.merged([(0..<700).map { stone("D\($0)", days: Double($0) / 10) }], revived: [:], now: t)
    check(merged.count == DocumentTombstones.maxCount && merged.first?.driveFileID == "D0" && merged.last?.driveFileID == "D499",
          "at most \(DocumentTombstones.maxCount), the newest")
    check(DocumentTombstones.lifetime >= 90 * 86_400, "kept at least 90 days")
    let parsed = DocumentTombstones.list(from: (DocumentTombstones.json([stone("A", days: 1)]) as [Any]) + [["drive_file_id": 3, "at": "x"] as [String: Any], "nichts"])
    check(parsed == [stone("A", days: 1)], "read back from the file; what is not valid is left out")
    var values = ConfigValues()
    values.documents = [ConfigDocument(driveFileID: "X", name: "X", revived: t)]
    values.documentsRemoved = [stone("Y", days: 1)]
    let raw = ConfigLogic.compose(raw: [:], values: values, updatedAt: t, appVersion: "1")
    let back = ConfigLogic.values(from: raw)
    check(back.documentsRemoved == values.documentsRemoved && back.documents.first?.revived == t, "the file keeps the deletions and when a document was brought back")
    check(ConfigLogic.values(from: [:]).documentsRemoved == nil, "a file of an older version has none")
    var older = raw
    older["files_removed"] = nil
    check(ConfigLogic.baseline(older, folders: [], documentFolders: [:], removed: [stone("Y", days: 1)])
            == ConfigLogic.baseline(raw, folders: [], documentFolders: [:]),
          "the deletions of this library count as in a file of an older version: the first start after the update is no change")

    // Library A: four documents, their originals uploaded into the app's folder by the app; one with notes.
    let store = ConfigStore(library: library)
    store.drive = { drive }
    store.restore = { try await recoverRestore($0) }
    await store.reconcile()
    var docs: [String: Doc] = [:]
    for (n, name) in ["Mathe", "Physik", "Chemie", tombstoneDeleted].enumerated() {
        docs[name] = try await recoverImport(name, seed: UInt64(40 + n), store: store)
    }
    let kariert = docs[tombstoneDeleted]!
    let notesFile = scratch("tombstones").appendingPathComponent("n.pdf")
    write(try recoverNotesPDF(kariert.driveFileID, name: kariert.name, amount: 200, seed: 50), to: notesFile)
    let notes = try await drive.createPDF(name: Config.annotatedName(for: kariert.name), parentID: try await recoverAppFolder(), from: notesFile)
    library.update(kariert.id) { $0.annotatedFileID = notes.id; $0.changeCounter = 2; $0.syncedCounter = 2; $0.copyInAppFolder = true }
    library.saveNow()
    store.collect()
    await store.push()
    check(await recoverListed() == ["Chemie", "Mathe", "Physik", tombstoneDeleted].sorted(), "A: all four listed")

    // Into the trash in A: no longer listed, named as deleted; its files stay in Drive.
    library.moveToTrash(kariert.id)
    store.collect()
    await store.push()
    var listedNow = await recoverListed()
    var removedNow = await tombstoneRemoved()
    check(!listedNow.contains(tombstoneDeleted) && removedNow == [kariert.driveFileID],
          "A: in the trash, not listed, named as deleted in the file")
    let filesBefore = await dump()
    check(live("\(tombstoneDeleted).pdf", in: filesBefore).count == 1 && live(Config.annotatedName(for: tombstoneDeleted), in: filesBefore).count == 1,
          "its original and its notes stay in Drive")

    // B, new, never knew it: brings back the three, writes the file, the deletion stays in it.
    check(install("tombstones-b"), "a new library B gets the three others, not the deleted one, and keeps the deletion in the file it writes")

    // An older version (1.0.0) in another library took it in from its files in Drive and lists it again, in a file
    // without the deletion: A, at its next start, puts the deletion back at once and does not take the document back.
    await tombstoneOtherWrites("ALTE-VERSION") { json in
        json["files_removed"] = nil
        var files = json["files"] as? [[String: Any]] ?? []
        files.append(["drive_file_id": kariert.driveFileID, "name": kariert.name, "page": 1, "notes_file_id": notes.id,
                      "original_copy_id": kariert.driveFileID])
        json["files"] = files
    }
    var next = ConfigStore(library: library)
    next.drive = { drive }
    next.restore = { try await recoverRestore($0) }
    await next.reconcile()
    check(library.trashed(kariert.id) != nil && library.doc(driveFileID: kariert.driveFileID) == nil, "A: a list naming it again does not take it out of the trash")
    check(await tombstoneRemoved() == [kariert.driveFileID], "A: the deletion is back in the file at once")

    // The older version writes again: it carries the deletion along (a key it does not know) but still lists the document.
    await tombstoneOtherWrites("ALTE-VERSION", hours: 2) { json in
        var files = json["files"] as? [[String: Any]] ?? []
        files.append(["drive_file_id": kariert.driveFileID, "name": kariert.name, "page": 1, "notes_file_id": notes.id,
                      "original_copy_id": kariert.driveFileID])
        json["files"] = files
    }
    check(install("tombstones-c"), "a new library C does not get it, though a list names it and its files lie in Drive")

    // Taken back from the trash in A: the deletion is gone from the file, the document listed again.
    library.restoreFromTrash(kariert.id)
    next.collect()
    await next.push()
    listedNow = await recoverListed()
    removedNow = await tombstoneRemoved()
    check(listedNow == ["Chemie", "Mathe", "Physik", tombstoneDeleted].sorted() && removedNow.isEmpty,
          "A: back from the trash, listed again, no longer named as deleted")

    // A library that read the file before writes it later, with the old deletion and without the document: A keeps it,
    // and its next start clears the deletion again (it was undone after it).
    let trashedAt = Date().addingTimeInterval(-600)
    await tombstoneOtherWrites("B-ALTER-STAND", hours: 3) { json in
        json["files"] = (json["files"] as? [[String: Any]] ?? []).filter { $0["drive_file_id"] as? String != kariert.driveFileID }
        json["files_removed"] = DocumentTombstones.json([DocumentTombstone(driveFileID: kariert.driveFileID, date: trashedAt)])
    }
    next = ConfigStore(library: library)
    next.drive = { drive }
    next.restore = { try await recoverRestore($0) }
    await next.reconcile()
    check(library.doc(kariert.id) != nil, "A: an old deletion in a newer file never takes the document out of the library")
    listedNow = await recoverListed()
    removedNow = await tombstoneRemoved()
    check(listedNow.contains(tombstoneDeleted) && removedNow.isEmpty, "A: listed again and the old deletion cleared at once")
    check(install("tombstones-d"), "a new library D gets it again, with its notes")

    // Deleted for good in A (Drive untouched): a new library E does not get it.
    let physik = docs["Physik"]!
    library.moveToTrash(physik.id)
    library.deleteForGood([physik.id])
    next.collect()
    await next.push()
    removedNow = await tombstoneRemoved()
    let filesNow = await dump()
    check(removedNow == [physik.driveFileID] && live("Physik.pdf", in: filesNow).count == 1,
          "deleted for good: named as deleted; its original stays in Drive")
    check(install("tombstones-e"), "a new library E gets neither what lies in A's trash nor what A deleted for good")

    // Another library deletes one A has: it stays in A (never dropped for a deletion elsewhere), and stays listed.
    let mathe = docs["Mathe"]!
    await tombstoneOtherWrites("LOESCHT-MATHE", hours: 4) { json in
        json["files_removed"] = DocumentTombstones.json([DocumentTombstone(driveFileID: mathe.driveFileID, date: Date()),
                                                         DocumentTombstone(driveFileID: physik.driveFileID, date: Date().addingTimeInterval(-60))])
    }
    next = ConfigStore(library: library)
    next.drive = { drive }
    next.restore = { try await recoverRestore($0) }
    await next.reconcile()
    library.update(mathe.id) { $0.lastPage = 7 }
    next.collect()
    await next.push()
    listedNow = await recoverListed()
    check(library.doc(mathe.id) != nil && listedNow.contains("Mathe"), "A: a deletion in another library leaves A's document where it is")
    check(await tombstoneRemoved() == [mathe.driveFileID, physik.driveFileID], "the other library's deletion stays in the file")
    store.drive = { nil }
    next.drive = { nil }
}

/// A new library (data container) at its first sync: the documents the file lists, then the look into Drive.
@MainActor
func phaseTombstonesFresh(_ label: String, expect: [String], rewrite: Bool = false, blind: Bool = false) async throws {
    check(library.docs.isEmpty, "\(label): a new library")
    let store = ConfigStore(library: library)
    store.drive = { drive }
    store.restore = { try await recoverRestore($0) }
    await store.reconcile()
    let recovery = DriveRecovery(url: library.store.root.appendingPathComponent("drive-recovery.json"))
    let found = try await recovery.scan(drive: drive, library: library, listed: store.listedDocuments, removed: store.removedDocumentIDs)
    _ = await store.enqueueRestore(found)
    let names = library.docs.map(\.name).sorted()
    check(names == expect.sorted(), "\(label): has \(expect.sorted()) (\(names))")
    let waiting = defaults.stringArray(forKey: ConfigStore.Key.pendingRestore) ?? []
    check(waiting.isEmpty, "\(label): nothing left waiting (\(waiting))")
    if expect.contains(tombstoneDeleted) {
        check(library.docs.first { $0.name == tombstoneDeleted }?.annotatedFileID != nil, "\(label): it comes back with its notes")
    }

    if blind {
        // The path of the bug: without the deletion's word the look into Drive takes its files for a lacking document,
        // and the queue would write it into the file for every library after.
        let other = DriveRecovery(url: scratch("tombstones-blind").appendingPathComponent("r.json"))
        let lacking = try await other.scan(drive: drive, library: library, listed: store.listedDocuments)
        check(lacking.map(\.name) == [tombstoneDeleted], "\(label): its files are still in Drive, found without the deletion (\(lacking.map(\.name)))")
        let taken = await store.enqueueRestore(lacking)
        let listedNow = await recoverListed()
        check(taken == 0 && !listedNow.contains(tombstoneDeleted),
              "\(label): handed to the queue anyway, it is neither fetched nor written into the file")
    }
    if rewrite, let first = library.docs.first {
        // This library writes the file: the deletion it never knew of stays in it.
        library.update(first.id) { $0.lastPage = 5 }
        store.collect()
        await store.push()
        let json = await remoteConfig()?.json ?? [:]
        check(json["written_by"] as? String == library.store.identity().id, "\(label): wrote the file")
        let removedNow = await tombstoneRemoved()
        let listedNow = await recoverListed()
        check(removedNow.count == 1 && !listedNow.contains(tombstoneDeleted),
              "\(label): the deletion survives its rewrite, the document is not listed")
    }
    let files = await dump()
    check(live("\(tombstoneDeleted).pdf", in: files).count == 1 && files.filter(\.trashed).isEmpty, "\(label): nothing in Drive touched")
    store.drive = { nil }
}

// MARK: tile-status: the line below a tile

func phaseTileStatus() async throws {
    let when = Date(timeIntervalSince1970: 1_800_000_000)
    func status(_ change: (inout Doc) -> Void) -> TileStatus {
        var doc = Doc(name: "Blatt", driveFileID: "DRIVE-1", driveParentID: nil)
        change(&doc)
        return TileStatus(doc)
    }
    let relative: (Date) -> String = { _ in "vor 3 Min." }
    check(status { _ in } == .noNotes && TileStatus.noNotes.text(relative: relative) == "Noch keine Notizen",
          "nothing written, no copy with notes: Noch keine Notizen")
    // Brought back from Drive (a new library): the notes of its copy, nothing uploaded here.
    let restored = status { $0.annotatedFileID = "NOTES-1"; $0.lastChanged = when }
    check(restored == .notesInDrive && restored.text(relative: relative) == "Notizen aus Drive",
          "notes brought back from Drive: Notizen aus Drive, not Noch keine Notizen (\(restored))")
    let uploaded = status { $0.annotatedFileID = "NOTES-1"; $0.lastSynced = when; $0.changeCounter = 3; $0.syncedCounter = 3 }
    check(uploaded == .uploaded(when) && uploaded.text(relative: relative) == "Hochgeladen vor 3 Min.", "uploaded here: Hochgeladen vor …")
    check(status { $0.annotatedFileID = "NOTES-1"; $0.changeCounter = 4; $0.syncedCounter = 3 } == .waiting, "written since: Wartet auf Upload")
    check(status { $0.changeCounter = 1 } == .onlyHere, "notes never uploaded: Nur auf diesem iPad")
    check(status { $0.originalPending = true } == .onlyHere, "original not in Drive yet: Nur auf diesem iPad")
    check(status { $0.annotatedFileID = "NOTES-1"; $0.lastError = "kaputt" }.text(relative: relative) == "Upload fehlgeschlagen", "a failed upload")
    let conflict = NotesConflict(otherFileID: "O", otherName: "Blatt (Notizen).pdf", ownName: "Blatt (Notizen, 1).pdf", date: when)
    check(status { $0.annotatedFileID = "NOTES-1"; $0.notesConflict = conflict }.text(relative: relative) == "Notizen-Konflikt", "a conflict not seen yet")
    var seen = conflict
    seen.seen = true
    check(status { $0.annotatedFileID = "NOTES-1"; $0.notesConflict = seen } == .notesInDrive, "a conflict seen: the usual line")
}

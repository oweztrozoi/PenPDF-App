import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  The app's folder in Drive (DriveTree.swift) meeting what others did: another iPad's folder changes through its
//  configuration, the user's doings in Drive (files moved out, trashed, a folder or "PenPDF" itself trashed or
//  deleted), Drive's refusals for one item, a rename made while one is under way; restoring, finding copies with
//  notes, deleting for good; and the copies of the originals against a full Drive and without Wi-Fi.
//  Each phase is a function of its own, called from main.swift.

/// The changes asked for since `start`.
func writes(since start: Int) async -> [TreeWrite] { Array(await treeWrites().dropFirst(start)) }

/// What another iPad's newer configuration brings: its folders, the folders removed there, the folder of each document.
@MainActor
func takeConfiguration(from other: TreeBench, into bench: TreeBench) {
    var places: [UUID: [String]] = [:]
    for doc in other.lib.docs {
        if let mine = bench.lib.doc(driveFileID: doc.driveFileID), let folder = doc.folder { places[mine.id] = folder }
    }
    bench.lib.adoptFolders(other.lib.folders, documents: places, removed: other.lib.removedFolders)
}

/// Two installations with the same documents in `folders`, both run once.
@MainActor
func twoBenches(_ name: String, folders: [[String]], app: String, clock: TestClock) async -> (TreeBench, TreeBench, [Doc]) {
    let a = TreeBench("\(name)-a", clock: clock)
    var docs: [Doc] = []
    for (n, folder) in folders.enumerated() { docs.append(await plantDoc(a, "\(name) \(n)", folder: folder, app: app)) }
    let b = TreeBench("\(name)-b", clock: clock)
    for doc in docs {
        var copy = doc
        copy.id = UUID()
        b.lib.add(copy)
    }
    _ = await a.run()
    _ = await b.run()
    return (a, b, docs)
}

// MARK: Other devices' changes, the user's doings in Drive, refusals for one item, a rename under way
@MainActor
func phaseDriveUser() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    let app = try await drive.ensureFolder(named: Config.appFolderName).id
    var files: [TreeFile] = []

    // A folder renamed and one moved on iPad B, done there in Drive first; A takes them from B's configuration.
    var (a, b, docs) = await twoBenches("Kurs", folders: [["Kurs"], ["Kurs", "Blätter"], ["Alt"], ["Archiv"]], app: app, clock: clock)
    let kurs = a.tree.state.folders["kurs"]!.id
    let alt = a.tree.state.folders["alt"]!.id
    try b.lib.renameFolder(["Kurs"], to: "Kurs neu")
    try b.lib.moveFolder(["Alt"], into: ["Archiv"])
    _ = await b.run()
    takeConfiguration(from: b, into: a)
    check(a.tree.state.hints.isEmpty, "another iPad's folder changes are no steps for this one in Drive")
    var start = await treeWrites().count
    _ = await a.run()
    _ = await a.run(check: true)
    files = await treeFiles()
    var changes = await writes(since: start)
    check(changes.isEmpty, "B first, then A: A changes nothing in Drive (\(changes.map { "\($0.what) \($0.name)" }))")
    check(a.tree.state.folders["kurs neu"]?.id == kurs && a.tree.state.folders["archiv/alt"]?.id == alt, "… and uses the folders B renamed and moved")
    check(liveFile(kurs, files) != nil && liveFile(alt, files) != nil && treePath(docs[1].annotatedFileID, files, root: app) == ["Kurs neu", "Blätter"]
          && treePath(docs[2].annotatedFileID, files, root: app) == ["Archiv", "Alt"], "nothing trashed, every copy where it belongs")

    // The other order: A takes the change and runs before B did it in Drive.
    (a, b, docs) = await twoBenches("Seminar", folders: [["Seminar"], ["Seminar", "Folien"]], app: app, clock: clock)
    let seminar = a.tree.state.folders["seminar"]!.id
    try b.lib.renameFolder(["Seminar"], to: "Seminar 2")
    takeConfiguration(from: b, into: a)
    start = await treeWrites().count
    _ = await a.run()
    changes = await writes(since: start)
    check(!changes.contains { $0.id == seminar } && !changes.contains { $0.what.contains("trash") },
          "A first: the folder B is about to rename is B's to change, A trashes nothing")
    _ = await b.run()
    clock.advance(minutes: 25 * 60)
    _ = await a.run()
    _ = await b.run()
    files = await treeFiles()
    let seminars = files.filter { $0.name == "Seminar 2" && $0.own && !$0.trashed && $0.parents == [app] }
    check(seminars.map(\.id) == [seminar], "after the checks: one „Seminar 2“, the one B renamed (\(seminars.map(\.id)))")
    check(docs.allSatisfy { doc in
        let folder = LibraryTree.folder(of: a.lib.doc(driveFileID: doc.driveFileID)!)
        return treePath(doc.annotatedFileID, files, root: app) == folder && liveFile(doc.annotatedFileID, files) != nil
    }, "… every copy with notes in it, none in the trash")

    // A folder deleted in Drive (the app does not know yet): what goes into it makes it anew at once, once.
    let c = TreeBench("drive-user-c", clock: clock)
    let lab1 = await plantDoc(c, "Lab 1", folder: ["Labor"], app: app)
    _ = await c.run()
    let labor = c.tree.state.folders["labor"]!.id
    await put(["id": labor, "hidden": true])
    try c.lib.createFolder(named: "Messungen", in: ["Labor"])
    let lab2 = await plantDoc(c, "Lab 2", folder: ["Labor", "Messungen"], app: app)
    var failure = await c.run()
    files = await treeFiles()
    let newLabor = c.tree.state.folders["labor"]?.id
    check(failure == nil && newLabor != nil && newLabor != labor, "a folder made in one gone from Drive: that one is made anew (\(failure.map { "\($0)" } ?? ""))")
    check(treePath(lab2.annotatedFileID, files, root: app) == ["Labor", "Messungen"], "… and what goes in, goes in")
    check(c.tree.state.files[lab1.annotatedFileID!]?.released == true, "the copy that lay in the deleted folder is left to the user")
    // A file to go into a folder gone in Drive: the file is asked for again (not taken for lost), the folder made anew.
    let pro = await plantDoc(c, "Projekt", folder: ["Projekt"], app: app)
    _ = await c.run()
    let projekt = c.tree.state.folders["projekt"]!.id
    let ownCopy = await put(["name": "Projekt.pdf", "mimeType": "application/pdf", "parents": [app], "text": "%PDF-own",
                             "appProperties": [DriveClient.copySourceKey: pro.driveFileID]])
    c.lib.update(pro.id) { $0.originalCopyID = ownCopy.id }
    await put(["id": projekt, "hidden": true])
    failure = await c.run()
    files = await treeFiles()
    let newProjekt = c.tree.state.folders["projekt"]?.id
    check(failure == nil && c.lib.doc(pro.id)?.originalCopyID == ownCopy.id && newProjekt != projekt
          && liveFile(ownCopy.id, files)?.parents == [newProjekt ?? ""], "a move into a folder gone in Drive: the copy stays the document's, a new folder takes it")
    // A copy of an original to go up into a folder gone in Drive: made there anew, uploaded once.
    let up = await plantDoc(c, "Hochladen", folder: ["Weg"], app: app, notes: false, opened: 1000)
    _ = await c.run()
    await put(["id": c.tree.state.folders["weg"]!.id, "hidden": true])
    failure = await c.run(copies: 1)
    files = await treeFiles()
    let uploaded = files.filter { $0.appProperties?[DriveClient.copySourceKey] == up.driveFileID && !$0.trashed }
    check(failure == nil && uploaded.count == 1 && treePath(uploaded.first?.id, files, root: app) == ["Weg"]
          && c.lib.doc(up.id)?.originalCopyID == uploaded.first?.id, "a copy into a folder gone in Drive: once, in the folder made anew")

    // The user's doings: a copy with notes moved out of "PenPDF" stays where the user put it, even when its document moves.
    let userFolder = await put(["name": "Meins", "mimeType": DriveFile.folderMimeType, "parents": ["root"], "foreign": true])
    let movedOut = await plantDoc(c, "Mitgenommen", folder: ["Kiste"], app: app)
    _ = await c.run()
    await put(["id": movedOut.annotatedFileID!, "parents": [userFolder.id]])
    c.lib.moveDocuments([movedOut.id], to: ["Andere Kiste"])
    start = await treeWrites().count
    _ = await c.run()
    clock.advance(minutes: 25 * 60)
    _ = await c.run()
    changes = await writes(since: start)
    files = await treeFiles()
    check(!changes.contains { $0.id == movedOut.annotatedFileID } && liveFile(movedOut.annotatedFileID, files)?.parents == [userFolder.id],
          "a file moved out of „PenPDF“ by the user is never moved back")
    // A pasted PDF's original, which the app uploaded itself, moved by the user into a folder of theirs: never moved back.
    let pastedOut = await put(["name": "Eingefügt draußen.pdf", "mimeType": "application/pdf", "parents": [userFolder.id], "text": "%PDF-p"])
    var pasted = Doc(name: "Eingefügt draußen", driveFileID: pastedOut.id, driveParentID: userFolder.id)
    pasted.originalCopyID = pastedOut.id
    pasted.location = .imported
    pasted.folder = ["Importiert"]
    c.lib.add(pasted)
    start = await treeWrites().count
    _ = await c.run()
    changes = await writes(since: start)
    files = await treeFiles()
    check(!changes.contains { $0.id == pastedOut.id } && liveFile(pastedOut.id, files)?.parents == [userFolder.id],
          "a pasted PDF's only original, out of „PenPDF“, is never moved")
    // A copy with notes the user trashed by itself: left in the trash.
    let binned = await plantDoc(c, "Weggeworfen", folder: ["Kiste"], app: app)
    _ = await c.run()
    await put(["id": binned.annotatedFileID!, "trashed": true])
    clock.advance(minutes: 25 * 60)
    start = await treeWrites().count
    _ = await c.run()
    changes = await writes(since: start)
    files = await treeFiles()
    check(!changes.contains { $0.id == binned.annotatedFileID } && files.first { $0.id == binned.annotatedFileID }?.trashed == true,
          "a copy with notes the user trashed stays in the trash")

    // One step Drive refuses for a reason that is no permission (403 for this one file): it is not taken for the user's,
    // the others go on, it is tried three times, then at the next check.
    let one = await plantDoc(c, "Eins", folder: ["Start"], app: app)
    let two = await plantDoc(c, "Zwei", folder: ["Start"], app: app)
    _ = await c.run()
    c.lib.moveDocuments([one.id, two.id], to: ["Ziel"])
    let patches = (await treeRequests()).filter { $0 == "PATCH /drive/v3/files/\(one.annotatedFileID!)" }.count
    await post("/_failcall", ["method": "PATCH", "path": "^/drive/v3/files/\(one.annotatedFileID!)$", "times": 3, "status": 403,
                              "message": "Cannot add the parent.", "reason": "cannotAddParent"])
    failure = await c.run()
    files = await treeFiles()
    check(failure != nil && c.tree.state.lastError != nil && treePath(two.annotatedFileID, files, root: app) == ["Ziel"],
          "one file refused: the other moves all the same (\(c.tree.state.lastError ?? ""))")
    check(c.lib.doc(one.id)?.copyInAppFolder == true && c.tree.state.files[one.annotatedFileID!]?.own == true, "… and the refused one is still the app's")
    _ = await c.run()
    _ = await c.run()
    let tries = (await treeRequests()).filter { $0 == "PATCH /drive/v3/files/\(one.annotatedFileID!)" }.count - patches
    _ = await c.run()
    let triesAfter = (await treeRequests()).filter { $0 == "PATCH /drive/v3/files/\(one.annotatedFileID!)" }.count - patches
    check(tries == 3 && triesAfter == 3, "three tries, then it waits (\(tries), \(triesAfter))")
    failure = await c.run(check: true)
    files = await treeFiles()
    check(failure == nil && treePath(one.annotatedFileID, files, root: app) == ["Ziel"], "at the check it is tried again, and goes")
    // A rename Drive keeps refusing holds up neither the daily check nor the rest; three times, then it is left to the check.
    try c.lib.createFolder(named: "Stur", in: [])
    _ = await c.run()
    let stur = c.tree.state.folders["stur"]!.id
    try c.lib.renameFolder(["Stur"], to: "Störrisch")
    await post("/_failcall", ["method": "PATCH", "path": "^/drive/v3/files/\(stur)$", "times": 9, "status": 400,
                              "message": "Bad Request", "reason": "badRequest"])
    clock.advance(minutes: 25 * 60)
    failure = await c.run()
    check(failure != nil && !c.tree.isCheckDue && c.tree.state.folders["störrisch"] != nil,
          "a rename refused: the check and the rest go through (\(c.tree.state.lastError ?? ""))")
    _ = await c.run()
    check(c.tree.state.hints.isEmpty, "… and the rename is not tried for ever")
    await post("/_failcall", ["clear": true])
    _ = await c.run()

    // Renamed again while the first rename is under way in Drive: the second is not lost.
    try c.lib.createFolder(named: "Eins", in: [])
    let inside = await plantDoc(c, "Im Ordner", folder: ["Eins"], app: app)
    _ = await c.run()
    let eins = c.tree.state.folders["eins"]!.id
    try c.lib.renameFolder(["Eins"], to: "Zwei")
    var again = false
    c.tree.crash = { step in
        if step == "relocate", !again {
            again = true
            _ = try? c.lib.renameFolder(["Zwei"], to: "Drei")
        }
        return false
    }
    start = await treeWrites().count
    _ = await c.run()
    c.tree.crash = nil
    _ = await c.run()
    files = await treeFiles()
    changes = await writes(since: start)
    check(files.first { $0.id == eins }?.name == "Drei" && !changes.contains { $0.what == "create" } && c.tree.state.hints.isEmpty,
          "renamed twice, the second while the first went to Drive: the same folder, now „Drei“ (\(changes.map { "\($0.what) \($0.name)" }))")
    check(treePath(inside.annotatedFileID, files, root: app) == ["Drei"], "… with what lies in it")

    // Each Drive file once in the plan: two documents that took one file for theirs do not move it back and forth.
    let shared = await plantDoc(c, "Geteilt", folder: ["Hier"], app: app)
    var twin = Doc(name: "Zwilling", driveFileID: "twin-original", driveParentID: nil)
    twin.annotatedFileID = shared.annotatedFileID
    twin.copyInAppFolder = true
    twin.folder = ["Dort"]
    c.lib.add(twin)
    check(c.lib.driveTreePlan(ownCopies: true).files.filter { $0.id == shared.annotatedFileID }.count == 1, "the plan has the file once")
    _ = await c.run()
    start = await treeWrites().count
    _ = await c.run()
    _ = await c.run()
    check(!(await writes(since: start)).contains { $0.id == shared.annotatedFileID }, "… and it is not moved back and forth")

    // A copy with notes found by its name in the app's folder only when it carries this original's notes.
    let carrier = scratch("carrier").appendingPathComponent("x.pdf")
    write(fakePDF(2000, seed: 3), to: carrier)
    try PDFPayload(originalFileID: "ORIGINAL-A", originalName: "Kapitel", layout: Data("{}".utf8), ink: nil).append(to: carrier)
    let bytes = try Data(contentsOf: carrier)
    await put(["name": "Kapitel (Notizen).pdf", "mimeType": "application/pdf", "parents": [app], "b64": bytes.base64EncodedString(), "ownedByMe": true])
    let scratchDir = scratch("notes-copy")
    check(await drive.notesCopy(named: "Kapitel (Notizen).pdf", of: "ORIGINAL-B", scratch: scratchDir) == nil,
          "a copy with notes of another original is not taken")
    check(await drive.notesCopy(named: "Kapitel (Notizen).pdf", of: "ORIGINAL-A", scratch: scratchDir) != nil, "… the one of this original is")
    // Copies with notes others own (a classmate's beside a shared original) are never found.
    await put(["name": "Geteilt (Notizen).pdf", "mimeType": "application/pdf", "parents": [userFolder.id], "text": "%PDF-k", "ownedByMe": false])
    let mineToo = await put(["name": "Geteilt (Notizen).pdf", "mimeType": "application/pdf", "parents": ["root"], "text": "%PDF-m", "ownedByMe": true])
    let found = try await drive.findPDFs(named: "Geteilt (Notizen).pdf")
    let inUsers = try await drive.findPDF(named: "Geteilt (Notizen).pdf", inFolder: userFolder.id)
    check(found.map(\.id) == [mineToo.id] && inUsers == nil, "only the user's own copies are found (\(found.map(\.id)))")

    // Restoring: a rate limit is no reason to take the copy or to give up; a file not marked as the copy is no copy.
    let original = await put(["name": "Quelle.pdf", "mimeType": "application/pdf", "parents": ["root"], "text": "%PDF-q", "foreign": true])
    let marked = await put(["name": "Quelle.pdf", "mimeType": "application/pdf", "parents": [app], "text": "%PDF-c",
                            "appProperties": [DriveClient.copySourceKey: original.id]])
    var entry = ConfigDocument(driveFileID: original.id, name: "Quelle")
    entry.originalCopyID = marked.id
    await post("/_failcall", ["method": "GET", "path": "^/drive/v3/files/\(original.id)$", "times": 1, "status": 403,
                              "message": "User Rate Limit Exceeded", "reason": "userRateLimitExceeded"])
    var thrown: Error?
    do { _ = try await DriveTreeSync.restoreSource(entry, drive: drive) } catch { thrown = error }
    check(thrown.map(DriveError.isRateLimit) == true, "a rate limit on the original: thrown, the document waits for a later run")
    await put(["id": original.id, "forbidden": true])
    check(try await DriveTreeSync.restoreSource(entry, drive: drive)?.file.id == marked.id, "no permission for the original: the app's copy")
    let unmarked = await put(["name": "Quelle.pdf", "mimeType": "application/pdf", "parents": [app], "text": "%PDF-u"])
    entry.originalCopyID = unmarked.id
    check(try await DriveTreeSync.restoreSource(entry, drive: drive) == nil, "a file not marked as the copy of this original is not taken")

    // Deleting for good: an ID another device's configuration named is trashed only when Drive marks it as the copy of
    // this original; the app's copy stays when the original is gone (it is the only one).
    start = await treeWrites().count
    var stranger = Doc(name: "Fremde Kopie", driveFileID: original.id, driveParentID: nil)
    stranger.originalCopyID = unmarked.id
    stranger = c.lib.add(stranger)
    c.lib.moveToTrash(stranger.id)
    await put(["id": original.id, "forbidden": false])
    _ = await c.lib.deleteForGood([stranger.id], alsoDrive: true, tree: c.tree, remote: drive)
    files = await treeFiles()
    changes = await writes(since: start)
    check(liveFile(unmarked.id, files) != nil && !changes.contains { $0.id == unmarked.id },
          "an app's file not marked as this original's copy is not trashed")
    let orphanOriginal = await put(["name": "Verwaist.pdf", "mimeType": "application/pdf", "parents": ["root"], "text": "%PDF-v", "foreign": true])
    let onlyCopy = await put(["name": "Verwaist.pdf", "mimeType": "application/pdf", "parents": [app], "text": "%PDF-v",
                              "appProperties": [DriveClient.copySourceKey: orphanOriginal.id]])
    var lonely = Doc(name: "Verwaist", driveFileID: orphanOriginal.id, driveParentID: nil)
    lonely.originalCopyID = onlyCopy.id
    lonely = c.lib.add(lonely)
    c.lib.moveToTrash(lonely.id)
    await put(["id": orphanOriginal.id, "trashed": true])
    let told = await c.lib.deleteForGood([lonely.id], alsoDrive: true, tree: c.tree, remote: drive)
    check(liveFile(onlyCopy.id, await treeFiles()) != nil && told?.contains("einzige") == true && c.lib.trashed(lonely.id) == nil,
          "the original gone: the app's copy, the only one left, stays, and the app says so (\(told ?? ""))")
    // Another iPad finds the app's copy by its mark (the configuration's word is not taken).
    let other = TreeBench("drive-user-other", clock: clock)
    var known = Doc(name: "Projekt", driveFileID: pro.driveFileID, driveParentID: nil)
    known.folder = ["Projekt"]
    write(fakePDF(1200, seed: 9), to: other.lib.files(for: known.id).original)
    known = other.lib.add(known)
    let uploadsBefore = (await treeWrites()).filter { $0.what == "create" && $0.name == "Projekt.pdf" }.count
    _ = await other.run(copies: 1)
    let uploadsAfter = (await treeWrites()).filter { $0.what == "create" && $0.name == "Projekt.pdf" }.count
    check(other.lib.doc(known.id)?.originalCopyID == ownCopy.id && uploadsAfter == uploadsBefore,
          "another iPad takes the copy Drive marks as this original's, uploads none")

    // "PenPDF" trashed by the user: nothing comes back, no new one is made for the folders; the next copy with notes
    // makes one (as the upload of notes does), and what lay in the old stays in the trash.
    await put(["id": app, "trashed": true])
    start = await treeWrites().count
    failure = await c.run()
    files = await treeFiles()
    changes = await writes(since: start)
    check(failure == nil && changes.isEmpty && !files.contains { $0.name == Config.appFolderName && $0.parents == ["root"] && !$0.trashed },
          "„PenPDF“ in the trash: no new one, nothing taken out of the trash")
    check(c.tree.state.rootNote?.contains("Papierkorb") == true, "… and the settings say so")
    let newRoot = try await drive.ensureFolder(named: Config.appFolderName).id
    let fresh = await put(["name": "Eins (Notizen).pdf", "mimeType": "application/pdf", "parents": [newRoot], "text": "%PDF-frisch"])
    c.tree.noteCreated(fresh.id, in: newRoot)
    c.lib.update(one.id) { $0.annotatedFileID = fresh.id }
    failure = await c.run()
    files = await treeFiles()
    check(failure == nil && c.tree.state.root == newRoot && treePath(fresh.id, files, root: newRoot) == LibraryTree.folder(of: c.lib.doc(one.id)!),
          "a new „PenPDF“ (made for a new upload): taken, the new copy sorted into it")
    check(liveFile(two.annotatedFileID, files) == nil && files.first { $0.id == two.annotatedFileID }?.trashed == true,
          "… what lay in the old one stays in the trash")
    check(!(await treeWrites()).contains { $0.foreign }, "nothing of the user's was asked to change")
}

// MARK: The copies of the originals: room in Drive, Wi-Fi, a failed upload
@MainActor
func phaseDriveQuota() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    let bench = TreeBench("drive-quota", clock: clock)
    let app = try await drive.ensureFolder(named: Config.appFolderName).id
    var docs: [Doc] = []
    for n in 0..<6 { docs.append(await plantDoc(bench, "Buch \(n)", folder: ["Bücher"], app: app, notes: false, opened: Double(n))) }
    func copied() -> Int { docs.filter { bench.lib.doc($0.id)?.originalCopyID != nil }.count }

    // Before anything goes up: what the copies will take.
    let usage = await bench.lib.driveUsage()
    let sizes = docs.compactMap { LibraryStore.fileSize(bench.lib.files(for: $0.id).original) }.reduce(0, +)
    check(usage.pending == 6 && usage.pendingBytes == sizes && usage.copies == 0, "the copies still to come and their size, before they are made")
    check(DriveTreeSync.reserve(limit: 15_000_000_000) == 1_500_000_000 && DriveTreeSync.reserve(limit: 5_000_000_000) == 1_000_000_000,
          "the reserve: a tenth of the storage, at least 1 GB")

    // Drive nearly full: no copy, quietly, the settings say why.
    await post("/_quota", ["limit": 1_000_000_500, "other": 0])
    var failure = await bench.run(copies: 3)
    check(failure == nil && copied() == 0 && bench.tree.state.copiesPaused == .quota && bench.tree.state.lastError == nil,
          "less than the reserve would stay free: no copy, no error (\(failure.map { "\($0)" } ?? ""))")
    // Room enough: they go up.
    await post("/_quota", ["limit": 100_000_000_000, "other": 0])
    failure = await bench.run(copies: 3)
    check(failure == nil && copied() == 3 && bench.tree.state.copiesPaused == nil, "room again: three copies")
    // Drive refuses for a full storage in the middle: the copies wait, nothing else is touched.
    await post("/_failcall", ["method": "PUT", "path": "^/upload/drive/v3/files", "times": 1, "status": 403,
                              "message": "The user's Drive storage quota has been exceeded.", "reason": "storageQuotaExceeded"])
    failure = await bench.run(copies: 3)
    check(failure == nil && copied() == 3 && bench.tree.state.copiesPaused == .quota && bench.tree.state.copyFailures == nil,
          "a full Drive in the middle: the copies wait, no error, nothing marked as failed")
    // Only mobile data: the copies wait for Wi-Fi (the uploads go on a connection of their own that refuses).
    failure = await bench.run(copies: 3, uploads: NoUnmeteredNetwork.client())
    check(failure == nil && copied() == 3 && bench.tree.state.copiesPaused == .wifi, "no Wi-Fi: the copies wait, no error")
    // An upload that fails: not tried again before a day, the others go on.
    let next = docs[2]
    await post("/_failcall", ["method": "PUT", "path": "^/upload/drive/v3/files", "times": 1, "status": 500])
    failure = await bench.run(copies: 3)
    check(failure != nil && bench.lib.doc(next.id)?.originalCopyID == nil && bench.tree.state.copyFailures?[next.driveFileID] != nil,
          "an upload that fails: noted")
    let tries = (await treeRequests()).filter { $0.hasPrefix("PUT /upload") }.count
    failure = await bench.run(copies: 3)
    check(failure == nil && bench.lib.doc(next.id)?.originalCopyID == nil && copied() == 5, "… not tried again the same day, the others go up")
    check((await treeRequests()).filter { $0.hasPrefix("PUT /upload") }.count == tries + 2, "… two uploads, not three")
    clock.advance(minutes: 25 * 60)
    failure = await bench.run(copies: 3)
    check(failure == nil && copied() == 6 && bench.tree.state.copiesPaused == nil, "a day later it goes up")
    let after = await bench.lib.driveUsage()
    check(after.pending == 0 && after.copies == 6, "nothing left to come: \(after)")

    // A copy broken off in the middle goes on from where it broke off at its next try (Drive keeps the session a week).
    let big = await plantDoc(bench, "Großes Buch", folder: ["Bücher"], app: app, notes: false, opened: 99)
    let original = bench.lib.files(for: big.id).original
    let size = Int(LibraryStore.fileSize(original) ?? 0)
    await post("/_cut", ["name": "Großes Buch.pdf", "after": 700])
    failure = await bench.run(copies: 3)
    check(failure != nil && bench.lib.doc(big.id)?.originalCopyID == nil && bench.tree.state.uploads?[big.driveFileID] != nil,
          "broken off: the session is kept (\(failure.map { "\($0)" } ?? ""))")
    bench.restart()
    clock.advance(minutes: 25 * 60)
    failure = await bench.run(copies: 3)
    let puts = await uploadsLog().filter { $0.name == "Großes Buch.pdf" }
    let made = (await treeFiles()).first { $0.id == bench.lib.doc(big.id)?.originalCopyID }
    check(failure == nil && made?.b64.flatMap { Data(base64Encoded: $0) } == (try? Data(contentsOf: original)),
          "the next run (after a restart) finishes it, every byte in place")
    check(puts.map(\.bytes) == [700, 0, size - 700] && puts.last?.range == "bytes 700-\(size - 1)/\(size)",
          "… sending only what was missing: \(puts.map { "\($0.range) \($0.bytes)" })")
    check(bench.tree.state.uploads == nil, "… and the session is forgotten")
}

/// A connection that refuses every request at once, as the system refuses one that may not use mobile data when only
/// mobile data is there (whatever the address, an upload session's too).
final class NoUnmeteredNetwork: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}

    static func client() -> DriveClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NoUnmeteredNetwork.self]
        let root = URL(string: base)!
        return DriveClient(auth: GoogleAuth(clientID: "test", storage: MemoryTokens()), session: URLSession(configuration: configuration),
                           endpoints: .init(api: root.appendingPathComponent("drive/v3"), upload: root.appendingPathComponent("upload/drive/v3")),
                           retryPolicy: .init(maxAttempts: 1, baseDelay: 0.01, maxDelay: 0.01))
    }
}

/// What the stand-in was sent for each piece of an upload.
struct UploadPiece: Decodable {
    var name: String
    var range: String
    var bytes: Int
}

func uploadsLog() async -> [UploadPiece] {
    let (data, _) = try! await URLSession.shared.data(from: URL(string: base + "/_uploads")!)
    return (try? JSONDecoder().decode([UploadPiece].self, from: data)) ?? []
}

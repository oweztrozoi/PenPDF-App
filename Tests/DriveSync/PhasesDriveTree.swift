import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  The library's folders in the app's Drive folder (DriveTree.swift): the tree, every kind of change, bursts, a run
//  cut short, two installations, folders the user trashed or renamed in Drive, the app's copies of the originals,
//  restoring from them, deleting for good. The user's files are planted "foreign": the stand-in refuses the app
//  every change to them and logs every change asked for (`/_writes`).
//  Each phase is a function of its own, called from main.swift (one phase per process).

/// A file at the stand-in, with what the tree needs.
struct TreeFile: Decodable {
    var id: String
    var name: String
    var mimeType: String
    var parents: [String]?
    var trashed: Bool
    var explicitlyTrashed: Bool?
    var isAppAuthorized: Bool?
    var appProperties: [String: String]?
    var createdTime: String?
    /// The bytes, for files under 2000 bytes.
    var b64: String?

    var isFolder: Bool { mimeType == DriveFile.folderMimeType }
    var own: Bool { isAppAuthorized == true }
}

/// A change the stand-in was asked for.
struct TreeWrite: Decodable {
    var method: String
    var id: String
    var name: String
    var what: String
    var foreign: Bool
}

func treeFiles() async -> [TreeFile] {
    let (data, _) = try! await URLSession.shared.data(from: URL(string: base + "/_dump")!)
    return try! JSONDecoder().decode([TreeFile].self, from: data)
}

func treeWrites() async -> [TreeWrite] {
    let (data, _) = try! await URLSession.shared.data(from: URL(string: base + "/_writes")!)
    return try! JSONDecoder().decode([TreeWrite].self, from: data)
}

func treeRequests() async -> [String] {
    let (data, _) = try! await URLSession.shared.data(from: URL(string: base + "/_log")!)
    return (try! JSONDecoder().decode([String].self, from: data)).filter { $0.contains("/drive/v3/") }
}

/// The names from the app's folder down to the folder an item lies in; nil when it does not lie below it.
func treePath(_ id: String?, _ files: [TreeFile], root: String) -> [String]? {
    guard let id else { return nil }
    var names: [String] = []
    var current = files.first { $0.id == id }?.parents?.first
    var steps = 0
    while let folder = current, folder != root, steps < 20 {
        guard let item = files.first(where: { $0.id == folder }) else { return nil }
        names.insert(item.name, at: 0)
        current = item.parents?.first
        steps += 1
    }
    return current == root ? names : nil
}

/// Every live folder of the app's below its folder, as a path, sorted: a tree to compare, duplicates included.
func ownTree(_ files: [TreeFile], root: String) -> [[String]] {
    let folders = files.filter { $0.isFolder && $0.own && !$0.trashed && $0.id != root }
    let paths = folders.compactMap { folder in treePath(folder.id, files, root: root).map { $0 + [folder.name] } }
    return paths.sorted { $0.joined(separator: "/") < $1.joined(separator: "/") }
}

func liveFile(_ id: String?, _ files: [TreeFile]) -> TreeFile? { files.first { $0.id == id && !$0.trashed } }

/// A library with the tree beside it, like one installation.
@MainActor
final class TreeBench {
    let dir: URL
    let lib: Library
    var tree: DriveTreeSync
    let clock: TestClock

    init(_ name: String, clock: TestClock) {
        dir = scratch(name)
        self.clock = clock
        lib = Library(root: dir.appendingPathComponent("PenPDF"), defaults: suite(name), now: { clock.now })
        tree = DriveTreeSync(url: dir.appendingPathComponent("drive-tree.json"), now: { clock.now })
        hook()
    }

    /// The app started anew: the tree as it was saved.
    func restart() {
        tree = DriveTreeSync(url: dir.appendingPathComponent("drive-tree.json"), now: { [clock] in clock.now })
        hook()
    }

    private func hook() {
        let tree = tree
        lib.foldersDidChange = { change in tree.note(change) }
    }

    @discardableResult
    func run(copies: Int = 0, ownCopies: Bool = true, check: Bool = false, budget: Int = 300, remote: DriveTreeRemote = drive,
             uploads: DriveTreeRemote? = nil) async -> Error? {
        var options = DriveTreeSync.Options()
        options.copies = copies
        options.check = check
        options.budget = budget
        options.uploads = uploads
        return await tree.run(lib.driveTreePlan(ownCopies: ownCopies), remote: remote, library: lib, options: options)
    }
}

private var plantSeed: UInt64 = 1

/// A document as the app has it after an import from Drive: the user's original in a folder of the user's (not the
/// app's), the app's copy with notes in the app's folder, the original on the iPad.
@MainActor
@discardableResult
func plantDoc(_ bench: TreeBench, _ name: String, folder: [String], userFolder: String = "root", app: String,
              notes: Bool = true, opened: Double = 0) async -> Doc {
    plantSeed += 1
    let user = await put(["name": "\(name).pdf", "mimeType": "application/pdf", "parents": [userFolder], "text": "%PDF-\(name)", "foreign": true])
    var doc = Doc(name: name, driveFileID: user.id, driveParentID: userFolder)
    if notes {
        let copy = await put(["name": "\(name) (Notizen).pdf", "mimeType": "application/pdf", "parents": [app], "text": "%PDF-notes-\(name)"])
        doc.annotatedFileID = copy.id
        doc.copyInAppFolder = true
    }
    doc.folder = folder
    doc.location = DriveLocation(root: .myDrive)
    doc.lastOpened = Date(timeIntervalSince1970: 1_790_000_000 + opened)
    write(fakePDF(1500 + Int(plantSeed) * 10, seed: plantSeed), to: bench.lib.files(for: doc.id).original)
    return bench.lib.add(doc)
}

// MARK: The tree, every kind of change, bursts, the user's files
@MainActor
func phaseDriveTree() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    let bench = TreeBench("drive-tree", clock: clock)
    let lib = bench.lib
    let app = try await drive.ensureFolder(named: Config.appFolderName).id
    let userUni = await put(["name": "Uni", "mimeType": DriveFile.folderMimeType, "parents": ["root"], "foreign": true])
    // A folder of the user's in the app's folder, named like a library folder: not the app's, never touched.
    let userPrivat = await put(["name": "Privat", "mimeType": DriveFile.folderMimeType, "parents": [app], "foreign": true])

    try lib.createFolder(named: "Leer", in: [])
    let d1 = await plantDoc(bench, "Blatt 1", folder: ["Uni", "Mathe", "Übungen"], userFolder: userUni.id, app: app)
    let d2 = await plantDoc(bench, "Skript Mathe", folder: ["Uni", "Mathe"], userFolder: userUni.id, app: app)
    let d3 = await plantDoc(bench, "Mechanik VO", folder: ["Uni", "Mechanik"], userFolder: userUni.id, app: app)
    let d4 = await plantDoc(bench, "Stundenplan", folder: [], app: app)
    let d5 = await plantDoc(bench, "Steuer", folder: ["Privat"], app: app)
    // A pasted PDF: its original is the app's own upload in the app's folder.
    let pastedFile = await put(["name": "Eingefügt.pdf", "mimeType": "application/pdf", "parents": [app], "text": "%PDF-pasted"])
    var pasted = Doc(name: "Eingefügt", driveFileID: pastedFile.id, driveParentID: app)
    pasted.location = .imported
    pasted.folder = ["Importiert"]
    write(fakePDF(900, seed: 77), to: lib.files(for: pasted.id).original)
    lib.add(pasted)

    // A fresh library: the whole tree at the first run.
    let failure = await bench.run()
    check(failure == nil, "the first run goes through: \(failure.map { "\($0)" } ?? "")")
    var files = await treeFiles()
    check(ownTree(files, root: app) == [["Importiert"], ["Leer"], ["Privat"], ["Uni"], ["Uni", "Mathe"], ["Uni", "Mathe", "Übungen"], ["Uni", "Mechanik"]],
          "the library's folders, empty ones too, each once in the app's folder: \(ownTree(files, root: app))")
    check(treePath(d1.annotatedFileID, files, root: app) == ["Uni", "Mathe", "Übungen"], "a copy with notes in its document's folder")
    check(treePath(d2.annotatedFileID, files, root: app) == ["Uni", "Mathe"], "… on every level")
    check(treePath(d4.annotatedFileID, files, root: app) == [], "a document at the top: its copy stays at the top of the app's folder")
    let ownPrivat = files.first { $0.name == "Privat" && $0.own && !$0.trashed }
    check(ownPrivat != nil && ownPrivat?.id != userPrivat.id && liveFile(d5.annotatedFileID, files)?.parents == [ownPrivat?.id ?? ""],
          "the user's folder of that name is not taken over: the app makes its own beside it")
    check(lib.doc(pasted.id)?.originalCopyID == pastedFile.id, "a pasted PDF: the original the app uploaded is its own copy")
    check(treePath(pastedFile.id, files, root: app) == ["Importiert"], "… and is sorted like the copies with notes")
    check(liveFile(d1.driveFileID, files)?.parents == [userUni.id] && liveFile(d4.driveFileID, files)?.parents == ["root"],
          "the user's originals stay where they are")
    var writes = await treeWrites()
    check(!writes.contains { $0.foreign }, "no change was even asked for on a file of the user's")

    // Idempotent: a second run changes nothing and asks Drive for the app's folder only.
    let writesBefore = writes.count
    let requestsBefore = await treeRequests().count
    _ = await bench.run()
    check(await treeWrites().count == writesBefore, "a second run changes nothing")
    let quietRequests = await treeRequests().count - requestsBefore
    check(quietRequests == 1, "… and asks one thing, where the app's folder is (\(quietRequests))")

    // A document moved: its copy follows; the user's folder of that name stays out of it.
    lib.moveDocuments([d3.id], to: ["Privat"])
    _ = await bench.run()
    files = await treeFiles()
    check(liveFile(d3.annotatedFileID, files)?.parents == [ownPrivat?.id ?? ""], "a document moved: its copy moves along")
    check(!files.contains { ($0.parents ?? []).contains(userPrivat.id) }, "nothing went into the user's folder")

    // A folder made.
    try lib.createFolder(named: "Physik", in: ["Uni"])
    _ = await bench.run()
    files = await treeFiles()
    check(ownTree(files, root: app).contains(["Uni", "Physik"]), "a folder made in the library is made in Drive")

    // A folder renamed: one request, the same folder in Drive, what lies in it untouched.
    let mathe = files.first { $0.name == "Mathe" && $0.own && !$0.trashed }?.id
    var start = await treeWrites().count
    try lib.renameFolder(["Uni", "Mathe"], to: "Mathe 1")
    _ = await bench.run()
    files = await treeFiles()
    var changes = Array(await treeWrites().dropFirst(start))
    check(changes.count == 1 && changes.first?.id == mathe && changes.first?.what == "rename",
          "a folder renamed is one rename in Drive: \(changes.map { "\($0.what) \($0.name)" })")
    check(treePath(d1.annotatedFileID, files, root: app) == ["Uni", "Mathe 1", "Übungen"], "… and what lies in it is in it still")

    // A folder moved: one request.
    start = await treeWrites().count
    try lib.moveFolder(["Uni", "Mathe 1"], into: ["Privat"])
    _ = await bench.run()
    files = await treeFiles()
    changes = Array(await treeWrites().dropFirst(start))
    check(changes.count == 1 && changes.first?.id == mathe && changes.first?.what == "move", "a folder moved is one move in Drive")
    check(treePath(d1.annotatedFileID, files, root: app) == ["Privat", "Mathe 1", "Übungen"]
          && treePath(d2.annotatedFileID, files, root: app) == ["Privat", "Mathe 1"], "… with all that lies in it")

    // Two folders merged: what lay in the one moves into the other; the emptied folder goes to the trash.
    let d6 = await plantDoc(bench, "Analysis 1", folder: ["Uni", "Analysis"], app: app)
    let d7 = await plantDoc(bench, "Analysis 2", folder: ["Privat", "Analysis"], app: app)
    _ = await bench.run()
    files = await treeFiles()
    let privatAnalysis = liveFile(d7.annotatedFileID, files)?.parents?.first
    try lib.moveFolder(["Privat", "Analysis"], into: ["Uni"])
    _ = await bench.run()
    files = await treeFiles()
    check(treePath(d7.annotatedFileID, files, root: app) == ["Uni", "Analysis"] && treePath(d6.annotatedFileID, files, root: app) == ["Uni", "Analysis"],
          "two folders merged: their copies lie in the one that stays")
    check(files.first { $0.id == privatAnalysis }?.explicitlyTrashed == true, "… the other, emptied, is in the Drive trash")

    // A folder deleted, empty: trashed. With something in it: what lay in it moves up a level; a folder in it as a
    // whole, in one request.
    try lib.createFolder(named: "Skripten", in: ["Privat", "Mathe 1"])
    _ = await bench.run()
    lib.deleteFolder(["Leer"])
    start = await treeWrites().count
    lib.deleteFolder(["Privat"])
    _ = await bench.run()
    files = await treeFiles()
    changes = Array(await treeWrites().dropFirst(start))
    check(ownTree(files, root: app).contains(["Mathe 1"]) && files.first { $0.id == mathe }.flatMap { treePath($0.id, files, root: app) } == [],
          "a folder deleted: the folder in it moves up a level, the same folder in Drive")
    check(changes.filter { $0.id == mathe }.count == 1, "… in one request")
    check(treePath(d3.annotatedFileID, files, root: app) == [] && treePath(d5.annotatedFileID, files, root: app) == [],
          "… the copies of its documents move up, too")
    check(files.first { $0.id == ownPrivat?.id }?.explicitlyTrashed == true && !ownTree(files, root: app).contains(["Leer"]),
          "… and the emptied folders go to the trash, the empty one too")
    check(files.first { $0.id == userPrivat.id }?.trashed == false, "the user's folder of that name stays")

    // Taken from another iPad's configuration.
    lib.adoptFolders(lib.folders + [["Archiv"]], documents: [d2.id: ["Archiv"]])
    _ = await bench.run()
    files = await treeFiles()
    check(treePath(d2.annotatedFileID, files, root: app) == ["Archiv"], "folders from another iPad's configuration are followed")

    // A document's first folder, worked out from where its original lies.
    let user2 = await put(["name": "Neu.pdf", "mimeType": "application/pdf", "parents": ["root"], "text": "%PDF-neu", "foreign": true])
    let copy2 = await put(["name": "Neu (Notizen).pdf", "mimeType": "application/pdf", "parents": [app], "text": "%PDF-n"])
    var fresh = Doc(name: "Neu", driveFileID: user2.id, driveParentID: "root")
    fresh.annotatedFileID = copy2.id
    fresh.copyInAppFolder = true
    lib.add(fresh)
    lib.update(fresh.id) { $0.location = DriveLocation(root: .myDrive, folders: [DriveFolderRef(id: "x", name: "Uni"), DriveFolderRef(id: "y", name: "Neu")]) }
    _ = await bench.run()
    files = await treeFiles()
    check(treePath(copy2.id, files, root: app) == ["Uni", "Neu"], "a document's first folder from Drive: its copy goes there")

    // A burst: a folder with 20 documents renamed three times before the run is one rename in Drive.
    var burst: [Doc] = []
    for n in 0..<20 { burst.append(await plantDoc(bench, "Kurs \(n)", folder: ["Kurs"], app: app)) }
    _ = await bench.run()
    files = await treeFiles()
    let kurs = liveFile(burst[0].annotatedFileID, files)?.parents?.first
    start = await treeWrites().count
    let requests = await treeRequests().count
    try lib.renameFolder(["Kurs"], to: "Kurs B")
    try lib.renameFolder(["Kurs B"], to: "Kurs C")
    try lib.renameFolder(["Kurs C"], to: "Kurs 2026")
    _ = await bench.run()
    files = await treeFiles()
    changes = Array(await treeWrites().dropFirst(start))
    let asked = await treeRequests().count - requests
    check(changes.count == 1 && changes.first?.id == kurs && files.first { $0.id == kurs }?.name == "Kurs 2026",
          "a folder with 20 documents renamed three times is one rename in Drive: \(changes.count)")
    check(asked == 2, "… two requests in all (the app's folder, the rename): \(asked)")
    check(burst.allSatisfy { treePath($0.annotatedFileID, files, root: app) == ["Kurs 2026"] }, "… and every copy lies in it")

    // Files the library took for the app's that are not: never touched, and the app makes its own instead.
    let usersPDF = await put(["name": "Fremd.pdf", "mimeType": "application/pdf", "parents": [app], "text": "%PDF-user", "foreign": true])
    let usersNotes = await put(["name": "Fremd (Notizen).pdf", "mimeType": "application/pdf", "parents": [app], "text": "%PDF-user-notes", "foreign": true])
    var mistaken = Doc(name: "Fremd", driveFileID: usersPDF.id, driveParentID: app)
    mistaken.location = .imported
    mistaken.folder = ["Uni"]
    mistaken.annotatedFileID = usersNotes.id
    mistaken.copyInAppFolder = true
    write(fakePDF(700, seed: 99), to: lib.files(for: mistaken.id).original)
    lib.add(mistaken)
    var other = await plantDoc(bench, "Falsche Kopie", folder: ["Uni"], app: app)
    lib.update(other.id) { $0.originalCopyID = usersPDF.id }
    other = lib.doc(other.id)!
    _ = await bench.run()
    _ = await bench.run()
    files = await treeFiles()
    writes = await treeWrites()
    check(liveFile(usersPDF.id, files)?.parents == [app] && liveFile(usersNotes.id, files)?.parents == [app],
          "files of the user's in the app's folder stay where they are")
    check(!writes.contains { $0.foreign }, "not one change was asked for on a file of the user's: \(writes.filter(\.foreign).map(\.name))")
    check(lib.doc(mistaken.id)?.copyInAppFolder == false && lib.doc(mistaken.id)?.originalCopyID == nil
          && lib.doc(other.id)?.originalCopyID == nil, "the documents no longer take them for the app's")
}

// MARK: Cut short: killed, offline, the requests used up
@MainActor
func phaseDriveTreeCrash() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    let bench = TreeBench("drive-tree-crash", clock: clock)
    let app = try await drive.ensureFolder(named: Config.appFolderName).id
    let paths: [[String]] = [["A"], ["A", "B"], ["A", "B", "C"], ["D"], ["D", "E"], ["F"]]
    var docs: [Doc] = []
    for n in 0..<12 { docs.append(await plantDoc(bench, "Dok \(n)", folder: paths[n % 6], app: app, opened: Double(n))) }
    let expected: [[String]] = [["A"], ["A", "B"], ["A", "B", "C"], ["D"], ["D", "E"], ["F"]]

    // Killed right after the third folder was made, before the app noted it.
    var made = 0
    bench.tree.crash = { step in
        if step == "create" { made += 1 }
        return step == "create" && made == 3
    }
    let first = await bench.run()
    check((first as? DriveTreeSync.Stop) == .crash, "the run is cut short where asked")
    bench.restart()
    check(await bench.run() == nil, "the next start goes on")
    var files = await treeFiles()
    check(ownTree(files, root: app) == expected, "no folder twice: \(ownTree(files, root: app))")

    // Killed right after a copy of an original went up, before the app noted it.
    bench.tree.crash = { $0 == "upload" }
    let second = await bench.run(copies: 2)
    check((second as? DriveTreeSync.Stop) == .crash, "cut short after an upload")
    bench.restart()
    _ = await bench.run(copies: 12)
    files = await treeFiles()
    let copies = files.filter { $0.appProperties?[DriveClient.copySourceKey] != nil && !$0.trashed }
    check(copies.count == 12 && Set(copies.compactMap { $0.appProperties?[DriveClient.copySourceKey] }).count == 12,
          "every document has one copy of its original, none twice: \(copies.count)")
    check(docs.allSatisfy { doc in
        let copy = bench.lib.doc(doc.id)?.originalCopyID
        return copy != nil && treePath(copy, files, root: app) == LibraryTree.folder(of: bench.lib.doc(doc.id)!)
    }, "… each noted, in its document's folder")

    // Offline in the middle of moving: what was done stays done, the rest follows.
    for (n, doc) in docs.enumerated() where n % 2 == 0 { bench.lib.moveDocuments([doc.id], to: ["F", "Neu \(n % 3)"]) }
    await post("/_offline", ["after": 6])
    let offline = await bench.run()
    check(offline != nil && bench.tree.state.lastError != nil, "offline: the run stops and says why (\(bench.tree.state.lastError ?? ""))")
    check(SettingsSummary.storage(documents: 3, trash: 0, driveProblem: true) == "3 Dokumente · Papierkorb leer · Drive-Ordner nicht abgeglichen",
          "… quietly, in the line under „Ablage“ in the settings")
    await post("/_offline", ["after": -1])
    bench.restart()
    check(await bench.run() == nil, "back online: the run goes through")

    // The requests of a run used up: a run of four at a time gets there, too.
    for (n, doc) in docs.enumerated() where n % 3 == 0 { bench.lib.moveDocuments([doc.id], to: ["G", "H"]) }
    var runs = 0
    var stop: Error? = DriveTreeSync.Stop.budget
    while stop != nil, runs < 40 {
        stop = await bench.run(budget: 4)
        runs += 1
        if stop != nil, bench.tree.state.unfinished != true { break }
    }
    check(stop == nil && runs > 1, "four requests a run: done after \(runs) runs")
    check(bench.tree.state.unfinished == nil && bench.tree.state.lastError == nil, "… and then nothing is left over or wrong")

    // A rate limit Drive keeps answering with (403): the run stops, nothing is taken for the user's; it goes on later.
    bench.lib.moveDocuments([docs[1].id], to: ["A"])
    await post("/_failcall", ["method": "PATCH", "path": "^/drive/v3/files/", "times": 1, "status": 403,
                              "message": "User Rate Limit Exceeded", "reason": "userRateLimitExceeded"])
    let limited = await bench.run()
    check(limited != nil && bench.lib.doc(docs[1].id)?.copyInAppFolder == true && bench.tree.state.files[docs[1].annotatedFileID!]?.own == true,
          "a rate limit: the run stops, the copy is still the app's")
    check(await bench.run() == nil, "… and the next run goes through")
    // A failure of Drive's own (500) on one request: the same.
    bench.lib.moveDocuments([docs[1].id], to: ["D"])
    await post("/_failcall", ["method": "PATCH", "path": "^/drive/v3/files/", "times": 1, "status": 500])
    let broken = await bench.run()
    check(broken != nil, "a failure in Drive: the run stops")
    check(await bench.run() == nil, "… and the next goes through")

    files = await treeFiles()
    let tree = ownTree(files, root: app)
    check(Set(tree.map { $0.joined(separator: "/") }).count == tree.count, "no folder twice in the end: \(tree)")
    let wanted = Set(bench.lib.folders.map { $0.joined(separator: "/") })
    check(Set(tree.map { $0.joined(separator: "/") }) == wanted, "the tree is the library's: \(tree) \(wanted)")
    for doc in docs {
        guard let now = bench.lib.doc(doc.id) else { continue }
        let folder = LibraryTree.folder(of: now)
        check(treePath(now.annotatedFileID, files, root: app) == folder && treePath(now.originalCopyID, files, root: app) == folder,
              "\(now.name): both copies in \(folder)")
    }
    let notes = files.filter { $0.name.hasSuffix("(Notizen).pdf") && !$0.trashed }
    check(notes.count == 12, "no copy with notes twice: \(notes.count)")
    check(!(await treeWrites()).contains { $0.foreign }, "nothing of the user's was asked to change")

    // Idempotent, also when the whole tree is checked.
    let start = await treeWrites().count
    _ = await bench.run(check: true)
    _ = await bench.run()
    check(await treeWrites().count == start, "two more runs, one checking the whole tree, change nothing")
}

// MARK: Two installations, the user's doings in Drive
@MainActor
func phaseDriveTreeTwo() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    let a = TreeBench("drive-tree-a", clock: clock)
    let app = try await drive.ensureFolder(named: Config.appFolderName).id
    var docs: [Doc] = []
    for (n, folder) in [["Uni", "Mathe"], ["Uni", "Mathe", "Übungen"], ["Uni", "Mechanik"], ["Privat"], ["Archiv"]].enumerated() {
        docs.append(await plantDoc(a, "Dok \(n)", folder: folder, app: app))
    }
    _ = await a.run()
    var files = await treeFiles()
    let treeA = ownTree(files, root: app)

    // A second iPad with the same library (its configuration came): it finds the tree and makes nothing.
    let b = TreeBench("drive-tree-b", clock: clock)
    for doc in docs {
        var copy = doc
        copy.id = UUID()
        b.lib.add(copy)
    }
    let start = await treeWrites().count
    check(await b.run() == nil, "the second installation's first run goes through")
    files = await treeFiles()
    check(await treeWrites().count == start, "… and changes nothing: no folder made, nothing moved")
    check(ownTree(files, root: app) == treeA, "… the tree is the one the first made")
    check(b.tree.state.folders == a.tree.state.folders, "… both know the same folders")

    // Two folders of one name made at once by both: the older stays, the younger is emptied and trashed.
    let uni = a.tree.state.folders["uni"]!.id
    let matheA = a.tree.state.folders["uni/mathe"]!.id
    let younger = await put(["name": "Mathe", "mimeType": DriveFile.folderMimeType, "parents": [uni], "createdTime": "2030-01-01T00:00:00.000Z"])
    let inYounger = await put(["name": "Zettel (Notizen).pdf", "mimeType": "application/pdf", "parents": [younger.id], "text": "%PDF-z"])
    let youngerSub = await put(["name": "Übungen", "mimeType": DriveFile.folderMimeType, "parents": [younger.id], "createdTime": "2030-01-01T00:00:01.000Z"])
    let inYoungerSub = await put(["name": "Blatt (Notizen).pdf", "mimeType": "application/pdf", "parents": [youngerSub.id], "text": "%PDF-b"])
    let usersThere = await put(["name": "Eigenes.pdf", "mimeType": "application/pdf", "parents": [younger.id], "text": "%PDF-e", "foreign": true])
    _ = await b.run(check: true)
    files = await treeFiles()
    let mathes = files.filter { $0.name == "Mathe" && $0.own && !$0.trashed && $0.parents == [uni] }
    check(mathes.count == 2 && mathes.contains { $0.id == younger.id }, "the younger stays while it holds a file of the user's")
    check(liveFile(inYounger.id, files)?.parents == [matheA], "the app's files in it move into the older")
    let ubungen = a.tree.state.folders["uni/mathe/übungen"]!.id
    check(liveFile(inYoungerSub.id, files)?.parents == [ubungen], "… folders of one name in both become one")
    check(liveFile(usersThere.id, files)?.parents == [younger.id], "… a file of the user's is not moved")
    await put(["id": usersThere.id, "parents": ["root"]])
    _ = await a.run(check: true)
    files = await treeFiles()
    check(files.first { $0.id == younger.id }?.explicitlyTrashed == true, "emptied, the younger goes to the trash")
    check(ownTree(files, root: app) == treeA, "one tree again: \(ownTree(files, root: app))")
    check(b.tree.state.folders["uni/mathe"]?.id == matheA && a.tree.state.folders["uni/mathe"]?.id == matheA, "both keep the older")

    // A folder the user trashed in Drive: left so, with the app's files in it; made anew only for a new file.
    let mechanik = a.tree.state.folders["uni/mechanik"]!.id
    await put(["id": mechanik, "trashed": true])
    files = await treeFiles()
    check(liveFile(docs[2].annotatedFileID, files) == nil, "trashed with its folder, the copy is in the trash, too")
    clock.advance(minutes: 25 * 60)
    var before = await treeWrites().count
    _ = await a.run()
    files = await treeFiles()
    var changed = await treeWrites().count - before
    check(a.tree.state.folders["uni/mechanik"] == nil && liveFile(docs[2].annotatedFileID, files) == nil
          && files.first { $0.id == docs[2].annotatedFileID }?.trashed == true && changed == 0,
          "a day later: not made anew, nothing taken out of the trash (\(changed) changes)")
    _ = await a.run(check: true)
    check(await treeWrites().count == before && a.tree.state.files[docs[2].annotatedFileID!]?.released == true, "… not at the next check either: left to the user")
    // The next copy with notes (the one in the trash is not written to) needs the folder: then it is made anew.
    let renewed = await put(["name": "Dok 2 (Notizen).pdf", "mimeType": "application/pdf", "parents": [app], "text": "%PDF-neu"])
    a.tree.noteCreated(renewed.id, in: app)
    a.lib.update(docs[2].id) { $0.annotatedFileID = renewed.id }
    _ = await a.run()
    files = await treeFiles()
    let fresh = a.tree.state.folders["uni/mechanik"]?.id
    check(fresh != nil && fresh != mechanik && liveFile(renewed.id, files)?.parents == [fresh ?? ""],
          "a new copy with notes: its folder is made anew, the copy in it")
    check(ownTree(files, root: app) == treeA, "… and the tree is whole again")

    // A folder the user renamed in Drive gets the library's name back.
    let privat = a.tree.state.folders["privat"]!.id
    await put(["id": privat, "name": "Privat (alt)"])
    before = await treeWrites().count
    _ = await a.run(check: true)
    files = await treeFiles()
    let renames = Array(await treeWrites().dropFirst(before))
    check(files.first { $0.id == privat }?.name == "Privat" && renames.count == 1, "a folder renamed in Drive gets its name back, in one step")

    // A folder the user moved out of the app's folder: it stays where the user put it, with the app's files in it.
    let archiv = a.tree.state.folders["archiv"]!.id
    await put(["id": archiv, "parents": ["root"]])
    before = await treeWrites().count
    _ = await a.run(check: true)
    _ = await a.run()
    files = await treeFiles()
    changed = await treeWrites().count - before
    check(a.tree.state.folders["archiv"] == nil && liveFile(docs[4].annotatedFileID, files)?.parents == [archiv]
          && files.first { $0.id == archiv }?.parents == ["root"] && changed == 0,
          "moved away by the user: left there, the app's files in it, nothing made anew (\(changed) changes)")

    // A folder deleted for good in Drive while the library renames another: the run goes through, nothing left hanging.
    let mathe = a.tree.state.folders["uni/mathe"]!.id
    await put(["id": mathe, "hidden": true])
    try a.lib.renameFolder(["Uni", "Mathe"], to: "Analysis")
    let gone = await a.run()
    check(gone == nil, "a folder gone from Drive, renamed in the library: the run goes through \(gone.map { "\($0)" } ?? "")")
    check(a.tree.state.hints.isEmpty, "… no rename left waiting")
    check(!(await treeWrites()).contains { $0.foreign }, "nothing of the user's was asked to change")
}

// MARK: The app's copies of the originals, restoring, deleting for good
@MainActor
func phaseDriveCopies() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    let bench = TreeBench("drive-copies", clock: clock)
    let lib = bench.lib
    let app = try await drive.ensureFolder(named: Config.appFolderName).id
    var docs: [Doc] = []
    for n in 0..<7 { docs.append(await plantDoc(bench, "Skript \(n)", folder: ["Kurs \(n % 2)"], app: app, notes: n < 4, opened: Double(n))) }

    // A few per run, the documents opened last first; resumable.
    func creates() async -> Int { (await treeWrites()).filter { $0.what == "create" && !$0.name.hasSuffix("(Notizen).pdf") && $0.name.hasPrefix("Skript") }.count }
    _ = await bench.run(copies: 3)
    check(await creates() == 3, "three copies in the first run")
    check([6, 5, 4].allSatisfy { lib.doc(docs[$0].id)?.originalCopyID != nil } && lib.doc(docs[0].id)?.originalCopyID == nil,
          "… of the documents opened last")
    _ = await bench.run(copies: 3)
    _ = await bench.run(copies: 3)
    _ = await bench.run(copies: 3)
    check(await creates() == 7, "then the rest, each once: \(await creates())")
    var files = await treeFiles()
    for doc in docs {
        let copy = liveFile(lib.doc(doc.id)?.originalCopyID, files)
        check(copy?.name == "\(doc.name).pdf" && copy?.appProperties?[DriveClient.copySourceKey] == doc.driveFileID
              && treePath(copy?.id, files, root: app) == doc.folder, "\(doc.name): its copy, marked with its original, in its folder")
        check(liveFile(doc.driveFileID, files)?.parents == ["root"], "… the original where it was")
        let bytes = try? Data(contentsOf: lib.files(for: doc.id).original)
        check(bytes != nil && copy?.b64.flatMap { Data(base64Encoded: $0) } == bytes, "… what went up is the original on the iPad")
    }

    // Switched off: no new copies; a document moved takes its copy with notes along, its copy of the original stays.
    let late = await plantDoc(bench, "Spät", folder: ["Kurs 0"], app: app)
    lib.moveDocuments([docs[0].id], to: ["Kurs 1"])
    _ = await bench.run(copies: 3, ownCopies: false)
    files = await treeFiles()
    check(lib.doc(late.id)?.originalCopyID == nil, "switched off: no copy for a new document")
    check(treePath(docs[0].annotatedFileID, files, root: app) == ["Kurs 1"] && treePath(lib.doc(docs[0].id)?.originalCopyID, files, root: app) == ["Kurs 0"],
          "… a moved document's copy with notes follows, its copy of the original stays")
    _ = await bench.run(copies: 3)
    files = await treeFiles()
    check(lib.doc(late.id)?.originalCopyID != nil && treePath(lib.doc(docs[0].id)?.originalCopyID, files, root: app) == ["Kurs 1"],
          "switched on again: the copy is made and the other follows")

    // Two copies of one original (two iPads at once): the older is taken, the other goes to the trash.
    let twice = await plantDoc(bench, "Doppelt", folder: ["Kurs 1"], app: app)
    let older = await put(["name": "Doppelt.pdf", "mimeType": "application/pdf", "parents": [app], "text": "%PDF-1",
                           "appProperties": [DriveClient.copySourceKey: twice.driveFileID], "createdTime": "2026-01-01T00:00:00.000Z"])
    let younger = await put(["name": "Doppelt.pdf", "mimeType": "application/pdf", "parents": [app], "text": "%PDF-2",
                             "appProperties": [DriveClient.copySourceKey: twice.driveFileID], "createdTime": "2026-01-02T00:00:00.000Z"])
    _ = await bench.run(copies: 3)
    files = await treeFiles()
    check(lib.doc(twice.id)?.originalCopyID == older.id && treePath(older.id, files, root: app) == ["Kurs 1"], "the older copy is taken and sorted")
    check(files.first { $0.id == younger.id }?.explicitlyTrashed == true, "… the younger is in the trash")

    // A copy the user put into the trash in Drive is left there, and not made anew (the user's doing).
    let gone = lib.doc(docs[1].id)!.originalCopyID!
    await put(["id": gone, "trashed": true])
    clock.advance(minutes: 25 * 60)
    let uploadsBefore = await creates()
    _ = await bench.run(copies: 3)
    _ = await bench.run(copies: 3)
    let uploadsAfter = await creates()
    let trashedCopy = (await treeFiles()).first { $0.id == gone }
    check(lib.doc(docs[1].id)?.originalCopyID == gone && uploadsAfter == uploadsBefore && trashedCopy?.trashed == true,
          "a copy trashed in Drive stays there and is not made anew")

    // Restoring on a new installation: the original first, the app's copy when the original is gone or unreadable.
    let doc = lib.doc(docs[2].id)!
    var entry = ConfigDocument(driveFileID: doc.driveFileID, name: doc.name, notesFileID: doc.annotatedFileID)
    entry.originalCopyID = doc.originalCopyID
    var source = try await DriveTreeSync.restoreSource(entry, drive: drive)
    check(source?.file.id == doc.driveFileID && source?.ownCopy == false, "restored from the original while it is there")
    await put(["id": doc.driveFileID, "trashed": true])
    source = try await DriveTreeSync.restoreSource(entry, drive: drive)
    check(source?.file.id == doc.originalCopyID && source?.ownCopy == true, "the original trashed: from the app's copy")
    await put(["id": doc.driveFileID, "trashed": false, "forbidden": true])
    source = try await DriveTreeSync.restoreSource(entry, drive: drive)
    check(source?.file.id == doc.originalCopyID, "the original no longer readable: from the app's copy")
    await put(["id": doc.originalCopyID!, "trashed": true])
    check(try await DriveTreeSync.restoreSource(entry, drive: drive) == nil, "neither there: nothing to restore")
    await put(["id": doc.driveFileID, "forbidden": false])
    await put(["id": doc.originalCopyID!, "trashed": false])
    // The copy's ID goes through the configuration file.
    var values = ConfigValues()
    values.documents = [entry]
    let read = ConfigLogic.values(from: ConfigLogic.compose(raw: [:], values: values, updatedAt: Date(), appVersion: "t")).documents.first
    check(read?.originalCopyID == doc.originalCopyID && read?.originalCopyID != nil, "the copy's ID is kept in the configuration file")
    let other = Library(root: scratch("copies-other").appendingPathComponent("PenPDF"), defaults: suite("copies-other"))
    var restored = Doc(name: doc.name, driveFileID: doc.driveFileID, driveParentID: nil)
    restored = other.add(restored, origin: .restored)
    other.applyState(entry, to: restored.id)
    check(other.doc(restored.id)?.originalCopyID == nil, "… but not taken over unchecked by another iPad (its tree finds the copy by its mark)")

    // Deleting for good. Only from the iPad: Drive untouched.
    var writes = await treeWrites().count
    lib.moveToTrash(docs[3].id)
    _ = await lib.deleteForGood([docs[3].id], alsoDrive: false, tree: bench.tree, remote: drive)
    let afterLocal = await treeWrites().count
    check(lib.trashed(docs[3].id) == nil && afterLocal == writes, "deleted from the iPad only: nothing changes in Drive")
    // With the copies in Drive: the copy with notes and the app's copy of the original go to the Drive trash, the
    // original stays.
    let doomed = lib.doc(docs[2].id)!
    lib.moveToTrash(doomed.id)
    let message = await lib.deleteForGood([doomed.id], alsoDrive: true, tree: bench.tree, remote: drive)
    files = await treeFiles()
    check(message == nil && lib.trashed(doomed.id) == nil, "deleted with its copies")
    check(files.first { $0.id == doomed.annotatedFileID }?.explicitlyTrashed == true
          && files.first { $0.id == doomed.originalCopyID }?.explicitlyTrashed == true, "… the copy with notes and the copy of the original are in the Drive trash")
    check(liveFile(doomed.driveFileID, files) != nil, "… the original is not touched")
    // A pasted PDF: the original the app uploaded is the only one and stays.
    let pastedFile = await put(["name": "Eingefügt.pdf", "mimeType": "application/pdf", "parents": [app], "text": "%PDF-p"])
    var pasted = Doc(name: "Eingefügt", driveFileID: pastedFile.id, driveParentID: app)
    pasted.originalCopyID = pastedFile.id
    pasted = lib.add(pasted)
    lib.moveToTrash(pasted.id)
    _ = await lib.deleteForGood([pasted.id], alsoDrive: true, tree: bench.tree, remote: drive)
    check(liveFile(pastedFile.id, await treeFiles()) != nil && lib.trashed(pasted.id) == nil, "a pasted PDF's original stays in Drive")
    // A copy that is not the app's is not touched; the document goes all the same.
    let usersFile = await put(["name": "Fremd.pdf", "mimeType": "application/pdf", "parents": [app], "text": "%PDF-f", "foreign": true])
    lib.update(docs[4].id) { $0.originalCopyID = usersFile.id }
    lib.moveToTrash(docs[4].id)
    writes = await treeWrites().count
    _ = await lib.deleteForGood([docs[4].id], alsoDrive: true, tree: bench.tree, remote: drive)
    check(liveFile(usersFile.id, await treeFiles()) != nil && lib.trashed(docs[4].id) == nil, "a file of the user's is not touched")
    check(!(await treeWrites()).dropFirst(writes).contains { $0.foreign }, "… not even asked to change")
    // Offline: the document stays in the trash, and the app says why.
    lib.moveToTrash(docs[5].id)
    let offline = await lib.deleteForGood([docs[5].id], alsoDrive: true, tree: bench.tree, remote: dead)
    check(offline != nil && lib.trashed(docs[5].id) != nil, "offline: it stays in the trash (\(offline ?? ""))")

    // What the app keeps in Drive, for the line in the settings.
    let usage = await lib.driveUsage()
    let left = lib.docs + lib.trash
    check(usage.notes == left.filter { $0.annotatedFileID != nil }.count && usage.copies == left.filter { $0.originalCopyID != nil }.count
          && usage.copiesBytes > 0, "the storage line counts the copies: \(usage)")

    // A PDF sorted into a folder of the app's folder still counts as brought in from outside Drive.
    let sub = bench.tree.state.folders["kurs 1"]!.id
    let inSub = await put(["name": "Innen.pdf", "mimeType": "application/pdf", "parents": [sub], "text": "%PDF-i"])
    let resolver = DriveFolderResolver(cache: DriveFolderCache(), source: drive, now: clock.now)
    check(try await resolver.locate(fileID: inSub.id)?.location == .imported, "in a folder of the app's folder: Importiert")
    check(!(await treeWrites()).contains { $0.foreign }, "nothing of the user's was asked to change")
}

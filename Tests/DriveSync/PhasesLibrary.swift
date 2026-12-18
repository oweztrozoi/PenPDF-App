import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  The library's folders from Drive, the Files app, PDFs from outside Drive.
//  Each phase is a function of its own, called from main.swift (one phase per process).

// MARK: Where the originals lie in Drive
@MainActor
func phasePaths() async throws {
    func folder(_ id: String, _ name: String, _ parents: [String]?, _ extra: [String: Any] = [:]) async {
        var spec: [String: Any] = ["id": id, "name": name, "mimeType": DriveFile.folderMimeType, "ownedByMe": true]
        if let parents { spec["parents"] = parents }
        spec.merge(extra) { $1 }
        await put(spec)
    }
    func pdf(_ id: String, _ parents: [String]?, _ extra: [String: Any] = [:]) async {
        var spec: [String: Any] = ["id": id, "name": "\(id).pdf", "mimeType": "application/pdf", "text": "%PDF-1.4", "ownedByMe": true]
        if let parents { spec["parents"] = parents }
        spec.merge(extra) { $1 }
        await put(spec)
    }
    func ref(_ id: String, _ name: String) -> DriveFolderRef { DriveFolderRef(id: id, name: name) }
    func requests() async -> Int {
        let (data, _) = try! await URLSession.shared.data(from: URL(string: base + "/_log")!)
        return (try! JSONDecoder().decode([String].self, from: data)).filter { $0.hasPrefix("GET /drive/v3/") }.count
    }
    // My Drive, a shared drive (files.get calls its top "Drive"), what others shared (its folder above hidden, or
    // forbidden), the app's folder, a circle, a chain of 60 folders, an own file without folder.
    await folder("F-UNI", "Uni", ["root"])
    await folder("F-MATHE", "Mathe", ["F-UNI"])
    await folder("F-UEB", "Übungen", ["F-MATHE"])
    await pdf("P-NESTED", ["F-UEB"])
    await pdf("P-TOP", ["root"])
    await post("/_drive", ["id": "0ADRIVE", "name": "Fachschaft Maschinenbau"])
    await folder("0ADRIVE", "Drive", nil, ["driveId": "0ADRIVE", "ownedByMe": false])
    await folder("F-SKR", "Skripten", ["0ADRIVE"], ["driveId": "0ADRIVE", "ownedByMe": false])
    await pdf("P-SHARED-DRIVE", ["F-SKR"], ["driveId": "0ADRIVE", "ownedByMe": false])
    await folder("H-PROF", "Prof privat", ["root"], ["hidden": true, "ownedByMe": false])
    await folder("F-VOR", "Vorlesung Mechanik", ["H-PROF"], ["ownedByMe": false])
    await pdf("P-WITH-ME", ["F-VOR"], ["ownedByMe": false])
    await pdf("P-LOOSE", nil, ["ownedByMe": false])
    await folder("H-FORBIDDEN", "Gesperrt", ["root"], ["forbidden": true, "ownedByMe": false])
    await pdf("P-FORBIDDEN", ["H-FORBIDDEN"], ["ownedByMe": false])
    let app = try await drive.ensureFolder(named: Config.appFolderName)
    await pdf("P-PASTED", [app.id])
    await folder("C1", "Kreis A", ["C2"])
    await folder("C2", "Kreis B", ["C1"])
    await pdf("P-CIRCLE", ["C1"])
    for n in 0..<60 { await folder("D\(n)", "Ebene \(n)", [n == 0 ? "root" : "D\(n - 1)"]) }
    await pdf("P-DEEP", ["D59"])
    await pdf("P-MINE", nil)

    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    var resolver = DriveFolderResolver(cache: DriveFolderCache(), source: drive, now: t0)
    func place(_ id: String) async -> DriveLocation? { try? await resolver.locate(fileID: id)?.location }
    let start = await requests()
    let nested = await place("P-NESTED")
    check(nested == DriveLocation(root: .myDrive, folders: [ref("F-UNI", "Uni"), ref("F-MATHE", "Mathe"), ref("F-UEB", "Übungen")])
          && nested?.pathText == "Meine Ablage › Uni › Mathe › Übungen", "nested in My Drive")
    check(await place("P-TOP") == DriveLocation(root: .myDrive), "at the top of My Drive")
    let shared = await place("P-SHARED-DRIVE")
    check(shared == DriveLocation(root: .sharedDrive, driveID: "0ADRIVE", driveName: "Fachschaft Maschinenbau", folders: [ref("F-SKR", "Skripten")])
          && shared?.names == ["Geteilte Ablagen", "Fachschaft Maschinenbau", "Skripten"], "in a shared drive, under its name")
    check(await place("P-WITH-ME") == DriveLocation(root: .sharedWithMe, folders: [ref("F-VOR", "Vorlesung Mechanik")]),
          "in a folder shared with the user whose folder above cannot be seen: under Für mich freigegeben")
    check(await place("P-LOOSE") == DriveLocation(root: .sharedWithMe), "a file shared on its own")
    check(await place("P-FORBIDDEN") == DriveLocation(root: .sharedWithMe), "a folder Drive answers 403 for counts as one that cannot be seen")
    check(await place("P-PASTED") == .imported, "in the app's own folder: Importiert")
    let circle = await place("P-CIRCLE")
    check(circle?.root == .other && circle?.folders.map(\.id) == ["C2", "C1"], "folders in a circle end the walk")
    let deep = await place("P-DEEP")
    check(deep?.root == .other && deep?.folders.count == 40 && deep?.folders.last?.id == "D59", "a chain longer than 40 folders is cut there")
    check(await place("P-MINE") == DriveLocation(root: .myDrive), "an own file without a folder: at the top of My Drive")
    check(await place("NO-SUCH-FILE") == nil, "a file Drive does not show: no new place (the last known one stays)")
    let firstRun = await requests() - start
    check(resolver.requests == firstRun && firstRun < 90, "one request per lookup, each folder asked once (\(firstRun))")

    // Within a day everything comes from the cache.
    let cache = resolver.cache
    resolver = DriveFolderResolver(cache: cache, source: drive, now: t0.addingTimeInterval(3600))
    let quiet = await requests()
    _ = await place("P-NESTED"); _ = await place("P-SHARED-DRIVE"); _ = await place("P-WITH-ME"); _ = await place("P-CIRCLE"); _ = await place("P-PASTED")
    check(await requests() == quiet && resolver.requests == 0, "within a day no request at all")

    // Renamed and moved in Drive.
    await put(["id": "F-MATHE", "name": "Mathe 1"])
    await put(["id": "P-TOP", "parents": ["F-UNI"]])
    check(await place("P-NESTED")?.folders.map(\.name) == ["Uni", "Mathe", "Übungen"], "a folder renamed: shown as it was within the day")
    resolver = DriveFolderResolver(cache: cache, source: drive, now: t0.addingTimeInterval(3600), force: true)
    let forced = await requests()
    check(await place("P-NESTED")?.folders.map(\.name) == ["Uni", "Mathe 1", "Übungen"], "pulled down: asked again at once")
    _ = await place("P-NESTED")
    check(await requests() - forced == 4 && resolver.requests == 4, "… each item once in that run (the file and its three folders)")
    resolver = DriveFolderResolver(cache: cache, source: drive, now: t0.addingTimeInterval(25 * 3600))
    check(try await resolver.locate(fileID: "P-TOP") == DriveFolderResolver.Found(location: DriveLocation(root: .myDrive, folders: [ref("F-UNI", "Uni")]), parent: "F-UNI"),
          "a day later a moved file shows in its new folder")
    check(await place("P-NESTED")?.folders.map(\.name) == ["Uni", "Mathe 1", "Übungen"], "… and a renamed folder with its new name")

    // In the library: every document gets its place, kept in the index for offline use.
    let lib = Library(root: scratch("paths").appendingPathComponent("PenPDF"), defaults: suite("paths"), now: { t0 })
    for (n, id) in ["P-NESTED", "P-TOP", "P-SHARED-DRIVE", "P-WITH-ME", "P-PASTED"].enumerated() {
        var doc = Doc(name: id, driveFileID: id, driveParentID: nil)
        doc.added = t0
        doc.lastOpened = t0.addingTimeInterval(Double(n))
        lib.add(doc)
    }
    var pending = Doc(name: "Eingefügt", driveFileID: "local-1", driveParentID: nil)
    pending.originalPending = true
    lib.add(pending)
    let fresh = DriveFolderResolver(cache: DriveFolderCache(), source: drive, now: t0.addingTimeInterval(30 * 3600))
    let failure = await lib.refreshLocations(with: fresh)
    check(failure == nil && lib.doc(driveFileID: "P-NESTED")?.location?.pathText == "Meine Ablage › Uni › Mathe 1 › Übungen"
          && lib.doc(driveFileID: "P-TOP")?.driveParentID == "F-UNI" && lib.doc(driveFileID: "local-1")?.location == .imported
          && lib.doc(driveFileID: "P-PASTED")?.location == .imported, "each document gets its place")
    let reopened = Library(root: lib.store.root, defaults: suite("paths"), now: { t0 })
    check(reopened.docs.map(\.location) == lib.docs.map(\.location) && reopened.docs.allSatisfy { $0.location != nil },
          "the places are kept in the index: the library knows its folders offline")
    let known = lib.docs
    check(await lib.refreshLocations(with: DriveFolderResolver(cache: DriveFolderCache(), source: dead, now: t0)) != nil && lib.docs == known,
          "offline: the error is told, the places stay")
    await put(["id": "P-WITH-ME", "hidden": true])
    _ = await lib.refreshLocations(with: DriveFolderResolver(cache: fresh.cache, source: drive, now: t0.addingTimeInterval(60 * 3600)))
    check(lib.doc(driveFileID: "P-WITH-ME")?.location == DriveLocation(root: .sharedWithMe, folders: [ref("F-VOR", "Vorlesung Mechanik")]),
          "a file Drive no longer shows keeps its last place")

    // At most so many requests per run; the next run goes on.
    let tight = Library(root: scratch("paths-budget").appendingPathComponent("PenPDF"), defaults: suite("paths-budget"), now: { t0 })
    for id in ["P-NESTED", "P-SHARED-DRIVE"] { tight.add(Doc(name: id, driveFileID: id, driveParentID: nil)) }
    let small = DriveFolderResolver(cache: DriveFolderCache(), source: drive, now: t0, budget: 3)
    let stop = await tight.refreshLocations(with: small)
    check((stop as? DriveFolderResolver.Stop) == .budget && small.requests == 3 && tight.docs.allSatisfy { $0.location == nil },
          "the requests of a run are bounded")
    let onward = DriveFolderResolver(cache: small.cache, source: drive, now: t0)
    check(await tight.refreshLocations(with: onward) == nil && tight.docs.allSatisfy { $0.location != nil }, "the next run goes on where the last stopped")
}

// MARK: The library as folders: its own folders, listing, search, order
@MainActor
func phaseTree() async throws {
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    func doc(_ name: String, _ folder: [String]?, location: DriveLocation? = nil, opened: Double, added: Double, changed: Double? = nil) -> Doc {
        var doc = Doc(name: name, driveFileID: "D-" + name, driveParentID: nil)
        doc.folder = folder
        doc.location = location
        doc.lastOpened = t.addingTimeInterval(opened)
        doc.added = t.addingTimeInterval(added)
        doc.lastChanged = changed.map { t.addingTimeInterval($0) }
        return doc
    }
    let fachschaft = DriveLocation(root: .sharedDrive, driveID: "0AD", driveName: "Fachschaft", folders: [DriveFolderRef(id: "SKR", name: "Skripten")])
    let shared = DriveLocation(root: .sharedWithMe, folders: [DriveFolderRef(id: "VOR", name: "Vorlesung")])
    let docs = [
        doc("Blatt 1", ["Uni", "Mathe"], opened: 50, added: 1, changed: 70),
        doc("Blatt 2", ["Uni", "Mathe"], opened: 30, added: 2),
        doc("Blatt 10", ["Uni", "mathe"], opened: 40, added: 3, changed: 90),
        doc("Übung 4", ["Uni", "Mathe", "Übungen"], opened: 10, added: 4),
        doc("Skript Physik", ["Uni", "Physik"], opened: 5, added: 5),
        doc("Altklausur", ["Uni", "Physik", "Übungen"], opened: 4, added: 6),
        doc("Protokoll", ["Sitzungen"], location: fachschaft, opened: 60, added: 9),
        doc("Vorlesung 3", nil, location: shared, opened: 20, added: 10),
        doc("Eingefügt", nil, location: .imported, opened: 80, added: 11),
        doc("Neu", nil, opened: 90, added: 12),
        doc("Oben", [], opened: 1, added: 13),
    ]
    let folders: [[String]] = [["Leer"], ["Uni", "Leer im Uni"]]
    let top = LibraryTree.contents(of: docs, folders: folders, at: [], order: .name)
    check(top.path.isEmpty && top.exists && top.folders.map(\.name) == ["Für mich freigegeben", "Importiert", "Leer", "Sitzungen", "Uni"]
          && top.documents.map(\.name) == ["Neu", "Oben"],
          "the top: the own folders, empty ones too; documents at the top, or without a folder and a place yet (\(top.folders.map(\.name)))")
    let uni = top.folders.first { $0.name == "Uni" }
    check(uni?.documentCount == 6 && uni?.folderCount == 3 && uni?.keys == ["Uni"] && uni?.lastOpened == t.addingTimeInterval(50)
          && uni?.lastChanged == t.addingTimeInterval(90), "a folder counts what lies in it and below, the folders in it (an empty one too), and knows its newest")
    let leer = top.folders.first { $0.name == "Leer" }
    check(leer?.documentCount == 0 && leer?.folderCount == 0 && leer?.summary == "Leer" && leer?.lastOpened == .distantPast, "an empty folder")
    check(LibraryTree.contents(of: docs, folders: folders, at: [], order: .lastOpened).folders.map(\.name)
          == ["Importiert", "Sitzungen", "Uni", "Für mich freigegeben", "Leer"], "folders by the newest document in them, empty ones last")
    let inMathe = LibraryTree.contents(of: docs, folders: folders, at: ["uni", "MATHE"], order: .name)
    check(inMathe.path.map(\.name) == ["Uni", "Mathe"] && inMathe.documents.map(\.name) == ["Blatt 1", "Blatt 2", "Blatt 10"]
          && inMathe.folders.map(\.name) == ["Übungen"] && inMathe.folders.first?.documentCount == 1 && inMathe.folders.first?.keys == ["Uni", "Mathe", "Übungen"],
          "a folder, found case aside: its path as first spelt, its documents by name (numbers by value), its folders")
    let matheKeys = ["Uni", "Mathe"]
    check(LibraryTree.contents(of: docs, at: matheKeys, order: .lastOpened).documents.map(\.name) == ["Blatt 1", "Blatt 10", "Blatt 2"], "by last opened")
    check(LibraryTree.contents(of: docs, at: matheKeys, order: .added).documents.map(\.name) == ["Blatt 10", "Blatt 2", "Blatt 1"], "by added, newest first")
    check(LibraryTree.contents(of: docs, at: matheKeys, order: .lastChanged).documents.map(\.name) == ["Blatt 10", "Blatt 1", "Blatt 2"],
          "by last changed; one never changed counts from when it came")
    check(LibraryTree.contents(of: docs, folders: folders, at: ["Uni"], order: .name).folders.map(\.name) == ["Leer im Uni", "Mathe", "Physik"]
          && LibraryTree.contents(of: docs, folders: folders, at: ["Uni"]).documents.isEmpty, "an empty folder among the others")
    let gone = LibraryTree.contents(of: docs, folders: folders, at: ["Uni", "Chemie"])
    check(!gone.exists && gone.documents.isEmpty && gone.folders.isEmpty && gone.path.map(\.name) == ["Uni", "Chemie"]
          && LibraryTree.contents(of: docs, folders: folders, at: ["Leer"]).exists, "a folder that is not there, and an empty one that is")
    check(LibraryTree.contents(of: docs, at: ["Für mich freigegeben", "Vorlesung"]).documents.map(\.name) == ["Vorlesung 3"]
          && LibraryTree.contents(of: docs, at: ["Importiert"]).documents.map(\.name) == ["Eingefügt"],
          "a document without a folder of its own yet lies in the one worked out from its place in Drive")
    check(docs[6].location?.pathText == "Geteilte Ablagen › Fachschaft › Skripten" && LibraryTree.folder(of: docs[6]) == ["Sitzungen"],
          "its own folder; where its original lies in Drive stays its origin")
    check(LibraryTree.recent(docs, limit: 3).map(\.name) == ["Neu", "Eingefügt", "Protokoll"], "Zuletzt geöffnet")
    check(LibraryTree.sorted(docs, by: .name).prefix(3).map(\.name) == ["Altklausur", "Blatt 1", "Blatt 2"], "all by name")
    check(LibraryTree.search("blatt", in: docs, order: .name).map(\.name) == ["Blatt 1", "Blatt 2", "Blatt 10"], "search: in the name, case aside")
    check(LibraryTree.search("ubung", in: docs, order: .name).map(\.name) == ["Übung 4", "Altklausur"], "accents aside; the name first, then the own folders")
    check(LibraryTree.search("mathe blatt", in: docs, order: .lastOpened).map(\.name) == ["Blatt 1", "Blatt 10", "Blatt 2"],
          "every word, in the name or an own folder")
    check(LibraryTree.search("physik", in: docs, order: .name).map(\.name) == ["Skript Physik", "Altklausur"], "by name, then by folder")
    check(LibraryTree.search("sitzungen", in: docs).map(\.name) == ["Protokoll"] && LibraryTree.search("skripten", in: docs).map(\.name) == ["Protokoll"]
          && LibraryTree.search("fachschaft protokoll", in: docs).map(\.name) == ["Protokoll"], "its own folder, and the folders of its origin in Drive")
    check(LibraryTree.search("importiert", in: docs).map(\.name) == ["Eingefügt"], "the folder worked out from Drive counts as its own")
    check(LibraryTree.search("  ", in: docs).isEmpty && LibraryTree.search("chemie", in: docs).isEmpty, "nothing searched, or nothing there: nothing found")
    check(LibraryTree.searchFolders("übungen", in: docs, folders: folders).map(\.id) == ["Uni/Mathe/Übungen", "Uni/Physik/Übungen"], "folders found by name")
    check(LibraryTree.searchFolders("leer", in: docs, folders: folders).map(\.id) == ["Leer", "Uni/Leer im Uni"], "empty ones too")
    let all = LibraryTree.allFolders(of: docs, folders: folders)
    check(all.count == 11 && all.enumerated().allSatisfy { index, folder in
        folder.path.count == 1 || all.prefix(index).contains { $0.keys == Array(folder.keys.dropLast()) }
    }, "every folder once, each after the one it lies in (\(all.count))")
}

// MARK: The Files app: names and the folder on disk
@MainActor
func phaseMirror() async throws {
    typealias N = MirrorNames
    check(N.clean("Kapitel 1: Grundlagen/Teil 2") == "Kapitel 1- Grundlagen-Teil 2", "/ and : become -")
    check(N.clean("  Zeile\neins\t zwei\u{7}  ") == "Zeile eins zwei", "control characters and white space: one space")
    check(N.clean("...versteckt") == "versteckt" && N.clean("") == "Ohne Namen" && N.clean("..") == "Ohne Namen" && N.clean(" \n ") == "Ohne Namen",
          "no hidden files, never empty")
    check(N.clean("U\u{308}bung").unicodeScalars.count == 5, "precomposed")
    let cut = N.clean(String(repeating: "ä", count: 300))
    check(cut.utf8.count == 254 && cut.allSatisfy { $0 == "ä" }, "at most 255 bytes, cut between characters")
    check(N.truncate(String(repeating: "🇦🇹", count: 40), bytes: 30) == String(repeating: "🇦🇹", count: 3)
          && N.truncate(String(repeating: "e\u{301}x", count: 50), bytes: 10) == String(repeating: "e\u{301}x", count: 2), "never inside a character")

    let t = Date(timeIntervalSince1970: 1_800_000_000)
    typealias C = LibraryTree.Component
    let uni = [C(key: "my", name: "Meine Ablage"), C(key: "f:U", name: "Uni")]
    func entry(_ name: String, _ folders: [C], _ order: Double) -> N.Entry { N.Entry(id: UUID(), name: name, folders: folders, added: t.addingTimeInterval(order)) }
    func paths(_ entries: [N.Entry], _ present: [String: N.Present] = [:]) -> [[String]] {
        let plan = N.plan(entries, present: present)
        return entries.map { entry in plan.first { $0.id == entry.id }.map { [$0.originalPath, $0.notesPath] } ?? [] }
    }
    var two = [entry("Blatt", uni, 1), entry("Blatt", uni, 2)]
    let expected = [["Meine Ablage/Uni/Blatt.pdf", "Meine Ablage/Uni/Blatt (Notizen).pdf"],
                    ["Meine Ablage/Uni/Blatt (2).pdf", "Meine Ablage/Uni/Blatt (2) (Notizen).pdf"]]
    check(paths(two) == expected && paths(two.reversed()).reversed() == expected, "two of a name in one folder: the older keeps it, the other gets (2)")
    two = [entry("Blatt", uni, 1), entry("blatt", uni, 2)]
    check(paths(two)[1] == ["Meine Ablage/Uni/blatt (2).pdf", "Meine Ablage/Uni/blatt (2) (Notizen).pdf"], "case does not tell names apart")
    two = [entry("Übung", uni, 1), entry("U\u{308}bung", uni, 2)]
    check(paths(two)[1] == ["Meine Ablage/Uni/Übung (2).pdf", "Meine Ablage/Uni/Übung (2) (Notizen).pdf"], "nor does the Unicode normalisation")
    two = [entry("X (Notizen)", [], 1), entry("X", [], 2)]
    check(paths(two) == [["X (Notizen).pdf", "X (Notizen) (Notizen).pdf"], ["X (2).pdf", "X (2) (Notizen).pdf"]],
          "a document named like another's copy with notes")
    two = [entry("X", [], 1), entry("X (Notizen)", [], 2)]
    check(paths(two) == [["X.pdf", "X (Notizen).pdf"], ["X (Notizen) (2).pdf", "X (Notizen) (2) (Notizen).pdf"]], "… and the other way round")
    let ownFolder = ["Meine Ablage": N.Present(folders: [N.key("uni"): "uni"]), "Meine Ablage/uni": N.Present(files: [N.key("BLATT.PDF")])]
    check(paths([entry("Blatt", uni, 1)], ownFolder) == [["Meine Ablage/uni/Blatt (2).pdf", "Meine Ablage/uni/Blatt (2) (Notizen).pdf"]],
          "a folder already there is used as it is spelt; a file of the user's keeps its name")
    two = [entry("A", uni + [C(key: "f:E1", name: "Übungen")], 1), entry("B", uni + [C(key: "f:E2", name: "Übungen")], 2)]
    check(paths(two).map { $0[0] } == ["Meine Ablage/Uni/Übungen/A.pdf", "Meine Ablage/Uni/Übungen (2)/B.pdf"], "two Drive folders of one name: two folders")
    two = [entry("Teil", uni + [C(key: "f:S", name: "Skript.pdf")], 1), entry("Skript", uni, 2)]
    check(paths(two)[1][0] == "Meine Ablage/Uni/Skript (2).pdf", "a folder and a file never share a name")
    check(paths([entry("Skript", uni, 1)], ["Meine Ablage/Uni": N.Present(folders: [N.key("skript.pdf"): "Skript.pdf"])])[0][0]
          == "Meine Ablage/Uni/Skript (2).pdf", "… nor a folder of the user's and a file")
    let long = String(repeating: "Lösung ", count: 60)
    let longPlan = N.plan([entry(long, uni, 1), entry(long, uni, 2)])
    check(longPlan.allSatisfy { $0.original.utf8.count <= 255 && $0.notes.utf8.count <= 255 } && longPlan[1].original.hasSuffix(" (2).pdf")
          && Set(longPlan.map { N.key($0.original) }).count == 2, "long names fit, with their number")
    let older = entry("Blatt", uni, 1)
    check(N.plan([older]).first == N.plan([entry("Blatt", uni, 5), older]).first { $0.id == older.id }, "a newer document of the name leaves the older's alone")

    // On disk.
    let root = scratch("mirror-lib").appendingPathComponent("PenPDF")
    let documents = scratch("mirror-documents")
    let lib = Library(root: root, defaults: suite("mirror"), now: { t })
    func add(_ name: String, _ location: DriveLocation?, seed: UInt64, notes: Bool, order: Double) -> Doc {
        var doc = Doc(name: name, driveFileID: "D-\(name)", driveParentID: nil)
        doc.location = location
        doc.added = t.addingTimeInterval(order)
        write(fakePDF(3_000 + Int(seed), seed: seed), to: lib.files(for: doc.id).original)
        if notes { write(fakePDF(4_000 + Int(seed), seed: seed + 100), to: lib.files(for: doc.id).annotated) }
        lib.add(doc)
        return doc
    }
    let mathe = DriveLocation(root: .myDrive, folders: [DriveFolderRef(id: "U", name: "Uni"), DriveFolderRef(id: "M", name: "Mathe")])
    let a = add("Blatt 1", mathe, seed: 1, notes: true, order: 1)
    let b = add("Blatt 2", mathe, seed: 2, notes: false, order: 2)
    let c = add("Skript", DriveLocation(root: .sharedDrive, driveID: "0A", driveName: "Fachschaft", folders: [DriveFolderRef(id: "S", name: "Skripten")]),
                seed: 3, notes: true, order: 3)
    _ = add("Neu", nil, seed: 4, notes: false, order: 4)
    func bytes(_ url: URL) -> Data? { try? Data(contentsOf: url) }
    let mirror = FilesMirror(documents: documents, manifestURL: root.appendingPathComponent("mirror.json"))
    var report = mirror.sync(lib.mirrorSources())
    var files = snapshot(documents)
    let dir = "Uni/Mathe/"
    check(Set(files.keys) == [dir + "Blatt 1.pdf", dir + "Blatt 1 (Notizen).pdf", dir + "Blatt 2.pdf", "Fachschaft/Skripten/Skript.pdf",
                              "Fachschaft/Skripten/Skript (Notizen).pdf", "Neu.pdf", N.readmeName],
          "the library's own folders (first from Drive), readable names (\(files.keys.sorted()))")
    check(files[dir + "Blatt 1.pdf"] == bytes(lib.files(for: a.id).original) && files[dir + "Blatt 1 (Notizen).pdf"] == bytes(lib.files(for: a.id).annotated)
          && files[dir + "Blatt 2.pdf"] == bytes(lib.files(for: b.id).original), "copies of the original and of the copy with notes")
    check(report.written == 6 && report.removed == 0, "six files written")
    check(mirror.sync(lib.mirrorSources()) == FilesMirror.Report(written: 0, unchanged: 6), "the second time nothing is written")

    // The user deletes one, changes another, puts files of their own, iOS fills the inbox.
    let docs = documents
    try? FileManager.default.removeItem(at: docs.appendingPathComponent(dir + "Blatt 1.pdf"))
    write(Data("meine Markierungen".utf8), to: docs.appendingPathComponent(dir + "Blatt 2.pdf"))
    write(Data("eigene Datei".utf8), to: docs.appendingPathComponent(dir + "Eigenes.pdf"))
    write(Data("fremd".utf8), to: docs.appendingPathComponent(dir + "Übung.pdf"))
    write(Data("aus Mail".utf8), to: docs.appendingPathComponent("Inbox/Anhang.pdf"))
    report = mirror.sync(lib.mirrorSources())
    files = snapshot(documents)
    check(report.written == 2 && report.keptAside == 1 && files[dir + "Blatt 1.pdf"] == bytes(lib.files(for: a.id).original)
          && files[dir + "Blatt 2.pdf"] == bytes(lib.files(for: b.id).original), "a file deleted or changed there is put back")
    check(files[dir + "Blatt 2 (bearbeitet).pdf"] == Data("meine Markierungen".utf8), "the changed one stays, as „… (bearbeitet).pdf“")
    check(files[dir + "Eigenes.pdf"] == Data("eigene Datei".utf8) && files["Inbox/Anhang.pdf"] == Data("aus Mail".utf8), "the user's files are left alone")
    let e = add("Übung", mathe, seed: 5, notes: false, order: 5)
    report = mirror.sync(lib.mirrorSources())
    files = snapshot(documents)
    check(files[dir + "Übung.pdf"] == Data("fremd".utf8) && files[dir + "Übung (2).pdf"] == bytes(lib.files(for: e.id).original),
          "a file of the user's keeps its name; the document takes the next")

    // A new copy with notes; a document renamed, one into the trash.
    write(fakePDF(5_555, seed: 77), to: lib.files(for: a.id).annotated)
    lib.update(a.id) { $0.name = "Blatt eins" }
    lib.moveToTrash(c.id)
    report = mirror.sync(lib.mirrorSources())
    files = snapshot(documents)
    check(files[dir + "Blatt eins (Notizen).pdf"] == fakePDF(5_555, seed: 77) && files[dir + "Blatt eins.pdf"] == bytes(lib.files(for: a.id).original)
          && files[dir + "Blatt 1.pdf"] == nil && files[dir + "Blatt 1 (Notizen).pdf"] == nil, "renamed: under the new name, with the newest copy with notes")
    check(!files.keys.contains { $0.hasPrefix("Fachschaft") }
          && !FileManager.default.fileExists(atPath: docs.appendingPathComponent("Fachschaft").path), "in the trash: gone from there, its empty folders too")
    check(report.removed == 4 && report.written == 2, "four removed, two written")

    // mirror.json lost: what lies there is recognised, nothing is doubled, nothing of the user's taken.
    let before = snapshot(documents)
    try? FileManager.default.removeItem(at: root.appendingPathComponent("mirror.json"))
    report = mirror.sync(lib.mirrorSources())
    check(report.adopted == 5 && report.written == 0 && snapshot(documents) == before, "after mirror.json was lost: taken over, nothing doubled (\(report))")
    check(mirror.sync(lib.mirrorSources()).unchanged == 5, "and from then on its own again")

    // A document without its original is left out; one changed there and no longer wanted stays the user's.
    write(Data("noch eine Änderung".utf8), to: docs.appendingPathComponent(dir + "Übung (2).pdf"))
    lib.moveToTrash(e.id)
    report = mirror.sync(lib.mirrorSources())
    check(bytes(docs.appendingPathComponent(dir + "Übung (2).pdf")) == Data("noch eine Änderung".utf8) && report.removed == 0,
          "a file the user changed is never deleted")
    lib.restoreFromTrash(e.id)
    try? FileManager.default.removeItem(at: lib.files(for: b.id).original)
    check(!lib.mirrorSources().contains { $0.id == b.id }, "a document without its original is not shown")

    // The library's own folders: a document moved, a folder renamed; the files follow, folders left empty go.
    lib.moveDocuments([a.id], to: ["Archiv"])
    _ = mirror.sync(lib.mirrorSources())
    files = snapshot(documents)
    check(files["Archiv/Blatt eins.pdf"] == bytes(lib.files(for: a.id).original) && files["Archiv/Blatt eins (Notizen).pdf"] != nil
          && files[dir + "Blatt eins.pdf"] == nil, "a document moved in the library moves in the Files app")
    _ = try? lib.renameFolder(["Archiv"], to: "Altes")
    _ = mirror.sync(lib.mirrorSources())
    files = snapshot(documents)
    check(files["Altes/Blatt eins.pdf"] != nil && files["Altes/Blatt eins (Notizen).pdf"] != nil
          && !FileManager.default.fileExists(atPath: docs.appendingPathComponent("Archiv").path), "a folder renamed: its files follow, the old folder goes")

    // A folder of the mirror's that the user replaced with a file of the same name: the file is the user's.
    lib.moveDocuments([a.id], to: ["Weg"])
    _ = mirror.sync(lib.mirrorSources())
    try? FileManager.default.removeItem(at: docs.appendingPathComponent("Weg"))
    write(Data("Datei des Nutzers".utf8), to: docs.appendingPathComponent("Weg"))
    lib.moveDocuments([a.id], to: ["Altes"])
    _ = mirror.sync(lib.mirrorSources())
    check(bytes(docs.appendingPathComponent("Weg")) == Data("Datei des Nutzers".utf8), "a folder that is no folder any more is never removed")
    check(!mirror.loadManifest().folders.contains("Weg"), "… and no longer the mirror's")
    // An empty folder of its own goes; one with something of the user's in it stays.
    lib.moveDocuments([a.id], to: ["Leer"])
    _ = mirror.sync(lib.mirrorSources())
    write(Data("auch des Nutzers".utf8), to: docs.appendingPathComponent("Leer/Zettel.txt"))
    lib.moveDocuments([a.id], to: ["Altes"])
    _ = mirror.sync(lib.mirrorSources())
    check(bytes(docs.appendingPathComponent("Leer/Zettel.txt")) == Data("auch des Nutzers".utf8), "a folder with a file of the user's stays")

    // Where the system cannot clone, the file is left out rather than copied in full, and "Speicher" says so.
    let noClone = FilesMirror(documents: scratch("mirror-noclone"), manifestURL: root.appendingPathComponent("mirror-noclone.json"))
    let refusing = lib.files(for: e.id).original
    noClone.place = { source, target in
        if source == refusing { return false }
        return try LibraryStore.placeCopy(of: source, at: target, cloneOnly: true)
    }
    report = noClone.sync(lib.mirrorSources())
    files = snapshot(noClone.documents)
    check(report.notCloned == 1 && !files.keys.contains { $0.hasSuffix("Übung.pdf") } && files.keys.contains { $0.hasSuffix("Blatt eins.pdf") },
          "a file that cannot be cloned is left out, the others are placed (\(report))")
    check(noClone.notCloned().files == 1 && noClone.notCloned().bytes == LibraryStore.fileSize(refusing), "… and counted for the settings")
    noClone.place = { try LibraryStore.placeCopy(of: $0, at: $1, cloneOnly: true) }
    _ = noClone.sync(lib.mirrorSources())
    check(noClone.notCloned().files == 0 && snapshot(noClone.documents).keys.contains { $0.hasSuffix("Übung.pdf") }, "once it can be cloned, it is there")
}

// MARK: PDFs from outside Drive: checks, the same PDF twice, names
@MainActor
func phaseImport() async throws {
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
    func sha(_ data: Data) -> String {
        var hasher = PortableSHA256()
        hasher.update(data)
        return hex(hasher.finalize())
    }
    check(ImportLogic.check(header: Data("%PDF-1.7\n".utf8), size: 9, name: "A") == nil, "a PDF")
    check(ImportLogic.check(header: Data(repeating: 0x20, count: 500) + Data("%PDF-1.4".utf8), size: 508, name: "A") == nil, "a few bytes before %PDF-")
    check(ImportLogic.check(header: Data(repeating: 0x20, count: 1020) + Data("%PDF-1.4".utf8), size: 1028, name: "A") == .notAPDF("A"), "but not more")
    check(ImportLogic.check(header: Data("Hallo".utf8), size: 5, name: "Brief.pdf") == .notAPDF("Brief.pdf"), "not a PDF")
    check(ImportLogic.check(header: Data(), size: 0, name: "Leer.pdf") == .empty("Leer.pdf"), "an empty file")
    check(ImportProblem.locked("Klausur.pdf").errorDescription?.contains("Passwort") == true
          && ImportProblem.notAPDF("Brief.pdf").errorDescription == "„Brief.pdf“ ist kein PDF.", "said in words")
    check(ImportLogic.baseName("Blatt 3.PDF") == "Blatt 3" && ImportLogic.baseName(" .pdf ") == nil && ImportLogic.baseName(nil) == nil
          && ImportLogic.baseName("Skript") == "Skript", "the name from the file name")
    check(ImportLogic.uniqueName("Blatt", among: ["blatt", "Blatt (2)", "Anderes"]) == "Blatt (3)" && ImportLogic.uniqueName("Übung", among: ["U\u{308}bung"]) == "Übung (2)"
          && ImportLogic.uniqueName("Neu", among: ["Blatt"]) == "Neu", "a name no other imported document has")
    check(sha(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
          && sha(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
          && sha(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)) == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
          "SHA-256 as FIPS 180-4 shows it")
    var million = PortableSHA256()
    for _ in 0..<(1_000_000 / 8) { million.update(Data("aaaaaaaa".utf8)) }
    check(hex(million.finalize()) == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0", "a million a's, in pieces")

    let lib = Library(root: scratch("import").appendingPathComponent("PenPDF"), defaults: suite("import"), now: { t })
    let incoming = lib.store.incomingURL
    let outside = scratch("outside")
    let big = fakePDF(3_000_000, seed: 5)
    write(big, to: outside.appendingPathComponent("Skript.pdf"))
    check(try ImportLogic.sha256(of: outside.appendingPathComponent("Skript.pdf")) == sha(big), "a large file is hashed in pieces, the same")
    let pdf = fakePDF(40_000, seed: 7)
    write(pdf, to: outside.appendingPathComponent("Blatt 3.pdf"))
    let staged = try ImportLogic.stage(outside.appendingPathComponent("Blatt 3.pdf"), in: incoming)
    check((try? Data(contentsOf: staged)) == pdf && (try? Data(contentsOf: outside.appendingPathComponent("Blatt 3.pdf"))) == pdf,
          "copied in; the file where it was stays as it is")
    let fine: (URL) -> ImportProblem? = { _ in nil }
    let prepared = try ImportLogic.prepare(staged: staged, name: "Blatt 3.pdf", validate: fine)
    check(prepared.name == "Blatt 3" && prepared.content == ImportLogic.Content(size: Int64(pdf.count), hash: sha(pdf)) && prepared.notesOf == nil,
          "checked and known by size and content")
    func refused(_ data: Data, _ name: String, _ validate: @escaping (URL) -> ImportProblem? = { _ in nil }) -> (ImportProblem?, Bool) {
        write(data, to: outside.appendingPathComponent(name))
        let staged = try! ImportLogic.stage(outside.appendingPathComponent(name), in: incoming)
        do {
            _ = try ImportLogic.prepare(staged: staged, name: name, validate: validate)
            return (nil, true)
        } catch {
            return (error as? ImportProblem, FileManager.default.fileExists(atPath: staged.path))
        }
    }
    var outcome = refused(Data("Hallo".utf8), "Brief.pdf")
    check(outcome.0 == .notAPDF("Brief.pdf") && !outcome.1, "not a PDF: refused, nothing kept")
    outcome = refused(Data(), "Leer.pdf")
    check(outcome.0 == .empty("Leer.pdf") && !outcome.1, "empty: refused")
    outcome = refused(pdf, "Klausur.pdf", { _ in .locked("Klausur.pdf") })
    check(outcome.0 == .locked("Klausur.pdf") && !outcome.1, "with a password (PDFKit tells on the iPad): refused")
    outcome = refused(pdf, "Kaputt.pdf", { _ in .damaged("Kaputt.pdf") })
    check(outcome.0 == .damaged("Kaputt.pdf") && !outcome.1, "damaged or without pages: refused")

    func bring(_ name: String, _ data: Data) throws -> Library.ImportResult {
        write(data, to: outside.appendingPathComponent(name))
        let prepared = try ImportLogic.prepare(staged: try ImportLogic.stage(outside.appendingPathComponent(name), in: incoming), name: name, validate: fine)
        let found = ImportLogic.duplicate(of: prepared.content, among: lib.knownOriginals())
        lib.remember(found.learned)
        return try lib.adopt(prepared, duplicate: found.id, fallback: "Importiert")
    }
    guard case let .added(doc) = try lib.adopt(prepared, duplicate: ImportLogic.duplicate(of: prepared.content, among: lib.knownOriginals()).id,
                                               fallback: "Importiert") else { check(false, "added"); return }
    check(doc.name == "Blatt 3" && doc.originalPending == true && doc.location == .imported && doc.driveFileID == "local-\(doc.id.uuidString)"
          && doc.originalHash == sha(pdf) && lib.docs == [doc], "a new document that goes into the app's Drive folder once, like a pasted PDF")
    check((try? Data(contentsOf: lib.files(for: doc.id).original)) == pdf && !FileManager.default.fileExists(atPath: staged.path)
          && (try? Data(contentsOf: lib.files(for: doc.id).meta)).flatMap(LibraryStore.decodeDoc) == doc, "its original moved in, its meta.json written")
    check(try bring("Kopie von Blatt 3.pdf", pdf) == .existing(doc) && lib.docs.count == 1, "the same PDF again, under another name: the first opens")
    var other = pdf
    other[other.count - 30] ^= 0xFF
    let second = try bring("Blatt 3.pdf", other)
    check(second.doc.name == "Blatt 3 (2)" && lib.docs.count == 2 && second == .added(second.doc), "the same size, other bytes: a document of its own, its name with (2)")
    let earlier = fakePDF(5_000, seed: 9)
    var old = Doc(name: "Alt", driveFileID: "DRIVE-ALT", driveParentID: nil)
    write(earlier, to: lib.files(for: old.id).original)
    lib.add(old)
    old = lib.doc(old.id)!
    var alike = fakePDF(5_000, seed: 10)
    var older = Doc(name: "Älter", driveFileID: "DRIVE-ÄLTER", driveParentID: nil)
    write(alike, to: lib.files(for: older.id).original)
    lib.add(older)
    older = lib.doc(older.id)!
    alike[alike.count - 40] ^= 0x55
    let lookalike = try bring("Ähnlich.pdf", alike)
    check(lookalike.doc.id != older.id && lookalike == .added(lookalike.doc) && lib.doc(older.id)?.originalHash == sha(fakePDF(5_000, seed: 10)),
          "a document from before 0.7 of the same size, other bytes: no duplicate (its content worked out on the way and kept)")
    check(try bring("Alt.pdf", earlier).doc.id == old.id && lib.doc(old.id)?.originalHash == sha(earlier) && lib.doc(old.id)?.originalSize == Int64(earlier.count),
          "a document from before 0.7 is recognised too; its content is worked out once and kept")
    write(opaque(700, seed: 3), to: lib.files(for: doc.id).dir.appendingPathComponent("ink.drawing"))
    lib.moveToTrash(doc.id)
    check(try bring("Blatt 3.pdf", pdf) == .restored(lib.doc(doc.id) ?? doc) && lib.trash.isEmpty
          && FileManager.default.fileExists(atPath: lib.files(for: doc.id).dir.appendingPathComponent("ink.drawing").path),
          "the same PDF as one in the trash: that one comes back, with its notes")
    check(((try? FileManager.default.contentsOfDirectory(atPath: incoming.path)) ?? []).isEmpty, "nothing is left in incoming/")
    // The document it duplicates deleted for good while the hash was worked out: a document after all, no error.
    let lateBytes = fakePDF(6_000, seed: 12)
    write(lateBytes, to: outside.appendingPathComponent("Spät.pdf"))
    let late = try ImportLogic.prepare(staged: try ImportLogic.stage(outside.appendingPathComponent("Spät.pdf"), in: incoming), name: "Spät.pdf", validate: fine)
    let afterAll = try? lib.adopt(late, duplicate: UUID(), fallback: "Importiert")
    check(afterAll.map { if case .added = $0 { return true } else { return false } } == true
          && afterAll.map { (try? Data(contentsOf: lib.files(for: $0.doc.id).original)) == lateBytes } == true,
          "the duplicate gone meanwhile: the PDF becomes a document after all")
    // Any of a document's files in Drive finds it, in the trash too (picking the app's own copy of a trashed one).
    lib.update(second.doc.id) { $0.annotatedFileID = "COPY-NOTES"; $0.originalCopyID = "COPY-OWN" }
    lib.moveToTrash(second.doc.id)
    check(lib.doc(anyFileID: "COPY-OWN")?.doc.id == second.doc.id && lib.doc(anyFileID: "COPY-OWN")?.inTrash == true
          && lib.doc(anyFileID: "COPY-NOTES")?.inTrash == true && lib.doc(anyFileID: old.driveFileID)?.inTrash == false
          && lib.doc(anyFileID: "NONE") == nil, "a document is found by any of its files, the app's copy of its original too")
    lib.restoreFromTrash(second.doc.id)
    let carrier = outside.appendingPathComponent("Blatt (Notizen).pdf")
    write(fakePDF(3_000, seed: 11), to: carrier)
    try PDFPayload(originalFileID: "DRIVE-ORIGINAL", originalName: "Blatt", layout: Data("{}".utf8), ink: nil).append(to: carrier)
    let notesCopy = try ImportLogic.prepare(staged: try ImportLogic.stage(carrier, in: incoming), name: "Blatt (Notizen).pdf", validate: fine)
    check(notesCopy.notesOf == "DRIVE-ORIGINAL", "a copy with notes from PenPDF is known by what it carries (its notes go onto the original)")
    try? FileManager.default.removeItem(at: notesCopy.staged)
    check(ImportLogic.stamp(Date(timeIntervalSince1970: 1_800_000_000)).range(of: #"^\d{1,2}\.\d\d\.\d{4}, \d{1,2}\.\d\d$"#, options: .regularExpression) != nil,
          "a name for a PDF without one: date and time, no colon (\(ImportLogic.stamp(Date(timeIntervalSince1970: 1_800_000_000))))")
}

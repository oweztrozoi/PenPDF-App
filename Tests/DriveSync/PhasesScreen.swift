import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  The pure parts of the library screen and the settings: the grid at the iPad's widths, the path bar and where its
//  steps lead, the order setting, the lines under the settings' topics; and the library's own folders: names, every
//  operation and what it tells, the first folder from Drive, the library keeping them, the configuration file
//  carrying them (round trip, a new installation, a newer and an older file).
//  Each phase is a function of its own, called from main.swift (one phase per process); its parts are functions too.

// MARK: The library screen, its own folders and the settings' summaries
@MainActor
func phaseLibrary() async throws {
    checkGrid()
    checkScreenParts()
    checkFolderNames()
    checkOwnFolders()
    checkFolderLibrary()
    try await checkFolderConfiguration()
    checkSummaries()
}

@MainActor
private func checkGrid() {
    // The grid: columns and tile width at the usual widths (Slide Over, Split View, iPad mini, 11", 13"; portrait and
    // landscape), margins taking what the whole-point tiles leave over.
    let widths: [(width: Double, columns: Int, tile: Double, margin: Double)] = [
        (320, 2, 130, 20), (375, 2, 157, 20.5), (507, 2, 223, 20.5), (678, 3, 199, 20.5), (744, 4, 161, 20),
        (820, 4, 180, 20), (834, 4, 183, 21), (1024, 5, 180, 22), (1032, 5, 182, 21), (1133, 6, 165, 21.5),
        (1180, 6, 173, 21), (1194, 6, 175, 22), (1210, 6, 178, 21), (1366, 7, 172, 21), (1376, 7, 173, 22.5),
    ]
    for (width, columns, tile, margin) in widths {
        let grid = LibraryGrid(width: width)
        check(grid.columns == columns && grid.tileWidth == tile && grid.margin == margin,
              "\(Int(width)) pt: \(columns) columns of \(tile) pt, margins \(margin) (\(grid.columns) of \(grid.tileWidth), \(grid.margin))")
        check(grid.used == width && grid.spacing == LibraryGrid.gap, "\(Int(width)) pt: margins, tiles and spacing make up exactly the width")
        check(grid.pictureHeight == (tile * 4 / 3).rounded(), "\(Int(width)) pt: the picture box is 3 : 4 (\(grid.pictureHeight))")
    }
    check(LibraryGrid(width: 820).columns == 4 && LibraryGrid(width: 1180).columns == 6 && LibraryGrid(width: 320).columns == 2,
          "11 inch: 4 columns upright, 6 across; Slide Over 2")
    var steady = true, previous = 0
    for width in stride(from: 300.0, through: 1400, by: 0.5) {
        let grid = LibraryGrid(width: width)
        let leftover = grid.margin - LibraryGrid.gap
        if grid.used != width || grid.columns < previous || grid.tileWidth != grid.tileWidth.rounded()
            || leftover < 0 || leftover >= Double(grid.columns) / 2
            || (grid.columns > LibraryGrid.minimumColumns && grid.tileWidth < LibraryGrid.minimumTile) {
            steady = false
            print("    \(width): \(grid)")
        }
        previous = grid.columns
    }
    check(steady, "from 300 to 1400 pt: the width is used exactly, more width never means fewer columns, whole-point tiles, "
          + "a margin is the gap and less than half a point per column, a tile narrower than the minimum only in two columns")
    let oddWidths: [Double] = [0, 1, 39, 61, -5, .nan, .infinity, -.infinity, 1e300]
    let odd = oddWidths.map(LibraryGrid.init(width:))
    check(odd.allSatisfy { $0.columns >= 2 && $0.columns <= 20 && $0.tileWidth >= 1 && $0.pictureHeight >= 1 && $0.margin >= 0
        && [$0.tileWidth, $0.pictureHeight, $0.margin, $0.width].allSatisfy(\.isFinite) }, "no width gives a negative or endless size")
    check(LibraryGrid(width: 2560).columns == 14 && LibraryGrid(width: 1e6).columns == 20, "an external display: more columns, up to 20")

}

@MainActor
private func checkScreenParts() {
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    let crumbs = LibraryTree.crumbs(at: ["Uni", "Mathe"])
    check(crumbs.map(\.name) == ["Bibliothek", "Uni", "Mathe"] && crumbs.map(\.keys) == [[], ["Uni"], ["Uni", "Mathe"]]
          && crumbs.map(\.here) == [false, false, true], "the path bar: Bibliothek › Uni › Mathe, the last is the page")
    check(LibraryTree.crumbs(at: []).map(\.name) == ["Bibliothek"] && LibraryTree.crumbs(at: []).first?.here == true, "the top itself")
    let uni = ["Uni"], mathe = ["Uni", "Mathe"]
    check(LibraryTree.jump(to: [], from: [uni, mathe]) == (0, nil), "to the top: everything closes")
    check(LibraryTree.jump(to: uni, from: [uni, mathe]) == (1, nil) && LibraryTree.jump(to: ["uni"], from: [uni, mathe]) == (1, nil),
          "a step that is open: back to it (case aside)")
    check(LibraryTree.jump(to: uni, from: [mathe]) == (0, uni), "a step skipped (a folder opened from the search): opened in its place")
    check(LibraryTree.jump(to: mathe, from: [uni, ["Uni", "Mathe", "Übungen"]]) == (1, mathe), "… keeping what lies above it")
    check(LibraryTree.placeText([]) == "Bibliothek" && LibraryTree.placeText(mathe) == "Uni › Mathe", "where something lies, under its name")

    // The order chosen, as stored.
    let store = suite("library-order")
    check(LibraryTree.Order.stored(store.object(forKey: LibraryTree.Order.key)) == .lastOpened, "nothing stored: last opened")
    store.set(LibraryTree.Order.name.rawValue, forKey: LibraryTree.Order.key)
    check(LibraryTree.Order.stored(store.object(forKey: LibraryTree.Order.key)) == .name, "stored: kept")
    check(LibraryTree.Order.allCases.allSatisfy { LibraryTree.Order.stored($0.rawValue) == $0 }
          && LibraryTree.Order.stored("nach Farbe") == .lastOpened && LibraryTree.Order.stored(3) == .lastOpened && LibraryTree.Order.stored(true) == .lastOpened,
          "every order comes back; anything unknown is last opened")
    check(Set(LibraryTree.Order.allCases.map(\.title)).count == 4 && LibraryTree.Order.key == "libraryOrder", "four orders, four names")
    func folder(_ documents: Int, _ folders: Int) -> LibraryTree.Folder {
        LibraryTree.Folder(path: [], documentCount: documents, folderCount: folders, lastOpened: t, added: t, lastChanged: t)
    }
    check(folder(1, 0).summary == "1 Dokument" && folder(8, 2).summary == "8 Dokumente · 2 Ordner" && folder(0, 0).summary == "Leer"
          && folder(0, 1).summary == "0 Dokumente · 1 Ordner", "a folder's line")

    // Dragging a document onto a folder: only the library's own texts count.
    let a = UUID(), b = UUID()
    check(DocumentDrag.ids([DocumentDrag.text(a), "Hallo", "penpdf-document:kaputt", a.uuidString, DocumentDrag.text(b)]) == [a, b],
          "dropped texts: the documents among them, nothing else")

    // A document's first folder, from where its original lies in Drive.
    func ref(_ name: String) -> DriveFolderRef { DriveFolderRef(id: "F-" + name, name: name) }
    check(LibraryTree.defaultFolder(for: DriveLocation(root: .myDrive, folders: [ref("Uni"), ref("Mathe")])) == ["Uni", "Mathe"]
          && LibraryTree.defaultFolder(for: DriveLocation(root: .myDrive)) == [], "My Drive: its folders at the top of the library, its top the top")
    check(LibraryTree.defaultFolder(for: DriveLocation(root: .sharedDrive, driveID: "0A", driveName: "Fachschaft", folders: [ref("Skripten")]))
          == ["Fachschaft", "Skripten"] && LibraryTree.defaultFolder(for: DriveLocation(root: .sharedDrive, driveID: "0B")) == ["Geteilte Ablage"],
          "a shared drive under its name")
    check(LibraryTree.defaultFolder(for: DriveLocation(root: .sharedWithMe, folders: [ref("Vorlesung")])) == ["Für mich freigegeben", "Vorlesung"]
          && LibraryTree.defaultFolder(for: .imported) == ["Importiert"]
          && LibraryTree.defaultFolder(for: DriveLocation(root: .other, folders: [ref("A")])) == ["Google Drive", "A"],
          "shared with the user, imported, the rest of Drive")
    check(LibraryTree.defaultFolder(for: DriveLocation(root: .myDrive, folders: [ref("Teil 1/2"), ref("  "), ref("..")])) == ["Teil 1-2", "Ohne Namen", "Ohne Namen"],
          "names Drive allows and folders do not: made valid")
    var doc = Doc(name: "Blatt", driveFileID: "D", driveParentID: nil)
    check(LibraryTree.folder(of: doc) == [], "no folder, no place: the top")
    doc.location = DriveLocation(root: .myDrive, folders: [ref("Uni")])
    check(LibraryTree.folder(of: doc) == ["Uni"], "no folder of its own yet: the one from Drive")
    doc.folder = ["Ablage", "Sonstiges"]
    check(LibraryTree.folder(of: doc) == ["Ablage", "Sonstiges"] && LibraryTree.components(of: doc).map(\.name) == ["Ablage", "Sonstiges"]
          && LibraryTree.components(of: doc.location).map(\.name) == ["Meine Ablage", "Uni"], "its own folder; Drive stays its origin")
}

@MainActor
private func checkFolderNames() {
    typealias N = FolderName
    check(N.validate("  Mathe  ") == .success("Mathe") && N.validate("Mathe\n  1\t") == .success("Mathe 1"), "trimmed, white space as one space")
    check(N.validate("") == .failure(.empty) && N.validate(" \n ") == .failure(.empty), "never empty")
    check(N.validate("Teil 1/2") == .failure(.slash), "no /")
    check(N.validate(String(repeating: "x", count: 81)) == .failure(.tooLong) && N.validate(String(repeating: "ä", count: 80)) == .success(String(repeating: "ä", count: 80)),
          "at most 80 characters")
    check(N.validate(".") == .failure(.dots) && N.validate("..") == .failure(.dots) && N.validate(".versteckt") == .success(".versteckt"), "not only dots")
    check(N.validate("mathe", among: ["Physik", "Mathe"]) == .failure(.exists("Mathe")), "a name taken beside it, case aside")
    check(N.validate("U\u{308}bung", among: ["Übung"]) == .failure(.exists("Übung")), "… and Unicode normalisation aside")
    check(N.validate("MATHE", among: ["Mathe"], except: "Mathe") == .success("MATHE"), "a folder may take another spelling of its own name")
    check(N.clean("Teil 1/2") == "Teil 1-2" && N.clean("") == "Ohne Namen" && N.clean("...") == "Ohne Namen"
          && N.clean(String(repeating: "y", count: 100)) == String(repeating: "y", count: 80) && N.clean("Mathe 1") == "Mathe 1", "made valid without asking; a valid name stays")
    check(N.isValid("Mathe") && !N.isValid(" Mathe") && !N.isValid("a/b") && !N.isValid(""), "valid as it is")
    check([N.Problem.empty, .slash, .tooLong, .dots, .exists("X"), .missing, .intoItself].allSatisfy { !$0.message.isEmpty }, "every problem is told in words")
}

@MainActor
private func checkOwnFolders() {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID()
    var tree = OwnFolders(paths: [["Uni"], ["uni", "Mathe"], ["Leer"]], documents: [a: ["Uni", "Mathe"], b: ["UNI", "Physik", "Übungen"], c: []])
    check(tree.paths == [["Leer"], ["Uni"], ["Uni", "Mathe"], ["Uni", "Physik"], ["Uni", "Physik", "Übungen"]],
          "every folder once, the folders above listed, in the first spelling, parents first (\(tree.paths))")
    check(tree.documents == [a: ["Uni", "Mathe"], b: ["Uni", "Physik", "Übungen"], c: []], "documents in the spelling of their folders; [] the top")
    check(tree.existing(["UNI", "mathe"]) == ["Uni", "Mathe"] && tree.existing(["Uni", "Chemie"]) == nil && tree.existing([]) == [], "a folder found, case aside")
    check(tree.children(of: ["Uni"]) == [["Uni", "Mathe"], ["Uni", "Physik"]] && tree.children(of: []) == [["Leer"], ["Uni"]], "what lies in a folder")

    // Making folders.
    var made = try? tree.create("Analysis", in: ["uni"])
    check(made?.path == ["Uni", "Analysis"] && made?.change.created == [["Uni", "Analysis"]] && made?.change.documents.isEmpty == true,
          "a new folder, in its parent's spelling")
    check((try? tree.create("mathe", in: ["Uni"])) == nil && throwsProblem({ _ = try tree.create("mathe", in: ["Uni"]) }) == .exists("Mathe"),
          "a name taken there is refused")
    check(throwsProblem({ _ = try tree.create("a/b", in: []) }) == .slash && throwsProblem({ _ = try tree.create(" ", in: []) }) == .empty,
          "a name that is none is refused")
    made = try? tree.create("Neu", in: ["Gibt", "Es Nicht"])
    check(made?.change.created == [["Gibt"], ["Gibt", "Es Nicht"], ["Gibt", "Es Nicht", "Neu"]], "a missing parent is made with it")

    // Documents into a folder.
    var change = tree.move(documents: [a, d], to: ["UNI", "analysis"])
    check(tree.documents[a] == ["Uni", "Analysis"] && tree.documents[d] == ["Uni", "Analysis"]
          && change.documents == [a: .init(from: ["Uni", "Mathe"], to: ["Uni", "Analysis"]), d: .init(from: nil, to: ["Uni", "Analysis"])]
          && change.created.isEmpty, "documents moved, one that had no folder yet among them; told from where to where")
    check(tree.move(documents: [a], to: ["Uni", "Analysis"]).isEmpty && tree.paths.contains(["Uni", "Mathe"]), "moved where it is: nothing; the folder left stays")

    // Renaming.
    change = (try? tree.rename(["Uni", "Physik"], to: "Physik 1")) ?? FolderChange()
    check(tree.existing(["Uni", "Physik"]) == nil && tree.existing(["Uni", "Physik 1", "Übungen"]) == ["Uni", "Physik 1", "Übungen"]
          && tree.documents[b] == ["Uni", "Physik 1", "Übungen"] && change.folders == [.init(from: ["Uni", "Physik"], to: ["Uni", "Physik 1"])]
          && change.documents[b]?.to == ["Uni", "Physik 1", "Übungen"], "renamed: what lies in it and below follows")
    check(((try? tree.rename(["Uni", "Physik 1"], to: "Physik 1")) ?? FolderChange(folders: [.init(from: [], to: nil)])).isEmpty, "the same name: nothing")
    change = (try? tree.rename(["uni", "physik 1"], to: "PHYSIK 1")) ?? FolderChange()
    check(tree.existing(["Uni", "Physik 1"]) == ["Uni", "PHYSIK 1"] && tree.documents[b] == ["Uni", "PHYSIK 1", "Übungen"]
          && change.folders == [.init(from: ["Uni", "Physik 1"], to: ["Uni", "PHYSIK 1"])], "another spelling of its own name")
    let e = UUID(), f = UUID()
    tree.move(documents: [e], to: ["Uni", "Mathe", "Übungen"])
    tree.move(documents: [f], to: ["Uni", "Analysis", "übungen"])
    change = (try? tree.rename(["Uni", "Mathe"], to: "analysis")) ?? FolderChange()
    check(tree.existing(["Uni", "Mathe"]) == nil && tree.children(of: ["Uni", "Analysis"]) == [["Uni", "Analysis", "übungen"]]
          && tree.documents[e] == ["Uni", "Analysis", "übungen"] && tree.documents[f] == ["Uni", "Analysis", "übungen"]
          && change.folders == [.init(from: ["Uni", "Mathe"], to: ["Uni", "Analysis"])],
          "renamed like a folder beside it: one folder, in the spelling there; folders of one name in them, too")
    check(throwsProblem({ _ = try tree.rename(["Uni", "Analysis"], to: "") }) == .empty
          && throwsProblem({ _ = try tree.rename(["Gibt es nicht"], to: "X") }) == .missing, "no name, or no such folder: refused")

    // Moving folders.
    change = (try? tree.move(folder: ["Uni", "Analysis"], into: [])) ?? FolderChange()
    check(tree.existing(["Analysis", "übungen"]) != nil && tree.existing(["Uni", "Analysis"]) == nil && tree.documents[a] == ["Analysis"]
          && tree.documents[e] == ["Analysis", "übungen"] && change.folders == [.init(from: ["Uni", "Analysis"], to: ["Analysis"])],
          "a folder moved to the top, what lies in it along")
    check(throwsProblem({ _ = try tree.move(folder: ["Analysis"], into: ["Analysis", "übungen"]) }) == .intoItself
          && throwsProblem({ _ = try tree.move(folder: ["Analysis"], into: ["analysis"]) }) == .intoItself, "never into itself or below itself")
    check(((try? tree.move(folder: ["Analysis"], into: [])) ?? FolderChange(created: [[]])).isEmpty
          && throwsProblem({ _ = try tree.move(folder: ["Analysis"], into: ["Gibt es nicht"]) }) == .missing, "where it is: nothing; nowhere: refused")
    let g = UUID()
    tree.move(documents: [g], to: ["Uni", "leer", "Tief"])
    change = (try? tree.move(folder: ["Uni", "leer"], into: [])) ?? FolderChange()
    check(tree.existing(["Uni", "leer"]) == nil && tree.documents[g] == ["Leer", "Tief"] && change.folders == [.init(from: ["Uni", "leer"], to: ["Leer"])],
          "moved where one of its name lies: the two become one")

    // Deleting.
    let x = UUID(), y = UUID(), z = UUID(), w = UUID()
    var other = OwnFolders(paths: [["Mathe"], ["Uni", "Mathe", "Blätter"], ["Uni", "Leer"]],
                           documents: [x: ["Uni"], y: ["Uni", "Mathe"], z: ["Uni", "Mathe", "Blätter"], w: ["Mathe"]])
    change = other.delete(["uni"])
    check(other.paths == [["Leer"], ["Mathe"], ["Mathe", "Blätter"]] && other.documents == [x: [], y: ["Mathe"], z: ["Mathe", "Blätter"], w: ["Mathe"]],
          "deleted: nothing lost, what lay in it one level up, a folder of one name there merged (\(other.paths))")
    check(change.folders == [.init(from: ["Uni"], to: nil)] && change.documents.count == 3 && change.documents[x] == .init(from: ["Uni"], to: []),
          "told: the folder gone, each document moved")
    check(other.delete(["Gibt es nicht"]).isEmpty && other.delete([]).isEmpty && other.paths.count == 3, "no such folder, or the top: nothing")
    other.remove(document: w)
    check(other.documents[w] == nil && other.paths.contains(["Mathe"]), "a document deleted for good: its folder stays")
}

/// The problem an operation threw, if it threw one.
private func throwsProblem(_ operation: () throws -> Void) -> FolderName.Problem? {
    do { try operation() } catch let problem as FolderName.Problem { return problem } catch { return nil }
    return nil
}

@MainActor
private func checkFolderLibrary() {
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    let root = scratch("own-folders").appendingPathComponent("PenPDF")
    let defaults = suite("own-folders")
    var heard: [FolderChange] = []
    var lib = Library(root: root, defaults: defaults, now: { t })
    lib.foldersDidChange = { heard.append($0) }
    func add(_ name: String, _ location: DriveLocation?) -> Doc {
        var doc = Doc(name: name, driveFileID: "D-" + name, driveParentID: nil)
        doc.location = location
        lib.add(doc)
        return lib.doc(doc.id) ?? doc
    }
    let mathe = DriveLocation(root: .myDrive, folders: [DriveFolderRef(id: "U", name: "Uni"), DriveFolderRef(id: "M", name: "Mathe")])
    let a = add("Blatt 1", mathe), b = add("Neu", nil), c = add("Eingefügt", .imported)
    check(a.folder == ["Uni", "Mathe"] && b.folder == nil && c.folder == ["Importiert"] && lib.folders == [["Importiert"], ["Uni"], ["Uni", "Mathe"]],
          "a document's first folder from Drive at once; without a place it waits at the top")
    check(heard.count == 2 && heard.allSatisfy { $0.cause == .defaultFolder } && heard.first?.documents[a.id] == .init(from: nil, to: ["Uni", "Mathe"]),
          "each first folder is told, as worked out from Drive")
    lib.update(b.id) { $0.location = DriveLocation(root: .myDrive, folders: [DriveFolderRef(id: "U", name: "Uni")]) }
    check(lib.doc(b.id)?.folder == ["Uni"] && heard.last?.documents[b.id] == .init(from: nil, to: ["Uni"]), "its place found later: its folder then")
    lib.update(a.id) { $0.location = DriveLocation(root: .sharedDrive, driveID: "0A", driveName: "Fachschaft") }
    check(lib.doc(a.id)?.folder == ["Uni", "Mathe"] && heard.count == 3, "moved in Drive afterwards: it stays where it is, Drive is its origin only")

    // Folders made, documents moved; empty folders kept on disk.
    check((try? lib.createFolder(named: " Leer ", in: [])) == ["Leer"] && heard.last?.created == [["Leer"]] && heard.last?.cause == .user, "a folder made")
    check(throwsProblem({ try lib.createFolder(named: "leer", in: []) }) == .exists("Leer"), "a name taken: refused")
    lib.moveDocuments([a.id], to: ["Leer"])
    check(lib.doc(a.id)?.folder == ["Leer"] && lib.folders.contains(["Uni", "Mathe"]) && heard.last?.documents[a.id] == .init(from: ["Uni", "Mathe"], to: ["Leer"]),
          "a document moved; the folder it left stays, empty")
    let kept = (try? Data(contentsOf: root.appendingPathComponent("library-folders.json"))).flatMap { try? JSONDecoder().decode([[String]].self, from: $0) }
    check(kept == [["Uni", "Mathe"]], "library-folders.json holds the folders no document lies in (\(String(describing: kept)))")
    lib = Library(root: root, defaults: defaults, now: { t })
    lib.foldersDidChange = { heard.append($0) }
    check(lib.folders == [["Importiert"], ["Leer"], ["Uni"], ["Uni", "Mathe"]] && lib.doc(a.id)?.folder == ["Leer"] && lib.doc(b.id)?.folder == ["Uni"],
          "the next start finds every folder, the empty ones too, and every document in its own")

    // Renamed with what lies in it, the trash too; deleted without losing anything.
    lib.moveToTrash(b.id)
    let count = heard.count
    check((try? lib.renameFolder(["Uni"], to: "Studium")) != nil && lib.trashed(b.id)?.folder == ["Studium"]
          && lib.folders.contains(["Studium", "Mathe"]) && !lib.folders.contains(["Uni"]) && heard.count == count + 1
          && heard.last?.folders == [.init(from: ["Uni"], to: ["Studium"])], "renamed: a document in the trash follows, a folder below too")
    lib.restoreFromTrash(b.id)
    check(lib.doc(b.id)?.folder == ["Studium"], "back from the trash into its folder")
    check(throwsProblem({ try lib.moveFolder(["Studium"], into: ["Studium", "Mathe"]) }) == .intoItself, "never into itself")
    check((try? lib.moveFolder(["Leer"], into: ["Studium", "Mathe"])) != nil && lib.doc(a.id)?.folder == ["Studium", "Mathe", "Leer"], "a folder moved with its document")
    lib.deleteFolder(["Studium"])
    check(lib.doc(b.id)?.folder == [] && lib.doc(a.id)?.folder == ["Mathe", "Leer"] && lib.folders == [["Importiert"], ["Mathe"], ["Mathe", "Leer"]]
          && heard.last?.folders == [.init(from: ["Studium"], to: nil)], "deleted: its documents and folders one level up")
    let reopened = Library(root: root, defaults: defaults, now: { t })
    check(reopened.folders == lib.folders && reopened.docs.map(\.folder) == lib.docs.map(\.folder) && reopened.trash.isEmpty, "all of it kept")

    // An entry from an older version without "folder" is read, and the start works its folder out once.
    var raw = (try? JSONSerialization.jsonObject(with: LibraryStore.encode(lib.docs) ?? Data())) as? [[String: Any]] ?? []
    for index in raw.indices { raw[index]["folder"] = nil }
    let older = (try? JSONSerialization.data(withJSONObject: raw)).flatMap(LibraryStore.decodeIndex)
    check(older?.count == 3 && older?.allSatisfy { $0.folder == nil } == true, "an index without folders is read")
    let fresh = scratch("own-folders-old").appendingPathComponent("PenPDF")
    try? FileManager.default.createDirectory(at: fresh.appendingPathComponent("docs"), withIntermediateDirectories: true)
    var placed = Doc(name: "Skript", driveFileID: "D-Skript", driveParentID: nil)
    placed.location = DriveLocation(root: .sharedWithMe, folders: [DriveFolderRef(id: "V", name: "Vorlesung")])
    var unplaced = Doc(name: "Offen", driveFileID: "D-Offen", driveParentID: nil)
    unplaced.folder = nil
    _ = LibraryStore(root: fresh).writeIndex([placed, unplaced])
    let started = Library(root: fresh, defaults: suite("own-folders-old"), now: { t })
    check(started.doc(placed.id)?.folder == ["Für mich freigegeben", "Vorlesung"] && started.doc(unplaced.id)?.folder == nil
          && started.folders == [["Für mich freigegeben"], ["Für mich freigegeben", "Vorlesung"]], "the start gives a document with a known place its first folder")
}

@MainActor
private func checkFolderConfiguration() async throws {
    // The file: a round trip, and what an older version or a broken entry leaves.
    var values = ConfigValues()
    values.folders = [["Leer"], ["Uni"], ["Uni", "Mathe"]]
    values.documents = [ConfigDocument(driveFileID: "F-1", name: "Blatt", folder: ["Uni", "Mathe"]), ConfigDocument(driveFileID: "F-2", name: "Oben", folder: []),
                        ConfigDocument(driveFileID: "F-3", name: "Ohne")]
    let composed = ConfigLogic.compose(raw: [:], values: values, updatedAt: Date(), appVersion: "test")
    let read = ConfigLogic.values(from: composed)
    check(read.folders == values.folders && read.documents.map(\.folder) == [["Uni", "Mathe"], [], nil], "folders and each document's folder: there and back")
    check(composed["folders"] != nil && (composed["files"] as? [[String: Any]])?[2]["folder"] == nil, "a document without a folder has none in the file")
    var older = composed
    older["folders"] = nil
    var files = older["files"] as? [[String: Any]] ?? []
    for index in files.indices { files[index]["folder"] = nil }
    older["files"] = files
    check(ConfigLogic.values(from: older).folders == nil && ConfigLogic.values(from: older).documents.allSatisfy { $0.folder == nil }
          && ConfigLogic.compose(raw: older, values: ConfigLogic.values(from: older), updatedAt: Date(), appVersion: "test")["folders"] == nil,
          "a file from before the folders: none, and none written back")
    var broken = composed
    broken["folders"] = [["Uni"], ["a/b"], "kaputt", [], ["ok", 5], ["  "]]
    files = broken["files"] as? [[String: Any]] ?? []
    files[0]["folder"] = ["Uni", ""]
    files[1]["folder"] = "Uni"
    broken["files"] = files
    let repaired = ConfigLogic.values(from: broken)
    check(repaired.folders == [["Uni"]] && repaired.documents[0].folder == nil && repaired.documents[1].folder == nil,
          "a path that is none is left out, a document's broken folder is none")
    let documentFolders = ["F-1": ["Uni", "Mathe"], "F-2": [String](), "F-3": ["Importiert"]]
    check(ConfigLogic.baseline(older, folders: values.folders ?? [], documentFolders: documentFolders)
          == ConfigLogic.fingerprint(ConfigLogic.compose(raw: older, values: { var v = ConfigLogic.values(from: older); v.folders = values.folders
              for i in v.documents.indices { v.documents[i].folder = documentFolders[v.documents[i].driveFileID] }; return v }(),
                                                          updatedAt: Date(timeIntervalSince1970: 0), appVersion: "")),
          "after the update the folders worked out here count as in an older file")
    check(ConfigLogic.baseline(composed, folders: [["Anders"]], documentFolders: [:]) == ConfigLogic.baseline(composed), "a file with folders keeps its own")

    // Through Drive: written, brought back by a new installation, a newer file wins, an older one loses.
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    let first = Library(root: scratch("config-folders-a").appendingPathComponent("PenPDF"), defaults: suite("config-folders-a"), now: { t })
    var blatt = Doc(name: "Blatt", driveFileID: "F-BLATT", driveParentID: nil)
    blatt.folder = ["Uni", "Mathe"]
    first.add(blatt)
    first.add(Doc(name: "Oben", driveFileID: "F-OBEN", driveParentID: nil))
    _ = try? first.createFolder(named: "Leer", in: [])
    let writer = ConfigStore(library: first)
    writer.drive = { drive }
    await writer.reconcile()
    writer.drive = { nil }
    guard let written = await remoteConfig() else { check(false, "config written"); return }
    let remote = ConfigLogic.values(from: written.json)
    check(remote.folders == [["Leer"], ["Uni"], ["Uni", "Mathe"]] && remote.documents.first { $0.driveFileID == "F-BLATT" }?.folder == ["Uni", "Mathe"]
          && remote.documents.first { $0.driveFileID == "F-OBEN" }?.folder == nil, "the file holds the folders and each document's folder")

    // A new installation: an empty library, no local file.
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PenPDF")
    try? FileManager.default.removeItem(at: support.appendingPathComponent(ConfigLogic.fileName))
    let second = Library(root: scratch("config-folders-b").appendingPathComponent("PenPDF"), defaults: suite("config-folders-b"), now: { t })
    var heard: [FolderChange] = []
    second.foldersDidChange = { heard.append($0) }
    let reader = ConfigStore(library: second)
    reader.restore = { document in
        let doc = Doc(name: document.name, driveFileID: document.driveFileID, driveParentID: nil)
        second.add(doc)
        second.applyState(document, to: doc.id)
        return true
    }
    reader.drive = { drive }
    await reader.reconcile()
    reader.drive = { nil }
    check(second.doc(driveFileID: "F-BLATT")?.folder == ["Uni", "Mathe"] && second.doc(driveFileID: "F-OBEN")?.folder == nil
          && second.folders == [["Leer"], ["Uni"], ["Uni", "Mathe"]], "a new installation: every document back in its folder, the empty folder too")
    check(heard.contains { $0.cause == .configuration }, "told as taken from the configuration")

    // Another iPad wrote a newer file: its folders win. Folders it no longer lists go only where it says they were
    // removed there (renamed, deleted); a list without them may just be older than they are.
    guard let current = await remoteConfig() else { check(false, "config still there"); return }
    var newer = current.json
    newer["updated_at"] = ConfigLogic.isoString(Date().addingTimeInterval(3600))
    newer["folders"] = [["Mathe 1"]]
    newer["folders_removed"] = [["path": ["Uni"], "at": ConfigLogic.isoString(Date())], ["path": ["Leer"], "at": ConfigLogic.isoString(Date())]]
    files = newer["files"] as? [[String: Any]] ?? []
    for index in files.indices where files[index]["drive_file_id"] as? String == "F-BLATT" { files[index]["folder"] = ["Mathe 1"] }
    newer["files"] = files
    await put(["id": current.file.id, "text": String(decoding: ConfigLogic.encode(newer)!, as: UTF8.self)])
    let later = ConfigStore(library: second)
    later.drive = { drive }
    await later.reconcile()
    later.drive = { nil }
    check(second.doc(driveFileID: "F-BLATT")?.folder == ["Mathe 1"] && second.folders == [["Mathe 1"]],
          "a newer file wins: the document moves, folders removed there and empty here go (\(second.folders))")
    check(heard.last?.cause == .configuration && heard.last?.documents.values.first?.to == ["Mathe 1"]
          && heard.last?.folders.contains(.init(from: ["Uni"], to: nil)) == true, "told: the move and the folders gone")

    // An older file loses against a change made here.
    guard let now = await remoteConfig() else { check(false, "config still there"); return }
    var stale = now.json
    stale["updated_at"] = ConfigLogic.isoString(Date().addingTimeInterval(-86_400))
    stale["folders"] = [["Alt"]]
    await put(["id": now.file.id, "text": String(decoding: ConfigLogic.encode(stale)!, as: UTF8.self)])
    _ = try? second.createFolder(named: "Lokal", in: [])
    try await Task.sleep(nanoseconds: 50_000_000)
    let again = ConfigStore(library: second)
    again.drive = { drive }
    await again.reconcile()
    again.drive = { nil }
    let pushed = ConfigLogic.values(from: (await remoteConfig())?.json ?? [:])
    check(second.folders == [["Lokal"], ["Mathe 1"]] && pushed.folders == [["Lokal"], ["Mathe 1"]],
          "an older file does not win; the folders made here go up (\(String(describing: pushed.folders)))")
}

@MainActor
private func checkSummaries() {
    // The settings' summaries.
    let opus = ClaudeChoice(model: "claude-opus-5-5", effort: "high"), sonnet = ClaudeChoice(model: "claude-sonnet-5-5", effort: "low")
    check(SettingsSummary.choice(sonnet) == "Sonnet 5.5 · niedrig" && SettingsSummary.choice(ClaudeChoice(model: "claude-haiku-5-5", effort: nil)) == "Haiku 5.5"
          && SettingsSummary.choice(ClaudeChoice(model: "claude-old", effort: "max")) == "claude-old · maximal", "a model and its strength")
    check(SettingsSummary.claude(hasKey: true, review: opus, transcription: sonnet) == "Review: Opus 5.5 · hoch, Transkription: Sonnet 5.5 · niedrig"
          && SettingsSummary.claude(hasKey: true, review: opus, transcription: nil) == "Review: Opus 5.5 · hoch, Transkription: aus"
          && SettingsSummary.claude(hasKey: false, review: opus, transcription: sonnet) == "Kein API-Key", "Claude: the key first, then both calls")
    check(SettingsSummary.choice(ClaudeUse.transcription.valid(model: nil, effort: "")) == "Sonnet 5.5 · niedrig"
          && SettingsSummary.choice(ClaudeUse.review.valid(model: "claude-gone", effort: nil)) == "Opus 5.5 · hoch",
          "what is stored, made valid as the pickers show it")
    check(SettingsSummary.timer(display: .ring, work: 25, shortBreak: 5, longBreak: 15) == "Ring · Pomodoro 25/5/15 min"
          && SettingsSummary.timer(display: .off, work: 50, shortBreak: 10, longBreak: 30) == "Keine Anzeige · Pomodoro 50/10/30 min", "the timers")
    check(SettingsSummary.storage(documents: 12, trash: 3) == "12 Dokumente · 3 im Papierkorb"
          && SettingsSummary.storage(documents: 1, trash: 0) == "1 Dokument · Papierkorb leer", "the library and its trash")
    check(SettingsSummary.writing(twoFingers: "undo", threeFingers: "redo", palmRejection: true) == "2 Finger: Rückgängig · 3 Finger: Wiederholen · Handballen ignoriert"
          && SettingsSummary.writing(twoFingers: "eraser", threeFingers: "???", palmRejection: false)
          == "2 Finger: Radierer und zurück · 3 Finger: Nichts · Handballen nicht ignoriert", "gestures; an action this version does not know does nothing")
    check(Set(SettingsSummary.tapActions.map(\.id)).count == 7 && Set(SettingsSummary.tapActions.map(\.name)).count == 7
          && SettingsSummary.tapActions.map(\.id) == ["none", "undo", "redo", "eraser", "ruler", "screenshot", "toolbar"], "the seven tap actions")
    check(SettingsSummary.look(paperTint: 0, background: .black, chromeTint: "") == "Papier weiß · Hintergrund Schwarz"
          && SettingsSummary.look(paperTint: 0.3, background: .glow, chromeTint: "#1E2A38") == "Papier 30 % wärmer · Hintergrund Leuchten · Leisten farbig"
          && SettingsSummary.look(paperTint: .nan, background: .image, chromeTint: "") == "Papier weiß · Hintergrund Bild"
          && SettingsSummary.look(paperTint: 7, background: .color, chromeTint: "") == "Papier 100 % wärmer · Hintergrund Farbe", "the looks")
    check(SettingsSummary.screenshot(target: "clipboard", crop: "page") == "Zwischenablage"
          && SettingsSummary.screenshot(target: "drive", crop: "handwriting") == "Google Drive · Handschrift"
          && SettingsSummary.screenshot(target: "both", crop: "screen") == "Zwischenablage und Drive · Bildschirm"
          && SettingsSummary.screenshot(target: "?", crop: "?") == "Zwischenablage und Drive · Bildschirm", "the screenshot; unknown values as their defaults")
    check(SettingsSummary.account(signedIn: false, email: "a@b.de", lastSync: "vor 3 Min.") == "Nicht angemeldet"
          && SettingsSummary.account(signedIn: true, email: "a@b.de", lastSync: "vor 3 Min.") == "a@b.de · zuletzt vor 3 Min."
          && SettingsSummary.account(signedIn: true, email: "", lastSync: nil) == "Angemeldet · noch nicht synchronisiert", "the account")
}

import Foundation

//  The library screen's logic (LibraryHome.swift, LibraryCreateActions.swift): "Weitermachen", page lines, filters,
//  search in a folder, the order of the folder chips, the layout by width, choosing several, the notice bar and the
//  entries of "+". Pure functions: no Drive, no disk.

func phaseLibraryHome() async throws {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    func doc(_ name: String, folder: [String] = [], opened: Double = 0, added: Double = 0, change: (inout Doc) -> Void = { _ in }) -> Doc {
        var doc = Doc(name: name, driveFileID: "DRIVE-\(name)", driveParentID: nil)
        doc.folder = folder
        doc.lastOpened = start.addingTimeInterval(opened)
        doc.added = start.addingTimeInterval(added)
        doc.annotatedFileID = nil
        change(&doc)
        return doc
    }
    let docs = [
        doc("Blatt 1", folder: ["Mathe 1"], opened: 50, added: 1),
        doc("Blatt 2", folder: ["Mathe 1"], opened: 10, added: 2) { $0.annotatedFileID = "N2"; $0.lastSynced = start },
        doc("Skript", folder: ["Mechanik"], opened: 90, added: 3) { $0.changeCounter = 2; $0.syncedCounter = 1; $0.annotatedFileID = "N3" },
        doc("Altklausur", folder: ["Mechanik", "Prüfung"], opened: 70, added: 4) { $0.lastError = "kaputt"; $0.annotatedFileID = "N4" },
        doc("Eingefügt", opened: 20, added: 5) { $0.originalPending = true; $0.driveFileID = "local-1" },
        doc("Konflikt", folder: ["Mathe 1"], opened: 30, added: 6) {
            $0.annotatedFileID = "N6"
            $0.notesConflict = NotesConflict(otherFileID: "O", otherName: "Konflikt (Notizen).pdf", ownName: "Konflikt (Notizen, 1).pdf", date: start)
        },
    ]

    // Weitermachen: exactly three, newest first.
    check(LibraryHome.resume(docs).map(\.name) == ["Skript", "Altklausur", "Blatt 1"], "Weitermachen: the three opened last, newest first")
    check(LibraryHome.resume(Array(docs.prefix(2))).count == 2 && LibraryHome.resume([]).isEmpty, "fewer documents: those there are")
    check(LibraryHome.resumeCount == 3, "never more than three")
    check(!LibraryHome.showsResume(documents: 3, topFolders: 0) && LibraryHome.showsResume(documents: 4, topFolders: 0)
          && LibraryHome.showsResume(documents: 1, topFolders: 1) && !LibraryHome.showsResume(documents: 0, topFolders: 2),
          "a section of its own only when the page does not show them all anyway")

    // Page lines.
    let read = doc("Lang") { $0.pageCount = 80; $0.lastPage = 11 }
    check(LibraryHome.pageText(read) == "Seite 12 von 80" && LibraryHome.progress(read) == 12.0 / 80, "Seite 12 von 80, 15 % in")
    check(LibraryHome.pageText(doc("Neu")) == nil && LibraryHome.progress(doc("Neu")) == nil, "never opened: no page line")
    check(LibraryHome.pageText(doc("Alt") { $0.lastPage = 4 }) == "Seite 5", "page known, count not (from another iPad)")
    check(LibraryHome.pageText(doc("Gekürzt") { $0.pageCount = 10; $0.lastPage = 30 }) == "Seite 10 von 10", "a page beyond the end: the last")
    check(LibraryHome.pageText(doc("Kaputt") { $0.pageCount = -3; $0.lastPage = -2 }) == nil, "nonsense counts: nothing")
    check(LibraryHome.pagesText(read) == "80 Seiten" && LibraryHome.pagesText(doc("Eins") { $0.pageCount = 1 }) == "1 Seite"
          && LibraryHome.pagesText(doc("Neu")) == nil, "how many pages")
    check(LibraryHome.dateLine(read, order: .added).label == "Hinzugefügt" && LibraryHome.dateLine(read, order: .name).label == "Geöffnet"
          && LibraryHome.dateLine(read, order: .lastChanged).date == read.changedDate, "the list's date goes by the order")

    // Grid or list, as stored.
    check(LibraryHome.Style.stored(nil) == .grid && LibraryHome.Style.stored("list") == .list && LibraryHome.Style.stored("kaputt") == .grid
          && LibraryHome.Style.grid.other == .list, "grid or list, as chosen; grid without a choice")
    check(LibraryTree.Order.stored("added") == .added && LibraryTree.Order.stored(nil) == .lastOpened, "the order as chosen")

    // Quick filters.
    let counts = LibraryHome.counts(docs)
    check(counts[.conflicts] == 1 && counts[.failed] == 1 && counts[.waiting] == 2 && counts[.onlyHere] == 1 && counts[.notes] == 4,
          "how many each filter finds (\(counts))")
    check(LibraryHome.chips(counts, chosen: nil) == [.conflicts, .failed, .onlyHere, .waiting, .notes], "the chips: problems first")
    check(LibraryHome.chips([.notes: 2], chosen: .conflicts) == [.conflicts, .notes], "the chosen chip stays when it finds nothing")
    check(LibraryHome.chips([:], chosen: nil).isEmpty, "nothing to filter: no chips")
    var seen = docs[5]
    seen.notesConflict?.seen = true
    check(!LibraryHome.Filter.conflicts.matches(seen) && LibraryHome.Filter.conflicts.matches(docs[5]), "a conflict looked at is no conflict")

    // Search and filters, in the whole library or in a folder.
    check(LibraryHome.found(docs, query: "", filter: .notes, order: .name).map(\.name) == ["Altklausur", "Blatt 2", "Konflikt", "Skript"],
          "a filter over the whole library, by name")
    check(LibraryHome.found(docs, query: "", filter: nil, in: ["Mechanik"], order: .lastOpened).map(\.name) == ["Skript", "Altklausur"],
          "a folder and what lies below it, by last opened")
    check(LibraryHome.found(docs, query: "blatt", filter: nil, in: ["mathe 1"], order: .name).map(\.name) == ["Blatt 1", "Blatt 2"],
          "search inside a folder, case aside")
    check(LibraryHome.found(docs, query: "blatt", filter: nil, in: ["Mechanik"], order: .name).isEmpty, "nothing of another folder")
    check(LibraryHome.found(docs, query: "mathe", filter: .notes, order: .name).map(\.name) == ["Blatt 2", "Konflikt"], "search and filter together")
    check(LibraryHome.found(docs, query: "  ", filter: nil, order: .added).first?.name == "Konflikt", "blank query: all, in the order")
    check(LibraryHome.foundFolders(docs, folders: [], query: "prüf").map(\.id) == ["Mechanik/Prüfung"]
          && LibraryHome.foundFolders(docs, folders: [], query: "mechanik", in: ["Mechanik"]).isEmpty
          && LibraryHome.foundFolders(docs, folders: [], query: "prüfung", in: ["Mechanik"]).map(\.id) == ["Mechanik/Prüfung"]
          && LibraryHome.foundFolders(docs, folders: [], query: "").isEmpty, "folders found below the folder searched, not itself")

    // Folder chips: the one used last first.
    let top = LibraryTree.contents(of: docs, folders: [["Leer"]], at: [], order: .name)
    check(LibraryHome.folderChips(top.folders).map(\.name) == ["Mechanik", "Mathe 1", "Leer"], "chips: used last first, empty ones last")
    check(LibraryHome.foldedCount(3, columns: 4) == 3 && LibraryHome.foldedCount(8, columns: 4) == 8 && LibraryHome.foldedCount(9, columns: 4) == 7
          && LibraryHome.foldedCount(5, columns: 1) == 1 && LibraryHome.foldedCount(0, columns: 0) == 0,
          "two rows; with more, one place for „Alle Ordner“")

    // Layout by width.
    let landscape = LibraryHome.Layout(width: 1180), portrait = LibraryHome.Layout(width: 820), slide = LibraryHome.Layout(width: 320)
    check(landscape.resumeColumns == 3 && portrait.resumeColumns == 3 && slide.resumeColumns == 1 && slide.compactCards && !portrait.compactCards,
          "three cards side by side on the iPad, one below the other in a narrow window")
    check(LibraryHome.Layout(width: 1180, largeText: true).resumeColumns == 1, "large text: one card per row")
    check(landscape.chipColumns == 6 && portrait.chipColumns == 4 && slide.chipColumns == 1 && LibraryHome.Layout(width: .nan).chipColumns == 1
          && LibraryHome.Layout(width: 1180, largeText: true).chipColumns < landscape.chipColumns,
          "chips per row (\(landscape.chipColumns), \(portrait.chipColumns), \(slide.chipColumns))")

    // Choosing several.
    var selection = LibraryHome.Selection()
    selection.toggle(docs[0].id)
    selection.toggle(docs[1].id)
    selection.toggle(docs[0].id)
    check(selection.count == 1 && selection.contains(docs[1].id), "chosen, and chosen again: not chosen")
    selection.toggleAll(docs.map(\.id))
    check(selection.count == docs.count, "all")
    selection.toggleAll(docs.map(\.id))
    check(selection.isEmpty, "all again: none")
    selection.toggleAll([docs[2].id, docs[3].id])
    selection.keep([docs[3].id, docs[4].id])
    check(selection.chosen(docs).map(\.name) == ["Altklausur"], "one gone from the library: no longer chosen")

    // Folders on the start page too.
    var withFolders = LibraryHome.Selection()
    withFolders.toggle(folder: ["Mathe"])
    withFolders.toggle(folder: ["Mathe", "Übungen"])
    withFolders.toggle(docs[0].id)
    check(withFolders.count == 3 && withFolders.contains(folder: ["Mathe"]) && !withFolders.isEmpty, "folders chosen with a document")
    check(withFolders.chosen(folders: [["Mathe"], ["Mathe", "Übungen"], ["Physik"]]) == [["Mathe"]],
          "a folder inside a chosen one goes with it")
    withFolders.toggle(folder: ["Mathe"])
    check(!withFolders.contains(folder: ["Mathe"]) && withFolders.count == 2, "a folder chosen again: not chosen")
    withFolders.toggleAll([docs[0].id], folders: [["Mathe", "Übungen"], ["Physik"]])
    check(withFolders.contains(folder: ["Physik"]) && withFolders.count == 3, "all: the folders shown too")
    withFolders.toggleAll([docs[0].id], folders: [["Mathe", "Übungen"], ["Physik"]])
    check(withFolders.isEmpty, "all again: none, folders too")
    withFolders.toggle(folder: ["Physik"])
    withFolders.keep(folders: [["Mathe"]])
    check(withFolders.isEmpty, "a folder gone: no longer chosen")
    withFolders.toggle(folder: ["Physik"])
    withFolders.clear()
    check(withFolders.isEmpty, "cleared")
    let inside = LibraryHome.documents(docs, chosen: [docs[0].id], inFolders: [LibraryTree.folder(of: docs[1])])
    check(inside.contains { $0.id == docs[0].id } && inside.contains { $0.id == docs[1].id }
          && Set(inside.map(\.id)).count == inside.count, "export: the chosen and those inside the chosen folders, each once")

    // The notice bar.
    var input = LibraryHome.NoticeInput()
    check(LibraryHome.notices(input).isEmpty, "all well: no bar")
    input.signedIn = false
    input.syncError = "Netz weg"
    input.saveFailure = "Speicher voll"
    input.conflicts = [.init(id: docs[5].id, name: "Konflikt", otherName: "A.pdf", ownName: "B.pdf")]
    input.otherLibrary = ("ABCDEF12", 3)
    input.recoveryNotice = "2 Dokumente aus Google Drive wiederhergestellt"
    let notices = LibraryHome.notices(input)
    check(notices.map(\.kind) == [.saveFailure, .conflict, .signedOut, .syncError, .otherLibrary, .recovery],
          "the most pressing first (\(notices.map(\.kind.rawValue)))")
    check(notices[1].actions == [.seen(docs[5].id)] && notices[1].text.contains("„A.pdf“") && notices[2].actions == [.signIn]
          && notices[4].actions == [.details, .dismiss] && notices[4].text.contains("3 Dokumente"), "what each says and offers")
    check(LibraryHome.notices(input, top: false).map(\.kind) == [.saveFailure], "on a folder's page only what cannot wait")
    check(LibraryHome.moreText(notices.count) == "5 weitere Hinweise" && LibraryHome.moreText(2) == "1 weiterer Hinweis"
          && LibraryHome.moreText(1) == nil, "the others folded")
    input.hiddenOtherLibrary = "ABCDEF12"
    input.failed = ["Altklausur"]
    check(!LibraryHome.notices(input).contains { $0.kind == .otherLibrary }, "the other library put away: gone until another one comes")
    check(!LibraryHome.notices(input).contains { $0.kind == .failedUploads }, "signed out: the sign-in, not failed uploads")
    input.signedIn = true
    input.failed = ["Altklausur", "Skript"]
    input.conflicts.append(.init(id: docs[0].id, name: "Blatt 1", otherName: "C.pdf", ownName: "D.pdf"))
    let more = LibraryHome.notices(input)
    check(more.first { $0.kind == .failedUploads }?.actions == [.retry, .show(.failed)] && more.first { $0.kind == .conflict }?.actions == [.show(.conflicts)]
          && !more.contains { $0.kind == .signedOut }, "several: counted, with the filter to show them")
    var nothing = LibraryHome.NoticeInput()
    nothing.signedIn = false
    nothing.hasDocuments = false
    check(LibraryHome.notices(nothing).isEmpty, "an empty library asks for the sign-in itself (its first steps)")

    // The entries of "+".
    let menu = LibraryCreateAction.menu
    check(LibraryCreateAction.scan.isAvailable && LibraryCreateAction.photos.isAvailable, "Scannen and Fotos: built (ScanViews.swift)")
    check(menu == [[.newDocument, .newFolder], [.scan, .photos, .importFiles, .importDrive], [.templates]], "the menu: new, brought in, kept in order")
    check(LibraryCreateAction.scan.hasOwnSheet && LibraryCreateAction.photos.hasOwnSheet && !LibraryCreateAction.importFiles.hasOwnSheet,
          "Scannen and Fotos bring their own screen")
    check(Set(LibraryCreateAction.allCases.map(\.title)).count == LibraryCreateAction.allCases.count, "every entry its own title")
}

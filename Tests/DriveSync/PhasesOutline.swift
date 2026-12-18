import Foundation

//  The table of contents (OutlineModel.swift) and the export sheet's logic (ExportSheetLogic.swift): entries bound to
//  sheet ids through moving, inserting and deleting, the file, the copy with notes, the tree an export writes; ranges,
//  file names, the options per format. Each phase a function of its own, called from main.swift.

// MARK: The table of contents
func phaseOutline() async throws {
    typealias M = OutlineModel
    func refs(_ ids: [String], pages: [Int?]) -> [OutlineSheetRef] { zip(ids, pages).map { OutlineSheetRef(id: $0, page: $1) } }
    var sheets = refs(["a", "b", "c", "d"], pages: [0, 1, 2, 3])

    // Adding: in page order, at the level of the one before.
    var model = M(origin: .user, entries: [])
    model = model.adding(title: "Kapitel 2", sheet: 2, sheets: sheets).model
    model = model.adding(title: "  Kapitel 1\n", sheet: 0, sheets: sheets).model
    model = model.adding(title: "", sheet: 3, sheets: sheets).model
    check(model.entries.map(\.title) == ["Kapitel 1", "Kapitel 2", "Seite 4"], "entries in page order, titles cleaned, an empty title is the page")
    check(model.resolved(in: sheets).map(\.sheet) == [0, 2, 3], "each leads to its sheet")

    // Nesting: indent with what is below, never deeper than one below the one before, outdent.
    let second = model.entries[1].id, third = model.entries[2].id
    check(!model.canIndent(model.entries[0].id), "the first cannot be indented")
    model = model.indenting(second)
    check(model.entries.map(\.level) == [0, 1, 0], "indented one level")
    check(!model.canIndent(second), "not deeper than one below the one before")
    model = model.indenting(third).indenting(third)
    check(model.entries.map(\.level) == [0, 1, 2], "three levels")
    model = model.outdenting(second)
    check(model.entries.map(\.level) == [0, 0, 1], "outdenting takes what is nested below along")
    let broken = M(origin: .user, entries: [OutlineEntry(title: "x", level: 4, sheet: "a", page: 0, position: 0),
                                            OutlineEntry(title: "y", level: 9, sheet: "b", page: 1, position: 1)]).normalized()
    check(broken.entries.map(\.level) == [0, 1], "levels made whole: the first at the top, none jumping")

    // Moving a part with what is nested below it.
    var tree = M(origin: .user, entries: ["A", "A1", "A2", "B", "C"].enumerated().map { index, title in
        OutlineEntry(id: title, title: title, level: title.count - 1, sheet: "a", page: 0, position: 0)
    })
    tree = tree.moving(from: 0, to: 4)
    check(tree.entries.map(\.id) == ["B", "A", "A1", "A2", "C"], "a moved entry takes its children along")
    check(tree.moving(from: 1, to: 2) == tree, "a place inside the moved part changes nothing")
    tree = tree.moving(from: 4, to: 0)
    check(tree.entries.map(\.id) == ["C", "B", "A", "A1", "A2"], "moved to the front")
    tree = tree.deleting("A")
    check(tree.entries.map(\.id) == ["C", "B", "A1", "A2"] && tree.entries.map(\.level) == [0, 0, 0, 0], "deleting lifts the children")

    // Bound to sheet ids: moved sheets, inserted sheets.
    model = M(origin: .user, entries: []).adding(title: "Eins", sheet: 1, sheets: sheets).model
    sheets = refs(["d", "x", "b", "a", "c"], pages: [3, nil, 1, 0, 2])
    check(model.resolved(in: sheets).first?.sheet == 2 && model.resolved(in: sheets).first?.missing == false,
          "after moving and inserting: still the same sheet")
    // A document never touched gets new ids at every opening: found by its page.
    let fresh = refs(["n0", "n1", "n2", "n3"], pages: [0, 1, 2, 3])
    check(model.resolved(in: fresh).first?.sheet == 1 && model.resolved(in: fresh).first?.missing == false, "new ids: found by the page")
    let rebound = model.rebound(to: fresh)
    check(rebound.entries.first?.sheet == "n1" && rebound.entries.first?.position == 1, "bound again to the ids on disk")
    // A deleted blank sheet: the entry stays, points at the one now in its place, marked.
    var blank = M(origin: .user, entries: []).adding(title: "Leer", sheet: 1, sheets: sheets).model
    check(blank.entries.first?.sheet == "x" && blank.entries.first?.page == nil, "an entry on a blank sheet")
    blank = blank.rebound(to: sheets)
    let without = refs(["d", "b", "a", "c"], pages: [3, 1, 0, 2])
    let gone = blank.resolved(in: without).first
    check(gone?.missing == true && gone?.sheet == 1 && blank.rebound(to: without).entries.count == 1,
          "its sheet deleted: kept, marked missing, leading to the next sheet")
    check(blank.rebound(to: without).entries.first?.sheet == "x", "a missing entry keeps what it had")
    check(blank.retargeting(blank.entries[0].id, to: 3, sheets: without).resolved(in: without).first.map { !$0.missing && $0.sheet == 3 } == true,
          "\"Aktuelle Seite als Ziel\" gives it a sheet again")
    check(M(origin: .user, entries: [OutlineEntry(title: "z", sheet: "q", page: nil, position: 9)]).resolved(in: without).first?.sheet == 3,
          "a position past the end: the last sheet")
    check(model.titlesBySheet(sheets) == ["b": ["Eins"]], "the overview's bookmarks by sheet")

    // From the PDF: nesting kept, too deep put at the deepest level, a node without page takes the one before.
    let nodes = [M.PDFNode(title: "Teil", page: 0, children: [M.PDFNode(title: "Abschnitt", page: 2, children: [
        M.PDFNode(title: "1", page: nil, children: [M.PDFNode(title: "2", page: 3, children: [M.PDFNode(title: "3", page: 3, children: [
            M.PDFNode(title: "4", page: 3, children: [M.PDFNode(title: "5", page: 3, children: [M.PDFNode(title: "6", page: 3)])])])])])])]),
        M.PDFNode(title: "Anhang", page: 1)]
    let imported = try require(M.fromPDF(nodes, sheets: fresh), "the PDF's outline becomes a table of contents")
    check(imported.origin == .pdf && imported.entries.count == 9, "origin \"pdf\", every node")
    check(imported.entries.map(\.level) == [0, 1, 2, 3, 4, 5, 5, 5, 0], "levels kept, the deepest ones at the sixth")
    check(imported.entries[2].page == 2 && imported.entries[0].sheet == "n0", "a node without a page: the page before; bound to the sheet")
    check(M.fromPDF([], sheets: fresh) == nil, "no outline: no table of contents")
    check(imported.renaming(imported.entries[0].id, to: "Neu").origin == .user, "any change makes it the user's")

    // Into an export: only the entries whose sheet is in it, nesting whole again, pages of the export.
    let export = treeOf(imported, sheets: fresh) { $0 == 1 ? nil : $0 * 2 + 1 }
    check(export.map(\.title) == ["Teil"] && export.first?.children.map(\.title) == ["Abschnitt"], "the tree as written")
    let whole = imported.exportTree(sheets: fresh) { $0 + 1 }
    check(whole.count == 2 && whole[1].page == 2 && whole[0].children[0].page == 3, "pages of the export, 1-based")
    let partial = imported.exportTree(sheets: fresh) { $0 == 0 ? nil : $0 + 1 }
    check(partial.first?.title == "Abschnitt" && partial.map(\.title).contains("Anhang"),
          "the parent's sheet not exported: the children move up")

    // The file: missing or broken is none, written atomically, read back; unknown and wrong fields do not break it.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("outline-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    check(OutlineStore.load(in: dir) == nil, "no file: no table of contents")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("kaputt".utf8).write(to: OutlineStore.url(in: dir))
    check(OutlineStore.load(in: dir) == nil && OutlineStore.data(in: dir) == nil, "a broken file: none, and not carried")
    check(OutlineStore.save(model, in: dir) && OutlineStore.load(in: dir) == model, "written and read back")
    let lenient = #"{"version":7,"origin":"zukunft","neu":1,"entries":[{"id":"e","title":"T","level":"x","sheet":"a"},5,{"title":"U","level":1}]}"#
    let read = M.load(Data(lenient.utf8))
    check(read?.entries.count == 2 && read?.origin == .user && read?.entries[0].level == 0 && read?.entries[1].level == 1,
          "a newer file: what reads is kept")

    // The copy with notes carries it; a device's own is never replaced.
    let payload = PDFPayload(originalFileID: "O", originalName: "Blatt", layout: Data("{}".utf8), outline: OutlineStore.data(in: dir))
    let coded = try JSONDecoder().decode(PDFPayload.self, from: JSONEncoder().encode(payload))
    check(coded.outline == OutlineStore.data(in: dir), "the copy with notes carries outline.json")
    let old = try JSONDecoder().decode(PDFPayload.self, from: Data(#"{"version":1,"originalFileID":"O","originalName":"B","layout":"e30="}"#.utf8))
    check(old.outline == nil, "an older copy without it reads")
    let other = dir.appendingPathComponent("other")
    check(OutlineStore.restore(coded.outline, into: other) && OutlineStore.load(in: other) == model, "put back on another iPad")
    check(!OutlineStore.restore(M(origin: .user, entries: []).data, into: other) && OutlineStore.load(in: other) == model,
          "one already there is never replaced")
    check(!OutlineStore.restore(Data("x".utf8), into: dir.appendingPathComponent("third")), "nothing readable: nothing written")
    check(LibraryStore.notesNames.contains(OutlineStore.fileName), "the file counts as notes of the document")
}

private func treeOf(_ model: OutlineModel, sheets: [OutlineSheetRef], page: (Int) -> Int?) -> [OutlineModel.ExportNode] {
    model.exportTree(sheets: sheets, pageOfSheet: page)
}

private func require<T>(_ value: T?, _ what: String) throws -> T {
    check(value != nil, what)
    guard let value else { throw CocoaError(.featureUnsupported) }
    return value
}

// MARK: The export sheet
func phaseExportLogic() async throws {
    typealias R = ExportRangeLogic
    check(R.positions(.all, count: 3) == [0, 1, 2] && R.positions(.all, count: 0) == nil, "all sheets; none without sheets")
    check(R.positions(.range(2...3), count: 5) == [1, 2] && R.positions(.range(4...9), count: 5) == [3, 4]
          && R.positions(.range(7...9), count: 5) == nil, "a range clamped to the document; wholly outside: none")
    check(R.positions(.selection(["c", "a"]), count: 3, ids: ["a", "b", "c"]) == [0, 2]
          && R.positions(.selection(["z"]), count: 3, ids: ["a", "b", "c"]) == nil, "the chosen sheets in the document's order")
    check(R.range(from: "5", to: "2", count: 9) == 2...5 && R.range(from: " 0", to: "99", count: 9) == 1...9
          && R.range(from: "", to: "3", count: 9) == nil && R.range(from: "a", to: "3", count: 9) == nil, "from–to as typed")

    typealias N = ExportNaming
    check(N.suggested(document: "Analysis.pdf", numbers: nil, total: 4, format: .annotated) == "Analysis", "the whole document: its name")
    check(N.suggested(document: "Analysis", numbers: [2, 3], total: 4, format: .annotated) == "Analysis – Seiten 2–3", "a part: its pages")
    check(N.suggested(document: "Analysis", numbers: [1, 2, 3, 4], total: 4, format: .original) == "Analysis (ohne Notizen)"
          && N.suggested(document: "A", numbers: nil, total: 1, format: .notesOnly) == "A (nur Notizen)", "the format said")
    check(N.pdfName("Blatt 1.PDF", fallback: "x") == "Blatt 1.pdf" && N.pdfName("  ", fallback: "Vorschlag") == "Vorschlag.pdf"
          && N.pdfName("a/b:c", fallback: "x") == "a-b-c.pdf" && N.pdfName("..geheim", fallback: "x") == "geheim.pdf", "typed names cleaned")
    let long = N.pdfName(String(repeating: "ä", count: 400), fallback: "x")
    check(long.utf8.count <= 255 && long.hasSuffix(".pdf"), "a long name fits a file system")
    check(N.imageName("Blatt", page: 3, pages: 12, type: .png) == "Blatt – Seite 03.png"
          && N.imageName("Blatt.pdf", page: 1, pages: 1, type: .jpeg) == "Blatt.jpg", "pictures numbered as long as the largest")
    check(N.unique("A.pdf", taken: ["a.pdf", "A 2.pdf"]) == "A 3.pdf" && N.unique("B.pdf", taken: ["A.pdf"]) == "B.pdf", "names made unique")

    // Options per format: only reads, the default draws everything.
    var settings = ExportSettings()
    check(settings.options(sheetRange: nil) == PDFExportOptions.full, "PDF with notes, everything on: as the export always was")
    settings.format = .original
    let plain = settings.options(sheetRange: 0...1)
    check(!plain.ink && !plain.stickers && !plain.reviewMarks && plain.pageContent && plain.sheetRange == 0...1, "without notes")
    settings.format = .notesOnly
    settings.whiteBackground = false
    let notes = settings.options(sheetRange: nil)
    check(notes.ink && !notes.pageContent && !notes.paper && !notes.whiteBackground, "only the notes, transparent")
    settings.format = .images
    check(!settings.options(sheetRange: nil).bookmarks && settings.options(sheetRange: nil).ink, "pictures: from a PDF with notes, no bookmarks")
    settings.resolution = 300
    settings.stickers = false
    check(ExportSettings.load(settings.data) == settings, "the choices are remembered")
    check(ExportSettings.load(Data(#"{"format":"neu","resolution":17,"stickers":false}"#.utf8)).format == .annotated
          && ExportSettings.load(Data(#"{"resolution":17,"stickers":false}"#.utf8)).resolution == 150
          && ExportSettings.load(Data(#"{"stickers":false}"#.utf8)).stickers == false && ExportSettings.load(nil) == ExportSettings(),
          "unknown or broken choices: the defaults")
}

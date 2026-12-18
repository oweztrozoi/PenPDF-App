import PDFKit
import UIKit

//  The self test's steps for the table of contents and the export sheet (SelfTestDevice.swift lists them under
//  "Schreiben"): an outline made, stored and read back; the export writes it as the PDF's bookmarks (nested, the pages
//  of the export; of a part only what is in it); the export sheet's formats give PDFs and pictures. Each in its own
//  folder, nothing of the real library.

enum OutlineSelfTest {
    static var steps: [SelfTestStep] {
        [SelfTestStep(id: "inhalt-lesezeichen", group: SelfTestDevice.writing, title: "Inhaltsverzeichnis anlegen, sichern, als Lesezeichen exportieren",
                      run: bookmarks),
         SelfTestStep(id: "export-formate", group: SelfTestDevice.writing, title: "Export: ohne Notizen, nur Notizen, Bilder", run: formats)]
    }

    @MainActor
    static func bookmarks(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let directory = context.folder
        let original = directory.appendingPathComponent("original.pdf")
        try SelfTestDevice.makePDF(2).write(to: original)
        let notes = SelfTestDevice.sampleNotes(in: directory)
        probe.expect(notes.ok, "die Notizen sind geschrieben")
        let sheets = notes.layout.sheets.map { OutlineSheetRef(id: $0.id, page: $0.pdfPageIndex) }
        var model = OutlineModel(origin: .user, entries: [])
        model = model.adding(title: "Kapitel 1", sheet: 0, sheets: sheets).model
        model = model.adding(title: "Abschnitt", sheet: 1, sheets: sheets).model
        model = model.indenting(model.entries[1].id)
        probe.expect(model.entries.map(\.level) == [0, 1], "zwei Einträge, der zweite eingerückt")
        probe.expect(OutlineStore.save(model, in: directory), "outline.json geschrieben")
        probe.expect(OutlineStore.load(in: directory) == model, "… und gleich wieder gelesen")

        let out = directory.appendingPathComponent("export.pdf")
        try PDFExport.writeAnnotatedPDF(original: original, directory: directory, to: out)
        let document = try probe.require(PDFDocument(url: out), "das exportierte PDF öffnet sich")
        let root = try probe.require(document.outlineRoot, "das PDF hat Lesezeichen")
        let first = try probe.require(root.numberOfChildren == 1 ? root.child(at: 0) : nil, "ein Lesezeichen oben (\(root.numberOfChildren))")
        probe.expect(first.label == "Kapitel 1", "das erste heißt „Kapitel 1“ (\(first.label ?? "-"))")
        let child = try probe.require(first.numberOfChildren == 1 ? first.child(at: 0) : nil, "darunter eines")
        probe.expect(child.label == "Abschnitt", "es heißt „Abschnitt“")
        probe.expect(child.destination?.page.map { document.index(for: $0) } == 1, "es führt zu Seite 2")
        let nodes = OutlinePDF.nodes(at: out)
        probe.expect(OutlineModel.fromPDF(nodes, sheets: sheets)?.entries.map(\.title) == ["Kapitel 1", "Abschnitt"],
                     "beim Import kommen die Lesezeichen als Inhaltsverzeichnis zurück")

        // Only the second sheet: only its entry, at page 1.
        let part = directory.appendingPathComponent("teil.pdf")
        try PDFExport.writeAnnotatedPDF(original: original, directory: directory, to: part, sheetIDs: [notes.layout.sheets[1].id])
        let partial = try probe.require(PDFDocument(url: part), "der Teil öffnet sich")
        probe.expect(partial.pageCount == 1, "eine Seite")
        let top = partial.outlineRoot.flatMap { $0.numberOfChildren == 1 ? $0.child(at: 0) : nil }
        probe.expect(top?.label == "Abschnitt" && top?.destination?.page.map { partial.index(for: $0) } == 0,
                     "im Teil nur der Eintrag, dessen Seite dabei ist, auf Seite 1")

        // Without bookmarks: none. The export changed nothing of the document.
        var options = PDFExportOptions()
        options.bookmarks = false
        let plain = directory.appendingPathComponent("ohne.pdf")
        try PDFExport.writeAnnotatedPDF(original: original, directory: directory, to: plain, options: options)
        probe.expect((PDFDocument(url: plain)?.outlineRoot?.numberOfChildren ?? 0) == 0, "ohne Lesezeichen, wenn abgeschaltet")
        probe.expect(OutlineStore.load(in: directory) == model, "das Inhaltsverzeichnis bleibt, wie es war")
    }

    @MainActor
    static func formats(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let directory = context.folder
        let original = directory.appendingPathComponent("original.pdf")
        try SelfTestDevice.makePDF(2).write(to: original)
        let notes = SelfTestDevice.sampleNotes(in: directory)
        probe.expect(notes.ok, "die Notizen sind geschrieben")
        let layoutBefore = try? Data(contentsOf: ReaderStorage.layoutURL(in: directory))
        let inkBefore = try? Data(contentsOf: ReaderStorage.inkURL(in: directory))
        let source = ExportSource(id: UUID(), name: "Selbsttest", original: original, directory: directory, sheetCount: 2, currentSheet: 0)
        var settings = ExportSettings()

        for format in [ExportFormat.annotated, .original, .notesOnly] {
            settings.format = format
            let files = try ExportJob.run([source], scope: .all, settings: settings, fileName: nil, progress: ExportProgress())
            probe.expect(files.count == 1 && files.first?.pathExtension == "pdf", "\(format.title): eine PDF-Datei")
            probe.expect(files.first.flatMap { PDFDocument(url: $0) }?.pageCount == 2, "\(format.title): zwei Seiten")
            ExportJob.remove(files)
        }
        settings.format = .images
        settings.imageType = .png
        settings.resolution = 72
        let pictures = try ExportJob.run([source], scope: .range(2...2), settings: settings, fileName: "Bild", progress: ExportProgress())
        probe.expect(pictures.count == 1 && pictures.first?.lastPathComponent == "Bild.png", "Bilder: eines je Seite (\(pictures.map(\.lastPathComponent)))")
        let image = pictures.first.flatMap { UIImage(contentsOfFile: $0.path) }
        probe.expect(image.map { abs($0.size.width * $0.scale - 595) < 3 } == true, "72 dpi: so breit wie die Seite in Punkten")
        ExportJob.remove(pictures)
        let stop = ExportProgress()
        stop.cancel()
        do {
            _ = try ExportJob.run([source], scope: .all, settings: settings, fileName: nil, progress: stop)
            probe.expect(false, "ein abgebrochener Export endet")
        } catch PDFExport.ExportError.cancelled {
            probe.expect(true, "abgebrochen")
        }
        probe.expect((try? Data(contentsOf: ReaderStorage.layoutURL(in: directory))) == layoutBefore
                     && (try? Data(contentsOf: ReaderStorage.inkURL(in: directory))) == inkBefore, "der Export ändert nichts am Dokument")
    }
}

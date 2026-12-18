import PDFKit
import UIKit

//  The self test's steps for scanning (SelfTestDevice.swift), without the camera: a made-up photo of a page with a
//  shadow (ScanFilter.samplePhoto) through the filters and into a PDF and into sheets for the reader, and the built-in
//  example answer of "Sauber neu setzen" set as a page with text. Each in the step's own folder.

enum ScanSelfTest {
    static let group = "Scannen"

    static var steps: [SelfTestStep] {
        [SelfTestStep(id: "scan-pdf", group: group, title: "Foto mit Schatten: Schwarz-Weiß, aufgehellt, als PDF", run: scanPDF),
         SelfTestStep(id: "scan-neu-setzen", group: group, title: "Beispielantwort sauber neu setzen, als PDF mit Text", run: rewrite)]
    }

    static func percent(_ share: Double) -> String { String(format: "%.1f %%", share * 100) }

    /// The made-up photo as a page of a session in `folder`.
    static func samplePage(in folder: URL, mode: ScanMode) throws -> ScanPage {
        let gray = ScanFilter.samplePhoto(width: 1200, height: 1600)
        guard let image = ScanImaging.image(gray), let data = ScanImaging.jpeg(image, quality: 0.9) else { throw SelfTestStop("Probefoto") }
        let name = UUID().uuidString + ".jpg"
        try data.write(to: folder.appendingPathComponent(name))
        return ScanPage(file: name, source: .photo, pixelWidth: gray.width, pixelHeight: gray.height, mode: mode)
    }

    @MainActor
    static func scanPDF(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let folder = context.folder
        let bwPage = try samplePage(in: folder, mode: .blackWhite)
        let rendered = try probe.require(ScanImaging.render(bwPage, folder: folder, crop: true), "das Probefoto wird gelesen")
        guard case let .gray(bw, bits) = rendered else { throw SelfTestStop("Schwarz-Weiß gibt ein Graubild") }
        probe.expect(bits, "Schwarz-Weiß als 1 Bit")
        let paperBlack = bw.share(below: 128, x: bw.width - 90, y: bw.height * 3 / 4, width: 70, height: 70)
        probe.expect(paperBlack < 0.01, "Papier im Schatten wird weiß (erwartet < 1 % schwarz, gemessen \(percent(paperBlack)))")
        // Only the pixels that are writing in the original count: the old 20 pixels at x1 − 90 lay half in a gap
        // between two words (at 1200 pixels wide the gaps are x 950–999), so at most half of them could be black.
        let original = ScanFilter.samplePhoto(width: 1200, height: 1600)
        probe.expect(bw.width == original.width && bw.height == original.height, "Schwarz-Weiß in der Größe des Fotos (\(bw.width)×\(bw.height))")
        for (index, line) in ScanFilter.sampleLines(width: bw.width, height: bw.height).prefix(3).enumerated() {
            let shadow = bw.share(below: 128, x: line.x1 - bw.width / 5, y: line.y, width: bw.width / 5, height: line.thickness,
                                  where: original, below: 100)
            let lit = bw.share(below: 128, x: line.x0, y: line.y, width: bw.width / 5, height: line.thickness, where: original, below: 100)
            probe.expect(shadow.pixels > 50 && shadow.share > 0.9,
                         "Schrift im Schatten bleibt schwarz (Zeile \(index + 1): erwartet > 90 % schwarz, gemessen \(percent(shadow.share)) "
                         + "von \(shadow.pixels) Schriftpixeln, x \(line.x1 - bw.width / 5)–\(line.x1), y \(line.y); "
                         + "Mittel dort \(Int(bw.mean(x: line.x1 - bw.width / 5, y: line.y, width: bw.width / 5, height: line.thickness))))")
            probe.expect(lit.share > 0.9, "Schrift im Licht bleibt schwarz (Zeile \(index + 1): gemessen \(percent(lit.share)) von \(lit.pixels))")
        }
        // A page photographed in poor light: never taken for a dark board (turned round, it came out almost blank).
        let dim = ScanFilter.dimSamplePhoto(width: 600, height: 800)
        probe.expect(!ScanFilter.isDarkBoard(dim), "ein dunkel fotografiertes Blatt gilt nicht als Tafel (\(ScanFilter.strokePolarity(dim)))")
        let dimBW = ScanFilter.blackWhite(dim)
        let dimLine = ScanFilter.sampleLines(width: 600, height: 800)[1]
        let dimInk = dimBW.share(below: 128, x: dimLine.x0, y: dimLine.y, width: dimLine.x1 - dimLine.x0, height: dimLine.thickness,
                                 where: ScanFilter.samplePhoto(width: 600, height: 800), below: 100)
        let dimPaper = dimBW.share(below: 128, x: 150, y: 600, width: 300, height: 40)
        probe.expect(dimInk.share > 0.9 && dimPaper < 0.01,
                     "dunkles Foto: Schrift schwarz, Papier weiß (gemessen \(percent(dimInk.share)) Schrift schwarz, \(percent(dimPaper)) Papier schwarz)")
        var light = bwPage
        light.mode = .grayLight
        if case let .gray(lighter, _)? = ScanImaging.render(light, folder: folder, crop: true) {
            let paper = lighter.mean(x: lighter.width - 90, y: lighter.height * 3 / 4, width: 70, height: 70)
            probe.expect(paper > 240, "aufgehellt: Papier weiß (erwartet > 240, gemessen \(Int(paper)))")
            let line = ScanFilter.sampleLines(width: lighter.width, height: lighter.height)[1]
            let ink = lighter.share(below: 128, x: line.x1 - lighter.width / 5, y: line.y, width: lighter.width / 5, height: line.thickness,
                                    where: original, below: 100)
            probe.expect(ink.share > 0.9, "aufgehellt: Schrift im Schatten dunkel (erwartet > 90 % unter 128, gemessen \(percent(ink.share)))")
        } else {
            probe.expect(false, "aufgehellt gibt ein Graubild")
        }
        var turned = bwPage
        turned.mode = .color
        turned.turns = 1
        let pages = [bwPage, light, turned]
        let url = folder.appendingPathComponent("scan.pdf")
        try ScanExport.writePDF(pages, folder: folder, crop: true, format: .image, placement: .after, title: "Selbsttest", to: url)
        probe.expect(context.validatePDF(url), "das PDF öffnet sich")
        let document = try probe.require(PDFDocument(url: url), "PDFKit liest das PDF")
        probe.expect(document.pageCount == 3, "drei Seiten (\(document.pageCount))")
        let expected = ScanGeometry.page(width: 1200, height: 1600, format: .image).page
        if let first = document.page(at: 0)?.bounds(for: .mediaBox) {
            probe.expect(abs(first.width - expected.width) < 1 && abs(first.height - expected.height) < 1, "Seite im Bildverhältnis (\(first.size))")
        }
        if let third = document.page(at: 2)?.bounds(for: .mediaBox) {
            probe.expect(third.width > third.height, "gedrehte Seite liegt quer")
        }
        let size = LibraryStore.fileSize(url) ?? 0
        probe.expect(size > 0 && size < 3_000_000, "klein genug (\(size / 1024) KB)")
        if let pixels = SelfTestDevice.Pixels(pdf: url, page: 0, scale: 0.5) {
            let shadow = pixels.count(in: CGRect(x: 0.9, y: 0.75, width: 0.08, height: 0.08), SelfTestDevice.dark)
            probe.expect(shadow == 0, "im PDF: Schatten weg (erwartet 0 dunkle Pixel, gemessen \(shadow))")
            let ink = pixels.count(SelfTestDevice.dark)
            probe.expect(ink > 500, "im PDF: Schrift da (erwartet > 500 dunkle Pixel, gemessen \(ink) bei \(pixels.width)×\(pixels.height))")
        }
        // A4 with a margin: the page is A4, its corner white.
        let a4URL = folder.appendingPathComponent("a4.pdf")
        try ScanExport.writePDF([bwPage], folder: folder, crop: true, format: .a4, placement: .after, title: "A4", to: a4URL)
        if let box = PDFDocument(url: a4URL)?.page(at: 0)?.bounds(for: .mediaBox) {
            probe.expect(abs(box.width - ScanGeometry.a4.width) < 1 && abs(box.height - ScanGeometry.a4.height) < 1, "A4 mit Rand ist A4")
        }
        // Sheets for an open document: PNGs of the right proportions.
        let sheets = try ScanExport.sheets([bwPage, turned], folder: folder, crop: true, format: .image, placement: .after,
                                           into: folder.appendingPathComponent("sheets"))
        probe.expect(sheets.count == 2, "zwei Blätter fürs offene Dokument")
        // "Auf dieses Blatt": the pictures alone, as PNGs no larger than ScanGeometry.onSheetLongEdge.
        let pictures = try ScanExport.pictures([bwPage, turned], folder: folder, crop: true, into: folder.appendingPathComponent("aufs-blatt"))
        probe.expect(pictures.count == 2, "zwei Bilder fürs Blatt (\(pictures.count))")
        for (picture, page) in zip(pictures, [bwPage, turned]) {
            let data = try probe.require(try? Data(contentsOf: picture), "Bild fürs Blatt geschrieben")
            let pixels = StickerImport.pixelSize(data) ?? .zero
            probe.expect(ReaderStickerFiles.isPNG(data) && data.count <= ReaderStickerFiles.maxBytes
                         && Int(max(pixels.width, pixels.height)) <= ScanGeometry.onSheetLongEdge(for: page.mode),
                         "Bild fürs Blatt: PNG, höchstens \(ScanGeometry.onSheetLongEdge(for: page.mode)) Pixel (gemessen "
                         + "\(Int(pixels.width))×\(Int(pixels.height)), \(data.count / 1024) KB)")
        }
        if let first = pictures.first.flatMap({ try? Data(contentsOf: $0) }).flatMap(StickerImport.pixelSize) {
            probe.expect(first.height > first.width, "Bild fürs Blatt hochkant wie das Foto (\(Int(first.width))×\(Int(first.height)))")
        }
        for sheet in sheets {
            let data = try probe.require(try? Data(contentsOf: sheet.png), "Blatt-Bild geschrieben")
            probe.expect(ReaderStickerFiles.isPNG(data) && data.count <= ReaderStickerFiles.maxBytes, "Blatt-Bild ist ein PNG in Sticker-Größe")
            if let pixels = StickerImport.pixelSize(data) {
                probe.expect(abs(pixels.width / pixels.height - sheet.picture.width / sheet.picture.height) < 0.02, "Blatt im Bildverhältnis")
            }
        }
    }

    @MainActor
    static func rewrite(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        guard case let .success(pages) = RewriteFormat.parse(RewriteFormat.sampleAnswer) else { throw SelfTestStop("die Beispielantwort lässt sich lesen") }
        let blocks = pages[0]
        probe.expect(blocks.count == 6, "sechs Blöcke (\(blocks.count))")
        probe.expect(blocks.contains { if case .sketch = $0 { return true }; return false }, "die Skizze ist dabei")
        let images = RewriteRender.images(blocks, scale: 1)
        probe.expect(images.count == 1, "eine Seite gesetzt (\(images.count))")
        if let first = images.first, let pixels = SelfTestDevice.Pixels(first) {
            let ink = pixels.count(SelfTestDevice.dark)
            probe.expect(ink > 300, "Text und Formeln gezeichnet (erwartet > 300 dunkle Pixel, gemessen \(ink))")
        }
        // Behind the photo and instead of it.
        var page = try samplePage(in: context.folder, mode: .grayLight)
        page.rewrite = blocks
        let after = context.folder.appendingPathComponent("dahinter.pdf")
        try ScanExport.writePDF([page], folder: context.folder, crop: true, format: .image, placement: .after, title: "Neu", to: after)
        let document = try probe.require(PDFDocument(url: after), "PDFKit liest das PDF")
        probe.expect(document.pageCount == 2, "Foto und neu gesetzte Seite (\(document.pageCount))")
        let text = document.page(at: 1)?.string ?? ""
        probe.expect(text.contains("Schiefe Ebene"), "die Überschrift ist Text im PDF")
        probe.expect(text.contains("Freischneiden"), "die Liste ist Text im PDF")
        if let box = document.page(at: 1)?.bounds(for: .mediaBox) {
            probe.expect(abs(box.width - ScanGeometry.a4.width) < 1, "neu gesetzt auf A4")
        }
        let instead = context.folder.appendingPathComponent("statt.pdf")
        try ScanExport.writePDF([page], folder: context.folder, crop: true, format: .image, placement: .replace, title: "Neu", to: instead)
        probe.expect(PDFDocument(url: instead)?.pageCount == 1, "statt des Fotos: nur die neue Seite")
        // A long answer runs onto more pages.
        let long = Array(repeating: RewriteBlock.paragraph(String(repeating: "Ein längerer Satz mit $x_i^2$ darin. ", count: 12)), count: 14)
        probe.expect(RewriteRender.pages(long).count >= 2, "ein langer Text bricht auf weitere Seiten um")
        // A broken answer is said in words.
        if case let .failure(problem) = RewriteFormat.parse("Das kann ich leider nicht lesen.") {
            probe.expect(!(problem.errorDescription ?? "").isEmpty, "kaputte Antwort: verständlicher Fehler")
        } else {
            probe.expect(false, "kaputte Antwort wird erkannt")
        }
    }
}

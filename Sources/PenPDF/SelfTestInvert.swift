import PDFKit
import UIKit

//  The self test's look at "Dunkles Blatt im Dunkelmodus" (ReaderInvertLogic.swift, ReaderInvertScan.swift): a page
//  with black text on white and a red photo, its photo found in the PDF, the page turned dark as the reader's tiles do —
//  pixel by pixel: the paper dark, the text light, the photo still red. In its own folder; nothing of the real library.

enum SelfTestInvert {
    static var steps: [SelfTestStep] {
        [SelfTestStep(id: "schreiben-dunkel", group: SelfTestDevice.writing,
                      title: "Dunkles Blatt: Papier dunkel, Schrift hell, Foto bleibt", run: darkPage)]
    }

    /// A page of A4: a black bar of "text" at the top, a red photo (an image, not a drawn rectangle) in the middle.
    static func makePage() -> Data {
        let a4 = ReaderLayoutMetrics.a4
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64), format: format).image { context in
            UIColor(red: 0.85, green: 0.1, blue: 0.1, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            UIColor(red: 0.95, green: 0.6, blue: 0.1, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 48, width: 64, height: 16))
        }
        return UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: a4)).pdfData { context in
            context.beginPage()
            UIColor.black.setFill()
            context.fill(CGRect(x: 60, y: 60, width: 300, height: 24))
            photo.draw(in: CGRect(x: 150, y: 300, width: 200, height: 200))
        }
    }

    @MainActor
    static func darkPage(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let url = context.folder.appendingPathComponent("dunkel.pdf")
        try makePage().write(to: url)
        let source = try ReaderPDFSource(url: url)
        let size = source.displaySize(ofPage: 0)
        let photos = source.keptPhotos(ofPage: 0)
        let expected = CGRect(x: 150, y: 300, width: 200, height: 200)
        probe.expect(photos.count == 1, "genau ein Foto gefunden (gefunden: \(photos.count))")
        if let found = photos.first {
            probe.expect(abs(found.minX - expected.minX) < 2 && abs(found.minY - expected.minY) < 2
                         && abs(found.width - expected.width) < 2 && abs(found.height - expected.height) < 2,
                         "das Foto liegt, wo es gezeichnet wurde (\(Int(found.minX)), \(Int(found.minY)), \(Int(found.width)) × \(Int(found.height)))")
        }
        // The page as a tile draws it: rendered, then turned dark with the photo kept (scale 1 pixel per point).
        let painter = ReaderSheetPainter(kind: .page(index: 0, segments: [.slice(top: 0, bottom: size.height)]), size: size, source: source)
        let width = Int(size.width), height = Int(size.height)
        let space = try probe.require(CGColorSpace(name: CGColorSpace.sRGB), "ein Farbraum")
        let bitmap = try probe.require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                                 space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                                     | CGBitmapInfo.byteOrder32Little.rawValue), "ein Bild der Seite")
        bitmap.translateBy(x: 0, y: CGFloat(height))
        bitmap.scaleBy(x: 1, y: -1)
        painter.draw(in: bitmap, clip: CGRect(origin: .zero, size: size), annotations: true)
        let data = try probe.require(bitmap.data, "die Pixel")
        let keep = ReaderInvert.pixelRects(painter.keptPhotoRects(), clip: CGRect(origin: .zero, size: size), width: width, height: height)
        ReaderInvert.Table(tint: 0).apply(to: data, width: width, height: height, bytesPerRow: bitmap.bytesPerRow, order: .bgra, keep: keep)
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let row = bitmap.bytesPerRow
        func pixel(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
            let i = y * row + x * 4
            return (Int(bytes[i + 2]), Int(bytes[i + 1]), Int(bytes[i]))
        }
        let paper = pixel(500, 780), text = pixel(200, 72), photo = pixel(250, 360), photoStripe = pixel(250, 490)
        probe.expect(max(paper.r, paper.g, paper.b) < 60 && max(paper.r, paper.g, paper.b) > 15,
                     "weißes Papier wird dunkelgrau (\(paper.r), \(paper.g), \(paper.b))")
        probe.expect(min(text.r, text.g, text.b) > 190, "schwarze Schrift wird hell (\(text.r), \(text.g), \(text.b))")
        probe.expect(photo.r > 180 && photo.g < 70 && photo.b < 70, "das Foto bleibt rot (\(photo.r), \(photo.g), \(photo.b))")
        probe.expect(photoStripe.r > 200 && photoStripe.g > 110 && photoStripe.b < 70,
                     "und sein oranger Streifen orange (\(photoStripe.r), \(photoStripe.g), \(photoStripe.b))")
        // A scanned page (one picture over all of it) is turned as a whole.
        probe.expect(ReaderInvert.keptPhotos([CGRect(origin: .zero, size: size)], page: size).isEmpty, "eine eingescannte Seite wird ganz umgedreht")
        // The export and the library's pictures never see any of it: the painter alone draws the light page.
        let plain = try probe.require(SelfTestDevice.Pixels(pdf: url, page: 0, scale: 0.5), "die Seite als Bild")
        let corner = CGRect(x: 0.6, y: 0.85, width: 0.3, height: 0.1)
        let white = plain.count(in: corner) { r, g, b, _ in min(r, g, b) > 0.95 }
        probe.expect(white > 0, "die PDF selbst bleibt weiß (erwartet > 0 weiße Pixel, gemessen \(white), mittlere Helligkeit "
                     + "\(SelfTestDevice.level(plain.meanLuminance(in: corner))))")
    }
}

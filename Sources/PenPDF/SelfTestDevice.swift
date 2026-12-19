import ImageIO
import PDFKit
import PencilKit
import UIKit
import UniformTypeIdentifiers

//  The self test's steps that need the device (SelfTestCore.swift): PencilKit's drawings stored and read back, the PDF
//  export with ink and a sticker looked at pixel by pixel, the templates drawn, SVG and GIF stickers through ImageIO,
//  formulas and sketches drawn, the correction mode's session, the icons in the bundle. Each in its own folder with
//  its own sticker store; nothing of the real library, settings, clipboard or Drive.

enum SelfTestDevice {
    static let writing = "Schreiben"
    static let templates = "Vorlagen"

    /// All steps in the order shown.
    static var steps: [SelfTestStep] {
        let logic = SelfTestLogic.steps
        func group(_ name: String) -> [SelfTestStep] { logic.filter { $0.group == name } }
        return group(SelfTestLogic.library)
            + [SelfTestStep(id: "schreiben-tinte", group: writing, title: "Striche speichern, neu laden, vergleichen", run: inkRoundTrip),
               SelfTestStep(id: "schreiben-export", group: writing, title: "PDF-Export mit Strichen und Sticker", run: export)]
            + OutlineSelfTest.steps
            + [SelfTestStep(id: "vorlagen", group: templates, title: "Kariert und liniert zeichnen, als PDF anlegen", run: templatesDrawn)]
            + group(SelfTestLogic.correction)
            + [SelfTestStep(id: "korrektur-formeln", group: SelfTestLogic.correction, title: "Formeln setzen und zeichnen", run: formulas),
               SelfTestStep(id: "korrektur-skizze", group: SelfTestLogic.correction, title: "Skizze zeichnen", run: sketchDrawn),
               SelfTestStep(id: "korrektur-sitzung", group: SelfTestLogic.correction, title: "Korrekturmodus öffnen, weiter, Stand bleibt", run: session)]
            + [SelfTestStep(id: "sticker-svg", group: SelfTestLogic.stickers, title: "SVG-Sticker zeichnen", run: svgSticker),
               SelfTestStep(id: "sticker-gif", group: SelfTestLogic.stickers, title: "Animiertes GIF importieren (Bilder, Dauern)", run: gifSticker),
               SelfTestStep(id: "sticker-platz", group: SelfTestLogic.stickers, title: "Sticker platzieren, speichern, neu laden", run: placedSticker)]
            + SelfTestInvert.steps
            + SelfTestStickers.steps
            + ScanSelfTest.steps
            + group(SelfTestLogic.stickers)
            + group(SelfTestLogic.various)
            + [SelfTestStep(id: "appsymbol-bilder", group: SelfTestLogic.various, title: "App-Symbole im Paket", run: iconsInBundle),
               SelfTestStep(id: "sprachen", group: SelfTestLogic.various, title: "Englische Texte im Paket, eigene Sprachen lesbar", run: languagesReadable)]
            + SelfTestLogic.networkSteps
    }

    @MainActor
    static func run(progress: (Int, SelfTestResult) -> Void) async -> [SelfTestResult] {
        await SelfTestRunner.run(steps, base: FileManager.default.temporaryDirectory, makePDF: makePDF,
                                 validatePDF: { AppModel.validatePDF($0, name: nil) == nil }, progress: progress)
    }

    static var environment: SelfTestEnvironment {
        let info = Bundle.main.infoDictionary
        let build = info?["CFBundleVersion"] as? String
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return SelfTestEnvironment(appVersion: build.map { "\(Config.appVersion) (\($0))" } ?? Config.appVersion,
                                   system: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
                                   device: machine.isEmpty ? UIDevice.current.model : machine, date: Date())
    }

    // MARK: Helpers

    static let a4 = ReaderLayoutMetrics.a4

    /// A real PDF of `pages` A4 pages, a line of text at the top of each and a mark of its own (no two are the same).
    static func makePDF(_ pages: Int) throws -> Data {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: a4))
        let mark = UUID().uuidString
        return renderer.pdfData { context in
            for page in 0..<max(pages, 1) {
                context.beginPage()
                ("PenPDF-Selbsttest · Seite \(page + 1) · \(mark)" as NSString)
                    .draw(at: CGPoint(x: 40, y: 12), withAttributes: [.font: UIFont.systemFont(ofSize: 8), .foregroundColor: UIColor.gray])
            }
        }
    }

    /// The handwriting of the sample as PencilKit strokes (a pen in dark blue).
    static func drawing(_ strokes: [[CGPoint]]) -> PKDrawing {
        let ink = PKInk(.pen, color: UIColor(red: 0.08, green: 0.18, blue: 0.55, alpha: 1))
        let start = Date()
        return PKDrawing(strokes: strokes.map { points in
            let controls = points.enumerated().map { index, point in
                PKStrokePoint(location: point, timeOffset: TimeInterval(index) * 0.02, size: CGSize(width: 4, height: 4),
                              opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            return PKStroke(ink: ink, path: PKStrokePath(controlPoints: controls, creationDate: start))
        })
    }

    /// A picture's pixels, RGBA, row 0 at the top.
    struct Pixels {
        let width: Int
        let height: Int
        private let bytes: [UInt8]

        init?(_ image: CGImage) {
            self.init(width: image.width, height: image.height) { context in
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
        }

        /// Page `index` of a PDF drawn on white, `scale` pixels per point.
        init?(pdf url: URL, page index: Int, scale: CGFloat) {
            guard let document = CGPDFDocument(url as CFURL), let page = document.page(at: index + 1) else { return nil }
            let box = page.getBoxRect(.mediaBox)
            self.init(width: Int(box.width * scale), height: Int(box.height * scale)) { context in
                context.setFillColor(UIColor.white.cgColor)
                context.fill(CGRect(x: 0, y: 0, width: box.width * scale, height: box.height * scale))
                context.scaleBy(x: scale, y: scale)
                context.translateBy(x: -box.minX, y: -box.minY)
                context.drawPDFPage(page)
            }
        }

        private init?(width: Int, height: Int, draw: (CGContext) -> Void) {
            guard width > 0, height > 0,
                  // Always 8-bit sRGB, RGBA in this byte order, whatever the picture came as (Display P3, extended range,
                  // 16-bit floats on the device): the checks read the bytes in this order.
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return nil }
            context.clear(CGRect(x: 0, y: 0, width: width, height: height))
            draw(context)
            guard let data = context.data else { return nil }
            self.width = width
            self.height = height
            bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
        }

        /// How many pixels in `rect` (shares 0…1 of width and height, y down) satisfy `test` (r, g, b, a in 0…1).
        func count(in rect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), _ test: (Double, Double, Double, Double) -> Bool) -> Int {
            let x0 = max(0, Int(rect.minX * CGFloat(width))), x1 = min(width, Int(rect.maxX * CGFloat(width)))
            let y0 = max(0, Int(rect.minY * CGFloat(height))), y1 = min(height, Int(rect.maxY * CGFloat(height)))
            var found = 0
            guard x1 > x0, y1 > y0 else { return 0 }
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let i = (y * width + x) * 4
                    let a = Double(bytes[i + 3]) / 255
                    // Premultiplied: back to the colour.
                    let un = a > 0 ? 1 / a : 0
                    if test(Double(bytes[i]) / 255 * un, Double(bytes[i + 1]) / 255 * un, Double(bytes[i + 2]) / 255 * un, a) { found += 1 }
                }
            }
            return found
        }

        var total: Int { width * height }

        /// The colour at a pixel (x right, y down), not premultiplied, 0…1.
        func rgba(_ x: Int, _ y: Int) -> (r: Double, g: Double, b: Double, a: Double) {
            let i = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
            let a = Double(bytes[i + 3]) / 255
            let un = a > 0 ? 1 / a : 0
            return (Double(bytes[i]) / 255 * un, Double(bytes[i + 1]) / 255 * un, Double(bytes[i + 2]) / 255 * un, a)
        }

        /// The colour at a pixel as 0…255 values, for the messages.
        func described(_ x: Int, _ y: Int) -> String {
            let p = rgba(x, y)
            return "RGBA \(SelfTestDevice.level(p.r))/\(SelfTestDevice.level(p.g))/\(SelfTestDevice.level(p.b))/\(SelfTestDevice.level(p.a)) bei (\(x),\(y))"
        }

        /// The brightness at a pixel as seen on white (0 black … 1 white).
        func luminance(_ x: Int, _ y: Int) -> Double {
            let p = rgba(x, y)
            return 1 - p.a + p.a * (0.3 * p.r + 0.59 * p.g + 0.11 * p.b)
        }

        /// The mean brightness (on white) in `rect` (shares, y down).
        func meanLuminance(in rect: CGRect) -> Double {
            let x0 = max(0, Int(rect.minX * CGFloat(width))), x1 = min(width, max(x0 + 1, Int(rect.maxX * CGFloat(width))))
            let y0 = max(0, Int(rect.minY * CGFloat(height))), y1 = min(height, max(y0 + 1, Int(rect.maxY * CGFloat(height))))
            guard x1 > x0, y1 > y0 else { return 0 }
            var sum = 0.0
            for y in y0..<y1 { for x in x0..<x1 { sum += luminance(x, y) } }
            return sum / Double((x1 - x0) * (y1 - y0))
        }

        /// The lines crossing the pixel row at `y` (share), between the shares `from` and `to` across: runs of pixels at
        /// least `contrast` darker than the row's median (the paper). Robust against anti-aliasing and tinted paper.
        func crossings(row y: Double, from: Double = 0, to: Double = 1, contrast: Double = 0.03) -> Crossings {
            let row = min(height - 1, max(0, Int(y * Double(height))))
            let x0 = max(0, Int(from * Double(width))), x1 = min(width, Int(to * Double(width)))
            return Crossings(values: (x0..<max(x0, x1)).map { luminance($0, row) }, contrast: contrast)
        }

        /// The lines crossing the pixel column at `x` (share), between the shares `from` and `to` down.
        func crossings(column x: Double, from: Double = 0, to: Double = 1, contrast: Double = 0.03) -> Crossings {
            let column = min(width - 1, max(0, Int(x * Double(width))))
            let y0 = max(0, Int(from * Double(height))), y1 = min(height, Int(to * Double(height)))
            return Crossings(values: (y0..<max(y0, y1)).map { luminance(column, $0) }, contrast: contrast)
        }
    }

    /// Lines crossing a row or column of pixels: how many, the paper's brightness there and the darkest pixel.
    struct Crossings: CustomStringConvertible {
        let count: Int
        let paper: Double
        let darkest: Double

        init(values: [Double], contrast: Double) {
            let sorted = values.sorted()
            paper = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
            darkest = sorted.first ?? 0
            var runs = 0, inside = false
            for value in values {
                let dark = value < paper - contrast
                if dark && !inside { runs += 1 }
                inside = dark
            }
            count = runs
        }

        var description: String { "\(count) Linien, Papier \(SelfTestDevice.level(paper)), dunkelster Punkt \(SelfTestDevice.level(darkest))" }
    }

    /// A brightness 0…1 as 0…255, for the messages.
    static func level(_ value: Double) -> Int { Int((value * 255).rounded()) }

    /// A red tint (the margin's light red too), not only a saturated red.
    static func reddish(_ r: Double, _ g: Double, _ b: Double, _ a: Double) -> Bool { a > 0.5 && r > 0.6 && r - max(g, b) > 0.15 }

    static func dark(_ r: Double, _ g: Double, _ b: Double, _ a: Double) -> Bool { a > 0.5 && 0.3 * r + 0.59 * g + 0.11 * b < 0.55 }
    static func red(_ r: Double, _ g: Double, _ b: Double, _ a: Double) -> Bool { a > 0.5 && r > 0.7 && g < 0.35 && b < 0.35 }
    static func notWhite(_ r: Double, _ g: Double, _ b: Double, _ a: Double) -> Bool { a > 0.5 && min(r, g, b) < 0.9 }
    static func opaque(_ r: Double, _ g: Double, _ b: Double, _ a: Double) -> Bool { a > 0.5 }

    /// The area of a handwriting line on its page, in shares of the page (a little around it).
    static func area(of line: Int) -> CGRect {
        let item = SelfTestSample.handwriting[line]
        let width = Double(item.text.count) * 0.72 * item.height * 1.414 / 1000 + 0.02
        return CGRect(x: item.x / 1000 - 0.01, y: item.y / 1000 - 0.01, width: width, height: item.height * 1.3 / 1000 + 0.02)
    }

    /// A square PNG of one colour, `size` pixels.
    static func png(_ color: UIColor, size: Int = 64) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        }
        return image.cgImage.flatMap(StickerImport.png)
    }

    /// An animated GIF of `colors.count` frames, `size` pixels square, with these delays (seconds).
    static func gif(_ colors: [UIColor], delays: [Double], size: Int = 64) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.gif.identifier as CFString, colors.count, nil) else { return nil }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for (color, delay) in zip(colors, delays) {
            guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: CGRect(x: 4, y: 4, width: size - 8, height: size - 8))
            guard let image = context.makeImage() else { return nil }
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay,
                                                                                              kCGImagePropertyGIFUnclampedDelayTime: delay]] as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    static let gifColors: [UIColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen]
    static let gifDelays = [0.1, 0.2, 0.3, 0.4]

    /// The sample's two sheets as stored with ink, for a PDF of two A4 pages.
    static func sampleNotes(in directory: URL, stickers: [ReaderSticker] = []) -> (layout: ReaderLayout, drawing: PKDrawing, ok: Bool) {
        var layout = SelfTestSample.layout(ids: [UUID().uuidString, UUID().uuidString])
        if !stickers.isEmpty { layout.sheets[0].stickers = stickers }
        let geometry = ReaderGeometry(layout: layout, pageSize: { _ in a4 })
        let drawing = Self.drawing(SelfTestSample.strokes(geometry: geometry))
        let ok = ReaderStorage(directory: directory).writeNow(layout: layout, drawing: drawing, pageCount: 2, pageSizes: [a4, a4])
        return (layout, drawing, ok)
    }

    // MARK: Writing

    @MainActor
    static func inkRoundTrip(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let directory = context.folder
        let (layout, drawing, ok) = sampleNotes(in: directory)
        probe.expect(drawing.strokes.count == SelfTestSample.strokes(geometry: ReaderGeometry(layout: layout, pageSize: { _ in a4 })).count
                     && drawing.strokes.count > 10, "die Striche entstehen (\(drawing.strokes.count))")
        probe.expect(ok, "layout.json und ink.drawing geschrieben")
        let snapshot = try ReaderStorage.read(directory: directory, pageCount: 2, pageSize: { _ in a4 }, requireConsistency: true)
        probe.expect(snapshot.isConsistent && !snapshot.isLegacy, "Tinte und Layout passen zusammen")
        let read = try probe.require(snapshot.drawing, "die Tinte wird gelesen")
        probe.expect(read.strokes.count == drawing.strokes.count, "gleich viele Striche (\(read.strokes.count) statt \(drawing.strokes.count))")
        let a = drawing.bounds, b = read.bounds
        probe.expect(abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1,
                     "die Striche liegen, wo sie waren")
        probe.expect(zip(drawing.strokes, read.strokes).allSatisfy { $0.path.count == $1.path.count }, "jeder Strich behält seine Punkte")
        probe.expect(snapshot.layout.sheets.map(\.id) == layout.sheets.map(\.id), "die Blätter behalten ihre IDs")
        probe.expect(ReaderStorage.hasAnnotations(directory: directory), "das Dokument gilt als beschrieben")
        // Damaged ink is told apart from no ink: never read as empty (it would be overwritten).
        try Data("kaputt".utf8).write(to: ReaderStorage.inkURL(in: directory))
        let damaged = try? ReaderStorage.read(directory: directory, pageCount: 2, pageSize: { _ in a4 }, requireConsistency: false)
        probe.expect(damaged?.isConsistent == false && damaged?.drawing == nil, "beschädigte Tinte wird erkannt, nicht als leer gelesen")
        probe.expect((try? ReaderStorage.read(directory: directory, pageCount: 2, pageSize: { _ in a4 }, requireConsistency: true)) == nil,
                     "… und nie als passendes Paar")
    }

    @MainActor
    static func export(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let directory = context.folder
        let original = directory.appendingPathComponent("original.pdf")
        try makePDF(2).write(to: original)
        let packs = StickerStore(directory: directory.appendingPathComponent("packs", isDirectory: true))
        let red = try probe.require(png(UIColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)), "ein Sticker-Bild entsteht")
        let name = try ReaderStickerFiles.store(red, in: directory, packs: packs)
        let sticker = ReaderSticker(id: "rot", image: name, x: 0.75, y: 0.5, width: 0.12, height: 0.12)
        let notes = sampleNotes(in: directory, stickers: [sticker])
        probe.expect(notes.ok, "die Notizen sind geschrieben")
        let out = directory.appendingPathComponent("export.pdf")
        let snapshot = try PDFExport.writeAnnotatedPDF(original: original, directory: directory, to: out)
        probe.expect(snapshot.layout == (try? Data(contentsOf: ReaderStorage.layoutURL(in: directory))), "exportiert aus genau dem gespeicherten Stand")
        let document = try probe.require(PDFDocument(url: out), "das exportierte PDF öffnet sich")
        probe.expect(document.pageCount == 2, "zwei Seiten (\(document.pageCount))")
        let scale: CGFloat = 1.5
        let page1 = try probe.require(Pixels(pdf: out, page: 0, scale: scale), "Seite 1 lässt sich zeichnen")
        let page2 = try probe.require(Pixels(pdf: out, page: 1, scale: scale), "Seite 2 lässt sich zeichnen")
        let plain = try probe.require(Pixels(pdf: original, page: 0, scale: scale), "das Original lässt sich zeichnen")
        let line = area(of: 0)
        let inked = page1.count(in: line, dark), before = plain.count(in: line, dark)
        probe.expect(before == 0 && inked > 40, "Seite 1: die Handschrift ist im Export (\(inked) Pixel, vorher \(before))")
        let inked2 = page2.count(in: area(of: 3), dark)
        probe.expect(inked2 > 40, "Seite 2: die Handschrift ist im Export (erwartet > 40 dunkle Pixel, gemessen \(inked2))")
        let empty = CGRect(x: 0.6, y: 0.7, width: 0.35, height: 0.25)
        let stray = page1.count(in: empty, dark)
        probe.expect(stray == 0, "wo nichts geschrieben ist, bleibt das Blatt leer (erwartet 0 dunkle Pixel, gemessen \(stray), "
                     + "mittlere Helligkeit \(level(page1.meanLuminance(in: empty))))")
        // The sticker: centre 0.75 × width across, 0.5 × width down.
        let spot = CGRect(x: 0.72, y: 0.5 * Double(page1.width) / Double(page1.height) - 0.02, width: 0.06, height: 0.04)
        let redThere = page1.count(in: spot, SelfTestDevice.red), redBefore = plain.count(in: spot, SelfTestDevice.red)
        probe.expect(redThere > 20, "der Sticker ist im Export, wo er liegt (erwartet > 20 rote Pixel, gemessen \(redThere); "
                     + page1.described(Int(spot.midX * CGFloat(page1.width)), Int(spot.midY * CGFloat(page1.height))) + ")")
        probe.expect(redBefore == 0, "… und nicht im Original (erwartet 0 rote Pixel, gemessen \(redBefore))")
        let thumbnail = PDFExport.thumbnail(original: original, directory: directory, maxSize: CGSize(width: 240, height: 320), scale: 2)
        let small = try probe.require(thumbnail?.cgImage.flatMap(Pixels.init), "ein Vorschaubild entsteht")
        let smallInk = small.count(in: CGRect(x: 0, y: 0.08, width: 0.5, height: 0.12), dark)
        probe.expect(small.width <= 480 && small.height <= 640 && smallInk > 0,
                     "das Vorschaubild zeigt die Handschrift (erwartet ≤ 480×640 und > 0 dunkle Pixel, gemessen "
                     + "\(small.width)×\(small.height), \(smallInk))")
        // Only one sheet ("Seiten" › "Exportieren").
        let one = directory.appendingPathComponent("eine.pdf")
        try PDFExport.writeAnnotatedPDF(original: original, directory: directory, to: one, sheetIDs: [notes.layout.sheets[1].id])
        probe.expect(PDFDocument(url: one)?.pageCount == 1, "nur ein Blatt exportiert: eine Seite")
    }

    @MainActor
    static func templatesDrawn(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        for pattern in [TemplateOptions.Pattern.grid, .lines] {
            let spec = TemplateOptions.builtIn(pattern).spec
            // Large enough that the 0.2 mm lines are a pixel and more: at 300 points and scale 1 they were a third of a
            // pixel, anti-aliased to almost white, and a 1-pixel strip could miss them.
            let image = TemplatePreview.image(spec, width: 600, scale: 2)
            let pixels = try probe.require(image.cgImage.flatMap(Pixels.init), "\(pattern.name): ein Bild entsteht")
            let share = Double(pixels.count(notWhite)) / Double(pixels.total)
            probe.expect(share > 0.005 && share < 0.5, "\(pattern.name): Linien auf dem Blatt (erwartet 0,5–50 % nicht weiß, gemessen "
                         + "\(String(format: "%.1f", share * 100)) % bei \(pixels.width)×\(pixels.height) Pixeln)")
            // Lines crossing a column down the middle (for a grid also a row across), counted as darker runs.
            let down = pixels.crossings(column: 0.5, from: 0.1, to: 0.9)
            if pattern == .lines {
                // The margin: 25 of 210 mm from the left, #E07A7A, a light red (no pixel of it is "red" as the
                // sticker checks mean it: green is 122 of 255).
                let margin = pixels.count(in: CGRect(x: 0.06, y: 0.2, width: 0.12, height: 0.6), reddish)
                probe.expect(margin > 20, "Liniert: der rote Rand (erwartet > 20 rötliche Pixel, gemessen \(margin); "
                             + pixels.described(Int(25.0 / 210 * Double(pixels.width)), pixels.height / 2) + ")")
                probe.expect(down.count > 10, "Liniert: Zeilen (erwartet > 10, gemessen \(down))")
            } else {
                let across = pixels.crossings(row: 0.5, from: 0.1, to: 0.9)
                probe.expect(across.count > 10 && down.count > 10,
                             "Kariert: Linien längs und quer (erwartet je > 10; quer: \(across); längs: \(down))")
            }
        }
        let blank = TemplatePreview.image(TemplateOptions.builtIn(.blank).spec, width: 200, scale: 1)
        let blankMarks = blank.cgImage.flatMap(Pixels.init)?.count(notWhite)
        probe.expect(blankMarks == 0, "Leer: ein leeres Blatt (erwartet 0 nicht weiße Pixel, gemessen \(blankMarks.map(String.init) ?? "kein Bild"))")
        let url = context.folder.appendingPathComponent("kariert.pdf")
        try TemplatePDF.write(spec: TemplateOptions.builtIn(.grid).spec, pages: 2, title: "Selbsttest", to: url)
        probe.expect(try TemplatePDF.pageCount(of: url) == 2, "als PDF angelegt: zwei Seiten")
        probe.expect(AppModel.validatePDF(url, name: nil) == nil, "das PDF lässt sich importieren")
    }

    // MARK: Correction mode

    @MainActor
    static func formulas(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        for source in ["\\frac{4}{2} = 2", "2 \\cdot 2 + 3 = 7", "\\sqrt{x^2+1}", "\\sum_{k=1}^{n} k", "(0|1)"] {
            let box = MathBox.layout(CorrectionMath.parse(source), size: 20, display: true)
            probe.expect(box.width > 5 && box.ascent + box.descent > 5, "„\(source)“ wird gesetzt")
            let size = CGSize(width: ceil(box.width) + 4, height: ceil(box.ascent + box.descent) + 4)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
                UIColor.white.setFill()
                renderer.fill(CGRect(origin: .zero, size: size))
                box.draw(in: renderer.cgContext, at: CGPoint(x: 2, y: box.ascent + 2), color: UIColor.black.cgColor)
            }
            let inked = image.cgImage.flatMap(Pixels.init)?.count(dark) ?? 0
            probe.expect(inked > 10, "„\(source)“ wird gezeichnet (erwartet > 10 dunkle Pixel, gemessen \(inked))")
        }
        let fraction = MathBox.layout(CorrectionMath.parse("\\frac{a}{b}"), size: 20, display: true)
        let plain = MathBox.layout(CorrectionMath.parse("a"), size: 20, display: true)
        probe.expect(fraction.ascent + fraction.descent > 1.5 * (plain.ascent + plain.descent), "ein Bruch steht über zwei Zeilen")
    }

    @MainActor
    static func sketchDrawn(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let data = try probe.require(CorrectionSketchArt.png(SelfTestSample.sketchSVG), "die Skizze wird gezeichnet")
        let size = try probe.require(StickerImport.pixelSize(data), "die Skizze ist ein Bild")
        probe.expect(max(size.width, size.height) == CGFloat(CorrectionSketchArt.placedEdge), "fürs Blatt in voller Größe (\(Int(size.width))×\(Int(size.height)))")
        let image = try probe.require(UIImage(data: data)?.cgImage.flatMap(Pixels.init), "das Bild lässt sich lesen")
        let redCount = image.count(red)
        probe.expect(redCount > 100, "die rote Gerade ist zu sehen (erwartet > 100 rote Pixel, gemessen \(redCount))")
        // The old spot (x 198–216, y 10–30 of 220×200) caught the end of the label "y = 2x + 1" (x 140 to about 218,
        // up to y ≈ 28 with the device's font). Above the label and right of the red line's top (x 135, y 15) nothing
        // is drawn.
        let empty = CGRect(x: 0.75, y: 0.0, width: 0.23, height: 0.06)
        let covered = image.count(in: empty, opaque)
        probe.expect(covered == 0, "um die Skizze herum durchsichtig (erwartet 0 deckende Pixel oben rechts, gemessen \(covered); "
                     + image.described(Int(0.86 * Double(image.width)), Int(0.03 * Double(image.height))) + ")")
        let total = image.count(opaque)
        probe.expect(total < image.total / 3, "der Grund ist durchsichtig (erwartet < 33 % deckend, gemessen \(total * 100 / max(image.total, 1)) %)")
        probe.expect(CorrectionSketchArt.image(SelfTestSample.stepSVG) != nil, "die Skizze eines Schritts für die Karte")
    }

    @MainActor
    static func session(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let directory = context.folder
        probe.expect(CorrectionSession(directory: directory) == nil, "ohne Korrektur kein Korrekturmodus")
        let (_, _, placed) = try SelfTestLogic.sample()
        let answer = try probe.require(placed, "die Beispielantwort ist lesbar")
        ReviewHistory.save([answer.round], to: directory)
        let session = try probe.require(CorrectionSession(directory: directory), "der Korrekturmodus öffnet sich")
        probe.expect(session.card == .intro(example: "b1") && session.focus?.example == session.set.example("b1")?.region, "er beginnt bei Aufgabe 1")
        probe.expect(session.summary.examples == 3 && CorrectionSession.hasUnfinished(in: directory), "drei Aufgaben, noch nicht fertig")
        session.next()
        let card = session.card
        probe.expect(session.index == 1 && session.finding?.steps.count == 3, "weiter zum ersten Befund")
        session.openArticle()
        probe.expect(session.phase == .article(step: 0), "„Erklären“ öffnet die Schritte")
        session.nextStep()
        probe.expect(session.phase == .article(step: 1), "der nächste Schritt")
        session.save()
        let again = try probe.require(CorrectionSession(directory: directory), "der Modus öffnet sich wieder")
        probe.expect(again.card == card && again.phase == .card, "nach dem Verlassen geht es an derselben Karte weiter")
        again.show(example: "b3")
        probe.expect(again.example?.id == "b3" && again.example?.sketch != nil, "Aufgabe 3 mit ihrer Skizze")
    }

    // MARK: Stickers

    @MainActor
    static func svgSticker(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let data = try probe.require(StickerImport.svgPNG(SelfTestSample.sketchSVG), "das SVG wird gezeichnet")
        probe.expect(ReaderStickerFiles.isPNG(data), "als PNG")
        let size = StickerImport.pixelSize(data) ?? .zero
        probe.expect(max(size.width, size.height) == CGFloat(StickerImport.maxLongEdge), "längste Seite \(StickerImport.maxLongEdge) Pixel (\(Int(size.width))×\(Int(size.height)))")
        let pixels = try probe.require(UIImage(data: data)?.cgImage.flatMap(Pixels.init), "das Bild lässt sich lesen")
        let lines = pixels.count(red), covering = pixels.count(opaque)
        probe.expect(lines > 50 && covering < pixels.total / 2,
                     "Linien zu sehen, der Rest durchsichtig (erwartet > 50 rote und < 50 % deckende Pixel, gemessen \(lines) rot, "
                     + "\(covering * 100 / max(pixels.total, 1)) % deckend)")
        probe.expect(StickerImport.svgPNG("<svg><kaputt") == nil, "kaputtes SVG: kein Sticker")
        let file = context.folder.appendingPathComponent("stern.svg")
        try Data(SelfTestSample.stepSVG.utf8).write(to: file)
        probe.expect(StickerImport.isStickerFile(file), "eine .svg-Datei gilt als Sticker")
    }

    @MainActor
    static func gifSticker(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let gif = try probe.require(Self.gif(gifColors, delays: gifDelays), "ein GIF mit vier Bildern entsteht")
        probe.expect(StickerAnimation.isGIF(gif), "es ist ein GIF")
        let still = try probe.require(StickerImport.normalizedPNG(gif), "das erste Bild wird der Sticker")
        let first = try probe.require(UIImage(data: still)?.cgImage.flatMap(Pixels.init), "das Bild lässt sich lesen")
        let firstRed = first.count(in: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2), red)
        probe.expect(firstRed > 0, "das erste Bild ist das rote (erwartet > 0 rote Pixel, gemessen \(firstRed); "
                     + first.described(first.width / 2, first.height / 2) + ")")
        let animation = try probe.require(StickerImport.animatedGIF(gif), "die Animation wird behalten")
        probe.expect(animation == gif, "ein kleines GIF bleibt Byte für Byte")
        probe.expect(StickerImport.animatedGIF(still) == nil, "ein stehendes Bild hat keine Animation")
        let store = StickerStore(directory: context.folder.appendingPathComponent("stickers", isDirectory: true))
        let name = try store.add(still, toPack: StickerStore.ownPack, name: "Eigene", notify: false, animation: animation)
        probe.expect(store.packs().first?.animated == [name], "im Paket als animiert vermerkt")
        let url = try probe.require(store.animationURL(pack: StickerStore.ownPack, name: name), "die Animation liegt neben dem Bild")
        let frames = try probe.require(StickerAnimationFrames.decodeForPage(url), "die Bilder werden fürs Blatt gelesen")
        probe.expect(frames.images.count == 4, "vier Bilder (\(frames.images.count))")
        probe.expect(abs(frames.timing.duration - 1.0) < 0.02, "zusammen 1 s (\(frames.timing.duration))")
        let expected = [0, 0.1, 0.3, 0.6, 1.0]
        probe.expect(frames.timing.keyTimes.count == 5 && zip(frames.timing.keyTimes, expected).allSatisfy { abs($0 - $1) < 0.02 },
                     "jedes Bild so lange wie im GIF (\(frames.timing.keyTimes.map { String(format: "%.2f", $0) }))")
        let colours = frames.images.compactMap(Pixels.init).map { $0.count(in: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2), red) > 0 }
        probe.expect(colours == [true, false, false, false], "nur das erste Bild ist rot: die Bilder sind verschieden")
        probe.expect(frames.animation().values?.count == 4 && frames.animation().duration == frames.timing.duration, "die Animation fürs Blatt")
        probe.expect(StickerAnimation.playing([ReaderSheet(id: "A", kind: .blank(size: a4, fill: .white),
                                                           stickers: [ReaderSticker(id: "g", image: name, x: 0.5, y: 0.5, width: 0.2, height: 0.2)])],
                                              visible: 0..<1, enabled: true, reduceMotion: false, active: true,
                                              hasAnimation: { $0 == name }) == ["A": ["g"]],
                     "auf einem sichtbaren Blatt spielt sie")
    }

    @MainActor
    static func placedSticker(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let directory = context.folder.appendingPathComponent("dokument", isDirectory: true)
        let packs = StickerStore(directory: context.folder.appendingPathComponent("stickers", isDirectory: true))
        let gif = try probe.require(Self.gif(gifColors, delays: gifDelays), "ein GIF entsteht")
        let still = try probe.require(StickerImport.normalizedPNG(gif), "sein erstes Bild")
        let name = try packs.add(still, toPack: StickerStore.ownPack, name: "Eigene", notify: false, animation: gif)
        let stored = try ReaderStickerFiles.store(still, in: directory, packs: packs)
        probe.expect(stored == name, "im Dokument unter demselben Namen")
        let animation = ReaderStickerFiles.url(StickerAnimation.name(forPNG: name)!, in: directory)
        probe.expect(FileManager.default.fileExists(atPath: animation.path), "die Animation kommt mit ins Dokument")
        let stickers = [ReaderSticker(id: "s1", image: name, x: 0.5, y: 0.4, width: 0.2, height: 0.2),
                        ReaderSticker(id: "s2", image: name, x: 0.2, y: 1.2, width: 0.1, height: 0.1)]
        let notes = sampleNotes(in: directory, stickers: stickers)
        probe.expect(notes.ok, "mit den Notizen gespeichert")
        let snapshot = try ReaderStorage.read(directory: directory, pageCount: 2, pageSize: { _ in a4 }, requireConsistency: true)
        probe.expect(snapshot.layout.sheets[0].stickers == stickers, "nach dem Neuladen liegen beide, wo sie lagen")
        probe.expect(ReaderStickerFiles.referencedNames(inLayout: snapshot.layoutData) == [name], "layout.json nennt das Bild")
        let payload = ReaderStickerFiles.payload(layout: snapshot.layoutData, directory: directory) ?? [:]
        probe.expect(payload.count == 2 && payload[name] == still, "die Notizen-Kopie trägt Bild und Animation")
        let elsewhere = context.folder.appendingPathComponent("anderes-ipad", isDirectory: true)
        probe.expect(ReaderStickerFiles.restore(payload, into: elsewhere) == 2, "auf einem anderen iPad kommen beide zurück")
        let placed = ReaderStickerArt.placed(snapshot.layout.sheets[0], size: a4, directory: directory)
        probe.expect(placed.count == 2 && abs(placed[0].rect.width - a4.width * 0.2) < 0.5, "zum Zeichnen in der richtigen Größe")
        let damaged = ReaderLayoutFile.StickerList.self
        let list = try JSONDecoder().decode(damaged, from: Data(#"[{"image": "\#(name)", "x": 0.5, "y": 0.5, "w": 0.1, "h": 0.1}, {"image": "x.png"}, 7]"#.utf8))
        probe.expect(list.stickers.count == 1, "kaputte Einträge fallen weg, der Rest bleibt")
    }

    // MARK: Languages

    @MainActor
    static func languagesReadable(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let pairs = AppLanguage.pairs
        probe.expect(pairs.count > 1000, "die englischen Texte sind im Paket (\(pairs.count))")
        probe.expect(pairs.allSatisfy { Phrase.slots(in: $0.de) == Phrase.slots(in: $0.en) }, "alle Platzhalter stimmen überein")
        for language in AppLanguage.store.languages() {
            let missing = language.missing(of: pairs).count
            probe.expect(missing < pairs.count, "„\(language.name)“: \(pairs.count - missing) von \(pairs.count) Texten")
        }
    }

    // MARK: Icons

    @MainActor
    static func iconsInBundle(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let missing = AppIconChoice.allCases.filter { $0.preview == nil || $0.pictureURL == nil }
        probe.expect(missing.isEmpty, "zu jedem Symbol Vorschau und Bild (fehlt: \(missing.map(\.title).joined(separator: ", ")))")
        let icons = (Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons~ipad") as? [String: Any])
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any])
        let alternates = Set(((icons?["CFBundleAlternateIcons"] as? [String: Any]) ?? [:]).keys)
        let wanted = Set(AppIconChoice.allCases.compactMap(\.alternateName))
        probe.expect(wanted.isSubset(of: alternates), "die anderen Symbole sind im Paket angemeldet (fehlt: \(wanted.subtracting(alternates).sorted().joined(separator: ", ")))")
    }
}

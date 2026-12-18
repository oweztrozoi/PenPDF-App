import Foundation

//  "Dunkles Blatt im Dunkelmodus": while the iPad is dark and the setting is on, the reader shows its sheets dark — the
//  paper dark grey, black text light — on the screen only. Pure rules, Foundation only, so they can be checked off the
//  device; the reader's tiles apply them to their bitmaps (ReaderRendering.swift), the photos of a page excluded
//  (ReaderInvertScan.swift finds them).
//
//  The rule, per pixel: the lightness is inverted and the hue kept. With mx = max(r, g, b) and mn = min(r, g, b), the
//  inverted value of a channel is v = c + 1 − (mx + mn) — in HSL terms L becomes 1 − L while H and S stay (white → 0,
//  black → 1, pure red stays pure red). The inverted value is then laid between the dark paper and the light ink:
//  out = paper + (ink − paper) · v per channel. So white paper becomes `paper` (not black, so that the sheet still
//  stands out from a black background), black text becomes `ink` (not pure white, which glares), red stays red, blue
//  stays blue. Linear in the components for a fixed order of the channels, so it holds for premultiplied values just
//  the same (v scales with alpha), and alpha is left alone. The paper tint ("Papierfarbe wärmer") warms both ends.
//  The ink (PencilKit) is drawn above the page and never passes through this: PencilKit adapts it itself when the
//  canvas runs dark.

enum ReaderInvert {
    /// UserDefaults key of the setting (off by default), synced as settings.dark_paper.
    static let key = "darkPaper"

    typealias RGB = (red: Double, green: Double, blue: Double)

    /// The dark paper (#1F1F21): lighter than the black around the sheets, darker than the bars.
    static let paper: RGB = (31.0 / 255, 31.0 / 255, 33.0 / 255)
    /// Black text on the dark paper (#E6E6E6).
    static let ink: RGB = (230.0 / 255, 230.0 / 255, 230.0 / 255)
    /// Paper and text at the full paper tint: a warm dark brown-grey (#2A2519) and a warm light (#EDE2C6).
    static let warmPaper: RGB = (42.0 / 255, 37.0 / 255, 25.0 / 255)
    static let warmInk: RGB = (237.0 / 255, 226.0 / 255, 198.0 / 255)

    /// Shown dark: the setting is on and the reader is shown dark (the iPad's appearance).
    static func isActive(setting: Bool, light: Bool) -> Bool { setting && !light }

    /// A stored or synced setting: only a real boolean counts.
    static func setting(from value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeIDCompat.isBool(number) else { return false }
        return number.boolValue
    }

    /// Paper and text at the paper tint `strength` (PaperTint, 0…1).
    static func ends(tint strength: Double) -> (paper: RGB, ink: RGB) {
        let s = PaperTint.clamp(strength)
        func mix(_ a: RGB, _ b: RGB) -> RGB {
            (a.red + (b.red - a.red) * s, a.green + (b.green - a.green) * s, a.blue + (b.blue - a.blue) * s)
        }
        return (mix(paper, warmPaper), mix(ink, warmInk))
    }

    /// One colour (components 0…1, not premultiplied) as the dark sheet shows it.
    static func apply(red: Double, green: Double, blue: Double, tint: Double) -> RGB {
        let r = min(max(red, 0), 1), g = min(max(green, 0), 1), b = min(max(blue, 0), 1)
        let shift = 1 - (max(r, g, b) + min(r, g, b))
        let e = ends(tint: tint)
        return (e.paper.red + (e.ink.red - e.paper.red) * (r + shift),
                e.paper.green + (e.ink.green - e.paper.green) * (g + shift),
                e.paper.blue + (e.ink.blue - e.paper.blue) * (b + shift))
    }

    /// The rule for 8-bit pixels at one tint, immutable, usable from any thread. Pixels of opaque bitmaps (the tiles)
    /// go through three tables of 256 entries; partly transparent ones are computed.
    struct Table: Sendable {
        let tint: Double
        /// For v = 0…255 (opaque): the output byte per channel.
        private let red: [UInt8]
        private let green: [UInt8]
        private let blue: [UInt8]
        /// The ends in bytes ×255 for the general (premultiplied) case.
        private let base: (Int, Int, Int)
        private let span: (Int, Int, Int)

        init(tint: Double) {
            self.tint = PaperTint.clamp(tint)
            let e = ReaderInvert.ends(tint: self.tint)
            func table(_ p: Double, _ i: Double) -> [UInt8] {
                (0..<256).map { v in UInt8(min(255, max(0, ((p + (i - p) * Double(v) / 255) * 255).rounded()))) }
            }
            red = table(e.paper.red, e.ink.red)
            green = table(e.paper.green, e.ink.green)
            blue = table(e.paper.blue, e.ink.blue)
            base = (Int((e.paper.red * 255).rounded()), Int((e.paper.green * 255).rounded()), Int((e.paper.blue * 255).rounded()))
            span = (Int(((e.ink.red - e.paper.red) * 255).rounded()), Int(((e.ink.green - e.paper.green) * 255).rounded()),
                    Int(((e.ink.blue - e.paper.blue) * 255).rounded()))
        }

        /// One pixel (premultiplied bytes); alpha stays.
        func pixel(red r: UInt8, green g: UInt8, blue b: UInt8, alpha a: UInt8) -> (UInt8, UInt8, UInt8) {
            let ri = Int(r), gi = Int(g), bi = Int(b), ai = Int(a)
            let mx = max(ri, gi, bi), mn = min(ri, gi, bi)
            let shift = ai - mx - mn
            // Premultiplied input that is not well formed (a channel above alpha) is clamped, never wrapped.
            let vr = min(max(ri + shift, 0), ai), vg = min(max(gi + shift, 0), ai), vb = min(max(bi + shift, 0), ai)
            if ai == 255 { return (red[vr], green[vg], blue[vb]) }
            func out(_ base: Int, _ span: Int, _ v: Int) -> UInt8 {
                UInt8(min(ai, max(0, (base * ai + span * v + 127) / 255)))
            }
            return (out(base.0, span.0, vr), out(base.1, span.1, vg), out(base.2, span.2, vb))
        }

        /// Applies the rule to `height` rows of `width` 4-byte pixels at `pixels`, `bytesPerRow` apart, in place —
        /// except inside `keep` (pixel rectangles, x and y from the first pixel of the first row), which stay as they
        /// are (the photos of a page).
        func apply(to pixels: UnsafeMutableRawPointer, width: Int, height: Int, bytesPerRow: Int, order: PaperTint.ByteOrder,
                   keep: [PixelRect] = []) {
            guard width > 0, height > 0, bytesPerRow >= width * 4 else { return }
            let (ro, go, bo) = order.offsets
            // Alpha is the fourth byte in both orders (premultipliedLast; premultipliedFirst little-endian).
            let ao = 3
            let kept = keep.compactMap { $0.clamped(width: width, height: height) }
            for row in 0..<height {
                let spans = ReaderInvert.spans(row: row, width: width, keep: kept)
                let start = pixels.advanced(by: row * bytesPerRow).assumingMemoryBound(to: UInt8.self)
                for span in spans {
                    var p = start + span.lowerBound * 4
                    for _ in span {
                        let (r, g, b) = pixel(red: p[ro], green: p[go], blue: p[bo], alpha: p[ao])
                        p[ro] = r
                        p[go] = g
                        p[bo] = b
                        p += 4
                    }
                }
            }
        }
    }

    /// A rectangle of pixels: x0..<x1, y0..<y1.
    struct PixelRect: Equatable, Sendable {
        var x0: Int
        var y0: Int
        var x1: Int
        var y1: Int

        func clamped(width: Int, height: Int) -> PixelRect? {
            let r = PixelRect(x0: max(0, x0), y0: max(0, y0), x1: min(width, x1), y1: min(height, y1))
            return r.x1 > r.x0 && r.y1 > r.y0 ? r : nil
        }
    }

    /// The parts of a row that are inverted: the whole row less the kept rectangles that cover it.
    static func spans(row: Int, width: Int, keep: [PixelRect]) -> [Range<Int>] {
        let cuts = keep.filter { row >= $0.y0 && row < $0.y1 }.map { $0.x0..<$0.x1 }.sorted { $0.lowerBound < $1.lowerBound }
        guard !cuts.isEmpty else { return [0..<width] }
        var result: [Range<Int>] = []
        var x = 0
        for cut in cuts {
            if cut.lowerBound > x { result.append(x..<min(cut.lowerBound, width)) }
            x = max(x, cut.upperBound)
            if x >= width { break }
        }
        if x < width { result.append(x..<width) }
        return result
    }

    /// Rectangles in a layer's units (y down) as pixel rectangles of a bitmap of `width` × `height` pixels that shows
    /// `clip` (same units), its first row the top of `clip`. Rounded outwards by one pixel at most, so that the
    /// anti-aliased edge of a photo is kept too.
    static func pixelRects(_ rects: [CGRect], clip: CGRect, width: Int, height: Int) -> [PixelRect] {
        guard clip.width > 0, clip.height > 0, width > 0, height > 0 else { return [] }
        let sx = Double(width) / Double(clip.width), sy = Double(height) / Double(clip.height)
        return rects.compactMap { rect in
            let shown = rect.intersection(clip)
            guard !shown.isNull, shown.width > 0, shown.height > 0 else { return nil }
            let x0 = Int(((Double(shown.minX - clip.minX)) * sx).rounded(.down))
            let y0 = Int(((Double(shown.minY - clip.minY)) * sy).rounded(.down))
            let x1 = Int(((Double(shown.maxX - clip.minX)) * sx).rounded(.up))
            let y1 = Int(((Double(shown.maxY - clip.minY)) * sy).rounded(.up))
            return PixelRect(x0: x0, y0: y0, x1: x1, y1: y1).clamped(width: width, height: height)
        }
    }

    // MARK: Photos of a page

    /// A transform of PDF space (a, b, c, d, tx, ty as in a PDF `cm`): x' = a·x + c·y + tx, y' = b·x + d·y + ty.
    struct Matrix: Equatable, Sendable {
        var a: Double = 1, b: Double = 0, c: Double = 0, d: Double = 1, tx: Double = 0, ty: Double = 0

        static let identity = Matrix()

        /// `self` applied first, then `other` (PDF: `cm` with M makes the new CTM M × CTM, i.e. M.then(CTM)).
        func then(_ other: Matrix) -> Matrix {
            Matrix(a: a * other.a + b * other.c, b: a * other.b + b * other.d,
                   c: c * other.a + d * other.c, d: c * other.b + d * other.d,
                   tx: tx * other.a + ty * other.c + other.tx, ty: tx * other.b + ty * other.d + other.ty)
        }

        func apply(x: Double, y: Double) -> (x: Double, y: Double) {
            (a * x + c * y + tx, b * x + d * y + ty)
        }

        /// The bounding box of the unit square (where an image is drawn) under this transform.
        var unitSquareBounds: CGRect {
            let corners = [apply(x: 0, y: 0), apply(x: 1, y: 0), apply(x: 0, y: 1), apply(x: 1, y: 1)]
            let xs = corners.map(\.x), ys = corners.map(\.y)
            guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max(),
                  [minX, maxX, minY, maxY].allSatisfy(\.isFinite) else { return .null }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
    }

    /// Where an image drawn with `ctm` (PDF page space) lies on the displayed page (points, y down from its top
    /// edge): `display` maps page space to the displayed page upright with y up (ReaderPDFSource.displayTransform),
    /// `height` is the displayed page's height.
    static func displayedRect(ctm: Matrix, display: Matrix, height: Double) -> CGRect {
        let up = ctm.then(display).unitSquareBounds
        guard !up.isNull else { return .null }
        return CGRect(x: up.minX, y: CGFloat(height) - up.maxY, width: up.width, height: up.height)
    }

    /// Images smaller than this (points, either side) are graphics, not photos: inverted with the page.
    static let minimumPhotoSide: CGFloat = 4
    /// Images covering this share of the page (together) make the page a scan: inverted with the page.
    static let scanShare: CGFloat = 0.85
    /// More images than this on one page: tiles of a scan or a pattern; the page is inverted as a whole.
    static let maximumPhotos = 400

    /// The photos of a page that keep their colours: the images on the displayed page (points, y down), clipped to it,
    /// without tiny ones; none at all when they cover the page (a scanned page is inverted as a whole, else a scanned
    /// script would stay white) or when there are very many.
    static func keptPhotos(_ rects: [CGRect], page: CGSize) -> [CGRect] {
        guard page.width > 0, page.height > 0 else { return [] }
        let bounds = CGRect(origin: .zero, size: page)
        let shown = rects.compactMap { rect -> CGRect? in
            let clipped = rect.standardized.intersection(bounds)
            guard !clipped.isNull, clipped.width >= minimumPhotoSide, clipped.height >= minimumPhotoSide else { return nil }
            return clipped
        }
        guard shown.count <= maximumPhotos else { return [] }
        let area = shown.reduce(CGFloat(0)) { $0 + $1.width * $1.height }
        if area >= scanShare * page.width * page.height { return [] }
        return shown
    }

    /// A sticker covering this share of its sheet is a page of its own (a scanned page laid in; on A4 within its 1 cm
    /// margin one covers about 85 %): shown dark with the dark sheet, as the page overview shows it. Smaller ones keep
    /// their colours.
    static let stickerPageShare: CGFloat = 0.7

    /// Whether a sticker at `rect` (sheet units, y down) is such a page on a sheet of `sheet`.
    static func stickerIsPage(_ rect: CGRect, sheet: CGSize) -> Bool {
        guard sheet.width > 0, sheet.height > 0 else { return false }
        let shown = rect.standardized.intersection(CGRect(origin: .zero, size: sheet))
        guard !shown.isNull else { return false }
        return shown.width * shown.height >= stickerPageShare * sheet.width * sheet.height
    }

    /// The photos of a page (displayed page points, y down) on a sheet made of `segments` of that page (sheet points,
    /// y down): each slice shows its part of the page at its own height; inserted room shows none.
    static func sheetRects(_ rects: [CGRect], segments: [ReaderSegment]) -> [CGRect] {
        guard !rects.isEmpty else { return [] }
        var result: [CGRect] = []
        var y: CGFloat = 0
        for segment in segments {
            let height = segment.height
            defer { y += height }
            guard height > 0, case let .slice(top, bottom) = segment else { continue }
            for rect in rects {
                let part = rect.intersection(CGRect(x: rect.minX, y: top, width: max(rect.width, 0), height: bottom - top))
                guard !part.isNull, part.height > 0, part.width > 0 else { continue }
                result.append(part.offsetBy(dx: 0, dy: y - top))
            }
        }
        return result
    }
}

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  The dark sheet ("Dunkles Blatt im Dunkelmodus", ReaderInvertLogic.swift), the book view ("Ansicht: Buch",
//  ReaderBookLogic.swift) and the rules for large documents (ReaderPerformanceLogic.swift). Each phase is a function of
//  its own, called from main.swift.

// MARK: Dark paper
@MainActor
func phaseDarkPaper() async throws {
    typealias I = ReaderInvert
    func near(_ a: I.RGB, _ b: (Double, Double, Double), _ tolerance: Double = 1e-9) -> Bool {
        abs(a.red - b.0) <= tolerance && abs(a.green - b.1) <= tolerance && abs(a.blue - b.2) <= tolerance
    }
    let paper = I.paper, ink = I.ink
    // White paper becomes the dark paper, black text the light ink; neither is pure black or white.
    check(near(I.apply(red: 1, green: 1, blue: 1, tint: 0), (paper.red, paper.green, paper.blue))
          && near(I.apply(red: 0, green: 0, blue: 0, tint: 0), (ink.red, ink.green, ink.blue)), "white → dark paper, black → light ink")
    check(paper.red > 0.1 && paper.red < 0.15 && ink.red < 0.95 && ink.red > 0.85, "the paper is dark grey, the ink not glaring white")
    // Mid grey stays mid; the hue of colours stays (red stays red, blue blue), their lightness turns.
    let grey = I.apply(red: 0.5, green: 0.5, blue: 0.5, tint: 0)
    check(abs(grey.red - (paper.red + ink.red) / 2) < 1e-9, "grey 50 % lies halfway")
    let red = I.apply(red: 1, green: 0, blue: 0, tint: 0)
    check(red.red > 0.85 && red.green < 0.15 && red.blue < 0.15, "pure red stays red: \(red)")
    let navy = I.apply(red: 0, green: 0, blue: 0.5, tint: 0)
    check(navy.blue > navy.red + 0.3 && navy.blue > 0.85 && navy.red > 0.4, "dark blue becomes light blue: \(navy)")
    let pale = I.apply(red: 1, green: 0.9, blue: 0.9, tint: 0)
    check(pale.red > pale.green && pale.red < 0.45, "a pale pink (a highlighted line) becomes a dark red tone: \(pale)")
    func hue(_ c: I.RGB) -> Double {
        let mx = max(c.red, c.green, c.blue), mn = min(c.red, c.green, c.blue)
        guard mx - mn > 1e-6 else { return -1 }
        var h: Double
        if mx == c.red { h = (c.green - c.blue) / (mx - mn) } else if mx == c.green { h = 2 + (c.blue - c.red) / (mx - mn) } else { h = 4 + (c.red - c.green) / (mx - mn) }
        h *= 60
        return h < 0 ? h + 360 : h
    }
    var worstHue = 0.0
    for (r, g, b) in [(0.8, 0.2, 0.1), (0.1, 0.6, 0.2), (0.2, 0.3, 0.9), (0.9, 0.8, 0.1), (0.5, 0.1, 0.6), (0.3, 0.7, 0.7)] {
        let a = hue((r, g, b)), o = hue(I.apply(red: r, green: g, blue: b, tint: 0))
        let d = abs(a - o)
        worstHue = max(worstHue, min(d, 360 - d))
    }
    check(worstHue < 12, "hues stay within a few degrees (worst \(worstHue)°)")
    // The paper tint warms both ends.
    let warm = I.ends(tint: 1)
    check(warm.paper.red > warm.paper.blue + 0.05 && warm.ink.red > warm.ink.blue + 0.1 && near(I.ends(tint: 0).paper, (paper.red, paper.green, paper.blue)),
          "the warm paper is a warm dark, the warm ink a warm light")
    check(I.isActive(setting: true, light: false) && !I.isActive(setting: true, light: true) && !I.isActive(setting: false, light: false),
          "only with the setting on and the iPad dark")
    check(I.setting(from: true) && !I.setting(from: 1) && !I.setting(from: "true") && !I.setting(from: nil), "stored: a real boolean only")

    // Bytes as the tiles have them (B, G, R, A), a padded row; and the photo left alone.
    let table = I.Table(tint: 0)
    var bgra: [UInt8] = [255, 255, 255, 255,   0, 0, 0, 255,   0, 0, 255, 255,   255, 255, 255, 255,   9, 9, 9, 9]
    bgra.withUnsafeMutableBytes {
        table.apply(to: $0.baseAddress!, width: 4, height: 1, bytesPerRow: 20, order: .bgra, keep: [I.PixelRect(x0: 3, y0: 0, x1: 4, y1: 1)])
    }
    check(Array(bgra[0..<4]) == [33, 31, 31, 255], "white → #1F1F21 in B, G, R order: \(Array(bgra[0..<4]))")
    check(Array(bgra[4..<8]) == [230, 230, 230, 255], "black → #E6E6E6")
    check(bgra[10] > 200 && bgra[8] < 60 && bgra[9] < 60, "red stays red: \(Array(bgra[8..<12]))")
    check(Array(bgra[12..<16]) == [255, 255, 255, 255] && Array(bgra[16..<20]) == [9, 9, 9, 9], "the kept photo pixel and the padding stay")
    // Premultiplied: half-transparent white becomes half-transparent paper.
    var half: [UInt8] = [128, 128, 128, 128]
    half.withUnsafeMutableBytes { table.apply(to: $0.baseAddress!, width: 1, height: 1, bytesPerRow: 4, order: .rgba) }
    check(half[3] == 128 && abs(Int(half[0]) - 16) <= 1, "premultiplied values scale with alpha: \(half)")
    // Bytes follow the rule within a step.
    var worst = 0.0
    let tinted = I.Table(tint: 0.6)
    for r in stride(from: 0, through: 255, by: 15) { for g in stride(from: 0, through: 255, by: 17) { for b in stride(from: 0, through: 255, by: 51) {
        var pixel: [UInt8] = [UInt8(r), UInt8(g), UInt8(b), 255]
        pixel.withUnsafeMutableBytes { tinted.apply(to: $0.baseAddress!, width: 1, height: 1, bytesPerRow: 4, order: .rgba) }
        let exact = I.apply(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, tint: 0.6)
        worst = max(worst, abs(Double(pixel[0]) - exact.red * 255), abs(Double(pixel[1]) - exact.green * 255), abs(Double(pixel[2]) - exact.blue * 255))
    } } }
    check(worst <= 1.0 + 1e-9, "bytes within rounding of the rule (worst \(worst))")

    // Rows less kept rectangles.
    let keep = [I.PixelRect(x0: 2, y0: 0, x1: 4, y1: 2), I.PixelRect(x0: 3, y0: 1, x1: 6, y1: 3)]
    check(I.spans(row: 0, width: 8, keep: keep) == [0..<2, 4..<8] && I.spans(row: 1, width: 8, keep: keep) == [0..<2, 6..<8]
          && I.spans(row: 5, width: 8, keep: keep) == [0..<8] && I.spans(row: 2, width: 6, keep: keep) == [0..<3],
          "a row is inverted around the photos")
    let rects = I.pixelRects([CGRect(x: 100, y: 50, width: 100, height: 100), CGRect(x: 900, y: 900, width: 10, height: 10)],
                             clip: CGRect(x: 0, y: 0, width: 512, height: 512), width: 1024, height: 1024)
    check(rects == [I.PixelRect(x0: 200, y0: 100, x1: 400, y1: 300)], "layer units to the tile's pixels, outside ones dropped: \(rects)")

    // Where images lie: the PDF matrix (y up) onto the displayed page (y down).
    let ctm = I.Matrix(a: 200, b: 0, c: 0, d: 100, tx: 50, ty: 600)
    let shown = I.displayedRect(ctm: ctm, display: .identity, height: 842)
    check(shown == CGRect(x: 50, y: 142, width: 200, height: 100), "an image at (50, 600) 200 × 100 lies 142 pt from the top: \(shown)")
    let scaled = I.Matrix(a: 2, b: 0, c: 0, d: 2, tx: 10, ty: 10).then(I.Matrix(a: 0.5, b: 0, c: 0, d: 0.5, tx: 0, ty: 0))
    check(scaled == I.Matrix(a: 1, b: 0, c: 0, d: 1, tx: 5, ty: 5), "matrices: the first, then the second")
    let rotated = I.Matrix(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0).unitSquareBounds
    check(rotated == CGRect(x: -1, y: 0, width: 1, height: 1), "a turned image: its bounds")
    // Photos kept, scans and specks not.
    let page = CGSize(width: 595, height: 842)
    check(I.keptPhotos([CGRect(x: 50, y: 100, width: 300, height: 200)], page: page) == [CGRect(x: 50, y: 100, width: 300, height: 200)],
          "a photo on the page stays")
    check(I.keptPhotos([CGRect(x: 0, y: 0, width: 595, height: 842)], page: page).isEmpty, "a scanned page is inverted as a whole")
    // Stickers: a scanned page laid in (whole sheet, or A4 within its 1 cm margin) goes dark with the sheet; a small one not.
    check(I.stickerIsPage(CGRect(x: 0, y: 0, width: 595, height: 842), sheet: page)
          && I.stickerIsPage(CGRect(x: 28.35, y: 28.35, width: 538.6, height: 785.2), sheet: page)
          && !I.stickerIsPage(CGRect(x: 100, y: 100, width: 200, height: 200), sheet: page)
          && !I.stickerIsPage(CGRect(x: 500, y: 700, width: 595, height: 842), sheet: page) && !I.stickerIsPage(.zero, sheet: .zero),
          "a sticker covering the sheet is a page (dark with it); small or mostly off the sheet: not")
    check(I.keptPhotos([CGRect(x: 0, y: 0, width: 595, height: 421), CGRect(x: 0, y: 421, width: 595, height: 421)], page: page).isEmpty,
          "a scan in strips too")
    check(I.keptPhotos([CGRect(x: 10, y: 10, width: 2, height: 300)], page: page).isEmpty, "a hairline image is a graphic")
    check(I.keptPhotos([CGRect(x: -100, y: 700, width: 300, height: 400)], page: page) == [CGRect(x: 0, y: 700, width: 200, height: 142)],
          "clipped to the page")
    check(I.keptPhotos(Array(repeating: CGRect(x: 1, y: 1, width: 10, height: 10), count: 401), page: page).isEmpty, "very many images: none kept")
    // Through the sheet's segments: room inserted pushes the lower part down.
    let segments: [ReaderSegment] = [.slice(top: 0, bottom: 300), .space(height: 100, fill: .white), .slice(top: 300, bottom: 842)]
    let photo = CGRect(x: 50, y: 250, width: 100, height: 100)
    let onSheet = I.sheetRects([photo], segments: segments)
    check(onSheet == [CGRect(x: 50, y: 250, width: 100, height: 50), CGRect(x: 50, y: 400, width: 100, height: 50)],
          "a photo cut by inserted room: both parts where the sheet shows them: \(onSheet)")
    let lower = I.sheetRects([photo], segments: [.slice(top: 300, bottom: 842)])
    check(lower == [CGRect(x: 50, y: 0, width: 100, height: 50)], "a part of a divided page shows its share")

    // The setting in the configuration file.
    check(!ConfigValues().darkPaper && !ConfigLogic.values(from: [:]).darkPaper, "off unless set")
    var values = ConfigValues()
    values.darkPaper = true
    let written = ConfigLogic.parse(ConfigLogic.encode(ConfigLogic.compose(raw: [:], values: values, updatedAt: Date(), appVersion: "test")) ?? Data()) ?? [:]
    check((written["settings"] as? [String: Any])?["dark_paper"] as? Bool == true && ConfigLogic.values(from: written).darkPaper,
          "written as settings.dark_paper and read back")
    check(!ConfigLogic.values(from: ConfigLogic.parse(Data(#"{"settings":{"dark_paper":1}}"#.utf8)) ?? [:]).darkPaper, "only a real boolean")

    // How fast: one 1024 × 1024 px tile with a photo.
    let width = 1024, height = 1024
    var big = [UInt8](repeating: 255, count: width * height * 4)
    let started = Date()
    big.withUnsafeMutableBytes {
        table.apply(to: $0.baseAddress!, width: width, height: height, bytesPerRow: width * 4, order: .bgra,
                    keep: [I.PixelRect(x0: 100, y0: 100, x1: 400, y1: 300)])
    }
    print("   dark paper: 1024 × 1024 px in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
    check(big[0] == 33 && big[(150 * width + 150) * 4] == 255, "the tile is dark, its photo not")
}

// MARK: Book view
@MainActor
func phaseBookView() async throws {
    typealias B = ReaderBook
    typealias M = ReaderViewMode
    // Which view a document opens in.
    check(M.mode(from: nil) == .scroll && M.mode(from: "book") == .book && M.mode(from: "pages") == .scroll && M.mode(from: 1) == .scroll,
          "the standard: scrolling unless \"book\"")
    check(M.resolve(document: "a", choices: nil, standard: nil) == .scroll && M.resolve(document: "a", choices: nil, standard: "book") == .book
          && M.resolve(document: "a", choices: ["a": "scroll"], standard: "book") == .scroll
          && M.resolve(document: "b", choices: ["a": "scroll"], standard: "book") == .book
          && M.resolve(document: "a", choices: ["a": "nonsense"], standard: "book") == .book, "a document's own choice wins")
    var choices: [String: String] = [:]
    for index in 0..<(M.rememberedLimit + 40) {
        choices = M.remembering(index % 2 == 0 ? .book : .scroll, for: "doc\(index)", in: choices, standard: "scroll")
    }
    check(choices.count <= M.rememberedLimit && choices["doc\(M.rememberedLimit + 39)"] == "scroll", "bounded, the newest kept: \(choices.count)")
    check(M.remembering(.book, for: "x", in: ["y": "scroll", "z": 3], standard: nil) == ["x": "book", "y": "scroll"], "junk dropped")

    // The sheet fits: portrait iPad (834 × 1194), A4 sheet (1000 × 1414 layout units).
    let portrait = B.Viewport(size: CGSize(width: 834, height: 1194), top: 64, bottom: 16, side: 12)
    let sheet = CGRect(x: 0, y: 1414 + 24, width: 1000, height: 1414)
    let fit = B.fitZoom(sheet: sheet.size, viewport: portrait)
    check(abs(fit - min(810.0 / 1000, 1114.0 / 1414)) < 1e-9, "fitted by the height that is left: \(fit)")
    let landscape = B.Viewport(size: CGSize(width: 1194, height: 834), top: 64, bottom: 16, side: 12)
    let wide = B.fitZoom(sheet: sheet.size, viewport: landscape)
    check(abs(wide - 754.0 / 1414) < 1e-9 && wide * 1000 < 1194, "landscape: one sheet by the height")
    let content = CGSize(width: 1000, height: 1414 * 3 + 48)
    let insets = B.insets(sheet: sheet, contentWidth: content.width, contentHeight: content.height, zoom: fit, viewport: portrait)
    // Fitted: one resting offset, the sheet in the middle of the room.
    let low = -insets.top, high = content.height * fit + insets.bottom - portrait.size.height
    check(abs(low - high) < 1e-6, "fitted: the scroll range is a single point")
    let rect = B.screenRect(sheet: sheet, zoom: fit, offset: CGPoint(x: -insets.left, y: low))
    check(abs(rect.minY - (64 + (1114 - 1414 * fit) / 2)) < 1e-6 && abs(rect.midX - 417) < 1e-6, "in the middle: \(rect)")
    // Zoomed in: from the sheet's top edge to its bottom edge, no further.
    let zoom = fit * 2
    let zoomed = B.insets(sheet: sheet, contentWidth: content.width, contentHeight: content.height, zoom: zoom, viewport: portrait)
    let top = B.screenRect(sheet: sheet, zoom: zoom, offset: CGPoint(x: -zoomed.left, y: -zoomed.top))
    let bottomY = content.height * zoom + zoomed.bottom - portrait.size.height
    let bottom = B.screenRect(sheet: sheet, zoom: zoom, offset: CGPoint(x: -zoomed.left, y: bottomY))
    check(abs(top.minY - 64) < 1e-6 && abs(bottom.maxY - (1194 - 16)) < 1e-6, "zoomed in: edge to edge of the sheet")
    let rightX = content.width * zoom + zoomed.right - portrait.size.width
    let right = B.screenRect(sheet: sheet, zoom: zoom, offset: CGPoint(x: rightX, y: -zoomed.top))
    check(abs(top.minX - 12) < 1e-6 && abs(right.maxX - (834 - 12)) < 1e-6, "and sideways")
    check(!B.isZoomedIn(zoom: fit * 1.01, fit: fit) && B.isZoomedIn(zoom: fit * 1.1, fit: fit), "a hair above the fit still turns")

    // Turning.
    check(B.target(from: 0, direction: 1, count: 3) == 1 && B.target(from: 2, direction: 1, count: 3) == nil
          && B.target(from: 0, direction: -1, count: 3) == nil && B.target(from: 2, direction: -1, count: 3) == 1, "the ends do not turn")
    check(B.direction(translationX: -40, velocityX: 0) == 1 && B.direction(translationX: 40, velocityX: 0) == -1
          && B.direction(translationX: 0, velocityX: -300) == 1, "to the left goes forward")
    check(B.beginsTurn(velocity: CGPoint(x: -500, y: 80), translation: CGPoint(x: -20, y: 3))
          && !B.beginsTurn(velocity: CGPoint(x: 50, y: 600), translation: CGPoint(x: 4, y: 30)), "sideways turns, up and down does not")
    check(B.edgeDirection(x: 30, width: 834) == -1 && B.edgeDirection(x: 800, width: 834) == 1 && B.edgeDirection(x: 417, width: 834) == nil,
          "a tap at the edge turns, in the middle not")

    // Double page: held across with two sheets or more; upright or a single sheet, one page.
    check(B.showsSpread(viewSize: CGSize(width: 1194, height: 834), count: 2) && !B.showsSpread(viewSize: CGSize(width: 834, height: 1194), count: 9)
          && !B.showsSpread(viewSize: CGSize(width: 1194, height: 834), count: 1) && !B.showsSpread(viewSize: CGSize(width: 600, height: 600), count: 5),
          "landscape: two pages, portrait: one")
    // Pairing: the first sheet alone on the right (a cover), then (1, 2), (3, 4) …; every sheet in exactly one spread.
    typealias S = B.Spread
    check(B.spread(of: 0, count: 5) == S(left: nil, right: 0) && B.spread(of: 1, count: 5) == S(left: 1, right: 2)
          && B.spread(of: 2, count: 5) == S(left: 1, right: 2) && B.spread(of: 4, count: 5) == S(left: 3, right: 4)
          && B.spread(of: 3, count: 4) == S(left: 3, right: nil) && B.spread(of: 9, count: 4) == S(left: 3, right: nil)
          && B.spread(of: -2, count: 4) == S(left: nil, right: 0), "cover on the right, then pairs; out of range clamped")
    for count in 1...9 {
        var seen: [Int] = []
        var spread: S? = B.spread(of: 0, count: count)
        var steps = 0
        while let current = spread, steps < 20 {
            seen += current.sheets
            check(current.sheets.allSatisfy { B.spread(of: $0, count: count) == current }, "sheet → its spread, \(count) sheets")
            spread = B.target(of: .spread(current), direction: 1, count: count).flatMap { arrangement -> S? in
                if case let .spread(next) = arrangement { return next }
                return nil
            }
            steps += 1
        }
        check(seen == Array(0..<count), "\(count) sheets: every sheet once, in order: \(seen)")
    }
    // Turning a spread: forward to the next pair, back to the one before; the ends do not turn.
    check(B.target(of: .spread(S(left: nil, right: 0)), direction: 1, count: 5) == .spread(S(left: 1, right: 2))
          && B.target(of: .spread(S(left: 1, right: 2)), direction: -1, count: 5) == .spread(S(left: nil, right: 0))
          && B.target(of: .spread(S(left: nil, right: 0)), direction: -1, count: 5) == nil
          && B.target(of: .spread(S(left: 3, right: 4)), direction: 1, count: 5) == nil
          && B.target(of: .spread(S(left: 3, right: nil)), direction: 1, count: 4) == nil, "spread turns and their ends")
    check(B.target(of: .single(1), direction: 1, count: 3) == .single(2) && B.target(of: .single(2), direction: 1, count: 3) == nil,
          "one page as before")
    check(B.activeSheet(of: .spread(S(left: 3, right: 4)), direction: 1) == 3 && B.activeSheet(of: .spread(S(left: 1, right: 2)), direction: -1) == 2
          && B.activeSheet(of: .spread(S(left: nil, right: 0)), direction: -1) == 0 && B.activeSheet(of: .spread(S(left: 3, right: nil)), direction: 1) == 3,
          "after a turn the pen goes to the page next to the turned one")
    check(B.arrangement(sheet: 2, count: 5, spread: true) == .spread(S(left: 1, right: 2)) && B.arrangement(sheet: 2, count: 5, spread: false) == .single(2)
          && B.arrangement(sheet: 0, count: 1, spread: true) == .single(0), "the arrangement for a sheet")
    // The page turner's faces: blank, sheet 0 | sheet 1, sheet 2 | … ; even left, odd right; an even count of faces.
    for count in 1...8 {
        let faces = B.faceCount(sheets: count)
        check(faces % 2 == 0 && faces >= count + 1 && faces <= count + 2, "\(count) sheets: \(faces) faces")
        let sheets = (0..<faces).compactMap { B.sheet(ofFace: $0, count: count) }
        check(sheets == Array(0..<count), "\(count) sheets: every sheet on one face")
        for sheet in 0..<count {
            let spread = B.spread(of: sheet, count: count)
            let face = B.faces(of: spread)
            check(face.left % 2 == 0 && face.right == face.left + 1 && face.right < faces
                  && B.sheet(ofFace: face.left, count: count) == spread.left && B.sheet(ofFace: face.right, count: count) == spread.right
                  && B.spread(ofFace: face.left, count: count) == spread && B.spread(ofFace: face.right, count: count) == spread,
                  "\(count) sheets, sheet \(sheet): faces \(face)")
        }
    }

    // A spread's frames: the other page beside the active one, centred on one line; an empty page as big as the sheet.
    let shown = CGRect(x: 0, y: 1438, width: 1000, height: 1414)
    let onLeft = B.spreadFrames(active: shown, other: CGSize(width: 1000, height: 707), activeOnLeft: true)
    check(onLeft.slot == CGRect(x: 1000 + B.spreadGap, y: 1438 + 353.5, width: 1000, height: 707)
          && onLeft.union == CGRect(x: 0, y: 1438, width: 2000 + B.spreadGap, height: 1414), "the other page on the right: \(onLeft.slot)")
    let cover = B.spreadFrames(active: CGRect(x: 0, y: 0, width: 1000, height: 1414), other: nil, activeOnLeft: false)
    check(cover.slot == CGRect(x: -1000 - B.spreadGap, y: 0, width: 1000, height: 1414) && abs(cover.union.midX - (-B.spreadGap / 2)) < 1e-9,
          "the cover on the right half, an empty slot on its left")
    // Fitted across, the spread rests in the middle with the gap at the screen's middle; insets hold it there.
    let across = B.Viewport(size: CGSize(width: 1194, height: 834), top: 64, bottom: 16, side: 12)
    let spreadFit = B.fitZoom(sheet: onLeft.union.size, viewport: across)
    let resting = B.restingRects([onLeft.active, onLeft.slot], shown: onLeft.union, viewport: across)
    check(abs(resting.zoom - spreadFit) < 1e-12 && abs((resting.rects[0].maxX + resting.rects[1].minX) / 2 - 597) < 1e-6
          && abs(resting.rects[0].midY - resting.rects[1].midY) < 1e-6 && resting.rects[0].minX >= 12 - 1e-9 && resting.rects[1].maxX <= 1194 - 12 + 1e-9,
          "two pages in the middle, the gap at the middle: \(resting.rects)")
    let spreadInsets = B.insets(sheet: onLeft.union, contentWidth: 1000, contentHeight: content.height, zoom: spreadFit, viewport: across)
    let restingOffset = CGPoint(x: -spreadInsets.left, y: -spreadInsets.top)
    let highX = 1000 * spreadFit + spreadInsets.right - across.size.width, highY = content.height * spreadFit + spreadInsets.bottom - across.size.height
    check(abs(highX - restingOffset.x) < 1e-6 && abs(highY - restingOffset.y) < 1e-6, "fitted: the spread does not move")
    let live = B.screenRect(sheet: onLeft.active, zoom: spreadFit, offset: restingOffset)
    let liveSlot = B.screenRect(sheet: onLeft.slot, zoom: spreadFit, offset: restingOffset)
    check(abs(live.minX - resting.rects[0].minX) < 1e-6 && abs(live.minY - resting.rects[0].minY) < 1e-6
          && abs(liveSlot.minX - resting.rects[1].minX) < 1e-6 && abs(liveSlot.minY - resting.rects[1].minY) < 1e-6,
          "the pictures of a turn lie exactly where the sheets rest")
    // The pages meet at the spine: no gap, square corners there, round outer ones; a page alone stays round.
    check(B.spreadGap == 0 && abs(resting.rects[0].maxX - resting.rects[1].minX) < 1e-9, "the two pages touch at the spine")
    check(B.spineEdge(of: 1, in: .spread(S(left: 1, right: 2))) == .right && B.spineEdge(of: 2, in: .spread(S(left: 1, right: 2))) == .left
          && B.spineEdge(of: 0, in: .spread(S(left: nil, right: 0))) == .none && B.spineEdge(of: 3, in: .spread(S(left: 3, right: nil))) == .none
          && B.spineEdge(of: 5, in: .spread(S(left: 1, right: 2))) == .none && B.spineEdge(of: 1, in: .single(1)) == .none,
          "square corners only where two pages meet")
    // One page: every sheet a front and a back (the back tinted like the paper, not UIKit's white wash).
    check(B.singleFaceCount(sheets: 3) == 6 && B.singleFace(sheet: 2, back: true) == 5 && B.sheet(ofSingleFace: 5, count: 3)! == (2, true)
          && B.sheet(ofSingleFace: 4, count: 3)! == (2, false) && B.sheet(ofSingleFace: 6, count: 3) == nil && B.sheet(ofSingleFace: -1, count: 3) == nil,
          "fronts and backs in one-page view")
    for count in 1...5 {
        let fronts = (0..<B.singleFaceCount(sheets: count)).compactMap { B.sheet(ofSingleFace: $0, count: count) }.filter { !$0.back }.map(\.sheet)
        check(fronts == Array(0..<count), "\(count) sheets: every sheet one front, in order")
    }
    check(B.backRect(CGRect(x: 10, y: 5, width: 100, height: 200), pageWidth: 130) == CGRect(x: 20, y: 5, width: 100, height: 200)
          && B.backRect(CGRect(x: 0, y: 0, width: 80, height: 90), pageWidth: 80) == CGRect(x: 0, y: 0, width: 80, height: 90),
          "the back mirrored across the page")
    // One page: the resting place is the one the insets hold.
    let single = B.restingRects([sheet], shown: sheet, viewport: portrait)
    check(abs(single.rects[0].minY - rect.minY) < 1e-6 && abs(single.rects[0].minX - rect.minX) < 1e-6 && abs(single.zoom - fit) < 1e-12,
          "one page rests where the insets hold it")
    // The other page takes the pen: its sheet goes where its slot was; nothing moves on screen, the old one becomes the slot.
    let otherFrame = CGRect(x: 0, y: 1438 + 1414 + 24, width: 1000, height: 707)
    for zoom in [spreadFit, spreadFit * 2.5] {
        let offset = CGPoint(x: -spreadInsets.left + 37, y: -spreadInsets.top + 12)
        let before = (B.screenRect(sheet: onLeft.active, zoom: zoom, offset: offset), B.screenRect(sheet: onLeft.slot, zoom: zoom, offset: offset))
        let swapped = B.swappedOffset(offset, slot: onLeft.slot, frame: otherFrame, zoom: zoom)
        let after = B.spreadFrames(active: otherFrame, other: onLeft.active.size, activeOnLeft: false)
        let now = (B.screenRect(sheet: after.active, zoom: zoom, offset: swapped), B.screenRect(sheet: after.slot, zoom: zoom, offset: swapped))
        func same(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 1e-6 && abs(a.minY - b.minY) < 1e-6 && abs(a.width - b.width) < 1e-6 && abs(a.height - b.height) < 1e-6
        }
        check(same(now.0, before.1) && same(now.1, before.0), "swapping pages keeps both on screen (zoom \(zoom))")
        // And the scroll range moves along with it.
        let a = B.insets(sheet: onLeft.union, contentWidth: 1000, contentHeight: content.height, zoom: zoom, viewport: across)
        let b = B.insets(sheet: after.union, contentWidth: 1000, contentHeight: content.height, zoom: zoom, viewport: across)
        check(abs((-b.left) - (-a.left + (otherFrame.minX - onLeft.slot.minX) * zoom)) < 1e-6
              && abs((-b.top) - (-a.top + (otherFrame.minY - onLeft.slot.minY) * zoom)) < 1e-6, "the scroll range moves with it")
    }

    // The course of turns: one turn, then a fast chain, then the ends.
    typealias F = B.TurnFlow
    var flow = F()
    check(flow.dragBegan() == [.showPictures] && flow.phase == .turning && !flow.mayReseed, "a drag shows the pictures, the turner is held")
    check(flow.transitionBegan() == [] && flow.dragEnded() == [] && flow.phase == .turning, "let go while the page still turns: up")
    check(flow.transitionFinished(moved: true) == [.moveCanvas, .waitForCanvas] && flow.phase == .settling && flow.mayReseed,
          "the turn ends: the canvas follows, then waits to be drawn")
    let first = flow.settlement
    check(flow.canvasDrawn(settlement: first) == [.hidePictures(animated: true)] && flow.phase == .idle, "drawn: the pictures go")
    // Chained as fast as the finger goes: the next drag begins while the page before still settles, or even before the
    // page turner told its end; the pictures never go in between and the canvas follows every turn that led somewhere.
    var chain = F()
    var effects: [F.Effect] = []
    effects += chain.dragBegan() + chain.transitionBegan() + chain.dragEnded()
    effects += chain.dragBegan()                        // the second drag before the first turn ended
    effects += chain.transitionFinished(moved: true)    // the first turn ends under the second drag
    check(effects == [.showPictures, .moveCanvas] && chain.phase == .turning, "a turn ending under the next drag: canvas moves, pictures stay")
    effects = chain.transitionBegan() + chain.dragEnded() + chain.transitionFinished(moved: true)
    check(effects == [.moveCanvas, .waitForCanvas] && chain.phase == .settling, "the last turn settles")
    let stale = chain.settlement
    check(chain.touchBegan(writes: false) == [] && chain.phase == .settling, "a finger that may turn leaves the pictures up")
    effects = chain.dragBegan()                         // a third drag while the second still settles
    check(effects == [.showPictures] && chain.phase == .turning && chain.canvasDrawn(settlement: stale) == [],
          "a drag while settling: the wait before is moot, the pictures stay")
    effects = chain.transitionBegan() + chain.dragEnded() + chain.transitionFinished(moved: false)
    check(effects == [.waitForCanvas] && chain.phase == .settling, "let go too early: the page falls back, nothing moves")
    check(chain.touchBegan(writes: true) == [.hidePictures(animated: false)] && chain.phase == .idle && chain.mayReseed,
          "the Pencil while settling: the canvas is seen at once")
    var end = F()
    check(end.dragBegan() == [.showPictures] && end.dragEnded() == [.waitForCanvas], "a drag at the end of the book turns nothing and settles")
    var dropped = F()
    _ = dropped.dragBegan() + dropped.transitionBegan()
    check(dropped.reset() == [.hidePictures(animated: false)] && dropped.phase == .idle && dropped.mayReseed
          && dropped.transitionFinished(moved: true) == [], "dropped (rotation): a late end changes nothing")
    var programmatic = F()
    check(programmatic.transitionBegan() == [.showPictures] && programmatic.transitionFinished(moved: true) == [.moveCanvas, .waitForCanvas],
          "a tap at the edge: one turn of the turner's own")

    // The action and the setting.
    let standard = ReaderBarArrangement.standard
    check(standard.more.contains(.viewMode) && !standard.bar.contains(.viewMode) && ReaderAction.viewMode.group == .switches
          && standard.normalized() == standard, "\"Ansicht\" lies in the menu by default")
    check(ConfigValues().readerView == "scroll", "scrolling is the standard")
    var values = ConfigValues()
    values.readerView = "book"
    let written = ConfigLogic.parse(ConfigLogic.encode(ConfigLogic.compose(raw: [:], values: values, updatedAt: Date(), appVersion: "test")) ?? Data()) ?? [:]
    check((written["settings"] as? [String: Any])?["reader_view"] as? String == "book" && ConfigLogic.values(from: written).readerView == "book",
          "written as settings.reader_view and read back")
    check(ConfigLogic.values(from: ConfigLogic.parse(Data(#"{"settings":{"reader_view":"spiral"}}"#.utf8)) ?? [:]).readerView == "scroll",
          "an unknown view: scrolling")
}

// MARK: Large documents
@MainActor
func phaseLargeDocs() async throws {
    // 1000 sheets of A4, 20 000 strokes: the index gives every sheet the same strokes, in order, as a pass per sheet.
    var frames: [CGRect] = []
    var top: CGFloat = 0
    for index in 0..<1000 {
        let height: CGFloat = index % 7 == 3 ? 707 : 1414
        frames.append(CGRect(x: 0, y: top, width: 1000, height: height))
        top += height + 24
    }
    var generator = SystemRandomNumberGenerator()
    var bounds: [CGRect] = []
    for _ in 0..<20_000 {
        let y = CGFloat.random(in: -50..<(top + 50), using: &generator)
        let x = CGFloat.random(in: -20..<1000, using: &generator)
        let h = CGFloat.random(in: 1..<(Bool.random(using: &generator) ? 40 : 600), using: &generator)
        bounds.append(CGRect(x: x, y: y, width: CGFloat.random(in: 1..<300, using: &generator), height: h))
    }
    bounds.append(.null)
    let started = Date()
    let buckets = ReaderInkBuckets.build(bounds: bounds, frames: frames)
    let built = Date().timeIntervalSince(started)
    var same = buckets.count == frames.count
    for (index, frame) in frames.enumerated() where same {
        let brute = bounds.indices.filter { !bounds[$0].isNull && bounds[$0].intersects(frame) }
        same = brute == buckets[index]
        if !same { print("   sheet \(index): \(buckets[index].count) vs \(brute.count)") }
    }
    check(same, "the index matches a pass per sheet for every sheet")
    print("   ink index: 20 000 strokes on 1000 sheets in \(Int(built * 1000)) ms")
    check(ReaderInkBuckets.build(bounds: bounds, frames: []).isEmpty && ReaderInkBuckets.build(bounds: [], frames: frames).allSatisfy(\.isEmpty),
          "empty documents and empty ink")

    // Writes: one waiting when a newer one is asked for is skipped; the newest never.
    var tickets = ReaderWriteTickets()
    let first = tickets.issue(), second = tickets.issue()
    check(tickets.isSuperseded(first) && !tickets.isSuperseded(second), "an older waiting write is superseded")
    let third = tickets.issue()
    check(tickets.isSuperseded(second) && !tickets.isSuperseded(third), "and so on")

    // Thumbnails: bounded by bytes.
    check(ReaderThumbnailCost.bytes(width: 200, height: 283, scale: 2) == 400 * 566 * 4 && ReaderThumbnailCost.limit >= 50 * 400 * 566 * 4,
          "a thumbnail's cost, and room for a screenful of them")
    check(ReaderThumbnailCost.bytes(width: .infinity, height: 10, scale: 2) > 0, "nonsense sizes stay bounded")
}

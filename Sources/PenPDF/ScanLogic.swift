import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

//  Scanning and photos as pages (ScanViews.swift, ScanImaging.swift): the part without UIKit, so the tests run it on
//  Linux. The pages of a session and what is chosen for them, the sizes of pictures and PDF pages, and the document
//  filters on a grey picture: the paper evened out (shadows and the grey of the paper divided away), "Graustufen
//  (aufgehellt)" and black and white with a threshold found from the evened-out picture. A dark board with light
//  writing is turned round first, so it comes out dark on white like a page.

// MARK: - Pages

enum ScanMode: String, Codable, CaseIterable, Sendable {
    case color
    case gray
    /// Grey with the paper evened out to white and the writing darkened.
    case grayLight
    case blackWhite

    var title: String {
        switch self {
        case .color: return tr("Farbe")
        case .gray: return tr("Graustufen")
        case .grayLight: return tr("Graustufen (aufgehellt)")
        case .blackWhite: return tr("Schwarz-Weiß")
        }
    }

    var short: String {
        switch self {
        case .color: return tr("Farbe")
        case .gray: return tr("Grau")
        case .grayLight: return tr("Hell")
        case .blackWhite: return "S/W"
        }
    }

    var symbol: String {
        switch self {
        case .color: return "paintpalette"
        case .gray: return "circle.lefthalf.filled"
        case .grayLight: return "sun.max"
        case .blackWhite: return "doc.plaintext"
        }
    }
}

/// How a picture sits on its PDF page.
enum ScanPageFormat: String, Codable, CaseIterable, Sendable {
    /// The page has the picture's proportions; the picture fills it.
    case image
    /// A4 (upright or across, as the picture), the picture fitted in with a margin.
    case a4

    var title: String {
        switch self {
        case .image: return tr("Seite wie das Bild")
        case .a4: return tr("A4 mit Rand")
        }
    }
}

/// Where a page set anew by the AI goes.
enum RewritePlacement: String, Codable, CaseIterable, Sendable {
    /// After the photo: nothing is lost.
    case after
    case replace

    var title: String {
        switch self {
        case .after: return tr("Als Seite dahinter")
        case .replace: return tr("Statt des Fotos")
        }
    }
}

/// Four corners of a document in a picture, as Vision gives them: shares of the width and height, y up.
struct ScanQuad: Codable, Equatable, Sendable {
    var topLeft: [Double]
    var topRight: [Double]
    var bottomRight: [Double]
    var bottomLeft: [Double]

    var isValid: Bool {
        [topLeft, topRight, bottomRight, bottomLeft].allSatisfy { $0.count == 2 && $0.allSatisfy { $0.isFinite && $0 >= -0.01 && $0 <= 1.01 } }
    }

    /// Share of the picture's area inside (shoelace).
    var area: Double {
        guard isValid else { return 0 }
        let points = [topLeft, topRight, bottomRight, bottomLeft]
        var sum = 0.0
        for index in 0..<4 {
            let a = points[index], b = points[(index + 1) % 4]
            sum += a[0] * b[1] - b[0] * a[1]
        }
        return abs(sum) / 2
    }
}

/// A page of a scan session: its picture on disk (never all of them in memory), what is chosen for it, and the page
/// the AI set anew from it.
struct ScanPage: Codable, Equatable, Identifiable, Sendable {
    enum Source: String, Codable, Sendable {
        /// From the document camera: already cut out and straightened.
        case camera
        case photo
    }

    var id: String = UUID().uuidString
    /// The picture (JPEG, longest edge at most ScanGeometry.maxLongEdge) in the session's folder.
    var file: String
    var source: Source
    var pixelWidth: Int
    var pixelHeight: Int
    /// Quarter turns clockwise.
    var turns: Int = 0
    var mode: ScanMode = .color
    /// The document found in a photo (ScanImaging.detectDocument), used while "Dokument zuschneiden" is on.
    var quad: ScanQuad?
    /// Set anew by the AI (RewriteFormat); nil: not (yet).
    var rewrite: [RewriteBlock]?

    /// The picture's size after the turns (before cutting out).
    var turnedSize: (width: Int, height: Int) {
        turns % 2 == 0 ? (pixelWidth, pixelHeight) : (pixelHeight, pixelWidth)
    }
}

enum ScanPageList {
    /// `id` moved to the place of `target` (before it when it lay after, after it when it lay before), as dragging one
    /// cell onto another does. Unchanged for unknown ids.
    static func moving(_ pages: [ScanPage], _ id: String, onto target: String) -> [ScanPage] {
        guard id != target, let from = pages.firstIndex(where: { $0.id == id }),
              let to = pages.firstIndex(where: { $0.id == target }) else { return pages }
        var pages = pages
        let page = pages.remove(at: from)
        pages.insert(page, at: to)
        return pages
    }

    /// One step earlier (-1) or later (+1).
    static func shifting(_ pages: [ScanPage], _ id: String, by step: Int) -> [ScanPage] {
        guard let from = pages.firstIndex(where: { $0.id == id }) else { return pages }
        let to = min(max(from + step, 0), pages.count - 1)
        guard to != from else { return pages }
        var pages = pages
        pages.swapAt(from, to)
        return pages
    }

    enum Output: Equatable, Sendable {
        /// The picture of page `index`.
        case picture(Int)
        /// The page set anew from page `index` (one or more PDF pages).
        case rewrite(Int)
    }

    /// What goes into the document, in order: each picture, and where it was set anew that page after it or instead.
    static func outputs(_ pages: [ScanPage], placement: RewritePlacement) -> [Output] {
        pages.indices.flatMap { index -> [Output] in
            guard let blocks = pages[index].rewrite, !blocks.isEmpty else { return [.picture(index)] }
            return placement == .replace ? [.rewrite(index)] : [.picture(index), .rewrite(index)]
        }
    }
}

// MARK: - Sizes

enum ScanGeometry {
    /// Longest edge of a picture kept, and of one put into a PDF (about 290 dpi on A4).
    static let maxLongEdge = 2400
    /// Longest edge of a picture laid into an open document (a PNG on a sheet; about 190 dpi on A4). Small enough that a
    /// grey page stays well below 1.5 MB: every sheet travels inside the copy with notes (ReaderStickerFiles.payload).
    static let insertLongEdge = 1600
    /// The same for a colour page, whose PNG is about three times the bytes of a grey one.
    static let insertColorLongEdge = 1400

    /// The longest edge of a sheet laid into an open document in `mode`.
    static func insertLongEdge(for mode: ScanMode) -> Int { mode == .color ? insertColorLongEdge : insertLongEdge }

    /// Longest edge of a picture laid onto the sheet one is on ("Auf dieses Blatt"): it covers part of a sheet, so
    /// less than a whole page needs (colour about 1.5 MB as PNG at most, grey and black and white far less).
    static func onSheetLongEdge(for mode: ScanMode) -> Int { mode == .color ? 1200 : 1400 }

    /// The share of the visible part of the sheet a picture laid onto it fits into.
    static let onSheetShare: CGFloat = 0.6

    /// Where the `index`-th picture of `pixels` (its proportions) lies when laid onto the sheet: fitted into
    /// `onSheetShare` of `visible` (the part of the sheet on screen, points), centred, each further one a little lower
    /// and to the right so none hides another completely.
    static func onSheetRect(pixels: CGSize, visible: CGRect, index: Int = 0) -> CGRect {
        guard pixels.width > 0, pixels.height > 0, visible.width > 0, visible.height > 0 else { return .zero }
        let room = CGSize(width: visible.width * onSheetShare, height: visible.height * onSheetShare)
        let factor = min(room.width / pixels.width, room.height / pixels.height)
        let size = CGSize(width: pixels.width * factor, height: pixels.height * factor)
        let step = min(visible.width, visible.height) * 0.04 * CGFloat(index % 6)
        return CGRect(x: visible.midX - size.width / 2 + step, y: visible.midY - size.height / 2 + step, width: size.width, height: size.height)
    }
    /// Longest edge of the previews in the grid.
    static let previewEdge = 360
    static let a4 = CGSize(width: 595.28, height: 841.89)
    /// The margin around a picture on an A4 page (1 cm).
    static let margin: CGFloat = 28.35
    /// A sheet in the reader is at most this many widths tall with its picture covering it (ReaderStickerGeometry).
    static let maxSheetAspect: CGFloat = 2

    /// `width`×`height` brought down to `longEdge` at most, proportions kept, never enlarged; at least 1×1.
    static func scaled(width: Int, height: Int, longEdge: Int) -> (width: Int, height: Int) {
        let long = max(width, height)
        guard long > longEdge, long > 0 else { return (max(width, 1), max(height, 1)) }
        let factor = Double(longEdge) / Double(long)
        return (max(1, Int((Double(width) * factor).rounded())), max(1, Int((Double(height) * factor).rounded())))
    }

    /// The PDF page (points) for a picture of `width`×`height` pixels and where the picture lies on it (y down). With
    /// `.image` the long side is that of A4; a picture more than `maxAspect` times as long as wide goes onto A4 instead.
    static func page(width: Int, height: Int, format: ScanPageFormat, maxAspect: CGFloat = 4) -> (page: CGSize, image: CGRect) {
        let w = CGFloat(max(width, 1)), h = CGFloat(max(height, 1))
        let aspect = max(w, h) / min(w, h)
        if format == .image, aspect <= maxAspect {
            let factor = a4.height / max(w, h)
            let size = CGSize(width: (w * factor * 100).rounded() / 100, height: (h * factor * 100).rounded() / 100)
            return (size, CGRect(origin: .zero, size: size))
        }
        let page = w > h ? CGSize(width: a4.height, height: a4.width) : a4
        let room = CGSize(width: page.width - 2 * margin, height: page.height - 2 * margin)
        let factor = min(room.width / w, room.height / h)
        let size = CGSize(width: w * factor, height: h * factor)
        return (page, CGRect(x: (page.width - size.width) / 2, y: (page.height - size.height) / 2, width: size.width, height: size.height))
    }
}

// MARK: - Filters

/// A grey picture, 8 bits, row after row, 0 black.
struct ScanGray: Equatable, Sendable {
    var width: Int
    var height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    init(width: Int, height: Int, fill: UInt8) {
        self.init(width: width, height: height, pixels: [UInt8](repeating: fill, count: max(0, width * height)))
    }

    subscript(x: Int, y: Int) -> UInt8 {
        get { pixels[y * width + x] }
        set { pixels[y * width + x] = newValue }
    }

    /// The mean of a rectangle (pixels), 0 when it is empty.
    func mean(x: Int, y: Int, width w: Int, height h: Int) -> Double {
        let x0 = max(0, x), y0 = max(0, y), x1 = min(width, x + w), y1 = min(height, y + h)
        guard x1 > x0, y1 > y0 else { return 0 }
        var sum = 0
        for row in y0..<y1 { for column in x0..<x1 { sum += Int(pixels[row * width + column]) } }
        return Double(sum) / Double((x1 - x0) * (y1 - y0))
    }

    /// Share of pixels in a rectangle that are below `level`.
    func share(below level: UInt8, x: Int, y: Int, width w: Int, height h: Int) -> Double {
        let x0 = max(0, x), y0 = max(0, y), x1 = min(width, x + w), y1 = min(height, y + h)
        guard x1 > x0, y1 > y0 else { return 0 }
        var count = 0
        for row in y0..<y1 { for column in x0..<x1 where pixels[row * width + column] < level { count += 1 } }
        return Double(count) / Double((x1 - x0) * (y1 - y0))
    }

    /// Of the pixels in a rectangle that are darker than `maskLevel` in `mask` (the writing of the original, same size),
    /// the share that is below `level` here, and how many such pixels there were. Gaps between words never count.
    func share(below level: UInt8, x: Int, y: Int, width w: Int, height h: Int, where mask: ScanGray, below maskLevel: UInt8) -> (share: Double, pixels: Int) {
        guard mask.width == width, mask.height == height else { return (0, 0) }
        let x0 = max(0, x), y0 = max(0, y), x1 = min(width, x + w), y1 = min(height, y + h)
        guard x1 > x0, y1 > y0 else { return (0, 0) }
        var inked = 0, kept = 0
        for row in y0..<y1 {
            for column in x0..<x1 where mask.pixels[row * width + column] < maskLevel {
                inked += 1
                if pixels[row * width + column] < level { kept += 1 }
            }
        }
        return (inked > 0 ? Double(kept) / Double(inked) : 0, inked)
    }
}

enum ScanFilter {
    /// The side of a cell the paper's brightness is estimated in (pixels).
    static let cell = 8
    /// Below this median of the paper estimate the picture is a dark board: it is turned round.
    static let darkBoard: Float = 95
    /// Thresholds black and white keeps between (on the evened-out picture, paper ≈ 255): anything clearly darker than
    /// the paper around it is writing, faint pencil too.
    static let thresholdRange = 210...224

    /// The paper's brightness per cell: the brightest of each cell (thin writing drops out), then a closing over a few
    /// cells (thicker writing drops out, the edges of shadows stay), then smoothed. `columns`×`rows` values.
    static func background(_ image: ScanGray) -> (values: [Float], columns: Int, rows: Int) {
        let columns = max(1, (image.width + cell - 1) / cell), rows = max(1, (image.height + cell - 1) / cell)
        var grid = [Float](repeating: 0, count: columns * rows)
        image.pixels.withUnsafeBufferPointer { pixels in
            for row in 0..<rows {
                let y0 = row * cell, y1 = min(image.height, y0 + cell)
                for column in 0..<columns {
                    let x0 = column * cell, x1 = min(image.width, x0 + cell)
                    // The brightest 2×2 mean, not the brightest pixel: in a dim photo the sensor's noise is large, and
                    // the brightest single pixel lies well above the paper (the paper then came out grey and speckled).
                    var best = 0
                    if y1 > y0 && x1 > x0 {
                        for y in y0..<y1 {
                            let line = y * image.width, below = min(y + 1, image.height - 1) * image.width
                            for x in x0..<x1 {
                                let right = min(x + 1, image.width - 1)
                                let sum = Int(pixels[line + x]) + Int(pixels[line + right]) + Int(pixels[below + x]) + Int(pixels[below + right])
                                if sum > best { best = sum }
                            }
                        }
                    }
                    grid[row * columns + column] = Float(best) / 4
                }
            }
        }
        // About 1.3 % of the long edge: writing up to about twice that thick drops out.
        let reach = max(1, Int((Double(max(image.width, image.height)) * 0.013 / Double(cell)).rounded()))
        grid = extreme(grid, columns: columns, rows: rows, radius: reach, maximum: true)
        grid = extreme(grid, columns: columns, rows: rows, radius: reach, maximum: false)
        grid = boxBlur(grid, columns: columns, rows: rows, radius: 2)
        return (grid, columns, rows)
    }

    /// The largest (or smallest) value in a square around each cell, as two passes (rows, then columns).
    static func extreme(_ grid: [Float], columns: Int, rows: Int, radius: Int, maximum: Bool) -> [Float] {
        var across = grid
        for row in 0..<rows {
            for column in 0..<columns {
                var value = grid[row * columns + column]
                for other in max(0, column - radius)...min(columns - 1, column + radius) {
                    let candidate = grid[row * columns + other]
                    value = maximum ? max(value, candidate) : min(value, candidate)
                }
                across[row * columns + column] = value
            }
        }
        var out = across
        for row in 0..<rows {
            for column in 0..<columns {
                var value = across[row * columns + column]
                for other in max(0, row - radius)...min(rows - 1, row + radius) {
                    let candidate = across[other * columns + column]
                    value = maximum ? max(value, candidate) : min(value, candidate)
                }
                out[row * columns + column] = value
            }
        }
        return out
    }

    static func boxBlur(_ grid: [Float], columns: Int, rows: Int, radius: Int) -> [Float] {
        var out = grid
        for row in 0..<rows {
            for column in 0..<columns {
                var sum: Float = 0, count: Float = 0
                for y in max(0, row - radius)...min(rows - 1, row + radius) {
                    for x in max(0, column - radius)...min(columns - 1, column + radius) {
                        sum += grid[y * columns + x]
                        count += 1
                    }
                }
                out[row * columns + column] = sum / max(count, 1)
            }
        }
        return out
    }

    static func median(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        return values.sorted()[values.count / 2]
    }

    /// A dark board with light writing. Dark alone is not enough: a page photographed in poor light is dark too, and
    /// turning it round made its writing vanish and the dark corners around it black blobs. So the writing decides:
    /// in blocks of `block` pixels it is what stands out from the block's median, lighter on a board, darker on paper.
    static func isDarkBoard(_ image: ScanGray) -> Bool {
        guard image.width > 0, image.height > 0 else { return false }
        let columns = max(1, (image.width + cell - 1) / cell), rows = max(1, (image.height + cell - 1) / cell)
        // The median of each cell's mean: writing on a board is too thin to lift it.
        var means: [Float] = []
        means.reserveCapacity(columns * rows)
        for row in stride(from: 0, to: rows, by: 2) {
            for column in stride(from: 0, to: columns, by: 2) {
                means.append(Float(image.mean(x: column * cell, y: row * cell, width: cell, height: cell)))
            }
        }
        guard median(means) < darkBoard else { return false }
        let strokes = strokePolarity(image)
        return strokes.lighter > 0 && strokes.lighter > 2 * strokes.darker
    }

    /// The side of a block the polarity of the writing is judged in, and how far a pixel must stand out of it.
    static let block = 32
    static let strokeContrast = 24

    /// How many pixels stand out lighter and how many darker than their block's median (every second pixel looked at).
    static func strokePolarity(_ image: ScanGray) -> (lighter: Int, darker: Int) {
        var lighter = 0, darker = 0
        var counts = [Int](repeating: 0, count: 256)
        image.pixels.withUnsafeBufferPointer { pixels in
            for y0 in stride(from: 0, to: image.height, by: block) {
                for x0 in stride(from: 0, to: image.width, by: block) {
                    let y1 = min(image.height, y0 + block), x1 = min(image.width, x0 + block)
                    for level in 0..<256 { counts[level] = 0 }
                    var total = 0
                    for y in stride(from: y0, to: y1, by: 2) {
                        for x in stride(from: x0, to: x1, by: 2) {
                            counts[Int(pixels[y * image.width + x])] += 1
                            total += 1
                        }
                    }
                    guard total > 0 else { continue }
                    var sum = 0, middle = 0
                    for level in 0..<256 {
                        sum += counts[level]
                        if sum * 2 > total { middle = level; break }
                    }
                    for level in 0..<256 where counts[level] > 0 {
                        if level > middle + strokeContrast { lighter += counts[level] }
                        else if level < middle - strokeContrast { darker += counts[level] }
                    }
                }
            }
        }
        return (lighter, darker)
    }

    static func inverted(_ image: ScanGray) -> ScanGray {
        var out = image
        out.pixels = image.pixels.map { 255 - $0 }
        return out
    }

    /// The paper evened out: each pixel divided by the paper's brightness around it, so paper is white under a shadow
    /// as in the light, and writing keeps its contrast to it. A dark board is turned round first.
    static func flattened(_ source: ScanGray) -> ScanGray {
        guard source.width > 0, source.height > 0 else { return source }
        let image = isDarkBoard(source) ? inverted(source) : source
        let (grid, columns, rows) = background(image)
        var out = image
        let width = image.width, height = image.height
        let half = Float(cell) / 2
        out.pixels.withUnsafeMutableBufferPointer { result in
            image.pixels.withUnsafeBufferPointer { pixels in
                for y in 0..<height {
                    // Bilinear between the cells' centres.
                    let gy = min(max((Float(y) + 0.5 - half) / Float(cell), 0), Float(rows - 1))
                    let r0 = Int(gy), r1 = min(r0 + 1, rows - 1)
                    let fy = gy - Float(r0)
                    for x in 0..<width {
                        let gx = min(max((Float(x) + 0.5 - half) / Float(cell), 0), Float(columns - 1))
                        let c0 = Int(gx), c1 = min(c0 + 1, columns - 1)
                        let fx = gx - Float(c0)
                        let top = grid[r0 * columns + c0] * (1 - fx) + grid[r0 * columns + c1] * fx
                        let bottom = grid[r1 * columns + c0] * (1 - fx) + grid[r1 * columns + c1] * fx
                        let paper = max(top * (1 - fy) + bottom * fy, 24)
                        let value = Float(pixels[y * width + x]) * 255 / paper
                        result[y * width + x] = UInt8(min(max(value, 0), 255))
                    }
                }
            }
        }
        return out
    }

    static func histogram(_ image: ScanGray) -> [Int] {
        var counts = [Int](repeating: 0, count: 256)
        for value in image.pixels { counts[Int(value)] += 1 }
        return counts
    }

    /// The level below which the share `fraction` of the pixels lies.
    static func percentile(_ histogram: [Int], _ fraction: Double) -> Int {
        let total = histogram.reduce(0, +)
        guard total > 0 else { return 0 }
        let wanted = Int(Double(total) * fraction)
        var sum = 0
        for (level, count) in histogram.enumerated() {
            sum += count
            if sum > wanted { return level }
        }
        return 255
    }

    /// Otsu's threshold: the level that best parts the pixels into two groups.
    static func otsu(_ histogram: [Int]) -> Int {
        let total = Double(histogram.reduce(0, +))
        guard total > 0 else { return 128 }
        let sumAll = histogram.enumerated().reduce(0.0) { $0 + Double($1.offset * $1.element) }
        var sumBelow = 0.0, weightBelow = 0.0, best = 0.0, level = 128
        for t in 0..<256 {
            weightBelow += Double(histogram[t])
            guard weightBelow > 0 else { continue }
            let weightAbove = total - weightBelow
            guard weightAbove > 0 else { break }
            sumBelow += Double(t * histogram[t])
            let meanBelow = sumBelow / weightBelow, meanAbove = (sumAll - sumBelow) / weightAbove
            let between = weightBelow * weightAbove * (meanBelow - meanAbove) * (meanBelow - meanAbove)
            if between > best {
                best = between
                level = t
            }
        }
        return level
    }

    /// "Graustufen (aufgehellt)": the paper evened out to white, the darkest writing to black, in between a curve
    /// that darkens faint writing a little.
    static func lightened(_ source: ScanGray) -> ScanGray {
        var image = flattened(source)
        let histogram = histogram(image)
        let black = min(max(percentile(histogram, 0.004), 0), 150)
        // Paper a little below its median is white already (it is 255 after evening out unless the photo is noisy).
        let white = max(min(236, paperLevel(histogram) - 8), black + 40)
        let span = Float(max(white - black, 1))
        var table = [UInt8](repeating: 255, count: 256)
        for level in 0..<256 {
            let share = Double(min(max(Float(level - black) / span, 0), 1))
            table[level] = UInt8(min(255, (pow(share, 1.35) * 255).rounded()))
        }
        image.pixels = image.pixels.map { table[Int($0)] }
        return image
    }

    /// The threshold black and white uses on an evened-out picture.
    static func threshold(_ flattened: ScanGray) -> Int {
        let counts = histogram(flattened)
        let level = min(max(otsu(counts), thresholdRange.lowerBound), thresholdRange.upperBound)
        // Most of a page is paper: when it did not come out quite white (noise in a dim photo), the cut goes down with
        // it, so the paper does not turn into black specks. Writing is far darker still.
        return min(level, Int(Double(paperLevel(counts)) * paperShare))
    }

    /// How far below the paper (its share) black and white cuts at most.
    static let paperShare = 0.88

    /// The paper's level of an evened-out picture: its median, kept between 150 and 255.
    static func paperLevel(_ histogram: [Int]) -> Int { min(max(percentile(histogram, 0.5), 150), 255) }

    /// Black and white (0 or 255): the evened-out picture cut at its threshold, single black specks removed.
    static func blackWhite(_ source: ScanGray) -> ScanGray {
        // A noisy photo (taken in poor light) smoothed a little first: there the noise is a good part of the paper's
        // brightness, and cut sharply it came out as grey dust. A clean one is not: faint pencil keeps its edges.
        var image = flattened(source)
        if noise(image) >= noisy { image = flattened(smoothed(source)) }
        let cut = UInt8(threshold(image))
        image.pixels = image.pixels.map { $0 < cut ? 0 : 255 }
        return despeckled(image)
    }

    /// From this noise on (`noise`) black and white smooths the photo first.
    static let noisy = 6

    /// The noise of the paper in an evened-out picture: the median difference between neighbours across, where both
    /// are paper (above 180), every third row looked at. 0 for a clean picture.
    static func noise(_ image: ScanGray) -> Int {
        guard image.width > 1, image.height > 0 else { return 0 }
        var counts = [Int](repeating: 0, count: 256)
        var total = 0
        image.pixels.withUnsafeBufferPointer { pixels in
            for y in stride(from: 0, to: image.height, by: 3) {
                let line = y * image.width
                for x in stride(from: 0, to: image.width - 1, by: 2) {
                    let a = Int(pixels[line + x]), b = Int(pixels[line + x + 1])
                    guard a > 180, b > 180 else { continue }
                    counts[abs(a - b)] += 1
                    total += 1
                }
            }
        }
        guard total > 0 else { return 0 }
        var sum = 0
        for (level, count) in counts.enumerated() {
            sum += count
            if sum * 2 > total { return level }
        }
        return 0
    }

    /// A 3×3 binomial blur (1 2 1), the edges repeated.
    static func smoothed(_ image: ScanGray) -> ScanGray {
        let width = image.width, height = image.height
        guard width > 2, height > 2 else { return image }
        var across = [UInt16](repeating: 0, count: width * height)
        image.pixels.withUnsafeBufferPointer { pixels in
            for y in 0..<height {
                let line = y * width
                for x in 0..<width {
                    let left = Int(pixels[line + max(x - 1, 0)]), right = Int(pixels[line + min(x + 1, width - 1)])
                    across[line + x] = UInt16(left + 2 * Int(pixels[line + x]) + right)
                }
            }
        }
        var out = image
        out.pixels.withUnsafeMutableBufferPointer { result in
            for y in 0..<height {
                let up = max(y - 1, 0) * width, line = y * width, down = min(y + 1, height - 1) * width
                for x in 0..<width {
                    let sum = Int(across[up + x]) + 2 * Int(across[line + x]) + Int(across[down + x])
                    result[line + x] = UInt8((sum + 8) / 16)
                }
            }
        }
        return out
    }

    /// A black pixel without a black neighbour becomes white.
    static func despeckled(_ image: ScanGray) -> ScanGray {
        guard image.width > 2, image.height > 2 else { return image }
        var out = image
        let width = image.width
        image.pixels.withUnsafeBufferPointer { pixels in
            out.pixels.withUnsafeMutableBufferPointer { result in
                for y in 1..<(image.height - 1) {
                    for x in 1..<(width - 1) where pixels[y * width + x] == 0 {
                        var alone = true
                        check: for dy in -1...1 {
                            for dx in -1...1 where dx != 0 || dy != 0 {
                                if pixels[(y + dy) * width + x + dx] == 0 { alone = false; break check }
                            }
                        }
                        if alone { result[y * width + x] = 255 }
                    }
                }
            }
        }
        return out
    }

    /// The filter of `mode` (colour and plain grey are not done here).
    static func apply(_ mode: ScanMode, to image: ScanGray) -> ScanGray {
        switch mode {
        case .color, .gray: return image
        case .grayLight: return lightened(image)
        case .blackWhite: return blackWhite(image)
        }
    }

    /// 1 bit per pixel, MSB first, rows padded to whole bytes; 1 white (DeviceGray).
    static func packedBits(_ image: ScanGray) -> (data: [UInt8], bytesPerRow: Int) {
        let bytesPerRow = (image.width + 7) / 8
        var data = [UInt8](repeating: 0, count: bytesPerRow * image.height)
        for y in 0..<image.height {
            for x in 0..<image.width where image.pixels[y * image.width + x] >= 128 {
                data[y * bytesPerRow + x / 8] |= 0x80 >> UInt8(x % 8)
            }
        }
        return (data, bytesPerRow)
    }

    /// A made-up photo of a page for the tests and the self test: paper of 225 darkening to 110 towards the right
    /// (a shadow), dark lines of "writing" (70) across it, a light pencil line (paper minus 45) near the bottom.
    static func samplePhoto(width: Int, height: Int) -> ScanGray {
        var image = ScanGray(width: width, height: height, fill: 0)
        for y in 0..<height {
            for x in 0..<width {
                let share = Double(x) / Double(max(width - 1, 1))
                image[x, y] = UInt8(225 - 115 * share * share)
            }
        }
        for (index, line) in sampleLines(width: width, height: height).enumerated() {
            for y in line.y..<(line.y + line.thickness) {
                for x in line.x0..<line.x1 {
                    // Words: gaps every so often.
                    if (x / max(width / 24, 1)) % 5 == 4 { continue }
                    image[x, y] = index == 0 ? 70 : (index % 2 == 0 ? 60 : 80)
                }
            }
        }
        let pencil = height * 9 / 10
        for y in pencil..<(pencil + max(2, height / 400)) {
            for x in (width / 10)..<(width * 9 / 10) { image[x, y] = UInt8(max(0, Int(image[x, y]) - 45)) }
        }
        return image
    }

    /// The made-up photo taken in poor light: at about 40 % of the brightness (paper 90 falling to 44, writing about 30),
    /// with sensor noise (±`noise`, always the same) and the dark table (20) in the four corners around the page.
    static func dimSamplePhoto(width: Int, height: Int, noise: Int = 6) -> ScanGray {
        var image = samplePhoto(width: width, height: height)
        var seed: UInt32 = 12345
        let corner = max(width, height) / 9
        for y in 0..<height {
            for x in 0..<width {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let jitter = noise > 0 ? Int(seed >> 16) % (2 * noise + 1) - noise : 0
                let inCorner = min(x, width - 1 - x) + min(y, height - 1 - y) < corner
                let base = inCorner ? 20 : Int(image[x, y]) * 2 / 5
                image[x, y] = UInt8(min(max(base + jitter, 0), 255))
            }
        }
        return image
    }

    /// The writing of `samplePhoto`: rows of strokes on the upper two thirds.
    static func sampleLines(width: Int, height: Int) -> [(x0: Int, x1: Int, y: Int, thickness: Int)] {
        let thickness = max(2, height / 300)
        return stride(from: height / 10, to: height * 2 / 3, by: max(height / 18, thickness * 3)).map { y in
            (width / 10, width * 9 / 10, y, thickness)
        }
    }
}

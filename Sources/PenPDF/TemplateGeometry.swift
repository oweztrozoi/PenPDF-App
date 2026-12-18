import Foundation

//  What a template draws on a page, as plain numbers: strokes, dots, boxes and labels in points (y down from the
//  page's top edge), in the order of its layers. The painter (TemplateRendering.swift) only strokes and fills these,
//  so the numbers checked here are what the reader, the thumbnails, the screenshots and the PDFs show. Counts are
//  bounded whatever the template says: a dot grid that would need more dots than `maxPerLayer` gets a wider spacing,
//  and layers beyond `maxElements` in all are left out.
//
//  A sheet from a template in a document (ReaderPattern) shows the template page repeated downwards every
//  `pageHeight` points, starting `top` points into it: a sheet grown by inserted room shows the pattern on, and the
//  lower part of a divided sheet continues where the upper one ended.

struct TemplateDrawing: Equatable, Sendable {
    struct Segment: Equatable, Sendable { var x1, y1, x2, y2: Double }
    struct Point: Equatable, Sendable { var x, y: Double }

    enum Item: Equatable, Sendable {
        /// Line segments of one width and colour.
        case stroke(color: ReaderColor, width: Double, segments: [Segment])
        /// Round dots of one radius and colour.
        case dots(color: ReaderColor, radius: Double, centers: [Point])
        /// A rectangle, filled and/or outlined.
        case box(x: Double, y: Double, w: Double, h: Double, fill: ReaderColor?, stroke: ReaderColor?, width: Double)
        /// One line of text; (x, y) its top left corner, `size` the font size, all in points.
        case label(x: Double, y: Double, size: Double, color: ReaderColor, text: String, bold: Bool)

        var count: Int {
            switch self {
            case let .stroke(_, _, segments): return segments.count
            case let .dots(_, _, centers): return centers.count
            case .box, .label: return 1
            }
        }
    }

    static let maxPerLayer = 25_000
    static let maxElements = 60_000

    /// Page size in points.
    var width: Double
    var height: Double
    var paper: ReaderColor
    var items: [Item]

    var elementCount: Int { items.reduce(0) { $0 + $1.count } }

    /// The template on a page of `width` × `height` points (its own format, or another one: mm stay mm, percent
    /// follows the page).
    init(spec: TemplateSpec, width: Double, height: Double) {
        let width = width.isFinite ? min(max(width, 1), 20_000) : 595
        let height = height.isFinite ? min(max(height, 1), 20_000) : 842
        self.width = width
        self.height = height
        paper = spec.paper
        items = []
        let k = TemplateSpec.pointsPerMM
        var total = 0
        for layer in spec.layers.prefix(TemplateSpec.maxLayers) {
            let made = Self.items(of: layer, width: width, height: height, k: k)
            let count = made.reduce(0) { $0 + $1.count }
            guard total + count <= Self.maxElements else { continue }
            total += count
            items += made
        }
    }

    /// Positions start + i · step inside [start, end], at most `limit`.
    static func steps(from start: Double, to end: Double, step: Double, limit: Int) -> [Double] {
        guard step > 0, start.isFinite, end.isFinite, end >= start else { return [] }
        let count = min(Int(saturating: ((end - start) / step + 1e-9).rounded(.down)) + 1, limit)
        return (0..<max(count, 0)).map { start + Double($0) * step }
    }

    /// Where an evenly spaced pattern starts so that it sits in the middle of [start, start + length].
    static func centeredStart(_ start: Double, length: Double, step: Double) -> Double {
        guard step > 0, length >= 0 else { return start }
        let used = (length / step + 1e-9).rounded(.down) * step
        return start + (length - used) / 2
    }

    private static func items(of layer: TemplateLayer, width: Double, height: Double, k: Double) -> [Item] {
        let lineWidth = layer.width * k
        let area = (layer.area ?? TemplateArea(x: 0, y: 0, w: 100, h: 100, percent: true)).rect(width: width, height: height)
        guard area.w >= 0, area.h >= 0 else { return [] }
        let limit = maxPerLayer
        switch layer.kind {
        case .lines:
            let step = max(layer.spacing, TemplateSpec.spacingRange.lowerBound) * k
            let ys = steps(from: area.y + step, to: area.y + area.h, step: step, limit: limit)
            guard !ys.isEmpty, area.w > 0 else { return [] }
            return [.stroke(color: layer.color, width: lineWidth,
                            segments: ys.map { Segment(x1: area.x, y1: $0, x2: area.x + area.w, y2: $0) })]
        case .grid:
            let step = max(layer.spacing, TemplateSpec.spacingRange.lowerBound) * k
            let xs = steps(from: centeredStart(area.x, length: area.w, step: step), to: area.x + area.w, step: step, limit: limit / 2)
            let ys = steps(from: centeredStart(area.y, length: area.h, step: step), to: area.y + area.h, step: step, limit: limit / 2)
            guard !xs.isEmpty || !ys.isEmpty else { return [] }
            var minor: [Segment] = [], major: [Segment] = []
            for (i, x) in xs.enumerated() {
                let segment = Segment(x1: x, y1: area.y, x2: x, y2: area.y + area.h)
                if layer.majorEvery > 0, i % layer.majorEvery == 0 { major.append(segment) } else { minor.append(segment) }
            }
            for (j, y) in ys.enumerated() {
                let segment = Segment(x1: area.x, y1: y, x2: area.x + area.w, y2: y)
                if layer.majorEvery > 0, j % layer.majorEvery == 0 { major.append(segment) } else { minor.append(segment) }
            }
            var result: [Item] = []
            if !minor.isEmpty { result.append(.stroke(color: layer.color, width: lineWidth, segments: minor)) }
            if !major.isEmpty { result.append(.stroke(color: layer.majorColor, width: layer.majorWidth * k, segments: major)) }
            return result
        case .dots:
            var step = max(layer.spacing, TemplateSpec.spacingRange.lowerBound) * k
            // Never more than `limit` dots: the spacing widens instead.
            let cells = (area.w / step + 1) * (area.h / step + 1)
            if cells > Double(limit) { step *= (cells / Double(limit)).squareRoot() * 1.01 }
            let xs = steps(from: centeredStart(area.x, length: area.w, step: step), to: area.x + area.w, step: step, limit: limit)
            let ys = steps(from: centeredStart(area.y, length: area.h, step: step), to: area.y + area.h, step: step, limit: limit)
            var centers: [Point] = []
            centers.reserveCapacity(min(xs.count * ys.count, limit))
            outer: for y in ys {
                for x in xs {
                    guard centers.count < limit else { break outer }
                    centers.append(Point(x: x, y: y))
                }
            }
            return centers.isEmpty ? [] : [.dots(color: layer.color, radius: min(layer.radius * k, step / 2), centers: centers)]
        case .margin:
            let at = layer.at * k
            let segment: Segment
            switch layer.side {
            case .left: segment = Segment(x1: min(at, width), y1: 0, x2: min(at, width), y2: height)
            case .right: segment = Segment(x1: max(width - at, 0), y1: 0, x2: max(width - at, 0), y2: height)
            case .top: segment = Segment(x1: 0, y1: min(at, height), x2: width, y2: min(at, height))
            case .bottom: segment = Segment(x1: 0, y1: max(height - at, 0), x2: width, y2: max(height - at, 0))
            }
            return [.stroke(color: layer.color, width: lineWidth, segments: [segment])]
        case .line:
            let sx = layer.percent ? width / 100 : k, sy = layer.percent ? height / 100 : k
            func cx(_ v: Double) -> Double { min(max(v * sx, 0), width) }
            func cy(_ v: Double) -> Double { min(max(v * sy, 0), height) }
            return [.stroke(color: layer.color, width: lineWidth,
                            segments: [Segment(x1: cx(layer.x1), y1: cy(layer.y1), x2: cx(layer.x2), y2: cy(layer.y2))])]
        case .rect:
            guard layer.area != nil, area.w > 0, area.h > 0, layer.fill != nil || layer.stroke != nil else { return [] }
            return [.box(x: area.x, y: area.y, w: area.w, h: area.h, fill: layer.fill, stroke: layer.stroke, width: lineWidth)]
        case .text:
            guard !layer.text.isEmpty else { return [] }
            let sx = layer.percent ? width / 100 : k, sy = layer.percent ? height / 100 : k
            return [.label(x: min(max(layer.x1 * sx, 0), width), y: min(max(layer.y1 * sy, 0), height), size: layer.size * k,
                           color: layer.color, text: layer.text, bold: layer.bold)]
        }
    }

    // MARK: Cache

    private static let lock = NSLock()
    private static var cache: [Key: TemplateDrawing] = [:]
    private static var order: [Key] = []

    private struct Key: Hashable {
        var spec: TemplateSpec
        var width: Double
        var height: Double
    }

    /// The same as `init`, kept for the last few templates and sizes asked for (a sheet's painter is made often).
    static func cached(spec: TemplateSpec, width: Double, height: Double) -> TemplateDrawing {
        let key = Key(spec: spec, width: (width * 100).rounded() / 100, height: (height * 100).rounded() / 100)
        lock.lock()
        if let hit = cache[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        let drawing = TemplateDrawing(spec: spec, width: key.width, height: key.height)
        lock.lock()
        cache[key] = drawing
        order.append(key)
        if order.count > 12 { cache[order.removeFirst()] = nil }
        lock.unlock()
        return drawing
    }
}

/// A blank sheet's template, stored with the sheet in layout.json so that the document keeps it on its own.
struct ReaderPattern: Equatable, Hashable, Sendable {
    var spec: TemplateSpec
    /// Where the sheet's top lies in the endless column of template pages (points): 0 for a whole sheet, the height
    /// of the parts above for the lower part of a divided one.
    var top: CGFloat
    /// Height of one template page on the sheet (points): the sheet's height when it was inserted.
    var pageHeight: CGFloat

    /// Template pages `k` whose band [k · pageHeight − top, (k + 1) · pageHeight − top] meets [minY, maxY] (sheet
    /// points, y down); at most 400, numbers beyond ±10⁹ (a broken file) held there.
    func pages(from minY: CGFloat, to maxY: CGFloat) -> ClosedRange<Int>? {
        guard pageHeight >= 1, pageHeight.isFinite, top.isFinite, minY.isFinite, maxY.isFinite, maxY >= minY else { return nil }
        func page(_ y: CGFloat) -> Int {
            let k = ((y + top) / pageHeight).rounded(.down)
            return Int(saturating: k.isFinite ? min(max(k, -1e9), 1e9) : 0)
        }
        let first = page(minY)
        let last = min(page(maxY), first + 399)
        return first...max(first, last)
    }

    /// The largest `top` and `pageHeight` kept (points; a stored file is not trusted).
    static let maxPoints: CGFloat = 1_000_000

    /// The pattern with valid numbers (stored files are not trusted).
    func sanitized(sheetHeight: CGFloat) -> ReaderPattern {
        let fallback = sheetHeight.isFinite ? min(max(sheetHeight, 1), Self.maxPoints) : 842
        return ReaderPattern(spec: spec, top: top.isFinite ? min(max(top, 0), Self.maxPoints) : 0,
                             pageHeight: pageHeight.isFinite && pageHeight >= 1 ? min(pageHeight, Self.maxPoints) : fallback)
    }
}

extension Int {
    /// `value` rounded towards zero, held within ±9 · 10¹⁵ (NaN is 0): unlike `Int(_:)` it never stops the app on a
    /// huge number from a broken file.
    init<F: BinaryFloatingPoint>(saturating value: F) {
        if value.isNaN {
            self = 0
        } else if value >= 9e15 {
            self = 9_000_000_000_000_000
        } else if value <= -9e15 {
            self = -9_000_000_000_000_000
        } else {
            self = Int(value)
        }
    }
}

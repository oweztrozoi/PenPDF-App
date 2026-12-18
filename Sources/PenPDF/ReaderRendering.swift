//
//  ReaderRendering.swift
//  PenPDF
//
//  Drawing of sheets and ink, shared by the reader (tiles, snapshot, thumbnails, fill colours) and
//  PDFExport. Coordinate conventions: see the top of ReaderModel.swift.
//
//  PDF pages are drawn with Core Graphics (CGPDFPage), which Apple's own CATiledLayer samples call from
//  the tile threads concurrently. PDFKit is only used for pages that carry visible annotations (form
//  fields, highlights from other apps …), because only PDFKit draws those; those calls are serialized
//  by a lock since PDFKit makes no promises about concurrent use.
//

import CoreGraphics
import Foundation
import PDFKit
import PencilKit
import QuartzCore
import UIKit

// MARK: - PDF source

/// Thread-safe access to one PDF file: page geometry and page drawing.
final class ReaderPDFSource: @unchecked Sendable {
    enum OpenError: Error {
        case unreadable
        case locked
    }

    let url: URL
    let pageCount: Int
    private let document: CGPDFDocument
    private let lock = NSLock()
    private var pages: [Int: CGPDFPage] = [:]
    private var sizes: [Int: CGSize] = [:]

    /// Serializes every use of PDFKit.
    private let kitLock = NSLock()
    private var kitDocument: PDFDocument?
    private var kitDocumentLoaded = false
    private var preparedKitPages = Set<Int>()
    /// Guards `annotatedPages` only, so tile threads can look it up while another one draws with PDFKit.
    private let annotationCacheLock = NSLock()
    private var annotatedPages: [Int: Bool] = [:]

    init(url: URL) throws {
        guard let document = CGPDFDocument(url as CFURL) else { throw OpenError.unreadable }
        if !document.isUnlocked {
            // Documents with an empty user password open without asking.
            _ = document.unlockWithPassword("")
        }
        guard document.isUnlocked else { throw OpenError.locked }
        guard document.numberOfPages > 0 else { throw OpenError.unreadable }
        self.url = url
        self.document = document
        pageCount = document.numberOfPages
    }

    private func cgPage(_ index: Int) -> CGPDFPage? {
        guard index >= 0, index < pageCount else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let page = pages[index] { return page }
        let page = document.page(at: index + 1)
        pages[index] = page
        return page
    }

    /// Size of the page as displayed (crop box clipped to the media box, rotated by /Rotate), in points.
    func displaySize(ofPage index: Int) -> CGSize {
        lock.lock()
        if let size = sizes[index] {
            lock.unlock()
            return size
        }
        lock.unlock()
        var size = ReaderLayoutMetrics.a4
        if let page = cgPage(index) {
            let box = Self.visibleBox(of: page)
            let rotation = ((Int(page.rotationAngle) % 360) + 360) % 360
            let rotated = (rotation == 90 || rotation == 270) ? CGSize(width: box.height, height: box.width) : box.size
            if rotated.width >= 1, rotated.height >= 1 { size = rotated }
        }
        lock.lock()
        sizes[index] = size
        lock.unlock()
        return size
    }

    private static func visibleBox(of page: CGPDFPage) -> CGRect {
        let media = page.getBoxRect(.mediaBox).standardized
        let crop = page.getBoxRect(.cropBox).standardized.intersection(media)
        return crop.isNull || crop.isEmpty ? media : crop
    }

    /// Draws page `index` into `context`, whose current space is the displayed page: points, origin at
    /// the top-left corner, y downwards. With `annotations`, pages that carry visible annotations are
    /// drawn by PDFKit (serialized); everything else by Core Graphics. Any thread.
    func drawPage(_ index: Int, in context: CGContext, annotations: Bool) {
        let size = displaySize(ofPage: index)
        context.saveGState()
        defer { context.restoreGState() }
        // The displayed page upright in (0, 0, W, H) with y up, as PDF drawing expects.
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        if annotations, hasVisibleAnnotations(index) {
            kitLock.lock()
            defer { kitLock.unlock() }
            if let page = kitPageLocked(index) {
                page.draw(with: .cropBox, to: context)
                return
            }
        }
        guard let page = cgPage(index) else { return }
        let transform = page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size),
                                                 rotate: 0, preserveAspectRatio: true)
        context.concatenate(transform)
        context.clip(to: Self.visibleBox(of: page))
        context.interpolationQuality = .high
        context.drawPDFPage(page)
    }

    /// Maps the page's own PDF space to the displayed page upright in (0, 0, W, H) with y up — the
    /// same transform `drawPage` uses.
    func displayTransform(ofPage index: Int) -> CGAffineTransform {
        guard let page = cgPage(index) else { return .identity }
        return page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: displaySize(ofPage: index)),
                                        rotate: 0, preserveAspectRatio: true)
    }

    private let photoLock = NSLock()
    private var photos: [Int: [CGRect]] = [:]

    /// The photos of page `index` that keep their colours on a dark sheet ("Dunkles Blatt im Dunkelmodus"), on the
    /// displayed page (points, y down): none for a scanned page (ReaderInvertScan.swift). Read once per page, kept for
    /// the source's lifetime (a few rectangles a page). Any thread.
    func keptPhotos(ofPage index: Int) -> [CGRect] {
        photoLock.lock()
        defer { photoLock.unlock() }
        if let known = photos[index] { return known }
        var found: [CGRect] = []
        if let page = cgPage(index) {
            found = ReaderInvertScan.keptPhotos(page: page, display: displayTransform(ofPage: index), size: displaySize(ofPage: index))
        }
        photos[index] = found
        return found
    }

    /// Lets go of the pages Core Graphics keeps open for this source (what it caches of them, decoded images among it,
    /// goes with them); they are opened again when drawn. The sizes stay. For a memory warning.
    func releasePages() {
        lock.lock()
        pages.removeAll()
        lock.unlock()
    }

    /// The PDFKit view of the same file (metadata, links, outline, annotations). Call with `kitLock` held.
    private func kitDocumentLocked() -> PDFDocument? {
        if !kitDocumentLoaded {
            kitDocumentLoaded = true
            let document = PDFDocument(url: url)
            if let document, document.isLocked { _ = document.unlock(withPassword: "") }
            if let document, !document.isLocked { kitDocument = document }
        }
        return kitDocument
    }

    /// A PDFKit page ready for drawing: links are hidden (they are recreated as links in the export and
    /// LaTeX's coloured frames around them are meant for the screen only), and so are popups (they
    /// only appear when opened). Call with `kitLock` held.
    private func kitPageLocked(_ index: Int) -> PDFPage? {
        guard index >= 0, index < pageCount, let page = kitDocumentLocked()?.page(at: index) else { return nil }
        if !preparedKitPages.contains(index) {
            preparedKitPages.insert(index)
            page.displaysAnnotations = true
            for annotation in page.annotations where Self.isLink(annotation) || Self.isPopup(annotation) {
                annotation.shouldDisplay = false
            }
        }
        return page
    }

    private func hasVisibleAnnotations(_ index: Int) -> Bool {
        annotationCacheLock.lock()
        let known = annotatedPages[index]
        annotationCacheLock.unlock()
        if let known { return known }
        kitLock.lock()
        let visible = kitPageLocked(index)?.annotations.contains { $0.shouldDisplay } ?? false
        kitLock.unlock()
        annotationCacheLock.lock()
        annotatedPages[index] = visible
        annotationCacheLock.unlock()
        return visible
    }

    /// Runs `body` with the PDFKit document (serialized with all other PDFKit use of this source).
    func withKitDocument<T>(_ body: (PDFDocument) -> T) -> T? {
        kitLock.lock()
        defer { kitLock.unlock() }
        guard let document = kitDocumentLocked() else { return nil }
        return body(document)
    }

    /// The document outline as Core Graphics reports it (for CGPDFContextSetOutline).
    var outline: CFDictionary? { document.outline }

    /// One line of a page's text, where it is on the displayed page (points, y down from the top edge).
    struct TextLine: Sendable {
        let text: String
        let top: CGFloat
        let bottom: CGFloat
        /// Most of the line is bold, or its text is clearly larger than the page's usual text.
        let emphasized: Bool
    }

    private let textLock = NSLock()
    private var textLines: [Int: [TextLine]] = [:]

    /// The page's text line by line, as PDFKit finds it (empty for a scanned page without text). Cached.
    /// Any thread (serialized with all other PDFKit use).
    func textLines(ofPage index: Int) -> [TextLine] {
        textLock.lock()
        if let cached = textLines[index] {
            textLock.unlock()
            return cached
        }
        textLock.unlock()
        let lines = withKitDocument { document -> [TextLine] in
            guard index >= 0, index < pageCount, let page = document.page(at: index), let string = page.string, !string.isEmpty,
                  let all = page.selection(for: NSRange(location: 0, length: (string as NSString).length)) else { return [] }
            let toDisplayed = displayTransform(ofPage: index)
            let pageSize = displaySize(ofPage: index)
            let height = pageSize.height
            var found: [(text: String, bounds: CGRect, size: CGFloat, boldShare: CGFloat)] = []
            for line in all.selectionsByLine() {
                guard let text = line.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
                let bounds = line.bounds(for: page).applying(toDisplayed).standardized
                // Text outside the visible part of the page (beyond the crop box) is not on the sheet.
                guard !bounds.isNull, bounds.height > 0, bounds.minY.isFinite,
                      bounds.intersects(CGRect(origin: .zero, size: pageSize)) else { continue }
                // Font size and boldness, weighted by characters.
                var characters = 0
                var sizeSum: CGFloat = 0
                var bold = 0
                if let attributed = line.attributedString, attributed.length > 0 {
                    attributed.enumerateAttribute(.font, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
                        guard let font = value as? UIFont else { return }
                        characters += range.length
                        sizeSum += font.pointSize * CGFloat(range.length)
                        if Self.isBold(font) { bold += range.length }
                    }
                }
                let size = characters > 0 ? sizeSum / CGFloat(characters) : 0
                found.append((text, bounds, size, characters > 0 ? CGFloat(bold) / CGFloat(characters) : 0))
            }
            // The page's usual text size: the median over its lines.
            let sizes = found.map(\.size).filter { $0 > 0 }.sorted()
            let usual = sizes.isEmpty ? 0 : sizes[sizes.count / 2]
            return found.map { line in
                TextLine(text: line.text, top: height - line.bounds.maxY, bottom: height - line.bounds.minY,
                         emphasized: line.boldShare >= 0.6 || (usual > 0 && line.size >= usual * 1.15))
            }
        } ?? []
        textLock.lock()
        textLines[index] = lines
        textLock.unlock()
        return lines
    }

    private static func isBold(_ font: UIFont) -> Bool {
        if font.fontDescriptor.symbolicTraits.contains(.traitBold) { return true }
        let name = font.fontName.lowercased()
        return ["bold", "black", "heavy", "semibold", "demi"].contains { name.contains($0) }
    }

    // `type` comes without the leading slash, the subtype constants with it; compare without.
    static func subtype(of annotation: PDFAnnotation) -> String {
        (annotation.type ?? "").replacingOccurrences(of: "/", with: "")
    }

    static func isLink(_ annotation: PDFAnnotation) -> Bool { subtype(of: annotation) == "Link" }

    static func isPopup(_ annotation: PDFAnnotation) -> Bool { subtype(of: annotation) == "Popup" }
}

// MARK: - Sheet painting

/// Draws one sheet (page slices, inserted room, blank page, a blank page's template). Immutable, usable from any thread.
struct ReaderSheetPainter: @unchecked Sendable {
    let kind: ReaderSheetKind
    /// Sheet size in points.
    let size: CGSize
    let source: ReaderPDFSource?
    /// A blank sheet's template, one template page as numbers (TemplateGeometry.swift).
    private let template: (pattern: ReaderPattern, drawing: TemplateDrawing)?
    /// Stickers, drawn above the page and below the ink (none for the screen's tiles: the reader shows them as layers of
    /// their own, so moving one redraws nothing).
    let stickers: [ReaderStickerArt.Placed]

    init(kind: ReaderSheetKind, size: CGSize, source: ReaderPDFSource?, stickers: [ReaderStickerArt.Placed] = []) {
        self.kind = kind
        self.size = size
        self.source = source
        self.stickers = stickers
        if case let .blank(_, _, pattern?) = kind {
            template = (pattern, TemplateDrawing.cached(spec: pattern.spec, width: Double(size.width), height: Double(pattern.pageHeight)))
        } else {
            template = nil
        }
    }

    /// The colour under everything: a blank sheet's fill, white for a page.
    var baseColor: ReaderColor {
        if case let .blank(_, fill, _) = kind { return fill }
        return .white
    }

    /// The photos on this sheet (sheet points, y down) that keep their colours on a dark sheet: those of its page, as
    /// far as its slices show them. None on a blank sheet. Any thread.
    func keptPhotoRects() -> [CGRect] {
        guard case let .page(index, segments) = kind, let source else { return [] }
        return ReaderInvert.sheetRects(source.keptPhotos(ofPage: index), segments: segments)
    }

    /// Draws the sheet into `context`, whose current space is the sheet in points (origin top-left,
    /// y down). Only parts intersecting `clip` (same space) are drawn.
    ///
    /// Seams between a slice and inserted room must be invisible (white room on white paper must not
    /// show a line). Therefore: the whole sheet first gets an opaque base, so no partly covered pixel can
    /// let the background through; fills and clips are not anti-aliased (each pixel belongs to exactly
    /// one segment in bitmaps); and rooms are painted last, reaching a hair (one device pixel, at most
    /// 0.5 pt) into their neighbours, which also closes the seam in PDF viewers that anti-alias
    /// abutting rectangles. Page content itself is drawn anti-aliased unless `smoothContent` is false.
    func draw(in context: CGContext, clip: CGRect, annotations: Bool, smoothContent: Bool = true) {
        drawContent(in: context, clip: clip, annotations: annotations, smoothContent: smoothContent)
        guard !stickers.isEmpty else { return }
        context.saveGState()
        context.clip(to: CGRect(origin: .zero, size: size).intersection(clip))
        ReaderStickerArt.draw(stickers, in: context, clip: clip)
        context.restoreGState()
    }

    /// A sheet with its stickers, their pictures read from the document `directory`.
    init(sheet: ReaderSheet, size: CGSize, source: ReaderPDFSource?, directory: URL?) {
        self.init(kind: sheet.kind, size: size, source: source,
                  stickers: ReaderStickerArt.placed(sheet, size: size, directory: directory))
    }

    private func drawContent(in context: CGContext, clip: CGRect, annotations: Bool, smoothContent: Bool) {
        let sheetRect = CGRect(origin: .zero, size: size)
        let area = sheetRect.intersection(clip)
        guard !area.isNull, area.width > 0, area.height > 0 else { return }
        context.saveGState()
        context.setShouldAntialias(false)
        context.setFillColor(baseColor.cgColor)
        context.fill(area)
        context.restoreGState()

        if let template {
            // Template pages one below the other, each drawn where it meets the clip.
            context.saveGState()
            context.clip(to: area)
            if let pages = template.pattern.pages(from: area.minY, to: area.maxY) {
                for page in pages {
                    let offset = CGFloat(page) * template.pattern.pageHeight - template.pattern.top
                    context.saveGState()
                    context.translateBy(x: 0, y: offset)
                    TemplatePainter.draw(template.drawing, in: context, clip: area.offsetBy(dx: 0, dy: -offset))
                    context.restoreGState()
                }
            }
            context.restoreGState()
        }

        guard case let .page(index, segments) = kind else { return }
        var rooms: [(rect: CGRect, fill: ReaderColor)] = []
        var y: CGFloat = 0
        for segment in segments {
            let height = segment.height
            let rect = CGRect(x: 0, y: y, width: size.width, height: height)
            y += height
            guard height > 0 else { continue }
            switch segment {
            case let .space(_, fill):
                rooms.append((rect, fill))
            case let .slice(top, _):
                guard rect.intersects(clip) else { continue }
                context.saveGState()
                context.setShouldAntialias(false)
                context.clip(to: rect)
                context.setShouldAntialias(smoothContent)
                context.translateBy(x: 0, y: rect.minY - top)
                source?.drawPage(index, in: context, annotations: annotations)
                context.restoreGState()
            }
        }
        guard !rooms.isEmpty else { return }
        let pixelsPerPoint = abs(context.userSpaceToDeviceSpaceTransform.d)
        let overlap = min(0.5, pixelsPerPoint > 0 ? 1 / pixelsPerPoint : 0.5)
        context.saveGState()
        context.setShouldAntialias(false)
        for room in rooms {
            let extended = room.rect.insetBy(dx: 0, dy: -overlap).intersection(sheetRect).intersection(clip)
            guard !extended.isNull, extended.height > 0 else { continue }
            context.setFillColor(room.fill.cgColor)
            context.fill(extended)
        }
        context.restoreGState()
    }

    /// The colour for room inserted at `y` (points): the dominant colour of the sheet just above the
    /// cut. A strip of up to 3 pt above the cut is rendered across the full width at about 3 pixels
    /// per point without anti-aliasing, so glyphs and paper stay separate pixels instead of blending
    /// into greys; the most frequent exact colour wins (paper beats text on any normal page), ties
    /// going to the colour that is more frequent in the row right at the cut. Returns the exact colour
    /// (white paper gives exactly white).
    func dominantColor(ofRowAbove y: CGFloat) -> ReaderColor {
        let segments: [ReaderSegment]
        switch kind {
        case let .blank(_, fill, _):
            return fill
        case let .page(_, pageSegments):
            segments = pageSegments
        }
        // The segment just above the cut (just below it for a cut at the very top).
        let probe = y > 0.01 ? y - 0.01 : 0.01
        var offset: CGFloat = 0
        var sliceRange: ClosedRange<CGFloat>?
        for segment in segments {
            let height = segment.height
            if probe >= offset, probe < offset + height {
                if case let .space(_, fill) = segment { return fill }
                sliceRange = offset...(offset + height)
                break
            }
            offset += height
        }
        guard let sliceRange else { return .white }
        let stripHeight: CGFloat = 3
        let stripTop: CGFloat
        let stripBottom: CGFloat
        if y > 0.01 {
            stripBottom = min(y, sliceRange.upperBound)
            stripTop = max(sliceRange.lowerBound, stripBottom - stripHeight)
        } else {
            stripTop = sliceRange.lowerBound
            stripBottom = min(sliceRange.upperBound, stripTop + stripHeight)
        }
        guard stripBottom > stripTop else { return .white }

        let pixelWidth = max(1, min(4096, Int(saturating: (size.width * 3).rounded(.up))))
        let scale = CGFloat(pixelWidth) / size.width
        let rows = max(1, min(16, Int(saturating: ((stripBottom - stripTop) * scale).rounded(.up))))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixelWidth, height: rows, bitsPerComponent: 8,
                                      bytesPerRow: pixelWidth * 4, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .white }
        context.setShouldAntialias(false)
        context.interpolationQuality = .none
        // Sheet space (y down) → the strip bitmap (y up); the strip's bottom edge is the cut.
        let stripTopInRows = stripBottom - CGFloat(rows) / scale
        context.translateBy(x: 0, y: CGFloat(rows))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: 0, y: -stripTopInRows)
        draw(in: context, clip: CGRect(x: 0, y: stripTopInRows, width: size.width, height: CGFloat(rows) / scale),
             annotations: false, smoothContent: false)

        guard let data = context.data else { return .white }
        let bytes = data.bindMemory(to: UInt8.self, capacity: pixelWidth * rows * 4)
        var counts: [Int: (all: Int, nearCut: Int)] = [:]
        // Bitmap memory starts with the top row; the last row is the one directly above the cut.
        for row in 0..<rows {
            let isNearCut = row == rows - 1
            for pixel in 0..<pixelWidth {
                let index = (row * pixelWidth + pixel) * 4
                let key = Int(bytes[index]) << 16 | Int(bytes[index + 1]) << 8 | Int(bytes[index + 2])
                let entry = counts[key] ?? (0, 0)
                counts[key] = (entry.all + 1, entry.nearCut + (isNearCut ? 1 : 0))
            }
        }
        guard let best = counts.max(by: { a, b in
            a.value.all != b.value.all ? a.value.all < b.value.all : a.value.nearCut < b.value.nearCut
        }) else { return .white }
        return ReaderColor(red: Double((best.key >> 16) & 0xFF) / 255,
                           green: Double((best.key >> 8) & 0xFF) / 255,
                           blue: Double(best.key & 0xFF) / 255)
    }

    /// The rows of the sheet that are one colour — gaps between lines, margins, inserted room — as
    /// ranges of layout units from its top. The sheet is rendered as in the export at half a pixel per
    /// layout unit, page content anti-aliased so that thin lines still mark their rows. Any thread.
    func uniformRanges() -> [ClosedRange<CGFloat>] {
        let unitsPerPixel: CGFloat = 2
        return withLowResolutionRendering(unitsPerPixel: unitsPerPixel) { pixels, width, height, bytesPerRow in
            let rows = ReaderPaging.uniformRows(pixels: pixels, width: width, height: height, bytesPerRow: bytesPerRow)
            return ReaderPaging.runs(of: rows, unitsPerRow: unitsPerPixel)
        } ?? []
    }

    /// Where the sheet shows printed content (anything that differs from its row's paper colour), as a
    /// grid over `layoutSize` (the sheet's size in layout units), for placing review labels. Any thread.
    func contentGrid(layoutSize: CGSize, cellSize: CGFloat = ReaderOccupancyGrid.labelCellSize) -> ReaderOccupancyGrid {
        let unitsPerPixel: CGFloat = 2
        return withLowResolutionRendering(unitsPerPixel: unitsPerPixel) { pixels, width, height, bytesPerRow in
            ReaderOccupancyGrid.content(pixels: pixels, width: width, height: height, bytesPerRow: bytesPerRow,
                                        unitsPerPixel: unitsPerPixel, size: layoutSize, cellSize: cellSize)
        } ?? ReaderOccupancyGrid(size: layoutSize, cellSize: cellSize)
    }

    /// Renders the sheet as in the export into an RGBA bitmap of `unitsPerPixel` layout units per pixel
    /// (page content anti-aliased, so thin lines still show) and hands its memory to `body`, top row first.
    private func withLowResolutionRendering<T>(unitsPerPixel: CGFloat,
                                               _ body: (UnsafeRawBufferPointer, Int, Int, Int) -> T) -> T? {
        guard size.width > 0, size.height > 0, unitsPerPixel > 0 else { return nil }
        let pixelsPerPoint = ReaderLayoutMetrics.contentWidth / size.width / unitsPerPixel
        let width = max(1, Int(saturating: (size.width * pixelsPerPoint).rounded(.up)))
        let height = max(1, min(Int(saturating: (size.height * pixelsPerPoint).rounded(.up)), 16_384))
        guard width <= 16_384, let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(UIColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Sheet space (points, y down); the first row in memory is the sheet's top.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: pixelsPerPoint, y: -pixelsPerPoint)
        draw(in: context, clip: CGRect(origin: .zero, size: size), annotations: true)
        guard let data = context.data else { return nil }
        let bytesPerRow = context.bytesPerRow
        return body(UnsafeRawBufferPointer(start: data, count: bytesPerRow * height), width, height, bytesPerRow)
    }
}

extension ReaderColor {
    /// The colour as the reader shows it with the paper tint `strength` (PaperTint; screen only).
    func tinted(_ strength: Double) -> ReaderColor {
        guard strength > 0 else { return self }
        let c = PaperTint.apply(red: red, green: green, blue: blue, strength: strength)
        return ReaderColor(red: c.red, green: c.green, blue: c.blue)
    }

    /// The colour as the reader shows it: with the paper tint, and on a dark sheet inverted (ReaderInvert; screen only).
    func shown(tint strength: Double, dark: Bool) -> ReaderColor {
        guard dark else { return tinted(strength) }
        let c = ReaderInvert.apply(red: red, green: green, blue: blue, tint: strength)
        return ReaderColor(red: c.red, green: c.green, blue: c.blue)
    }
}

// MARK: - Pages of a sheet

/// How the export (and a review of the whole document) cuts a sheet into pages of its original format.
enum ReaderPaginator {
    /// The pages of `sheet` as ranges of layout units from its top: one range for the whole sheet unless
    /// it is taller than `formatHeight` (layout units). Automatic cuts avoid ink (`strokes`: those on the
    /// sheet) and go where the sheet is one colour (ReaderPaging.split). Any thread.
    static func pieces(of sheet: ReaderSheet, frame: ReaderSheetFrame, painter: ReaderSheetPainter,
                       formatHeight: CGFloat, strokes: [PKStroke]) -> [ClosedRange<CGFloat>] {
        ReaderPaging.pieces(height: frame.frame.height, formatHeight: formatHeight) {
            let blocked = strokes.compactMap { stroke -> ClosedRange<CGFloat>? in
                let bounds = stroke.renderBounds
                guard !bounds.isNull, bounds.minY.isFinite, bounds.maxY.isFinite else { return nil }
                return (bounds.minY - frame.frame.minY - 1.5)...(bounds.maxY - frame.frame.minY + 1.5)
            }
            return ReaderPaging.subtracting(blocked, from: painter.uniformRanges())
        }
    }
}

// MARK: - Tiles

/// Tiled layer for one page sheet; draws on Core Animation's tile threads. With a paper tint ("Papierfarbe wärmer")
/// each tile is rendered into a bitmap of its own, tinted (PaperTint) and drawn from there; the tint is fixed for the
/// layer's lifetime, so a new strength means a new layer (ReaderSheetView.configure).
final class ReaderTiledLayer: CATiledLayer {
    private let painter: ReaderSheetPainter?
    /// Layout units per point of the sheet.
    private let layoutScale: CGFloat
    /// Height of the layer in layout units (fixed for its lifetime).
    private let layoutHeight: CGFloat
    /// The paper tint of this layer's tiles; nil: none.
    private let tint: PaperTint.Table?
    /// The dark sheet of this layer's tiles ("Dunkles Blatt im Dunkelmodus"; it takes the tint into its ends); nil: none.
    private let dark: ReaderInvert.Table?
    /// How far the tiles are (shared with copies Core Animation makes of the layer).
    let progress: TileProgress

    /// Tiles drawing and drawn, for knowing when a layer that replaces another one has caught up. Any thread.
    final class TileProgress: @unchecked Sendable {
        private let lock = NSLock()
        private var drawing = 0
        private var drawn = 0
        private var lastDrawn: CFTimeInterval = 0

        fileprivate func begin() {
            lock.lock()
            drawing += 1
            lock.unlock()
        }

        fileprivate func end() {
            lock.lock()
            drawing -= 1
            drawn += 1
            lastDrawn = CACurrentMediaTime()
            lock.unlock()
        }

        /// At least one tile is drawn, none is being drawn, and the last one has had `quiet` seconds to fade in.
        func isSettled(quiet: CFTimeInterval) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return drawn > 0 && drawing == 0 && CACurrentMediaTime() - lastDrawn >= quiet
        }
    }

    /// `overlaying`: the layer is laid over the one it replaces until its tiles are there (ReaderSheetView), so it
    /// has no background of its own and is not opaque; tiles not yet drawn show the old layer underneath.
    init(painter: ReaderSheetPainter, layoutScale: CGFloat, paperTint: Double = 0, dark: Bool = false, overlaying: Bool = false) {
        self.painter = painter
        self.layoutScale = layoutScale
        layoutHeight = painter.size.height * layoutScale
        let table = PaperTint.Table(strength: paperTint)
        tint = dark || table.isIdentity ? nil : table
        self.dark = dark ? ReaderInvert.Table(tint: paperTint) : nil
        progress = TileProgress()
        super.init()
        // Sheets are 1000 layout units wide; the reader zooms up to 6× of fit width and out to 0.5× or, with
        // "Weitestes Herauszoomen", down to ten sheets in the screen's height (≈ 0.08 points per unit). Four minified
        // and four magnified levels cover that with sharp text at every zoom; far out the tiles are drawn at 1/8 or
        // 1/16 of the resolution instead of 1/4, so ten sheets on screen cost little to draw and to keep.
        levelsOfDetail = 9
        levelsOfDetailBias = 4
        tileSize = CGSize(width: 512, height: 512)
        isOpaque = !overlaying
        backgroundColor = overlaying ? nil : painter.baseColor.shown(tint: paperTint, dark: dark).cgColor
        needsDisplayOnBoundsChange = true
    }

    override init(layer: Any) {
        let other = layer as? ReaderTiledLayer
        painter = other?.painter
        layoutScale = other?.layoutScale ?? 1
        layoutHeight = other?.layoutHeight ?? 0
        tint = other?.tint
        dark = other?.dark
        progress = other?.progress ?? TileProgress()
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        painter = nil
        layoutScale = 1
        layoutHeight = 0
        tint = nil
        dark = nil
        progress = TileProgress()
        super.init(coder: coder)
    }

    /// New tiles fade in over what is there (the coarser level of detail while zooming, the old tint, the paper)
    /// instead of popping in. Short, so that the page is sharp right after a zoom; Core Animation animates the tiles on
    /// its own (it costs no drawing). Was 0 since the first version, for no recorded reason.
    static let fade: CFTimeInterval = 0.18

    override class func fadeDuration() -> CFTimeInterval { fade }

    override func draw(in context: CGContext) {
        progress.begin()
        defer { progress.end() }
        guard let painter, layoutScale > 0 else { return }
        // On iOS, Core Animation hands layers a context in their own top-left, y-down coordinates
        // (Apple's tiled PDF samples rely on it). Should it ever be y-up, flip it so the sheet stays upright.
        if context.ctm.d > 0 {
            context.translateBy(x: 0, y: layoutHeight)
            context.scaleBy(x: 1, y: -1)
        }
        let clip = context.boundingBoxOfClipPath
        let clipInPoints = CGRect(x: clip.minX / layoutScale, y: clip.minY / layoutScale,
                                  width: clip.width / layoutScale, height: clip.height / layoutScale)
        if let dark, drawTinted(in: context, clip: clip, clipInPoints: clipInPoints, painter: painter, tint: nil, dark: dark) { return }
        if dark == nil, let tint, drawTinted(in: context, clip: clip, clipInPoints: clipInPoints, painter: painter, tint: tint) { return }
        context.scaleBy(x: layoutScale, y: layoutScale)
        painter.draw(in: context, clip: clipInPoints, annotations: true)
    }

    /// Renders the tile (`clip`, layer units, y down) into an sRGB bitmap at the context's pixel density, tints its
    /// pixels — or turns them dark, the page's photos left as they are — and draws the result in place. False if no
    /// bitmap could be made (then the tile is drawn as it is).
    private func drawTinted(in context: CGContext, clip: CGRect, clipInPoints: CGRect, painter: ReaderSheetPainter,
                            tint: PaperTint.Table?, dark: ReaderInvert.Table? = nil) -> Bool {
        let device = context.userSpaceToDeviceSpaceTransform
        let density = max(hypot(device.a, device.b), hypot(device.c, device.d))
        guard density > 0, clip.width > 0, clip.height > 0, clip.width.isFinite, clip.height.isFinite else { return false }
        let width = Int(saturating: (clip.width * density).rounded(.up)), height = Int(saturating: (clip.height * density).rounded(.up))
        guard width > 0, height > 0, width <= 4096, height <= 4096,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                         | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
        // Layer space (y down) onto the bitmap (y up; its first row in memory is the tile's top).
        bitmap.translateBy(x: 0, y: CGFloat(height))
        bitmap.scaleBy(x: CGFloat(width) / clip.width, y: -CGFloat(height) / clip.height)
        bitmap.translateBy(x: -clip.minX, y: -clip.minY)
        bitmap.scaleBy(x: layoutScale, y: layoutScale)
        painter.draw(in: bitmap, clip: clipInPoints, annotations: true)
        guard let pixels = bitmap.data else { return false }
        if let dark {
            // The photos in layer units, then in this bitmap's pixels (its first row is the tile's top).
            let photos = painter.keptPhotoRects().map {
                CGRect(x: $0.minX * layoutScale, y: $0.minY * layoutScale, width: $0.width * layoutScale, height: $0.height * layoutScale)
            }
            dark.apply(to: pixels, width: width, height: height, bytesPerRow: bitmap.bytesPerRow, order: .bgra,
                       keep: ReaderInvert.pixelRects(photos, clip: clip, width: width, height: height))
        } else {
            tint?.apply(to: pixels, width: width, height: height, bytesPerRow: bitmap.bytesPerRow, order: .bgra)
        }
        guard let image = bitmap.makeImage() else { return false }
        // An image is drawn with its top row at the rect's larger y: flipped, so that it lands upright in y down.
        context.saveGState()
        context.translateBy(x: 0, y: clip.minY + clip.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .none
        context.draw(image, in: clip)
        context.restoreGState()
        return true
    }
}

/// One sheet in the underlay, in layout coordinates. Page sheets render through a tiled layer;
/// blank sheets are just their colour. The corners are rounded on screen (only here, not in exports or
/// thumbnails) by four small corner shapes in the colour around the sheets above the content — vector
/// shapes, so they stay sharp at any zoom, and no rounded mask (which would cost an offscreen pass while
/// scrolling). Only over a picture or the glow, which no flat shape can match, the layer clips its corners.
final class ReaderSheetView: UIView {
    private(set) var kind: ReaderSheetKind
    private(set) var size: CGSize
    private var tiledLayer: ReaderTiledLayer?
    /// The layer of the previous paper tint, kept under the new one until the new tiles are there (cross-fade).
    private var retiringLayer: ReaderTiledLayer?
    /// Longest a retiring layer is kept (seconds): a sheet whose tiles are not drawn (out of view) lets go of it.
    private static let retireTimeout: CFTimeInterval = 3
    private var cornerLayers: [CAShapeLayer] = []
    /// Corner radius in layout units (the view's own coordinates).
    private var cornerRadius: CGFloat = 0
    private var cornerGeometry: (size: CGSize, radius: CGFloat)?
    /// What surrounds the sheet on screen, which the corner shapes are filled with; nil: a picture or a glow lies
    /// behind the sheet (ReaderBackdropView), so the corners are clipped instead (the layer's own rounded corners).
    private var cornerFill: UIColor? = .black
    /// The sheet's stickers, one layer each above the page (below the corner shapes); the view is in layout units.
    private let stickerLayer: CALayer = {
        let layer = CALayer()
        layer.zPosition = 5
        return layer
    }()
    private var shownStickers: [ReaderSticker] = []
    private var hiddenSticker: String?
    private var stickerDarkTint: Double?

    /// Shows `stickers` (pictures from the document `directory`); `hidden` is left out (it is being moved). `darkTint`
    /// (the dark sheet's paper tint, nil while light): a sticker covering the sheet (a scanned page) is shown dark as
    /// the sheet is, so the ink (light on the dark sheet) stays readable on it, as in the page overview.
    func setStickers(_ stickers: [ReaderSticker], directory: URL, hidden: String?, darkTint: Double? = nil) {
        guard stickers != shownStickers || hidden != hiddenSticker || darkTint != stickerDarkTint else { return }
        shownStickers = stickers
        hiddenSticker = hidden
        stickerDarkTint = darkTint
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if stickerLayer.superlayer == nil { layer.addSublayer(stickerLayer) }
        stickerLayer.frame = bounds
        var layers = stickerLayer.sublayers ?? []
        while layers.count < stickers.count {
            let added = CALayer()
            added.contentsGravity = .resize
            added.minificationFilter = .trilinear
            stickerLayer.addSublayer(added)
            layers.append(added)
        }
        let unit = CGRect(origin: .zero, size: CGSize(width: bounds.width, height: bounds.height))
        for (index, item) in layers.enumerated() {
            guard index < stickers.count else {
                item.removeFromSuperlayer()
                continue
            }
            let sticker = stickers[index]
            let rect = sticker.rect(in: unit)
            if let darkTint, ReaderInvert.stickerIsPage(rect, sheet: bounds.size) {
                item.contents = ReaderStickerArt.darkImage(sticker.image, in: directory, tint: darkTint)
                    ?? ReaderStickerArt.image(sticker.image, in: directory)
            } else {
                item.contents = ReaderStickerArt.image(sticker.image, in: directory)
            }
            item.frame = rect
            item.isHidden = sticker.id == hidden
        }
    }

    /// Animated stickers: those in `frames` (by sticker id) play as their layer's contents, below the ink like the
    /// picture and following the sheet; the others show their picture (the first frame). Core Animation plays them
    /// (nothing on the main thread); a layer already playing the same frames goes on undisturbed.
    func setStickerFrames(_ frames: [String: StickerFrames]) {
        guard let layers = stickerLayer.sublayers else { return }
        for (index, item) in layers.enumerated() where index < shownStickers.count {
            let wanted = frames[shownStickers[index].id]
            let current = item.value(forKey: "stickerFrames") as? StickerFrames
            if wanted === current, (wanted != nil) == (item.animation(forKey: "frames") != nil) { continue }
            item.removeAnimation(forKey: "frames")
            item.setValue(wanted, forKey: "stickerFrames")
            if let wanted { item.add(wanted.animation(), forKey: "frames") }
        }
    }

    func setCornerRadius(_ radius: CGFloat) {
        guard radius != cornerRadius else { return }
        cornerRadius = radius
        updateCorners()
        if layer.shadowPath != nil {
            layer.shadowPath = Self.outline(bounds, radius: radius, spine: spineEdge)
        }
    }

    /// `outline`: a fine edge around the sheet (ReaderBackdropView.sheetOutline), nil for none. One layout unit wide,
    /// drawn by the layer above its content and following its rounded corners.
    func setCornerFill(_ fill: UIColor?, outline: UIColor? = nil) {
        layer.borderColor = outline?.cgColor
        layer.borderWidth = outline == nil ? 0 : 1
        guard fill != cornerFill else { return }
        cornerFill = fill
        cornerGeometry = nil
        updateCorners()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if stickerLayer.superlayer != nil, stickerLayer.frame != bounds {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            stickerLayer.frame = bounds
            CATransaction.commit()
        }
        updateCorners()
    }

    /// The edge at the spine of a spread in the book (ReaderBook.spineEdge): its corners are square there.
    private(set) var spineEdge: ReaderBook.SpineEdge = .none

    func setSpineEdge(_ edge: ReaderBook.SpineEdge) {
        guard edge != spineEdge else { return }
        spineEdge = edge
        cornerGeometry = nil
        updateCorners()
        if layer.shadowPath != nil { layer.shadowPath = Self.outline(bounds, radius: cornerRadius, spine: edge) }
    }

    /// A sheet's outline: rounded as on screen (the same curve as the corner shapes), square at the spine edge.
    static func outline(_ rect: CGRect, radius: CGFloat, spine: ReaderBook.SpineEdge) -> CGPath {
        let corner = min(max(radius, 0), rect.width / 2, rect.height / 2)
        let rounded = UIBezierPath(roundedRect: rect, cornerRadius: corner).cgPath
        let half: CGRect
        switch spine {
        case .none: return rounded
        case .left: half = CGRect(x: rect.minX, y: rect.minY, width: rect.width / 2, height: rect.height)
        case .right: half = CGRect(x: rect.midX, y: rect.minY, width: rect.width / 2, height: rect.height)
        }
        return rounded.union(CGPath(rect: half, transform: nil))
    }

    /// The corners (top left, top right, bottom left, bottom right) that are round.
    private var roundCorners: [Bool] {
        switch spineEdge {
        case .none: return [true, true, true, true]
        case .left: return [false, true, false, true]
        case .right: return [true, false, true, false]
        }
    }

    private func updateCorners() {
        let size = bounds.size
        let radius = min(cornerRadius, size.width / 2, size.height / 2)
        if let geometry = cornerGeometry, geometry.size == size, geometry.radius == radius { return }
        cornerGeometry = (size, radius)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let cornerFill, radius > 0.5, size.width > 0, size.height > 0 else {
            cornerLayers.forEach { $0.isHidden = true }
            let clipped = cornerFill == nil && radius > 0.5
            layer.cornerCurve = .continuous
            layer.cornerRadius = clipped ? radius : 0
            layer.masksToBounds = clipped
            switch spineEdge {
            case .none: layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            case .left: layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
            case .right: layer.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
            }
            return
        }
        layer.cornerRadius = 0
        layer.masksToBounds = false
        if cornerLayers.isEmpty {
            cornerLayers = (0..<4).map { _ in
                let corner = CAShapeLayer()
                corner.fillRule = .evenOdd
                corner.masksToBounds = true
                corner.zPosition = 10
                layer.addSublayer(corner)
                return corner
            }
        }
        // A continuous ("squircle") corner reaches about 1.53 radii along each edge.
        let extent = min(radius * 1.6, size.width / 2, size.height / 2)
        let rounded = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: radius).cgPath
        let origins = [CGPoint(x: 0, y: 0), CGPoint(x: size.width - extent, y: 0),
                       CGPoint(x: 0, y: size.height - extent), CGPoint(x: size.width - extent, y: size.height - extent)]
        for (corner, origin) in zip(cornerLayers, origins) {
            let box = CGRect(origin: .zero, size: CGSize(width: extent, height: extent))
            corner.frame = CGRect(origin: origin, size: box.size)
            // Black where the corner box lies outside the rounded sheet (even-odd). The rectangle reaches
            // past the box and the box's bounds cut it, so the box's outer edges are as hard as the sheet's
            // own: no anti-aliased grey hairline where the black corner meets the black surroundings.
            let path = CGMutablePath()
            path.addRect(box.insetBy(dx: -extent, dy: -extent))
            path.addPath(rounded, transform: CGAffineTransform(translationX: -origin.x, y: -origin.y))
            corner.path = path
            corner.fillColor = cornerFill.cgColor
            corner.isHidden = false
        }
        // Square at the spine of a spread: no corner shapes there.
        for (corner, round) in zip(cornerLayers, roundCorners) where !round { corner.isHidden = true }
    }

    /// The paper tint the sheet is shown with (PaperTint; 0: white).
    private(set) var paperTint: Double = 0
    /// The sheet is shown dark ("Dunkles Blatt im Dunkelmodus"; ReaderInvert).
    private(set) var dark = false

    init(kind: ReaderSheetKind, size: CGSize, frame: CGRect, source: ReaderPDFSource?, displayScale: CGFloat,
         paperTint: Double = 0, dark: Bool = false) {
        self.kind = kind
        self.size = size
        super.init(frame: frame)
        isUserInteractionEnabled = false
        configure(kind: kind, size: size, frame: frame, source: source, displayScale: displayScale, paperTint: paperTint, dark: dark)
    }

    /// A soft light glow around the sheet (`color` nil: none), `radius` in layout units — so that a dark sheet is seen to
    /// lie on the dark ground. Drawn by the layer's shadow along a fixed path (no offscreen pass); not where the corners
    /// are clipped (a picture or the glow behind the sheets), which the fine edge then marks alone.
    func setHalo(_ color: UIColor?, radius: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let color, radius > 0 else {
            if layer.shadowOpacity != 0 { layer.shadowOpacity = 0 }
            layer.shadowPath = nil
            return
        }
        layer.shadowColor = color.cgColor
        layer.shadowOpacity = 1
        layer.shadowRadius = radius
        layer.shadowOffset = .zero
        layer.shadowPath = Self.outline(bounds, radius: cornerRadius, spine: spineEdge)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Updates the view; the tiled layer is replaced only if the sheet's content or the paper tint changed. A new
    /// tint cross-fades: the new layer lies over the old one, its tiles fade in as they are drawn, and the old one goes
    /// once they are all there. A new content (a structural edit) replaces the layer at once — the old one would show
    /// the sheet as it was.
    func configure(kind: ReaderSheetKind, size: CGSize, frame: CGRect, source: ReaderPDFSource?, displayScale: CGFloat,
                   paperTint: Double = 0, dark: Bool = false) {
        let lookChanged = paperTint != self.paperTint || dark != self.dark
        let contentChanged = kind != self.kind || size != self.size || lookChanged
            || (tiledLayer == nil && needsTiles(kind))
        let tintOnly = kind == self.kind && size == self.size && lookChanged && tiledLayer != nil
            && self.frame == frame
        self.kind = kind
        self.size = size
        self.paperTint = paperTint
        self.dark = dark
        if self.frame != frame {
            self.frame = frame
            if layer.shadowPath != nil {
                layer.shadowPath = Self.outline(bounds, radius: cornerRadius, spine: spineEdge)
            }
        }
        switch kind {
        case let .blank(_, fill, .none):
            retire()
            tiledLayer?.removeFromSuperlayer()
            tiledLayer = nil
            backgroundColor = fill.shown(tint: paperTint, dark: dark).uiColor
        case .page, .blank:
            // A page, or a blank sheet with a template: drawn in tiles.
            if case let .blank(_, fill, _) = kind {
                backgroundColor = fill.shown(tint: paperTint, dark: dark).uiColor
            } else {
                backgroundColor = ReaderColor.white.shown(tint: paperTint, dark: dark).uiColor
            }
            if contentChanged {
                let layer = ReaderTiledLayer(painter: ReaderSheetPainter(kind: kind, size: size, source: source),
                                             layoutScale: frame.width / size.width, paperTint: paperTint, dark: dark,
                                             overlaying: tintOnly)
                layer.contentsScale = displayScale
                layer.frame = bounds
                if tintOnly, let old = tiledLayer {
                    // The layer underneath is the last one whose tiles were all there; one replaced again before it
                    // caught up goes at once.
                    if retiringLayer == nil { retiringLayer = old } else { old.removeFromSuperlayer() }
                    self.layer.insertSublayer(layer, above: retiringLayer)
                    tiledLayer = layer
                    watchRetirement(of: layer, since: CACurrentMediaTime())
                } else {
                    retire()
                    tiledLayer?.removeFromSuperlayer()
                    self.layer.addSublayer(layer)
                    tiledLayer = layer
                }
                layer.setNeedsDisplay()
            } else if let tiledLayer, tiledLayer.frame != bounds {
                tiledLayer.frame = bounds
            }
        }
        updateCorners()
    }

    /// The page's tiles are drawn and faded in (a plain blank sheet has none to wait for): the book takes the pictures
    /// of a turn away once the sheets under them are drawn (ReaderBookTurner).
    var tilesDrawn: Bool {
        guard let tiledLayer else { return true }
        return tiledLayer.progress.isSettled(quiet: ReaderTiledLayer.fade)
    }

    /// Lets go of the layer of the previous tint.
    private func retire() {
        retiringLayer?.removeFromSuperlayer()
        retiringLayer = nil
    }

    /// Takes the old layer away once `layer`'s tiles are drawn and faded in (checked ten times a second, cheap).
    private func watchRetirement(of layer: ReaderTiledLayer, since start: CFTimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak layer] in
            guard let self, let layer, layer === self.tiledLayer, self.retiringLayer != nil else { return }
            if layer.progress.isSettled(quiet: ReaderTiledLayer.fade + 0.05) || self.window == nil
                || CACurrentMediaTime() - start > Self.retireTimeout {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.retire()
                CATransaction.commit()
            } else {
                self.watchRetirement(of: layer, since: start)
            }
        }
    }

    /// A page, or a blank sheet with a template; a plain blank sheet is just its colour.
    private func needsTiles(_ kind: ReaderSheetKind) -> Bool {
        if case .blank(_, _, .none) = kind { return false }
        return true
    }
}

// MARK: - Ink as vectors

/// Renders PencilKit strokes as Core Graphics vector geometry (no GPU, any thread). A faithful
/// approximation for pen, monoline, fountain pen and marker; pencil, crayon and watercolour become
/// plain translucent strokes.
enum ReaderInkPainter {
    /// Draws `strokes` (layout coordinates) into `context`, whose CTM maps layout coordinates to the target.
    static func draw(_ strokes: [PKStroke], in context: CGContext) {
        let light = UITraitCollection(userInterfaceStyle: .light)
        for stroke in strokes {
            draw(stroke, in: context, traits: light)
        }
    }

    private struct Style {
        var alpha: CGFloat
        var blend: CGBlendMode
        var needsLayer: Bool
    }

    private static func draw(_ stroke: PKStroke, in context: CGContext, traits: UITraitCollection) {
        let color = stroke.ink.color.resolvedColor(with: traits)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 1
        if !color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            var white: CGFloat = 0
            if color.getWhite(&white, alpha: &alpha) { red = white; green = white; blue = white }
        }
        guard alpha > 0.001 else { return }
        let opaqueColor = UIColor(red: red, green: green, blue: blue, alpha: 1).cgColor

        // Visible parts of the path: the ranges not removed by the bitmap eraser.
        let ranges: [ClosedRange<CGFloat>?] = stroke.mask == nil || stroke.maskedPathRanges.isEmpty
            ? [nil]
            : stroke.maskedPathRanges.map { Optional($0) }
        var runs: [[PKStrokePoint]] = []
        var opacitySum: CGFloat = 0
        var opacityCount: CGFloat = 0
        for range in ranges {
            var points: [PKStrokePoint] = []
            let firstWidth = stroke.path.first.map { max($0.size.width, $0.size.height) } ?? 2
            let step = min(max(firstWidth * 0.4, 0.6), 2)
            for point in stroke.path.interpolatedPoints(in: range, by: .distance(step)) {
                points.append(point)
                opacitySum += min(max(point.opacity, 0), 1)
                opacityCount += 1
            }
            if !points.isEmpty { runs.append(points) }
        }
        guard !runs.isEmpty else { return }
        let meanOpacity = opacityCount > 0 ? opacitySum / opacityCount : 1

        let style = self.style(for: stroke.ink.inkType, colorAlpha: alpha, meanOpacity: meanOpacity)
        context.saveGState()
        defer { context.restoreGState() }
        context.concatenate(stroke.transform)
        if let mask = stroke.mask {
            // The mask is in the stroke's own (pre-transform) space.
            context.addPath(mask.cgPath)
            context.clip()
        }
        if style.needsLayer {
            context.setAlpha(style.alpha)
            context.setBlendMode(style.blend)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.setAlpha(1)
            context.setBlendMode(.normal)
        }
        context.setStrokeColor(opaqueColor)
        context.setFillColor(opaqueColor)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for run in runs {
            drawRun(run, in: context)
        }
        if style.needsLayer {
            context.endTransparencyLayer()
        }
    }

    private static func style(for type: PKInkingTool.InkType, colorAlpha: CGFloat, meanOpacity: CGFloat) -> Style {
        switch type {
        case .marker:
            // Highlighter: the colour multiplies with what is below; the stroke does not darken itself.
            return Style(alpha: colorAlpha, blend: .multiply, needsLayer: true)
        case .pen, .monoline, .fountainPen:
            let alpha = colorAlpha * meanOpacity
            return Style(alpha: alpha, blend: .normal, needsLayer: alpha < 0.99)
        case .pencil:
            return Style(alpha: colorAlpha * min(max(meanOpacity, 0.35), 1) * 0.85, blend: .normal, needsLayer: true)
        case .watercolor:
            return Style(alpha: colorAlpha * 0.55, blend: .multiply, needsLayer: true)
        case .crayon:
            return Style(alpha: colorAlpha * 0.85, blend: .normal, needsLayer: true)
        default:
            let alpha = colorAlpha * meanOpacity
            return Style(alpha: alpha, blend: .normal, needsLayer: alpha < 0.99)
        }
    }

    /// One continuous part of a stroke: round-capped polylines whose width follows the points.
    private static func drawRun(_ points: [PKStrokePoint], in context: CGContext) {
        if points.count == 1 || pathLength(points) < 0.01 {
            let point = points[0]
            let diameter = max(point.size.width, point.size.height, 0.1)
            context.fillEllipse(in: CGRect(x: point.location.x - diameter / 2, y: point.location.y - diameter / 2,
                                           width: diameter, height: diameter))
            return
        }
        // Width of the nib (an ellipse of point.size, turned by the azimuth) across the direction of travel.
        func width(at index: Int) -> CGFloat {
            let point = points[index]
            let previous = points[max(index - 1, 0)].location
            let next = points[min(index + 1, points.count - 1)].location
            var dx = next.x - previous.x
            var dy = next.y - previous.y
            let length = (dx * dx + dy * dy).squareRoot()
            if length > 0 { dx /= length; dy /= length } else { dx = 1; dy = 0 }
            let normalX = -dy
            let normalY = dx
            let a = point.size.width / 2
            let b = point.size.height / 2
            let cosine = cos(point.azimuth)
            let sine = sin(point.azimuth)
            let alongU = normalX * cosine + normalY * sine
            let alongV = -normalX * sine + normalY * cosine
            return max(2 * ((a * alongU) * (a * alongU) + (b * alongV) * (b * alongV)).squareRoot(), 0.1)
        }
        // Consecutive points of similar width share one polyline; round joins hide the steps.
        var start = 0
        var startWidth = width(at: 0)
        var index = 1
        while index < points.count {
            let current = width(at: index)
            let isLast = index == points.count - 1
            if isLast || abs(current - startWidth) > max(0.08 * startWidth, 0.15) {
                context.beginPath()
                context.move(to: points[start].location)
                for position in (start + 1)...index {
                    context.addLine(to: points[position].location)
                }
                context.setLineWidth((startWidth + current) / 2)
                context.strokePath()
                start = index
                startWidth = current
            }
            index += 1
        }
    }

    private static func pathLength(_ points: [PKStrokePoint]) -> CGFloat {
        var length: CGFloat = 0
        for index in 1..<max(points.count, 1) where index < points.count {
            let a = points[index - 1].location
            let b = points[index].location
            length += ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)).squareRoot()
            if length > 0.01 { break }
        }
        return length
    }
}

// MARK: - Sheet as image (thumbnails)

enum ReaderSheetImageRenderer {
    /// A sheet with its ink as an image `width` points wide. Any thread (vector ink, no GPU).
    static func image(painter: ReaderSheetPainter, frame: ReaderSheetFrame, strokes: [PKStroke],
                      width: CGFloat, scale: CGFloat) -> UIImage? {
        guard width >= 1, width.isFinite, frame.size.width > 0 else { return nil }
        let height = max(1, (width * frame.size.height / frame.size.width).rounded())
        let size = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(scale, 1)
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { rendererContext in
            let context = rendererContext.cgContext
            let pointScale = width / frame.size.width
            context.saveGState()
            context.scaleBy(x: pointScale, y: pointScale)
            painter.draw(in: context, clip: CGRect(origin: .zero, size: frame.size), annotations: false)
            context.restoreGState()
            guard !strokes.isEmpty else { return }
            context.saveGState()
            context.clip(to: CGRect(origin: .zero, size: size))
            let layoutScale = width / frame.frame.width
            context.scaleBy(x: layoutScale, y: layoutScale)
            context.translateBy(x: -frame.frame.minX, y: -frame.frame.minY)
            ReaderInkPainter.draw(strokes, in: context)
            context.restoreGState()
        }
    }
}

extension ReaderSheetImageRenderer {
    /// The whole sheet as a PNG, `longEdge` pixels on its longer side: page content, the ink (as vector
    /// geometry, like the export) and the given correction figures (sheet layout coordinates), on opaque
    /// white with square corners. Any thread.
    /// With `rows` (layout units from the sheet's top) only those rows, in full width; `longEdge` is then
    /// the longer side of that part.
    static func png(painter: ReaderSheetPainter, frame: ReaderSheetFrame, strokes: [PKStroke],
                    figures: [ReaderReviewFigure], rows: ClosedRange<CGFloat>? = nil, longEdge: Int) -> Data? {
        let full = frame.frame.size
        let top = min(max(rows?.lowerBound ?? 0, 0), full.height)
        let bottom = min(max(rows?.upperBound ?? full.height, top), full.height)
        let size = CGSize(width: full.width, height: bottom - top)
        guard longEdge > 0, size.width > 0, size.height > 0, frame.scale > 0 else { return nil }
        let scale = CGFloat(longEdge) / max(size.width, size.height)
        let pixelSize = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: pixelSize, format: format).image { rendererContext in
            let context = rendererContext.cgContext
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(origin: .zero, size: pixelSize))
            // The sheet's layout coordinates (origin at its top-left corner), the shown rows at the top.
            context.scaleBy(x: pixelSize.width / size.width, y: pixelSize.height / size.height)
            context.translateBy(x: 0, y: -top)
            let sheetRect = CGRect(x: 0, y: top, width: size.width, height: size.height)
            context.saveGState()
            context.clip(to: sheetRect)
            context.scaleBy(x: frame.scale, y: frame.scale)
            painter.draw(in: context, clip: CGRect(x: 0, y: top / frame.scale, width: frame.size.width,
                                                   height: size.height / frame.scale), annotations: true)
            context.restoreGState()
            if !strokes.isEmpty {
                context.saveGState()
                context.clip(to: sheetRect)
                context.translateBy(x: -frame.frame.minX, y: -frame.frame.minY)
                ReaderInkPainter.draw(strokes, in: context)
                context.restoreGState()
            }
            if !figures.isEmpty {
                context.saveGState()
                context.clip(to: sheetRect)
                ReaderReviewPainter.draw(figures, in: context)
                context.restoreGState()
            }
        }
        return image.pngData()
    }
}

// MARK: - Ink as image (snapshot only)

enum ReaderInkImageRenderer {
    /// PencilKit's image rendering (Metal) has crashed on older iPads at very high render scales; above
    /// this, the strokes are enlarged geometrically instead, which gives the same pixels.
    private static let maximumScale: CGFloat = 4

    /// Renders `rect` (layout coordinates) of the ink at `scale` pixels per unit, with light appearance
    /// (in dark mode PencilKit would turn black ink white) — or dark (`dark`), as the canvas shows ink on dark
    /// sheets. Foreground only (PencilKit uses the GPU).
    static func image(of drawing: PKDrawing, from rect: CGRect, scale: CGFloat, dark: Bool = false) -> UIImage? {
        let strokes = ReaderInkEditor.strokes(of: drawing, intersecting: rect)
        guard !strokes.isEmpty, rect.width > 0, rect.height > 0, scale > 0 else { return nil }
        var visible = PKDrawing(strokes: strokes)
        var source = rect
        var renderScale = scale
        if scale > maximumScale {
            let factor = scale / maximumScale
            visible = visible.transformed(using: CGAffineTransform(scaleX: factor, y: factor))
            source = CGRect(x: rect.minX * factor, y: rect.minY * factor, width: rect.width * factor, height: rect.height * factor)
            renderScale = maximumScale
        }
        var image: UIImage?
        UITraitCollection(userInterfaceStyle: dark ? .dark : .light).performAsCurrent {
            image = visible.image(from: source, scale: renderScale)
        }
        return image
    }
}

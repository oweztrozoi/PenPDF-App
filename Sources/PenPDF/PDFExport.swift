//
//  PDFExport.swift
//  PenPDF
//
//  Writes a PDF with the reader's sheets and ink, renders library thumbnails, and tells whether a
//  document has notes at all. Layout and file conventions: see ReaderModel.swift.
//
//  Pages: a sheet exactly as high as its original format (within rounding) becomes one page exactly as
//  before (its own size). Every part of a divided sheet ("Seite trennen") becomes a page of its own. A
//  sheet taller than its format is cut into pieces, at the latest place that cuts through no ink and
//  preferably runs through inserted room or a one-colour row of the page (hard at the format height if
//  there is none; ReaderPaging.swift). Every piece, and every part lower than its format, goes top-aligned
//  onto a page of the original format, the rest of the page filled with the colour the sheet continues
//  with there (white on a normal page). Page breaks of older versions count as divided sheets.
//  Page slices are drawn as vectors (the original page content clipped and moved into place; text stays
//  text), inserted room and blank pages as filled rectangles, and the ink as vector geometry built from
//  the strokes' paths (ReaderInkPainter) — no PencilKit image rendering, so this works on any thread and
//  while the app is in the background. Strokes and corrections across a cut are drawn on both pages,
//  clipped. Claude's corrections are drawn (vectors, the text as text) when they are shown in the reader.
//  Kept: metadata, the outline (entries point to the first page of the first sheet showing their page;
//  positions are kept for pages exported unchanged), URL links and links to pages (they jump to the top
//  of the target sheet's first page).
//  The table of contents of the document (outline.json, OutlineModel.swift) replaces the original outline when there is
//  one: its entries lead to the first page of their sheet as exported (after moving and inserting); of a part of the
//  document only the entries whose sheet is in it. `PDFExportOptions` leaves out ink, page content, stickers, review
//  marks, paper colours or bookmarks (the export sheet); its default draws everything, as always.
//  Lost: editable form fields (they stay visible), other annotations become part of the page, named
//  destinations, page labels, tagged structure, attachments and JavaScript.
//

import CoreGraphics
import Foundation
import PDFKit
import PencilKit
import UIKit

/// The bytes of layout.json, ink.drawing and review.json that belong together (nil: no such file).
struct ReaderSnapshot {
    let layout: Data
    let ink: Data?
    let review: Data?

    init(layout: Data, ink: Data?, review: Data? = nil) {
        self.layout = layout
        self.ink = ink
        self.review = review
    }
}

enum PDFExport {
    enum ExportError: LocalizedError {
        case unreadable
        case locked
        case notesUnreadable
        case cannotWrite
        case snapshotInvalid
        case notesExist
        case cancelled

        var errorDescription: String? {
            switch self {
            case .unreadable:
                return tr("Die PDF-Datei konnte nicht gelesen werden.")
            case .locked:
                return tr("Die PDF-Datei ist mit einem Passwort geschützt und kann nicht exportiert werden.")
            case .notesUnreadable:
                return tr("Die Notizen zu dieser PDF-Datei konnten nicht gelesen werden.")
            case .cannotWrite:
                return tr("Die PDF-Datei mit den Notizen konnte nicht gespeichert werden.")
            case .snapshotInvalid:
                return tr("Die gespeicherten Notizen sind beschädigt oder passen nicht zu dieser PDF-Datei.")
            case .notesExist:
                return tr("Zu diesem Dokument gibt es schon Notizen; sie werden nicht überschrieben.")
            case .cancelled:
                return tr("Der Export wurde abgebrochen.")
            }
        }
    }

    /// Writes a copy of the original with the ink burned in (pages: see the top of this file). Reads
    /// layout.json / ink.drawing (or the legacy per-page ink) and review.json itself. Any thread; throws
    /// on failure; writes atomically. Returns exactly the consistent pair of layout and ink contents it
    /// rendered from (for the legacy format: the contents those files get when the document is next
    /// opened), and the review.json it read. With `sheetIDs` only those sheets are written, in the document's order
    /// ("Seiten" → "Exportieren"): links and outline entries only where they lead to a page that is written (the
    /// outline of the original is left out then).
    @discardableResult
    ///
    /// `options` (default: everything) chooses what is drawn and which sheets (`sheetRange`, besides `sheetIDs`);
    /// `progress` is told the share done (0…1) after every sheet and stops the export (`ExportError.cancelled`) by
    /// returning false. Reads only: no file of the document is changed.
    static func writeAnnotatedPDF(original: URL, directory: URL, to destination: URL,
                                  sheetIDs: Set<String>? = nil, options: PDFExportOptions = .full,
                                  progress: ((Double) -> Bool)? = nil) throws -> ReaderSnapshot {
        let source: ReaderPDFSource
        do {
            source = try ReaderPDFSource(url: original)
        } catch ReaderPDFSource.OpenError.locked {
            throw ExportError.locked
        } catch {
            throw ExportError.unreadable
        }
        let sizes = (0..<source.pageCount).map { source.displaySize(ofPage: $0) }
        let pageSize: (Int) -> CGSize = { index in index >= 0 && index < sizes.count ? sizes[index] : ReaderLayoutMetrics.a4 }
        let snapshot: ReaderStorage.Snapshot
        do {
            snapshot = try ReaderStorage.read(directory: directory, pageCount: source.pageCount, pageSize: pageSize,
                                              requireConsistency: true)
        } catch {
            throw ExportError.notesUnreadable
        }
        guard var drawing = snapshot.drawing else { throw ExportError.notesUnreadable }
        var layout = snapshot.layout
        // Page breaks of an older version: divided sheets, as the reader will make them when it opens the
        // document (the files stay as they are here).
        var legacySplits: [ReaderSheetSplit] = []
        if let conversion = ReaderStructure.convertingLegacyBreaks(layout: layout, drawing: drawing, pageSize: pageSize) {
            layout = conversion.result.layout
            drawing = conversion.result.drawing
            legacySplits = conversion.splits
        }
        let geometry = ReaderGeometry(layout: layout, pageSize: pageSize)
        guard !layout.sheets.isEmpty, geometry.frames.count == layout.sheets.count else { throw ExportError.unreadable }
        let includedIndices = Set(layout.sheets.indices.filter { index in
            (sheetIDs.map { $0.contains(layout.sheets[index].id) } ?? true) && (options.sheetRange.map { $0.contains(index) } ?? true)
        })
        guard !includedIndices.isEmpty else { throw ExportError.unreadable }
        let partial = includedIndices.count < layout.sheets.count
        /// The sheet as drawn: without stickers, without paper colour and template, as the options say.
        func drawn(_ sheet: ReaderSheet) -> ReaderSheet {
            var sheet = sheet
            if !options.stickers { sheet.stickers = [] }
            if !options.paper {
                switch sheet.kind {
                case let .blank(size, _, _): sheet.kind = .blank(size: size, fill: .white, pattern: nil)
                case let .page(index, segments):
                    sheet.kind = .page(index: index, segments: segments.map { segment in
                        if case let .space(height, _) = segment { return .space(height: height, fill: .white) }
                        return segment
                    })
                }
            }
            return sheet
        }
        var done = 0
        func report() throws {
            guard let progress else { return }
            if !progress(Double(done) / Double(max(includedIndices.count * 2, 1))) { throw ExportError.cancelled }
        }

        // Write next to the destination (same volume), then swap the finished file in.
        let fileManager = FileManager.default
        let workDirectory = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                appropriateFor: destination, create: true)
        defer { try? fileManager.removeItem(at: workDirectory) }
        let temporaryURL = workDirectory.appendingPathComponent(UUID().uuidString + ".pdf")

        let info = source.withKitDocument { documentInfo(of: $0) } ?? [kCGPDFContextCreator as String: "PenPDF"]
        guard let context = CGContext(temporaryURL as CFURL, mediaBox: nil, info as CFDictionary) else {
            throw ExportError.cannotWrite
        }

        // The first sheet showing each original page: target of links and outline entries.
        var firstSheetOfPage: [Int: Int] = [:]
        for (index, sheet) in layout.sheets.enumerated() where includedIndices.contains(index) {
            if let page = sheet.pdfPageIndex, firstSheetOfPage[page] == nil { firstSheetOfPage[page] = index }
        }
        let strokesBySheet = bucketStrokes(of: drawing, into: geometry)
        try report()

        // Claude's corrections, if they are shown.
        let reviewData = try? Data(contentsOf: ReaderReviewStore.url(in: directory))
        var marksBySheet: [String: [ReaderReviewMark]] = [:]
        if options.reviewMarks, let reviewData, let review = ReaderReviewStore.decode(reviewData), review.visible {
            let marks = review.marks.map { mark in legacySplits.reduce(mark) { $0.split(by: $1) } }
            marksBySheet = Dictionary(grouping: marks, by: \.sheetID)
        }

        // The pages of every sheet (layout units from its top) and the first output page of each sheet.
        var plans: [[ClosedRange<CGFloat>]] = []
        var firstPageOfSheet: [Int] = []
        var pageTotal = 0
        for (index, sheet) in layout.sheets.enumerated() {
            guard includedIndices.contains(index) else {
                plans.append([])
                firstPageOfSheet.append(pageTotal)
                continue
            }
            let frame = geometry.frames[index]
            let painter = ReaderSheetPainter(sheet: drawn(sheet), size: frame.size, source: source, directory: directory)
            let pieces = autoreleasepool {
                ReaderPaginator.pieces(of: sheet, frame: frame, painter: painter,
                                       formatHeight: sheet.formatSize(pageSize: pageSize).height * frame.scale,
                                       strokes: strokesBySheet[index])
            }
            plans.append(pieces.isEmpty ? [0...frame.frame.height] : pieces)
            firstPageOfSheet.append(pageTotal)
            pageTotal += plans[index].count
            done += 1
            try report()
        }

        for (index, sheet) in layout.sheets.enumerated() where includedIndices.contains(index) {
            let frame = geometry.frames[index]
            let painter = ReaderSheetPainter(sheet: drawn(sheet), size: frame.size, source: source, directory: directory)
            let marks = marksBySheet[sheet.id] ?? []
            var figures: [ReaderReviewFigure] = []
            if !marks.isEmpty {
                // Labels placed as in the reader: away from printed content and ink where possible.
                var occupied = painter.contentGrid(layoutSize: frame.frame.size)
                occupied.formUnion(.ink(of: strokesBySheet[index], sheetFrame: frame.frame))
                figures = ReaderReviewPainter.figures(for: marks, sheetSize: frame.frame.size, occupied: occupied)
            }
            let pieces = plans[index]
            // A sheet as high as its format keeps its own size; pieces and lower parts go onto pages of the
            // original format.
            let format = sheet.formatSize(pageSize: pageSize)
            let fitsExactly = pieces.count == 1
                && frame.size.height >= format.height - ReaderPaging.fitTolerance / max(frame.scale, 0.0001)
            let pageBox = fitsExactly ? frame.size : format
            for (position, piece) in pieces.enumerated() {
                autoreleasepool {
                    let top = pieces.count == 1 ? 0 : piece.lowerBound / frame.scale
                    let bottom = pieces.count == 1 ? frame.size.height : piece.upperBound / frame.scale
                    var mediaBox = CGRect(origin: .zero, size: pageBox)
                    let mediaBoxData = withUnsafeBytes(of: &mediaBox) { Data($0) } as CFData
                    context.beginPDFPage([kCGPDFContextMediaBox as String: mediaBoxData] as CFDictionary)
                    drawPiece(top: top, bottom: bottom, frame: frame, painter: options.pageContent ? painter : nil,
                              strokes: options.ink ? strokesBySheet[index] : [], figures: figures, pageSize: pageBox,
                              white: !options.pageContent && options.whiteBackground, in: context)
                    if position == 0 {
                        context.addDestination(destinationName(forSheet: index) as CFString, at: CGPoint(x: 0, y: pageBox.height))
                    }
                    if options.pageContent, case let .page(pageIndex, segments) = sheet.kind {
                        addLinks(ofPage: pageIndex, segments: segments, piece: top...bottom, pageHeight: pageBox.height,
                                 source: source, firstSheetOfPage: firstSheetOfPage, context: context)
                    }
                    context.endPDFPage()
                }
            }
            done += 1
            try report()
        }

        if options.bookmarks {
            // The document's own table of contents, else the original outline (moved to where its pages went).
            let refs = layout.sheets.map { OutlineSheetRef(id: $0.id, page: $0.pdfPageIndex) }
            let pageOfSheet: (Int) -> Int? = { index in
                includedIndices.contains(index) && index < firstPageOfSheet.count ? firstPageOfSheet[index] + 1 : nil
            }
            if let own = OutlineStore.load(in: directory) {
                if let tree = OutlinePDF.dictionary(own.exportTree(sheets: refs, pageOfSheet: pageOfSheet)) {
                    CGPDFContextSetOutline(context, tree)
                }
            } else if !partial, let outline = outline(of: source, layout: layout, plans: plans, firstSheetOfPage: firstSheetOfPage,
                                                      firstPageOfSheet: firstPageOfSheet, pageSize: pageSize) {
                CGPDFContextSetOutline(context, outline)
            } else if partial, let nodes = source.withKitDocument({ OutlinePDF.nodes(of: $0) }),
                      let model = OutlineModel.fromPDF(nodes, sheets: refs),
                      let tree = OutlinePDF.dictionary(model.exportTree(sheets: refs, pageOfSheet: pageOfSheet)) {
                CGPDFContextSetOutline(context, tree)
            }
        }
        context.closePDF()

        guard let written = CGPDFDocument(temporaryURL as CFURL), written.numberOfPages == pageTotal else {
            throw ExportError.cannotWrite
        }
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: temporaryURL)
        } else {
            try fileManager.moveItem(at: temporaryURL, to: destination)
        }
        return ReaderSnapshot(layout: snapshot.layoutData, ink: snapshot.inkData, review: reviewData)
    }

    /// Draws the part `top…bottom` (points from the sheet's top) of a sheet onto the current page, at its
    /// top edge; below it the page is filled with the colour the sheet continues with. For a piece that is
    /// the whole sheet on a page of the sheet's size this is the same as drawing the sheet.
    /// Without a painter (only the notes) nothing of the sheet is drawn: the page stays transparent, or white (`white`).
    private static func drawPiece(top: CGFloat, bottom: CGFloat, frame: ReaderSheetFrame, painter: ReaderSheetPainter?,
                                  strokes: [PKStroke], figures: [ReaderReviewFigure], pageSize: CGSize, white: Bool = false,
                                  in context: CGContext) {
        let size = frame.size
        let height = bottom - top
        let isWholeSheet = top <= 0.001 && abs(bottom - size.height) <= 0.001 && abs(pageSize.height - size.height) <= 0.001
        context.saveGState()
        // Page space: points, origin top-left, y down.
        context.translateBy(x: 0, y: pageSize.height)
        context.scaleBy(x: 1, y: -1)
        if white {
            context.saveGState()
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(origin: .zero, size: pageSize))
            context.restoreGState()
        }
        if !isWholeSheet {
            if let painter, height < pageSize.height - 0.001 {
                // Reaching under the piece's lower edge by a hair, so no seam can show between piece and fill.
                let overlap = min(0.5, height)
                context.saveGState()
                context.setShouldAntialias(false)
                context.setFillColor(painter.dominantColor(ofRowAbove: bottom).cgColor)
                context.fill(CGRect(x: 0, y: height - overlap, width: pageSize.width, height: pageSize.height - height + overlap))
                context.restoreGState()
            }
            context.saveGState()
            context.clip(to: CGRect(x: 0, y: 0, width: size.width, height: height))
            // The sheet in points again, moved up so the piece starts at the page's top edge.
            context.translateBy(x: 0, y: -top)
        }
        let pieceRect = CGRect(x: 0, y: top, width: size.width, height: height)
        painter?.draw(in: context, clip: pieceRect, annotations: true)
        if !strokes.isEmpty {
            context.saveGState()
            context.clip(to: pieceRect)
            context.scaleBy(x: 1 / frame.scale, y: 1 / frame.scale)
            context.translateBy(x: -frame.frame.minX, y: -frame.frame.minY)
            ReaderInkPainter.draw(strokes, in: context)
            context.restoreGState()
        }
        if !figures.isEmpty {
            context.saveGState()
            context.clip(to: pieceRect)
            // The sheet's layout coordinates.
            context.scaleBy(x: 1 / frame.scale, y: 1 / frame.scale)
            ReaderReviewPainter.draw(figures, in: context)
            context.restoreGState()
        }
        if !isWholeSheet { context.restoreGState() }
        context.restoreGState()
    }

    /// Puts a snapshot into a document directory that has no notes yet (freshly downloaded original),
    /// so the document opens editable with that ink, layout (divided sheets included: they come back as
    /// parts that can be joined; page breaks of an older version are kept as they are and become divided
    /// sheets when the document is opened) and review marks.
    /// Validates that layout and ink decode and that the layout fits the original at `original` (page
    /// count); throws otherwise and leaves the directory untouched. layout.json is written anew (digest,
    /// stroke count and "modified" computed for exactly these bytes of ink), so the reader accepts the pair
    /// as-is; review.json is written as given (dropped if it does not decode; a review.json already in the
    /// directory is removed when the snapshot has none). `hasAnnotations` is true afterwards whenever the
    /// snapshot holds ink, a changed layout or review marks. Any thread.
    static func restore(_ snapshot: ReaderSnapshot, original: URL, into directory: URL) throws {
        let source: ReaderPDFSource
        do {
            source = try ReaderPDFSource(url: original)
        } catch ReaderPDFSource.OpenError.locked {
            throw ExportError.locked
        } catch {
            throw ExportError.unreadable
        }
        guard let pair = ReaderStorage.decodePair(layoutData: snapshot.layout, inkData: snapshot.ink,
                                                  pageCount: source.pageCount) else {
            throw ExportError.snapshotInvalid
        }
        // Never overwrite notes; files without any notes (an untouched document) may be replaced.
        guard !ReaderStorage.hasAnnotations(directory: directory) else { throw ExportError.notesExist }
        let sizes = (0..<source.pageCount).map { source.displaySize(ofPage: $0) }
        let pageSize: (Int) -> CGSize = { index in index >= 0 && index < sizes.count ? sizes[index] : ReaderLayoutMetrics.a4 }
        let inkData = snapshot.ink.flatMap { $0.isEmpty ? nil : $0 } ?? pair.drawing.dataRepresentation()
        let files: (layoutData: Data, inkData: Data)
        do {
            files = try ReaderStorage.encode(layout: pair.layout, drawing: pair.drawing, inkData: inkData,
                                             pageCount: source.pageCount, pageSize: pageSize)
        } catch {
            throw ExportError.snapshotInvalid
        }
        let fileManager = FileManager.default
        let inkURL = ReaderStorage.inkURL(in: directory)
        let layoutURL = ReaderStorage.layoutURL(in: directory)
        let reviewURL = ReaderReviewStore.url(in: directory)
        let review = snapshot.review.flatMap { data in ReaderReviewStore.decode(data) != nil ? data : nil }
        let previousReview = try? Data(contentsOf: reviewURL)
        func restoreReview() {
            if let previousReview {
                try? previousReview.write(to: reviewURL, options: .atomic)
            } else {
                try? fileManager.removeItem(at: reviewURL)
            }
        }
        // The marks first: a failure here leaves everything as it was.
        do {
            if let review {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                try review.write(to: reviewURL, options: .atomic)
            } else if fileManager.fileExists(atPath: reviewURL.path) {
                try fileManager.removeItem(at: reviewURL)
            }
        } catch {
            restoreReview()
            throw ExportError.cannotWrite
        }
        let previousInk = try? Data(contentsOf: inkURL)
        do {
            try ReaderStorage.writeFiles(layoutData: files.layoutData, inkData: files.inkData, to: directory)
        } catch {
            // Back to how it was: a lone new ink file next to an old (or no) layout must not stay.
            if let previousInk {
                try? previousInk.write(to: inkURL, options: .atomic)
            } else if !fileManager.fileExists(atPath: layoutURL.path) {
                try? fileManager.removeItem(at: inkURL)
            }
            restoreReview()
            throw ExportError.cannotWrite
        }
    }

    /// Small thumbnail of the first sheet incl. ink, for the library grid; nil rather than wrong.
    /// Any thread.
    static func thumbnail(original: URL, directory: URL, maxSize: CGSize, scale: CGFloat) -> UIImage? {
        guard maxSize.width >= 1, maxSize.height >= 1, let source = try? ReaderPDFSource(url: original) else { return nil }
        let sizes = (0..<source.pageCount).map { source.displaySize(ofPage: $0) }
        let pageSize: (Int) -> CGSize = { index in index >= 0 && index < sizes.count ? sizes[index] : ReaderLayoutMetrics.a4 }
        guard let snapshot = try? ReaderStorage.read(directory: directory, pageCount: source.pageCount,
                                                     pageSize: pageSize, requireConsistency: true),
              let drawing = snapshot.drawing,
              let sheet = snapshot.layout.sheets.first else { return nil }
        let geometry = ReaderGeometry(layout: snapshot.layout, pageSize: pageSize)
        guard let frame = geometry.frames.first else { return nil }
        let fit = min(maxSize.width / frame.size.width, maxSize.height / frame.size.height)
        let width = max(1, (frame.size.width * fit).rounded(.down))
        return ReaderSheetImageRenderer.image(painter: ReaderSheetPainter(sheet: sheet, size: frame.size, source: source, directory: directory),
                                              frame: frame,
                                              strokes: ReaderInkEditor.strokes(of: drawing, intersecting: frame.frame),
                                              width: width, scale: scale > 0 ? scale : 2)
    }

    /// Any ink, any change of the page structure (blank pages, cuts, inserted room, divided sheets, page
    /// breaks of older versions) or any review mark. Cheap: reads only layout.json and review.json (or
    /// looks at the legacy ink folder).
    static func hasAnnotations(directory: URL) -> Bool {
        ReaderStorage.hasAnnotations(directory: directory)
    }

    // MARK: - Helpers

    /// Strokes per sheet: every stroke goes to each sheet its rendered area touches (clipped there).
    private static func bucketStrokes(of drawing: PKDrawing, into geometry: ReaderGeometry) -> [[PKStroke]] {
        var buckets = Array(repeating: [PKStroke](), count: geometry.frames.count)
        for stroke in drawing.strokes {
            let bounds = stroke.renderBounds
            guard !bounds.isNull, bounds.height.isFinite else { continue }
            for index in geometry.sheets(intersecting: bounds.minY, bounds.maxY)
            where geometry.frames[index].frame.intersects(bounds) {
                buckets[index].append(stroke)
            }
        }
        return buckets
    }

    private static func destinationName(forSheet index: Int) -> String {
        "penpdf-sheet-\(index + 1)"
    }

    /// Recreates the page's URL links and links to pages on the output page showing the part `piece`
    /// (points from the sheet's top) of its sheet, moved with the slice they lie in. A link belongs to
    /// the piece its middle is in and is clipped to it.
    private static func addLinks(ofPage pageIndex: Int, segments: [ReaderSegment], piece: ClosedRange<CGFloat>,
                                 pageHeight: CGFloat, source: ReaderPDFSource, firstSheetOfPage: [Int: Int],
                                 context: CGContext) {
        // The displayed original page (y down) the links are read from; `pageHeight` is the output page's.
        let sourceHeight = source.displaySize(ofPage: pageIndex).height
        let toDisplayed = source.displayTransform(ofPage: pageIndex)
        let links: [(rect: CGRect, url: URL?, targetPage: Int?)] = source.withKitDocument { document in
            guard let page = document.page(at: pageIndex) else { return [] }
            return page.annotations.compactMap { annotation in
                guard ReaderPDFSource.isLink(annotation) else { return nil }
                let rect = annotation.bounds.applying(toDisplayed).standardized
                let url = annotation.url ?? (annotation.action as? PDFActionURL)?.url
                var target: Int?
                if url == nil, let targetPage = (annotation.destination ?? (annotation.action as? PDFActionGoTo)?.destination)?.page {
                    let index = document.index(for: targetPage)
                    if index != NSNotFound { target = index }
                }
                return (rect, url, target)
            }
        } ?? []
        for link in links {
            // y down on the displayed page.
            let top = sourceHeight - link.rect.maxY
            let bottom = sourceHeight - link.rect.minY
            let middle = (top + bottom) / 2
            var offset: CGFloat = 0
            for segment in segments {
                defer { offset += segment.height }
                guard case let .slice(sliceTop, sliceBottom) = segment, middle >= sliceTop, middle <= sliceBottom else { continue }
                let sheetMiddle = offset + (middle - sliceTop)
                // Only on the page whose piece holds the link's middle.
                guard sheetMiddle >= piece.lowerBound, sheetMiddle < piece.upperBound else { break }
                let sheetTop = max(offset + (max(top, sliceTop) - sliceTop), piece.lowerBound)
                let sheetBottom = min(offset + (min(bottom, sliceBottom) - sliceTop), piece.upperBound)
                // Page space with y up; the piece starts at the page's top edge.
                let rect = CGRect(x: link.rect.minX, y: pageHeight - (sheetBottom - piece.lowerBound),
                                  width: link.rect.width, height: sheetBottom - sheetTop)
                guard rect.width > 0, rect.height > 0 else { break }
                if let url = link.url {
                    context.setURL(url as CFURL, for: rect)
                } else if let target = link.targetPage, let sheet = firstSheetOfPage[target] {
                    context.setDestination(destinationName(forSheet: sheet) as CFString, for: rect)
                }
                break
            }
        }
    }

    /// The original outline with destinations moved to the first output page of their sheet.
    private static func outline(of source: ReaderPDFSource, layout: ReaderLayout, plans: [[ClosedRange<CGFloat>]],
                                firstSheetOfPage: [Int: Int], firstPageOfSheet: [Int],
                                pageSize: (Int) -> CGSize) -> CFDictionary? {
        guard let root = source.outline as? [String: Any] else { return nil }
        // Sheets that show their page unchanged on one page keep the exact position of an entry.
        var untouched = Set<Int>()
        for (index, sheet) in layout.sheets.enumerated() where index < plans.count && plans[index].count == 1 {
            if case let .page(page, segments) = sheet.kind, segments.count == 1,
               case let .slice(top, bottom) = segments[0], abs(top) < 0.01, abs(bottom - pageSize(page).height) < 0.01 {
                untouched.insert(index)
            }
        }
        func convert(_ node: [String: Any]) -> [String: Any] {
            let destinationKey = kCGPDFOutlineDestination as String
            let rectKey = kCGPDFOutlineDestinationRect as String
            let childrenKey = kCGPDFOutlineChildren as String
            var result = node
            if let pageNumber = (node[destinationKey] as? NSNumber)?.intValue {
                if let sheet = firstSheetOfPage[pageNumber - 1], sheet < firstPageOfSheet.count {
                    result[destinationKey] = NSNumber(value: firstPageOfSheet[sheet] + 1)
                    if let rectValue = node[rectKey] as? NSDictionary, untouched.contains(sheet),
                       let rect = CGRect(dictionaryRepresentation: rectValue as CFDictionary) {
                        result[rectKey] = rect.applying(source.displayTransform(ofPage: pageNumber - 1)).standardized.dictionaryRepresentation
                    } else {
                        result.removeValue(forKey: rectKey)
                    }
                } else {
                    result.removeValue(forKey: destinationKey)
                    result.removeValue(forKey: rectKey)
                }
            }
            if let children = node[childrenKey] as? [[String: Any]] {
                result[childrenKey] = children.map(convert)
            }
            return result
        }
        return convert(root) as CFDictionary
    }

    private static func documentInfo(of document: PDFDocument) -> [String: Any] {
        let attributes = document.documentAttributes ?? [:]
        var info: [String: Any] = [:]
        let mapping: [(PDFDocumentAttribute, CFString)] = [
            (.titleAttribute, kCGPDFContextTitle),
            (.authorAttribute, kCGPDFContextAuthor),
            (.subjectAttribute, kCGPDFContextSubject),
            (.creatorAttribute, kCGPDFContextCreator),
        ]
        for (attribute, key) in mapping {
            if let value = attributes[attribute.rawValue] as? String, !value.isEmpty {
                info[key as String] = value
            }
        }
        if let keywords = attributes[PDFDocumentAttribute.keywordsAttribute.rawValue] {
            if let list = keywords as? [String], !list.isEmpty {
                info[kCGPDFContextKeywords as String] = list
            } else if let text = keywords as? String, !text.isEmpty {
                info[kCGPDFContextKeywords as String] = text
            }
        }
        if info[kCGPDFContextCreator as String] == nil {
            info[kCGPDFContextCreator as String] = "PenPDF"
        }
        return info
    }
}

//
//  ReaderModel.swift
//  PenPDF
//
//  The reader's document model: which sheets there are (original pages, possibly cut open by
//  inserted room or divided into parts, and blank pages), how they are stacked in layout coordinates,
//  how ink moves when the structure changes, and how everything is stored in the document directory.
//
//  LAYOUT CONVENTION (shared by the reader, the snapshot, thumbnails and PDFExport)
//  -------------------------------------------------------------------------------
//  • A sheet is either an original PDF page or a blank page. An original page sheet is an ordered list
//    of segments: slices of the page as displayed (crop box rotated by /Rotate, y downwards from its top
//    edge, in points) and inserted spaces (height in points, fill colour). An unmodified document has
//    one sheet per PDF page with a single slice covering the whole page.
//  • Sheet size in PDF points: original page width × (sum of segment heights); blank: its own size.
//  • Layout coordinates: every sheet is scaled to the common width 1000 (`contentWidth`); sheets are
//    stacked from y = 0 downwards with `sheetGap` between them. Sheet i occupies
//    (0, top_i, 1000, height_i · 1000 / width_i). Layout scale of a sheet: s = 1000 / width (units/point).
//  • Ink: ONE PKDrawing for the whole document, in layout coordinates (that is the PKCanvasView's
//    unzoomed content space). A layout point (x, y) on sheet i is the sheet point (x / s, (y − top_i) / s),
//    y down from the top edge of the sheet.
//  • A sheet can be divided into two sheets ("Seite trennen") and joined again: the parts share a `group`
//    (the id of the sheet first divided) and stand one below the other with the usual gap; the upper part
//    keeps the sheet's id. A part of a page is a page sheet with the segments that fell to it (it may hold
//    only inserted room); a part of a blank sheet is a blank sheet that keeps the whole sheet's format.
//    Joining two adjacent parts of one group gives back exactly the sheet there was. Older files had
//    page breaks inside sheets instead; they are read as `legacyBreaks` and turned into divided sheets.
//  • The export puts every sheet (every part too) onto pages of its original format, cutting a sheet
//    taller than that automatically (see ReaderPaging.swift); a blank sheet keeps its own format in
//    `blankFormatHeight`.
//  • Files in the document directory: `layout.json` (this model, plus the SHA-256 of the ink data and its
//    stroke count) and `ink.drawing` (PKDrawing.dataRepresentation()). Both are written atomically, ink
//    first, so a reader that finds the digest of `ink.drawing` equal to the one in `layout.json` has a
//    consistent pair. The legacy format `ink/<pageIndex>.drawing` (one drawing per page in units of 1/D
//    point, D = min(2, 2048 / longer side)) is converted once and the folder renamed to `ink-v1`.
//    Claude's review marks live in `review.json` (see ReaderReview.swift), anchored to sheet ids.
//

import CryptoKit
import Foundation
import PencilKit
import UIKit

// The layout itself (sheets, segments, geometry) is in ReaderLayoutModel.swift.

extension ReaderColor {
    var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: 1) }
}

// MARK: - Structural edits

/// How a structural edit moved the content inside one sheet: everything centred at or below `threshold`
/// (layout units from the sheet's top edge) moved by `delta` — the rule the ink follows. Review marks,
/// which are anchored to sheets, follow it too.
struct ReaderSheetShift: Equatable, Sendable {
    var sheetID: String
    var threshold: CGFloat
    var delta: CGFloat
}

/// A sheet was split at `at` (layout units from its top): what lay below moved to the new sheet, the
/// same distance higher up in it.
struct ReaderSheetSplit: Equatable, Sendable {
    var sheetID: String
    var newSheetID: String
    var at: CGFloat
}

/// Two parts were joined: the lower one's content now lies in the upper one, `upperHeight` (layout units)
/// further down.
struct ReaderSheetMerge: Equatable, Sendable {
    var upperID: String
    var lowerID: String
    var upperHeight: CGFloat
}

/// Pure functions that change the layout and move the ink accordingly.
enum ReaderStructure {
    struct Result {
        var layout: ReaderLayout
        var drawing: PKDrawing
        /// Set by edits inside a sheet (room inserted or resized).
        var shift: ReaderSheetShift?
        /// Set when a sheet was split into two.
        var split: ReaderSheetSplit?
        /// Set when two parts were joined.
        var merge: ReaderSheetMerge?
    }

    /// Room of `height` points inserted at `y` (points from the top of sheet `sheet`).
    static func insertSpace(layout: ReaderLayout, drawing: PKDrawing, geometry: ReaderGeometry,
                            sheet: Int, at y: CGFloat, height: CGFloat, fill: ReaderColor) -> Result {
        guard sheet >= 0, sheet < layout.sheets.count, height > 0 else { return Result(layout: layout, drawing: drawing) }
        var layout = layout
        let frame = geometry.frames[sheet]
        let epsilon: CGFloat = 0.5
        switch layout.sheets[sheet].kind {
        case let .blank(size, fill, pattern):
            // The export keeps cutting a grown blank page into pages of its own format; a template goes on below.
            if layout.sheets[sheet].blankFormatHeight == nil { layout.sheets[sheet].blankFormatHeight = size.height }
            layout.sheets[sheet].kind = .blank(size: CGSize(width: size.width, height: size.height + height), fill: fill,
                                               pattern: pattern)
        case let .page(index, segments):
            var segments = segments
            var offset: CGFloat = 0
            for position in segments.indices {
                let segmentHeight = segments[position].height
                let isLast = position == segments.count - 1
                if y > offset + segmentHeight + epsilon, !isLast {
                    offset += segmentHeight
                    continue
                }
                let local = min(max(y - offset, 0), segmentHeight)
                switch segments[position] {
                case let .space(existing, existingFill):
                    segments[position] = .space(height: existing + height, fill: existingFill)
                case let .slice(top, bottom):
                    if local <= epsilon {
                        if position > 0, case let .space(previous, previousFill) = segments[position - 1] {
                            segments[position - 1] = .space(height: previous + height, fill: previousFill)
                        } else {
                            segments.insert(.space(height: height, fill: fill), at: position)
                        }
                    } else if local >= segmentHeight - epsilon {
                        if position + 1 < segments.count, case let .space(next, nextFill) = segments[position + 1] {
                            segments[position + 1] = .space(height: next + height, fill: nextFill)
                        } else {
                            segments.insert(.space(height: height, fill: fill), at: position + 1)
                        }
                    } else {
                        let cut = top + local
                        segments.replaceSubrange(position...position, with: [
                            .slice(top: top, bottom: cut), .space(height: height, fill: fill), .slice(top: cut, bottom: bottom),
                        ])
                    }
                }
                break
            }
            layout.sheets[sheet].kind = .page(index: index, segments: segments)
        }
        let cutY = frame.frame.minY + y * frame.scale
        let drawing = ReaderInkEditor.shiftingStrokes(of: drawing, centeredAtOrBelow: cutY, by: height * frame.scale)
        let shift = ReaderSheetShift(sheetID: layout.sheets[sheet].id, threshold: y * frame.scale, delta: height * frame.scale)
        layout.sheets[sheet].stickers = ReaderStickerMoves.shifted(layout.sheets[sheet].stickers, threshold: shift.threshold, delta: shift.delta)
        return Result(layout: layout, drawing: drawing, shift: shift)
    }

    /// Gives the inserted room `segment` of sheet `sheet` a new height; at (almost) zero it is removed
    /// and the slices around it join again.
    static func resizeSpace(layout: ReaderLayout, drawing: PKDrawing, geometry: ReaderGeometry,
                            sheet: Int, segment: Int, to newHeight: CGFloat) -> Result {
        guard sheet >= 0, sheet < layout.sheets.count,
              case let .page(index, segments) = layout.sheets[sheet].kind,
              segment >= 0, segment < segments.count,
              case let .space(oldHeight, fill) = segments[segment] else { return Result(layout: layout, drawing: drawing) }
        var target = max(0, newHeight)
        // A part of a split page that holds nothing but this room keeps some of it (it would vanish).
        if !segments.indices.contains(where: { $0 != segment && segments[$0].height > 0.01 }) {
            target = max(target, minimumPartHeight / max(geometry.frames[sheet].scale, 0.0001))
        }
        var newSegments = segments
        if target < 1 {
            newSegments.remove(at: segment)
            if segment > 0, segment < newSegments.count,
               case let .slice(topA, bottomA) = newSegments[segment - 1],
               case let .slice(topB, bottomB) = newSegments[segment], abs(bottomA - topB) < 0.01 {
                newSegments.replaceSubrange((segment - 1)...segment, with: [.slice(top: topA, bottom: bottomB)])
            }
        } else {
            newSegments[segment] = .space(height: target, fill: fill)
        }
        var layout = layout
        layout.sheets[sheet].kind = .page(index: index, segments: newSegments)

        let frame = geometry.frames[sheet]
        let spaceTop = segments[..<segment].reduce(0) { $0 + $1.height }
        let finalHeight = target < 1 ? 0 : target
        let threshold = frame.frame.minY + (spaceTop + min(oldHeight, finalHeight)) * frame.scale
        let drawing = ReaderInkEditor.shiftingStrokes(of: drawing, centeredAtOrBelow: threshold,
                                                      by: (finalHeight - oldHeight) * frame.scale)
        let shift = ReaderSheetShift(sheetID: layout.sheets[sheet].id,
                                     threshold: (spaceTop + min(oldHeight, finalHeight)) * frame.scale,
                                     delta: (finalHeight - oldHeight) * frame.scale)
        layout.sheets[sheet].stickers = ReaderStickerMoves.shifted(layout.sheets[sheet].stickers, threshold: shift.threshold, delta: shift.delta)
        return Result(layout: layout, drawing: drawing, shift: shift)
    }

    /// Inserts a blank sheet after `after` (-1 = before the first sheet), with a template's pattern if given.
    /// Returns its index.
    static func insertBlank(layout: ReaderLayout, drawing: PKDrawing, geometry: ReaderGeometry,
                            after: Int, size: CGSize, fill: ReaderColor, pattern: ReaderPattern? = nil) -> (Result, Int) {
        var layout = layout
        let position = min(max(after + 1, 0), layout.sheets.count)
        layout.sheets.insert(ReaderSheet(id: UUID().uuidString, kind: .blank(size: size, fill: fill, pattern: pattern)), at: position)
        let newHeight = size.height * ReaderLayoutMetrics.contentWidth / max(size.width, 1)
        let threshold: CGFloat
        if position == 0 {
            threshold = -.greatestFiniteMagnitude
        } else {
            threshold = geometry.frames[position - 1].frame.maxY + ReaderLayoutMetrics.sheetGap / 2
        }
        let drawing = ReaderInkEditor.shiftingStrokes(of: drawing, centeredAtOrBelow: threshold,
                                                      by: newHeight + ReaderLayoutMetrics.sheetGap)
        return (Result(layout: layout, drawing: drawing), position)
    }

    /// Removes a blank sheet together with the ink on it. Nil if the sheet is not blank or the last one.
    static func deleteBlank(layout: ReaderLayout, drawing: PKDrawing, geometry: ReaderGeometry, at index: Int) -> Result? {
        guard index >= 0, index < layout.sheets.count, layout.sheets.count > 1, layout.sheets[index].isBlank else { return nil }
        var layout = layout
        layout.sheets.remove(at: index)
        let frame = geometry.frames[index].frame
        var drawing = ReaderInkEditor.removingStrokes(of: drawing, centeredIn: frame.minY...frame.maxY)
        drawing = ReaderInkEditor.shiftingStrokes(of: drawing, centeredAtOrBelow: frame.maxY,
                                                  by: -(frame.height + ReaderLayoutMetrics.sheetGap))
        return Result(layout: layout, drawing: drawing)
    }
}

extension ReaderStructure {
    /// Neither part of a split made by the user may be lower than this (layout units, about 1 cm of an
    /// A4 page).
    static let minimumPartHeight: CGFloat = 50

    /// Splits sheet `index` at `y` (points from its top, strictly inside) into two sheets, the lower one
    /// right after it with a new id; the upper keeps the sheet's id. A page's parts keep their slices and
    /// rooms (a part may hold only room); a blank sheet's parts keep its format. Ink centred below the cut
    /// goes with the lower part, which moves down by the gap between sheets (the rule of inserting room).
    /// Returns the result and the new sheet's index.
    static func splitSheet(layout: ReaderLayout, drawing: PKDrawing, geometry: ReaderGeometry, sheet index: Int,
                           at y: CGFloat) -> (Result, Int)? {
        guard index >= 0, index < layout.sheets.count, index < geometry.frames.count, y.isFinite else { return nil }
        let sheet = layout.sheets[index]
        let frame = geometry.frames[index]
        guard y > ReaderSheetSplitting.tolerance, y < frame.size.height - ReaderSheetSplitting.tolerance else { return nil }
        let group = sheet.group ?? sheet.id
        var upper = sheet
        upper.group = group
        upper.legacyBreaks = []
        var lower = ReaderSheet(id: UUID().uuidString, kind: sheet.kind, group: group)
        switch sheet.kind {
        case let .blank(size, fill, pattern):
            let format = sheet.blankFormatHeight ?? size.height
            upper.kind = .blank(size: CGSize(width: size.width, height: y), fill: fill, pattern: pattern)
            upper.blankFormatHeight = format
            // The lower part's template goes on where the upper part's ends.
            var continued = pattern
            continued?.top += y
            lower.kind = .blank(size: CGSize(width: size.width, height: size.height - y), fill: fill, pattern: continued)
            lower.blankFormatHeight = format
        case let .page(pageIndex, segments):
            var fills: [ReaderColor] = []
            let parts = ReaderSheetSplitting.split(splittingSegments(segments, fills: &fills), at: y)
            guard !parts.upper.isEmpty, !parts.lower.isEmpty else { return nil }
            upper.kind = .page(index: pageIndex, segments: readerSegments(parts.upper, fills: fills))
            lower.kind = .page(index: pageIndex, segments: readerSegments(parts.lower, fills: fills))
        }
        // Stickers go with the part their centre lies in, as the ink.
        let stickers = ReaderStickerMoves.split(sheet.stickers, at: y * frame.scale)
        upper.stickers = stickers.upper
        lower.stickers = stickers.lower
        var result = layout
        result.sheets[index] = upper
        result.sheets.insert(lower, at: index + 1)
        let cut = frame.frame.minY + y * frame.scale
        let moved = ReaderInkEditor.shiftingStrokes(of: drawing, centeredAtOrBelow: cut, by: ReaderLayoutMetrics.sheetGap)
        let split = ReaderSheetSplit(sheetID: sheet.id, newSheetID: lower.id, at: y * frame.scale)
        return (Result(layout: result, drawing: moved, split: split), index + 1)
    }

    /// Whether sheet `index` and the one right after it are parts of one split sheet (the same page, or
    /// the same blank sheet) that can be joined.
    static func canMerge(_ layout: ReaderLayout, upper index: Int) -> Bool {
        guard index >= 0, index + 1 < layout.sheets.count else { return false }
        let upper = layout.sheets[index]
        let lower = layout.sheets[index + 1]
        guard let group = upper.group, group == lower.group else { return false }
        switch (upper.kind, lower.kind) {
        case let (.page(a, _), .page(b, _)): return a == b
        case (.blank, .blank): return true
        default: return false
        }
    }

    /// Joins sheet `index` with the one after it: their segments in a row, a slice or a room the split had
    /// divided whole again — exactly the sheet there was. It keeps the upper part's id; the group goes once
    /// no other part of it is left. The lower part's ink moves up by the gap.
    static func mergeSheets(layout: ReaderLayout, drawing: PKDrawing, geometry: ReaderGeometry, upper index: Int) -> Result? {
        guard canMerge(layout, upper: index), index + 1 < geometry.frames.count else { return nil }
        let upper = layout.sheets[index]
        let lower = layout.sheets[index + 1]
        var merged = upper
        switch (upper.kind, lower.kind) {
        case let (.page(pageIndex, a), .page(_, b)):
            var fills: [ReaderColor] = []
            let joined = ReaderSheetSplitting.join(splittingSegments(a, fills: &fills), splittingSegments(b, fills: &fills))
            merged.kind = .page(index: pageIndex, segments: readerSegments(joined, fills: fills))
            merged.blankFormatHeight = nil
        case let (.blank(a, fill, pattern), .blank(b, _, _)):
            let height = a.height + b.height
            merged.kind = .blank(size: CGSize(width: a.width, height: height), fill: fill, pattern: pattern)
            // As before the split: no own format if the sheet is as high as it.
            let format = upper.blankFormatHeight ?? lower.blankFormatHeight
            merged.blankFormatHeight = format.flatMap { abs($0 - height) < ReaderSheetSplitting.tolerance ? nil : $0 }
        default:
            return nil
        }
        let others = layout.sheets.indices.contains { $0 != index && $0 != index + 1 && layout.sheets[$0].group == upper.group }
        merged.group = others ? upper.group : nil
        merged.stickers = ReaderStickerMoves.joined(upper.stickers, lower.stickers, upperHeight: geometry.frames[index].frame.height)
        var result = layout
        result.sheets[index] = merged
        result.sheets.remove(at: index + 1)
        let upperFrame = geometry.frames[index].frame
        let threshold = upperFrame.maxY + ReaderLayoutMetrics.sheetGap / 2
        let moved = ReaderInkEditor.shiftingStrokes(of: drawing, centeredAtOrBelow: threshold, by: -ReaderLayoutMetrics.sheetGap)
        let merge = ReaderSheetMerge(upperID: upper.id, lowerID: lower.id, upperHeight: upperFrame.height)
        return Result(layout: result, drawing: moved, merge: merge)
    }

    /// Moves the sheets `ids` (with the parts standing next to them of the same divided page) to `target` as
    /// ReaderReorder.swift describes; every stroke moves with the sheet nearest to its centre. Nil if nothing moves.
    static func moveSheets(layout: ReaderLayout, drawing: PKDrawing, geometry: ReaderGeometry, ids: Set<String>,
                           to target: ReaderReorder.Target) -> Result? {
        guard let plan = ReaderReorder.plan(layout: layout, geometry: geometry, moving: ids, to: target) else { return nil }
        var changed = false
        let strokes = drawing.strokes.map { stroke -> PKStroke in
            let dy = plan.delta(forInkCenteredAt: ReaderInkEditor.center(of: stroke))
            guard dy != 0, dy.isFinite else { return stroke }
            changed = true
            var moved = stroke
            moved.transform = stroke.transform.concatenating(CGAffineTransform(translationX: 0, y: dy))
            return moved
        }
        var moved = drawing
        if changed { moved.strokes = strokes }
        return Result(layout: plan.layout, drawing: moved)
    }

    /// Older files kept page breaks inside sheets; every break becomes a split (the lowest first, so the
    /// upper part keeps the sheet's id), moving the ink like a split. Nil if there is nothing to convert.
    /// `splits` are in the order they were made (apply them to anchored marks in that order).
    static func convertingLegacyBreaks(layout: ReaderLayout, drawing: PKDrawing,
                                       pageSize: (Int) -> CGSize) -> (result: Result, splits: [ReaderSheetSplit])? {
        guard layout.sheets.contains(where: { !$0.legacyBreaks.isEmpty }) else { return nil }
        var current = layout
        var ink = drawing
        var splits: [ReaderSheetSplit] = []
        for index in layout.sheets.indices.reversed() {
            let breaks = current.sheets[index].legacyBreaks
            current.sheets[index].legacyBreaks = []
            for position in breaks.sorted(by: >) {
                let geometry = ReaderGeometry(layout: current, pageSize: pageSize)
                guard index < geometry.frames.count, geometry.frames[index].scale > 0,
                      let (result, _) = splitSheet(layout: current, drawing: ink, geometry: geometry, sheet: index,
                                                   at: position / geometry.frames[index].scale),
                      let split = result.split else { continue }
                current = result.layout
                ink = result.drawing
                splits.append(split)
            }
        }
        return (Result(layout: current, drawing: ink), splits)
    }

    // MARK: Segments for splitting

    private static func splittingSegments(_ segments: [ReaderSegment], fills: inout [ReaderColor]) -> [ReaderSheetSplitting.Segment] {
        segments.map { segment in
            switch segment {
            case let .slice(top, bottom):
                return .slice(top, bottom)
            case let .space(height, fill):
                let tag: Int
                if let known = fills.firstIndex(of: fill) {
                    tag = known
                } else {
                    fills.append(fill)
                    tag = fills.count - 1
                }
                return .space(height, fill: tag)
            }
        }
    }

    private static func readerSegments(_ segments: [ReaderSheetSplitting.Segment], fills: [ReaderColor]) -> [ReaderSegment] {
        segments.map { segment in
            segment.isSpace
                ? .space(height: segment.height, fill: fills.indices.contains(segment.fill) ? fills[segment.fill] : .white)
                : .slice(top: segment.top, bottom: segment.top + segment.height)
        }
    }
}

enum ReaderInkEditor {
    /// Vertical centre of a stroke; a cut through a stroke keeps it whole on this side.
    static func center(of stroke: PKStroke) -> CGFloat { stroke.renderBounds.midY }

    static func shiftingStrokes(of drawing: PKDrawing, centeredAtOrBelow y: CGFloat, by dy: CGFloat) -> PKDrawing {
        guard dy != 0, dy.isFinite else { return drawing }
        let move = CGAffineTransform(translationX: 0, y: dy)
        var changed = false
        let strokes = drawing.strokes.map { stroke -> PKStroke in
            guard center(of: stroke) >= y else { return stroke }
            changed = true
            var moved = stroke
            moved.transform = stroke.transform.concatenating(move)
            return moved
        }
        guard changed else { return drawing }
        var result = drawing
        result.strokes = strokes
        return result
    }

    static func removingStrokes(of drawing: PKDrawing, centeredIn range: ClosedRange<CGFloat>) -> PKDrawing {
        let strokes = drawing.strokes
        let kept = strokes.filter { !range.contains(center(of: $0)) }
        guard kept.count != strokes.count else { return drawing }
        var result = drawing
        result.strokes = kept
        return result
    }

    /// Strokes whose rendered area intersects `rect` (layout coordinates).
    static func strokes(of drawing: PKDrawing, intersecting rect: CGRect) -> [PKStroke] {
        drawing.strokes.filter { $0.renderBounds.intersects(rect) }
    }
}

// The stored file format (ReaderLayoutFile) is in ReaderLayoutFile.swift.

// MARK: - Storage

/// Reads and writes `layout.json` + `ink.drawing` of one document directory.
final class ReaderStorage: @unchecked Sendable {
    let directory: URL
    private let queue = DispatchQueue(label: "PenPDF.ReaderStorage", qos: .utility)

    init(directory: URL) {
        self.directory = directory
    }

    static func layoutURL(in directory: URL) -> URL { directory.appendingPathComponent("layout.json") }
    static func inkURL(in directory: URL) -> URL { directory.appendingPathComponent("ink.drawing") }
    static func legacyURL(in directory: URL) -> URL { directory.appendingPathComponent("ink", isDirectory: true) }

    // MARK: Writing

    /// Writes of the pair asked for so far: one still waiting when a newer one is asked for is skipped (the newer one
    /// writes everything it would have), so that a large document whose ink takes long to encode does not pile up
    /// writes behind each other (ReaderWriteTickets).
    private let ticketLock = NSLock()
    private var tickets = ReaderWriteTickets()

    private func issueTicket() -> Int {
        ticketLock.lock()
        defer { ticketLock.unlock() }
        return tickets.issue()
    }

    private func isSuperseded(_ ticket: Int) -> Bool {
        ticketLock.lock()
        defer { ticketLock.unlock() }
        return tickets.isSuperseded(ticket)
    }

    /// Writes both files on the storage queue. `completion` (main thread) reports success; it is not called for a
    /// write that a newer one made unnecessary before it began (the newer one reports).
    func writeLater(layout: ReaderLayout, drawing: PKDrawing, pageCount: Int, pageSizes: [CGSize],
                    completion: @escaping @MainActor (Bool) -> Void) {
        let directory = self.directory
        let ticket = issueTicket()
        queue.async {
            if self.isSuperseded(ticket) { return }
            let ok = Self.write(layout: layout, drawing: drawing, pageCount: pageCount, pageSizes: pageSizes, to: directory)
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(ok) } }
        }
    }

    /// Writes both files now (after any pending write, which it makes unnecessary), on the calling thread's behalf.
    @discardableResult
    func writeNow(layout: ReaderLayout, drawing: PKDrawing, pageCount: Int, pageSizes: [CGSize]) -> Bool {
        let directory = self.directory
        _ = issueTicket()
        return queue.sync {
            Self.write(layout: layout, drawing: drawing, pageCount: pageCount, pageSizes: pageSizes, to: directory)
        }
    }

    /// Writes another file of the document (review.json) atomically on the same queue, so it lands after
    /// the layout and ink writes started before it.
    func writeLater(_ data: Data, to url: URL) {
        queue.async {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Returns once every write started so far is on disk.
    func waitForPendingWrites() {
        queue.sync {}
    }

    private static func write(layout: ReaderLayout, drawing: PKDrawing, pageCount: Int, pageSizes: [CGSize],
                              to directory: URL) -> Bool {
        let pageSize: (Int) -> CGSize = { index in
            index >= 0 && index < pageSizes.count ? pageSizes[index] : ReaderLayoutMetrics.a4
        }
        let inkData = drawing.dataRepresentation()
        do {
            let files = try encode(layout: layout, drawing: drawing, inkData: inkData,
                                   pageCount: pageCount, pageSize: pageSize)
            try writeFiles(layoutData: files.layoutData, inkData: files.inkData, to: directory)
            try? FileManager.default.removeItem(at: rescueURL(in: directory))
            try? FileManager.default.removeItem(at: failureURL(in: directory))
            return true
        } catch {
            // The pair could not be written. The ink at least must not be lost: it goes into a file of
            // its own, which the next opening takes instead of ink.drawing; and the reason is noted.
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? inkData.write(to: rescueURL(in: directory), options: .atomic)
            try? Data(String(describing: error).utf8).write(to: failureURL(in: directory), options: .atomic)
            return false
        }
    }

    /// The newest ink, written alone when layout + ink could not be written together; gone again with
    /// the next pair that is written.
    static func rescueURL(in directory: URL) -> URL { directory.appendingPathComponent("ink.rescue.drawing") }
    /// Why the last write failed (text), while it has not succeeded again.
    static func failureURL(in directory: URL) -> URL { directory.appendingPathComponent("save-error.txt") }

    /// The ink a failed write left behind, if it can be read.
    static func rescuedDrawing(in directory: URL) -> PKDrawing? {
        guard let data = try? Data(contentsOf: rescueURL(in: directory)), !data.isEmpty else { return nil }
        return try? PKDrawing(data: data)
    }

    /// The bytes of layout.json and ink.drawing for a state; `inkData` must be `drawing`'s data.
    static func encode(layout: ReaderLayout, drawing: PKDrawing, inkData: Data, pageCount: Int,
                       pageSize: (Int) -> CGSize) throws -> (layoutData: Data, inkData: Data) {
        let file = ReaderLayoutFile(layout: layout, inkDigest: digest(of: inkData),
                                    strokeCount: drawing.strokes.count,
                                    modified: layout.isModified(pageCount: pageCount, pageSize: pageSize))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try encoder.encode(file), inkData)
    }

    /// Writes a pair atomically: ink first, so a reader that sees the new layout also finds its ink.
    static func writeFiles(layoutData: Data, inkData: Data, to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try inkData.write(to: inkURL(in: directory), options: .atomic)
        try layoutData.write(to: layoutURL(in: directory), options: .atomic)
    }

    static func digest(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Reading

    struct Snapshot {
        var layout: ReaderLayout
        /// Nil if ink.drawing exists but cannot be decoded (then it must not be overwritten).
        var drawing: PKDrawing?
        /// The state came from the legacy format (nothing in the new format on disk yet).
        var isLegacy: Bool
        /// Legacy ink files exist that were converted into `drawing`.
        var hasLegacyInk: Bool
        /// The bytes of layout.json and ink.drawing this state was read from (for the legacy format: the
        /// bytes these files will have). With `requireConsistency` they are guaranteed to belong together.
        var layoutData: Data
        var inkData: Data?
        /// The digest in layout.json matches ink.drawing (false e.g. after a kill between the two writes).
        var isConsistent: Bool
    }

    /// Reads a consistent layout + ink pair, converting the legacy format in memory if needed.
    /// `pageSize` gives the displayed size of an original page. Throws if no consistent pair can be read.
    static func read(directory: URL, pageCount: Int, pageSize: (Int) -> CGSize,
                     requireConsistency: Bool) throws -> Snapshot {
        let fileManager = FileManager.default
        let layoutURL = layoutURL(in: directory)
        if !fileManager.fileExists(atPath: layoutURL.path) {
            let layout = ReaderLayout.original(pageCount: pageCount, pageSize: pageSize)
            let (drawing, found) = legacyDrawing(directory: directory, layout: layout, pageCount: pageCount, pageSize: pageSize)
            // The reader may have converted the legacy ink (and moved the folder) meanwhile: then the
            // new files are the truth.
            if !fileManager.fileExists(atPath: layoutURL.path) {
                let files = try encode(layout: layout, drawing: drawing, inkData: drawing.dataRepresentation(),
                                       pageCount: pageCount, pageSize: pageSize)
                return Snapshot(layout: layout, drawing: drawing, isLegacy: true, hasLegacyInk: found,
                                layoutData: files.layoutData, inkData: files.inkData, isConsistent: true)
            }
        }
        var lastError: Error = CocoaError(.fileReadCorruptFile)
        for attempt in 0..<6 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.05) }
            do {
                let layoutData = try Data(contentsOf: layoutURL)
                let file = try JSONDecoder().decode(ReaderLayoutFile.self, from: layoutData)
                let layout = file.layout.sanitized(pageCount: pageCount, pageSize: pageSize)
                let inkURL = inkURL(in: directory)
                let inkData = fileManager.fileExists(atPath: inkURL.path) ? try Data(contentsOf: inkURL) : nil
                let isConsistent: Bool
                if let expected = file.inkDigest {
                    isConsistent = inkData.map { digest(of: $0) == expected } ?? false
                } else {
                    isConsistent = true
                }
                if requireConsistency, !isConsistent {
                    // The writer may be between its two atomic renames; try again shortly.
                    lastError = CocoaError(.fileReadCorruptFile)
                    continue
                }
                guard let inkData, !inkData.isEmpty else {
                    return Snapshot(layout: layout, drawing: PKDrawing(), isLegacy: false, hasLegacyInk: false,
                                    layoutData: layoutData, inkData: inkData, isConsistent: isConsistent)
                }
                let drawing = try? PKDrawing(data: inkData)
                return Snapshot(layout: layout, drawing: drawing, isLegacy: false, hasLegacyInk: false,
                                layoutData: layoutData, inkData: inkData, isConsistent: isConsistent)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// Decodes a stored pair without touching any file: the layout (validated against `pageCount`) and
    /// the drawing (empty if there is no ink). Nil if either does not decode or the layout does not fit.
    static func decodePair(layoutData: Data, inkData: Data?, pageCount: Int) -> (layout: ReaderLayout, drawing: PKDrawing)? {
        guard let file = try? JSONDecoder().decode(ReaderLayoutFile.self, from: layoutData) else { return nil }
        let layout = file.layout
        guard !layout.sheets.isEmpty else { return nil }
        for sheet in layout.sheets {
            switch sheet.kind {
            case let .page(index, segments):
                // A part of a split page may hold only room.
                guard index >= 0, index < pageCount, !segments.isEmpty,
                      sheet.group != nil || segments.contains(where: { !$0.isSpace }) else { return nil }
            case let .blank(size, _, _):
                guard size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1 else { return nil }
            }
        }
        guard let inkData, !inkData.isEmpty else { return (layout, PKDrawing()) }
        guard let drawing = try? PKDrawing(data: inkData) else { return nil }
        return (layout, drawing)
    }

    /// The legacy per-page drawings converted into one drawing in layout coordinates of `layout`
    /// (which must be the original layout). Unreadable files are skipped (and stay in the folder).
    static func legacyDrawing(directory: URL, layout: ReaderLayout, pageCount: Int,
                              pageSize: (Int) -> CGSize) -> (PKDrawing, Bool) {
        let folder = legacyURL(in: directory)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return (PKDrawing(), false) }
        let geometry = ReaderGeometry(layout: layout, pageSize: pageSize)
        var result = PKDrawing()
        var found = false
        for name in names.sorted() where name.hasSuffix(".drawing") {
            guard let index = Int(name.dropLast(".drawing".count)), index >= 0, index < pageCount,
                  index < geometry.frames.count,
                  let data = try? Data(contentsOf: folder.appendingPathComponent(name)), !data.isEmpty,
                  let drawing = try? PKDrawing(data: data) else { continue }
            found = true
            let size = pageSize(index)
            let legacyScale = min(2, 2048 / max(size.width, size.height, 1))
            let frame = geometry.frames[index]
            let transform = CGAffineTransform(scaleX: frame.scale / legacyScale, y: frame.scale / legacyScale)
                .concatenating(CGAffineTransform(translationX: frame.frame.minX, y: frame.frame.minY))
            result.append(drawing.transformed(using: transform))
        }
        return (result, found)
    }

    /// After a successful conversion: moves `ink/` aside to `ink-v1` (never deletes it).
    static func retireLegacyFolder(in directory: URL) {
        let fileManager = FileManager.default
        let folder = legacyURL(in: directory)
        guard fileManager.fileExists(atPath: folder.path) else { return }
        var target = directory.appendingPathComponent("ink-v1", isDirectory: true)
        var counter = 2
        while fileManager.fileExists(atPath: target.path) {
            target = directory.appendingPathComponent("ink-v1-\(counter)", isDirectory: true)
            counter += 1
        }
        try? fileManager.moveItem(at: folder, to: target)
    }

    /// Any ink, any change of the page structure (split sheets and older page breaks included) or any review
    /// mark, judged from the files alone (cheap).
    static func hasAnnotations(directory: URL) -> Bool {
        if ReaderReviewStore.hasMarks(directory: directory) { return true }
        let fileManager = FileManager.default
        let layoutURL = layoutURL(in: directory)
        if fileManager.fileExists(atPath: layoutURL.path) {
            guard let data = try? Data(contentsOf: layoutURL),
                  let file = try? JSONDecoder().decode(ReaderLayoutFile.self, from: data) else {
                // Unknown state: better report changes than hide them.
                return true
            }
            if let modified = file.modified, let strokes = file.strokeCount {
                return modified || strokes > 0
            }
            return true
        }
        let folder = legacyURL(in: directory)
        guard let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return false }
        return names.contains { name in
            guard name.hasSuffix(".drawing") else { return false }
            let size = (try? fileManager.attributesOfItem(atPath: folder.appendingPathComponent(name).path)[.size] as? NSNumber)?.intValue ?? 0
            return size > 0
        }
    }
}

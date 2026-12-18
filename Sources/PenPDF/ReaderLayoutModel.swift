//
//  ReaderLayoutModel.swift
//  PenPDF
//
//  The reader's layout as data: sheets, their segments and how they stand in layout coordinates (the
//  convention is described at the top of ReaderModel.swift). Foundation only, so the pure logic built on
//  it (ReaderReorder.swift) can be checked off the device; what needs PencilKit or UIKit stays in
//  ReaderModel.swift.
//

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum ReaderLayoutMetrics {
    /// Every sheet is scaled to this width in layout coordinates.
    static let contentWidth: CGFloat = 1000
    /// Vertical gap between sheets, in layout units.
    static let sheetGap: CGFloat = 24
    /// A4 portrait in points, for a blank page that has no page before it.
    static let a4 = CGSize(width: 595.28, height: 841.89)
}

// MARK: - Model

/// An opaque sRGB colour as stored in layout.json.
struct ReaderColor: Codable, Equatable, Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double

    static let white = ReaderColor(red: 1, green: 1, blue: 1)
}

enum ReaderSegment: Equatable, Sendable {
    /// The part of the displayed page from `top` to `bottom` (points, y down from the page's top edge).
    case slice(top: CGFloat, bottom: CGFloat)
    /// Inserted room.
    case space(height: CGFloat, fill: ReaderColor)

    /// Height on the sheet, in points.
    var height: CGFloat {
        switch self {
        case let .slice(top, bottom): return max(0, bottom - top)
        case let .space(height, _): return max(0, height)
        }
    }

    var isSpace: Bool {
        if case .space = self { return true }
        return false
    }
}

enum ReaderSheetKind: Equatable, Sendable {
    case page(index: Int, segments: [ReaderSegment])
    /// A blank sheet; with a template (TemplateGeometry.swift) its pattern is drawn on the fill.
    case blank(size: CGSize, fill: ReaderColor, pattern: ReaderPattern? = nil)
}

struct ReaderSheet: Equatable, Sendable {
    var id: String
    var kind: ReaderSheetKind
    /// Parts of a split sheet share this (the id of the sheet they came from); nil for a whole sheet.
    var group: String?
    /// A blank sheet's own page height in points: from before room was inserted into it, or the height of
    /// the page a blank part was split from (nil: its height).
    var blankFormatHeight: CGFloat?
    /// Page breaks of older files (layout units from the sheet's top); turned into splits when read for
    /// use (ReaderStructure.convertingLegacyBreaks), never written by this version.
    var legacyBreaks: [CGFloat] = []
    /// Stickers on the sheet, the last on top (StickerModel.swift).
    var stickers: [ReaderSticker] = []

    var isBlank: Bool {
        if case .blank = kind { return true }
        return false
    }

    /// The template of a blank sheet, if it has one.
    var pattern: ReaderPattern? {
        if case let .blank(_, _, pattern) = kind { return pattern }
        return nil
    }

    var pdfPageIndex: Int? {
        if case let .page(index, _) = kind { return index }
        return nil
    }

    /// Size in PDF points; `pageSize` is the displayed size of an original page.
    func size(pageSize: (Int) -> CGSize) -> CGSize {
        switch kind {
        case let .blank(size, _, _):
            return CGSize(width: max(size.width, 1), height: max(size.height, 1))
        case let .page(index, segments):
            let width = pageSize(index).width
            let height = segments.reduce(0) { $0 + $1.height }
            return CGSize(width: max(width, 1), height: max(height, 1))
        }
    }

    /// The page format the export puts this sheet on, in points: the original page (also for a part of a
    /// split page), or for a blank sheet its own size before room was inserted or it was split.
    func formatSize(pageSize: (Int) -> CGSize) -> CGSize {
        let size = self.size(pageSize: pageSize)
        switch kind {
        case let .page(index, _):
            return CGSize(width: size.width, height: max(pageSize(index).height, 1))
        case .blank:
            return CGSize(width: size.width, height: max(blankFormatHeight ?? size.height, 1))
        }
    }

    /// Height in layout units (the sheet scaled to the width 1000).
    func layoutHeight(pageSize: (Int) -> CGSize) -> CGFloat {
        let size = self.size(pageSize: pageSize)
        return size.height * ReaderLayoutMetrics.contentWidth / size.width
    }

    /// The segments of a page sheet in the form ReaderContentMap works with (nil for a blank sheet).
    var contentSegments: [ReaderContentMap.Segment]? {
        guard case let .page(_, segments) = kind else { return nil }
        return segments.map { segment in
            switch segment {
            case let .slice(top, bottom): return ReaderContentMap.Segment(top: top, height: max(0, bottom - top), isSpace: false)
            case let .space(height, _): return ReaderContentMap.Segment(top: 0, height: max(0, height), isSpace: true)
            }
        }
    }
}

struct ReaderLayout: Equatable, Sendable {
    var sheets: [ReaderSheet]

    /// One untouched sheet per page.
    static func original(pageCount: Int, pageSize: (Int) -> CGSize) -> ReaderLayout {
        ReaderLayout(sheets: (0..<pageCount).map { index in
            ReaderSheet(id: UUID().uuidString,
                        kind: .page(index: index, segments: [.slice(top: 0, bottom: pageSize(index).height)]))
        })
    }

    /// True if the layout differs from one untouched sheet per page (blank pages, cuts, inserted room,
    /// split sheets, page breaks of older files, stickers).
    func isModified(pageCount: Int, pageSize: (Int) -> CGSize) -> Bool {
        guard sheets.count == pageCount else { return true }
        for (position, sheet) in sheets.enumerated() {
            guard sheet.legacyBreaks.isEmpty, sheet.group == nil, sheet.stickers.isEmpty,
                  case let .page(index, segments) = sheet.kind, index == position, segments.count == 1,
                  case let .slice(top, bottom) = segments[0],
                  abs(top) < 0.01, abs(bottom - pageSize(index).height) < 0.01 else { return true }
        }
        return false
    }

    /// Drops what cannot belong to this PDF (pages out of range) and clamps slices to their page; groups
    /// of split sheets and page breaks of older files are kept.
    func sanitized(pageCount: Int, pageSize: (Int) -> CGSize) -> ReaderLayout {
        var result: [ReaderSheet] = []
        func append(_ sheet: ReaderSheet, kind: ReaderSheetKind) {
            var clean = ReaderSheet(id: sheet.id, kind: kind, group: sheet.group)
            if case .blank = kind, let format = sheet.blankFormatHeight, format.isFinite, format >= 1 {
                clean.blankFormatHeight = format
            }
            clean.legacyBreaks = ReaderPaging.normalizedBreaks(sheet.legacyBreaks, height: clean.layoutHeight(pageSize: pageSize))
            let height = Double(clean.layoutHeight(pageSize: pageSize) / ReaderLayoutMetrics.contentWidth)
            clean.stickers = sheet.stickers.prefix(ReaderStickerGeometry.maxPerSheet).map { ReaderStickerGeometry.clamped($0, sheetHeight: height) }
            result.append(clean)
        }
        for sheet in sheets {
            switch sheet.kind {
            case let .blank(size, fill, pattern):
                let size = CGSize(width: size.width.isFinite && size.width > 1 ? size.width : ReaderLayoutMetrics.a4.width,
                                  height: size.height.isFinite && size.height > 1 ? size.height : ReaderLayoutMetrics.a4.height)
                append(sheet, kind: .blank(size: size, fill: fill, pattern: pattern?.sanitized(sheetHeight: sheet.blankFormatHeight ?? size.height)))
            case let .page(index, segments):
                guard index >= 0, index < pageCount else { continue }
                let pageHeight = pageSize(index).height
                var clean: [ReaderSegment] = []
                for segment in segments {
                    switch segment {
                    case let .slice(top, bottom):
                        let t = min(max(top, 0), pageHeight)
                        let b = min(max(bottom, t), pageHeight)
                        if b - t > 0.01 { clean.append(.slice(top: t, bottom: b)) }
                    case let .space(height, fill):
                        if height.isFinite, height > 0.01 { clean.append(.space(height: height, fill: fill)) }
                    }
                }
                // A whole page without anything of the page cannot be: repair. A part of a split page may
                // hold only room.
                if !clean.contains(where: { !$0.isSpace }), sheet.group == nil || clean.isEmpty {
                    clean = [.slice(top: 0, bottom: pageHeight)] + clean
                }
                append(sheet, kind: .page(index: index, segments: clean))
            }
        }
        if result.isEmpty { return .original(pageCount: pageCount, pageSize: pageSize) }
        return ReaderLayout(sheets: result)
    }
}

// MARK: - Geometry

struct ReaderSheetFrame: Sendable {
    /// Sheet size in points.
    let size: CGSize
    /// Layout units per point.
    let scale: CGFloat
    /// Where the sheet is in layout coordinates.
    let frame: CGRect
}

struct ReaderGeometry: Sendable {
    let frames: [ReaderSheetFrame]
    let contentHeight: CGFloat

    init(layout: ReaderLayout, pageSize: (Int) -> CGSize) {
        var frames: [ReaderSheetFrame] = []
        frames.reserveCapacity(layout.sheets.count)
        var top: CGFloat = 0
        for sheet in layout.sheets {
            let size = sheet.size(pageSize: pageSize)
            let scale = ReaderLayoutMetrics.contentWidth / size.width
            let frame = CGRect(x: 0, y: top, width: ReaderLayoutMetrics.contentWidth, height: size.height * scale)
            frames.append(ReaderSheetFrame(size: size, scale: scale, frame: frame))
            top = frame.maxY + ReaderLayoutMetrics.sheetGap
        }
        self.frames = frames
        contentHeight = max(1, top - ReaderLayoutMetrics.sheetGap)
    }

    /// The sheet whose frame contains `y`, nil in a gap or outside.
    func sheet(containing y: CGFloat) -> Int? {
        let index = nearestSheet(to: y)
        guard index >= 0, index < frames.count else { return nil }
        let frame = frames[index].frame
        return y >= frame.minY && y <= frame.maxY ? index : nil
    }

    /// The sheet closest to `y` (0 for an empty geometry).
    func nearestSheet(to y: CGFloat) -> Int {
        guard !frames.isEmpty else { return 0 }
        var low = 0
        var high = frames.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if frames[mid].frame.minY <= y { low = mid } else { high = mid - 1 }
        }
        // `low` is the last sheet starting at or above y; the next one may be closer (y in the gap).
        if low + 1 < frames.count {
            let below = frames[low + 1].frame.minY - y
            let above = y - frames[low].frame.maxY
            if above > 0, below < above { return low + 1 }
        }
        return low
    }

    /// Sheets whose frames intersect the vertical range.
    func sheets(intersecting lower: CGFloat, _ upper: CGFloat) -> Range<Int> {
        guard !frames.isEmpty, upper >= lower else { return 0..<0 }
        var first = nearestSheet(to: lower)
        if first > 0, frames[first - 1].frame.maxY >= lower { first -= 1 }
        var last = first
        while last + 1 < frames.count, frames[last + 1].frame.minY <= upper { last += 1 }
        return first..<(last + 1)
    }
}

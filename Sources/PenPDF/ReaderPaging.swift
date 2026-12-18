//
//  ReaderPaging.swift
//  PenPDF
//
//  Pure geometry shared by the export, the review pictures and the reader — no UIKit, no PencilKit, so
//  it can be checked anywhere:
//  • how a sheet is split into two sheets and joined again (the segments of a page),
//  • how a sheet taller than its format is cut into pages of that format (automatic cuts at the latest
//    position that cuts through nothing),
//  • which rows of a rendered sheet are one colour,
//  • how a position on a sheet maps between two versions of its structure (inserted room),
//  • how review marks map from a picture's 0…1000 coordinates to layout coordinates,
//  • where the labels of review marks go.
//  All lengths are layout units of one sheet (its width is 1000) unless stated otherwise.
//

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - Cutting sheets into pages

enum ReaderPaging {
    /// A piece at most this much taller than its format still fits on one page (rounding).
    static let fitTolerance: CGFloat = 0.5
    /// An automatic cut never makes a page shorter than this share of the format.
    static let minimumPieceFraction: CGFloat = 0.3
    /// An automatic cut in a free gap leaves up to this much of the gap above the content that follows,
    /// so the next page does not start right at the edge of a line.
    static let cutMargin: CGFloat = 12
    /// Page breaks of older files (now converted into split sheets) closer than this to an edge of the
    /// sheet or to another break are dropped.
    static let minimumBreakGap: CGFloat = 4

    /// Sorted breaks strictly inside a sheet of `height`, without near-duplicates (older files only).
    static func normalizedBreaks(_ breaks: [CGFloat], height: CGFloat) -> [CGFloat] {
        var result: [CGFloat] = []
        for value in breaks.filter({ $0.isFinite }).sorted() {
            guard value >= minimumBreakGap, value <= height - minimumBreakGap else { continue }
            if let last = result.last, value - last < minimumBreakGap { continue }
            result.append(value)
        }
        return result
    }

    /// The pieces of a sheet `height` high, top to bottom: one piece, unless the sheet is taller than
    /// `formatHeight`; then it is cut automatically (see `split`). `freeRanges` (sorted, disjoint) are the
    /// positions where a cut cuts through nothing; it is evaluated only if a cut is needed.
    static func pieces(height: CGFloat, formatHeight: CGFloat,
                       freeRanges: () -> [ClosedRange<CGFloat>]) -> [ClosedRange<CGFloat>] {
        guard height > 0, height.isFinite else { return [] }
        guard formatHeight > 1, formatHeight.isFinite, height > formatHeight + fitTolerance else { return [0...height] }
        return split(0...height, formatHeight: formatHeight, freeRanges: freeRanges())
    }

    /// Cuts `part` into pieces no taller than `formatHeight`. Each cut goes as late as possible: into
    /// the latest free range that reaches into the allowed window (from `minimumPieceFraction` of the
    /// format to the full format) — exactly at the format height if that range continues past it,
    /// otherwise up to `cutMargin` above the end of the range (at least in its middle). Without a free
    /// range in the window the cut is made hard at the format height.
    static func split(_ part: ClosedRange<CGFloat>, formatHeight: CGFloat,
                      freeRanges: [ClosedRange<CGFloat>]) -> [ClosedRange<CGFloat>] {
        guard formatHeight > 1 else { return [part] }
        var result: [ClosedRange<CGFloat>] = []
        var start = part.lowerBound
        let end = part.upperBound
        // At most 10 000 pieces (only a broken file could ask for more).
        while end - start > formatHeight + fitTolerance, result.count < 10_000 {
            let limit = start + formatHeight
            let lower = start + formatHeight * minimumPieceFraction
            var cut = limit
            for range in freeRanges.reversed() where range.lowerBound <= limit && range.upperBound >= lower {
                if range.upperBound >= limit {
                    cut = limit
                } else {
                    let gap = range.upperBound - max(range.lowerBound, start)
                    cut = max(max(range.lowerBound, lower), range.upperBound - min(gap / 2, cutMargin))
                }
                break
            }
            result.append(start...cut)
            start = cut
        }
        result.append(start...end)
        return result
    }

    // MARK: Ranges

    /// Sorted, overlapping or touching ranges joined.
    static func merged(_ ranges: [ClosedRange<CGFloat>]) -> [ClosedRange<CGFloat>] {
        var result: [ClosedRange<CGFloat>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// `ranges` minus everything in `blocked`; ranges that shrink to nothing disappear.
    static func subtracting(_ blocked: [ClosedRange<CGFloat>], from ranges: [ClosedRange<CGFloat>]) -> [ClosedRange<CGFloat>] {
        let blocks = merged(blocked)
        var result: [ClosedRange<CGFloat>] = []
        for range in merged(ranges) {
            var parts = [range]
            for block in blocks where block.upperBound > range.lowerBound && block.lowerBound < range.upperBound {
                parts = parts.flatMap { part -> [ClosedRange<CGFloat>] in
                    var kept: [ClosedRange<CGFloat>] = []
                    if block.lowerBound > part.lowerBound { kept.append(part.lowerBound...min(block.lowerBound, part.upperBound)) }
                    if block.upperBound < part.upperBound { kept.append(max(block.upperBound, part.lowerBound)...part.upperBound) }
                    return kept
                }
            }
            result += parts.filter { $0.upperBound > $0.lowerBound }
        }
        return result
    }

    // MARK: Rows of one colour

    /// For each row of an RGBA bitmap with 8 bits per channel (first row in memory first): whether it is
    /// one colour — every pixel within `tolerance` (per channel) of the row's median colour, except for at
    /// most `maxOutliers` pixels (specks of a scan).
    static func uniformRows(pixels: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int,
                            tolerance: Int = 24, maxOutliers: Int = 2) -> [Bool] {
        guard width > 0, height > 0, bytesPerRow >= width * 4, pixels.count >= bytesPerRow * (height - 1) + width * 4 else {
            return Array(repeating: false, count: max(height, 0))
        }
        var result = Array(repeating: false, count: height)
        var histograms = Array(repeating: 0, count: 3 * 256)
        for row in 0..<height {
            let base = row * bytesPerRow
            for index in histograms.indices { histograms[index] = 0 }
            for pixel in 0..<width {
                let offset = base + pixel * 4
                histograms[Int(pixels[offset])] += 1
                histograms[256 + Int(pixels[offset + 1])] += 1
                histograms[512 + Int(pixels[offset + 2])] += 1
            }
            var median = [0, 0, 0]
            for channel in 0..<3 {
                var seen = 0
                for value in 0..<256 {
                    seen += histograms[channel * 256 + value]
                    if seen * 2 >= width { median[channel] = value; break }
                }
            }
            var outliers = 0
            for pixel in 0..<width {
                let offset = base + pixel * 4
                if abs(Int(pixels[offset]) - median[0]) > tolerance
                    || abs(Int(pixels[offset + 1]) - median[1]) > tolerance
                    || abs(Int(pixels[offset + 2]) - median[2]) > tolerance {
                    outliers += 1
                    if outliers > maxOutliers { break }
                }
            }
            result[row] = outliers <= maxOutliers
        }
        return result
    }

    /// Runs of `true` rows as ranges, row `r` covering `origin + r · unitsPerRow …` one row further.
    static func runs(of rows: [Bool], unitsPerRow: CGFloat, origin: CGFloat = 0) -> [ClosedRange<CGFloat>] {
        var result: [ClosedRange<CGFloat>] = []
        var start: Int?
        for (row, isFree) in rows.enumerated() {
            if isFree, start == nil { start = row }
            if !isFree, let first = start {
                result.append((origin + CGFloat(first) * unitsPerRow)...(origin + CGFloat(row) * unitsPerRow))
                start = nil
            }
        }
        if let first = start {
            result.append((origin + CGFloat(first) * unitsPerRow)...(origin + CGFloat(rows.count) * unitsPerRow))
        }
        return result
    }
}

// MARK: - Positions across structure changes

/// Maps a position on a page sheet between two versions of its segments (in points, y down), by what
/// is shown there: a point on the page stays on the same point of the page, a point in inserted room
/// stays at the same depth in the room at the same cut (clamped if the room got smaller; on the cut
/// itself if the room is gone).
enum ReaderContentMap {
    struct Segment: Equatable {
        /// Slices: the page's y of the slice's top edge; rooms: unused.
        var top: CGFloat
        var height: CGFloat
        var isSpace: Bool
    }

    /// A position by content: `page` y on the page and the depth `room` into the room at that cut.
    struct Position: Equatable {
        var page: CGFloat
        var room: CGFloat
    }

    static let tolerance: CGFloat = 0.01

    static func position(of y: CGFloat, in segments: [Segment]) -> Position {
        var offset: CGFloat = 0
        var previousEnd: CGFloat?
        var index = 0
        while index < segments.count {
            let segment = segments[index]
            if !segment.isSpace {
                if y <= offset + segment.height {
                    return Position(page: segment.top + min(max(y - offset, 0), segment.height), room: 0)
                }
                previousEnd = segment.top + segment.height
                offset += segment.height
                index += 1
            } else {
                var end = index
                var height: CGFloat = 0
                while end < segments.count, segments[end].isSpace {
                    height += segments[end].height
                    end += 1
                }
                let cut = previousEnd ?? (end < segments.count ? segments[end].top : 0)
                if y <= offset + height { return Position(page: cut, room: max(y - offset, 0)) }
                offset += height
                index = end
            }
        }
        return Position(page: previousEnd ?? 0, room: 0)
    }

    static func y(of position: Position, in segments: [Segment]) -> CGFloat {
        if position.room > 0 {
            var offset: CGFloat = 0
            var previousEnd: CGFloat?
            var index = 0
            while index < segments.count {
                let segment = segments[index]
                if !segment.isSpace {
                    previousEnd = segment.top + segment.height
                    offset += segment.height
                    index += 1
                    continue
                }
                var end = index
                var height: CGFloat = 0
                while end < segments.count, segments[end].isSpace {
                    height += segments[end].height
                    end += 1
                }
                let cut = previousEnd ?? (end < segments.count ? segments[end].top : 0)
                if abs(cut - position.page) <= tolerance { return offset + min(position.room, height) }
                offset += height
                index = end
            }
        }
        var offset: CGFloat = 0
        var nearest: (distance: CGFloat, y: CGFloat)?
        for segment in segments {
            defer { offset += segment.height }
            guard !segment.isSpace else { continue }
            if position.page >= segment.top - tolerance, position.page <= segment.top + segment.height + tolerance {
                return offset + min(max(position.page - segment.top, 0), segment.height)
            }
            let distance = min(abs(position.page - segment.top), abs(position.page - segment.top - segment.height))
            let candidate = position.page < segment.top ? offset : offset + segment.height
            if distance < (nearest?.distance ?? .greatestFiniteMagnitude) { nearest = (distance, candidate) }
        }
        return nearest?.y ?? 0
    }

    static func map(_ y: CGFloat, from old: [Segment], to new: [Segment]) -> CGFloat {
        if old == new { return y }
        return self.y(of: position(of: y, in: old), in: new)
    }

    /// Whether the page's y lies on one of the sheet's slices (a part of a split page shows only some).
    static func contains(_ page: CGFloat, in segments: [Segment]) -> Bool {
        segments.contains { !$0.isSpace && page >= $0.top - tolerance && page <= $0.top + $0.height + tolerance }
    }
}

// MARK: - Splitting and joining sheets

/// A sheet's segments (points, y down) as the split and the join work with them: slices of the page and
/// rooms with a fill (an opaque tag here).
enum ReaderSheetSplitting {
    struct Segment: Equatable {
        /// Slices: the page's y of the slice's top edge; rooms: unused.
        var top: CGFloat
        var height: CGFloat
        var isSpace: Bool
        /// Rooms: which fill (compared, never interpreted).
        var fill: Int

        static func slice(_ top: CGFloat, _ bottom: CGFloat) -> Segment {
            Segment(top: top, height: bottom - top, isSpace: false, fill: 0)
        }

        static func space(_ height: CGFloat, fill: Int = 0) -> Segment {
            Segment(top: 0, height: height, isSpace: true, fill: fill)
        }
    }

    static let tolerance: CGFloat = 0.01

    /// The segments above and below `y`: a slice or a room that the cut goes through is divided in two.
    static func split(_ segments: [Segment], at y: CGFloat) -> (upper: [Segment], lower: [Segment]) {
        var upper: [Segment] = []
        var lower: [Segment] = []
        var offset: CGFloat = 0
        for segment in segments {
            defer { offset += segment.height }
            if offset + segment.height <= y + tolerance {
                upper.append(segment)
            } else if offset >= y - tolerance {
                lower.append(segment)
            } else {
                let local = y - offset
                if segment.isSpace {
                    upper.append(.space(local, fill: segment.fill))
                    lower.append(.space(segment.height - local, fill: segment.fill))
                } else {
                    upper.append(.slice(segment.top, segment.top + local))
                    lower.append(.slice(segment.top + local, segment.top + segment.height))
                }
            }
        }
        return (upper.filter { $0.height > tolerance }, lower.filter { $0.height > tolerance })
    }

    /// The two parts as one again: a slice or a room the split divided becomes whole (a page slice that
    /// continues where the other ends; two rooms of the same fill), so splitting and joining give back
    /// exactly what there was.
    static func join(_ upper: [Segment], _ lower: [Segment]) -> [Segment] {
        guard let last = upper.last, let first = lower.first else { return upper + lower }
        if !last.isSpace, !first.isSpace, abs(last.top + last.height - first.top) <= tolerance {
            return upper.dropLast() + [.slice(last.top, first.top + first.height)] + lower.dropFirst()
        }
        if last.isSpace, first.isSpace, last.fill == first.fill {
            return upper.dropLast() + [.space(last.height + first.height, fill: last.fill)] + lower.dropFirst()
        }
        return upper + lower
    }

    static func height(of segments: [Segment]) -> CGFloat {
        segments.reduce(0) { $0 + $1.height }
    }
}

// MARK: - Review marks: picture ↔ layout

enum ReaderReviewMapping {
    /// A mark's box in a picture's 0…1000 coordinates, clamped to the picture; nil if nothing is left.
    static func clampedBox(x: Double, y: Double, width: Double, height: Double) -> CGRect? {
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite else { return nil }
        var left = x, right = x + width, top = y, bottom = y + height
        if right < left { swap(&left, &right) }
        if bottom < top { swap(&top, &bottom) }
        left = min(max(left, 0), 1000)
        right = min(max(right, 0), 1000)
        top = min(max(top, 0), 1000)
        bottom = min(max(bottom, 0), 1000)
        guard right - left > 0, bottom - top > 0 else { return nil }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// A box in picture coordinates (0…1000 on both axes) → the layout rect it covers when the picture
    /// shows the layout rect `shown`.
    static func layoutRect(of box: CGRect, in shown: CGRect) -> CGRect {
        CGRect(x: shown.minX + box.minX / 1000 * shown.width, y: shown.minY + box.minY / 1000 * shown.height,
               width: box.width / 1000 * shown.width, height: box.height / 1000 * shown.height)
    }
}

// MARK: - Occupied areas

/// A coarse map of where a sheet is covered — by ink or by printed content — in square cells of
/// `cellSize` layout units, origin at the sheet's top-left corner.
struct ReaderOccupancyGrid: Equatable {
    let cellSize: CGFloat
    let columns: Int
    let rows: Int
    private(set) var cells: [Bool]

    init(size: CGSize, cellSize: CGFloat) {
        let cell = max(cellSize, 1)
        self.cellSize = cell
        columns = max(1, min(Int(saturating: (max(size.width, 1) / cell).rounded(.up)), 10_000))
        rows = max(1, min(Int(saturating: (max(size.height, 1) / cell).rounded(.up)), 100_000))
        cells = Array(repeating: false, count: columns * rows)
    }

    var isEmpty: Bool { !cells.contains(true) }

    func isMarked(column: Int, row: Int) -> Bool {
        column >= 0 && column < columns && row >= 0 && row < rows && cells[row * columns + column]
    }

    /// Marks every cell `rect` touches (a point marks its cell).
    mutating func mark(_ rect: CGRect) {
        guard let range = cells(touching: rect) else { return }
        for row in range.rows {
            for column in range.columns { cells[row * columns + column] = true }
        }
    }

    /// Marks what `other` marks (same size and cells).
    mutating func formUnion(_ other: ReaderOccupancyGrid) {
        guard other.columns == columns, other.rows == rows, other.cellSize == cellSize else { return }
        for index in cells.indices where other.cells[index] { cells[index] = true }
    }

    /// The part of `rect` (in layout units²) that lies in marked cells.
    func coveredArea(in rect: CGRect) -> CGFloat {
        guard rect.width > 0, rect.height > 0, let range = cells(touching: rect) else { return 0 }
        var area: CGFloat = 0
        for row in range.rows {
            for column in range.columns where cells[row * columns + column] {
                let cell = CGRect(x: CGFloat(column) * cellSize, y: CGFloat(row) * cellSize, width: cellSize, height: cellSize)
                let overlap = cell.intersection(rect)
                if !overlap.isNull { area += overlap.width * overlap.height }
            }
        }
        return area
    }

    private func cells(touching rect: CGRect) -> (rows: ClosedRange<Int>, columns: ClosedRange<Int>)? {
        guard !rect.isNull, rect.minX.isFinite, rect.minY.isFinite, rect.maxX.isFinite, rect.maxY.isFinite else { return nil }
        let firstColumn = max(0, Int(saturating: (rect.minX / cellSize).rounded(.down)))
        let firstRow = max(0, Int(saturating: (rect.minY / cellSize).rounded(.down)))
        let lastColumn = min(columns - 1, max(firstColumn, Int(saturating: ((rect.maxX - 0.0001) / cellSize).rounded(.down))))
        let lastRow = min(rows - 1, max(firstRow, Int(saturating: ((rect.maxY - 0.0001) / cellSize).rounded(.down))))
        guard firstColumn <= lastColumn, firstRow <= lastRow, firstColumn < columns, firstRow < rows else { return nil }
        return (firstRow...lastRow, firstColumn...lastColumn)
    }

    /// Printed content of a rendered sheet (RGBA, 8 bits per channel, first row in memory = top, each
    /// pixel `unitsPerPixel` layout units): pixels that differ from their row's median colour by more
    /// than `tolerance` mark their cell.
    static func content(pixels: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int,
                        unitsPerPixel: CGFloat, size: CGSize, cellSize: CGFloat, tolerance: Int = 40) -> ReaderOccupancyGrid {
        var grid = ReaderOccupancyGrid(size: size, cellSize: cellSize)
        guard width > 0, height > 0, bytesPerRow >= width * 4, pixels.count >= bytesPerRow * (height - 1) + width * 4 else {
            return grid
        }
        var histograms = Array(repeating: 0, count: 3 * 256)
        for row in 0..<height {
            let base = row * bytesPerRow
            for index in histograms.indices { histograms[index] = 0 }
            for pixel in 0..<width {
                let offset = base + pixel * 4
                histograms[Int(pixels[offset])] += 1
                histograms[256 + Int(pixels[offset + 1])] += 1
                histograms[512 + Int(pixels[offset + 2])] += 1
            }
            var median = [0, 0, 0]
            for channel in 0..<3 {
                var seen = 0
                for value in 0..<256 {
                    seen += histograms[channel * 256 + value]
                    if seen * 2 >= width { median[channel] = value; break }
                }
            }
            let y = CGFloat(row) * unitsPerPixel
            for pixel in 0..<width {
                let offset = base + pixel * 4
                if abs(Int(pixels[offset]) - median[0]) > tolerance
                    || abs(Int(pixels[offset + 1]) - median[1]) > tolerance
                    || abs(Int(pixels[offset + 2]) - median[2]) > tolerance {
                    grid.mark(CGRect(x: CGFloat(pixel) * unitsPerPixel, y: y, width: unitsPerPixel, height: unitsPerPixel))
                }
            }
        }
        return grid
    }
}

// MARK: - Review labels

enum ReaderReviewPlacement {
    /// Frames for the labels of marks on a sheet of `sheetSize`. `marks[i]` is the area mark i draws
    /// (its frame, underline or tick); `sizes[i]` its label (zero: none), which must fit the sheet's width.
    ///
    /// Labels never knowingly cover marks or other labels, and as little of `occupied` (ink, printed
    /// content) as possible. The candidates, in this order of preference: below the mark (left-aligned
    /// with it), above it, to its right, to its left, then further down (and further up) in small steps.
    /// Every candidate lies inside the sheet. The one chosen has the lowest cost: covering a mark or a
    /// label counts a million per unit², covered ink or print one per unit², and the preference order
    /// and the distance from the mark add a little (moving 100 units away is worth about a fifth of a
    /// typical label not covering ink). Marks are placed top to bottom, left to right.
    static func labelFrames(marks: [CGRect], sizes: [CGSize], sheetSize: CGSize, occupied: ReaderOccupancyGrid? = nil,
                            gap: CGFloat = 5, margin: CGFloat = 6, step: CGFloat = 6) -> [CGRect?] {
        var frames = [CGRect?](repeating: nil, count: marks.count)
        var placed: [CGRect] = []
        let order = marks.indices.sorted { a, b in
            marks[a].minY != marks[b].minY ? marks[a].minY < marks[b].minY : marks[a].minX < marks[b].minX
        }
        let obstacles = marks.map { $0.insetBy(dx: -1.5, dy: -1.5) }
        for index in order where index < sizes.count {
            let size = sizes[index]
            guard size.width > 0, size.height > 0 else { continue }
            let candidates = self.candidates(around: marks[index], size: size, sheetSize: sheetSize,
                                             gap: gap, margin: margin, step: step)
            var best: (frame: CGRect, cost: CGFloat)?
            for candidate in candidates {
                var hard: CGFloat = 0
                for obstacle in obstacles { hard += overlap(obstacle, candidate.frame) }
                for label in placed { hard += overlap(label.insetBy(dx: -1.5, dy: -1.5), candidate.frame) }
                let soft = occupied?.coveredArea(in: candidate.frame) ?? 0
                let cost = hard * 1_000_000 + soft + candidate.penalty
                if cost < (best?.cost ?? .greatestFiniteMagnitude) { best = (candidate.frame, cost) }
                // Nothing beats a free spot at the preferred place.
                if cost == 0 { break }
            }
            guard let frame = best?.frame else { continue }
            frames[index] = frame
            placed.append(frame)
        }
        return frames
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let common = a.intersection(b)
        return common.isNull ? 0 : common.width * common.height
    }

    /// The places a label may go, inside the sheet, with what each costs by its position alone.
    static func candidates(around mark: CGRect, size: CGSize, sheetSize: CGSize, gap: CGFloat, margin: CGFloat,
                           step: CGFloat) -> [(frame: CGRect, penalty: CGFloat)] {
        let right = sheetSize.width - margin
        let bottom = sheetSize.height - margin
        let alignedX = min(max(mark.minX, margin), max(margin, right - size.width))
        let sideY = min(max(mark.minY, margin), max(margin, bottom - size.height))
        func fits(_ frame: CGRect) -> Bool {
            frame.minX >= margin - 0.001 && frame.maxX <= right + 0.001 && frame.minY >= margin - 0.001 && frame.maxY <= bottom + 0.001
        }
        var result: [(CGRect, CGFloat)] = []
        let preferred: [(CGRect, CGFloat)] = [
            (CGRect(x: alignedX, y: mark.maxY + gap, width: size.width, height: size.height), 0),
            (CGRect(x: alignedX, y: mark.minY - gap - size.height, width: size.width, height: size.height), 150),
            (CGRect(x: mark.maxX + gap, y: sideY, width: size.width, height: size.height), 250),
            (CGRect(x: mark.minX - gap - size.width, y: sideY, width: size.width, height: size.height), 350),
        ]
        result += preferred.filter { fits($0.0) }
        // Not further than this from the mark, or the label no longer reads as belonging to it.
        let stepSize = max(step, 1)
        var distance = stepSize
        while distance <= 360 {
            let down = CGRect(x: alignedX, y: mark.maxY + gap + distance, width: size.width, height: size.height)
            if fits(down) { result.append((down, 500 + distance * 10)) }
            let up = CGRect(x: alignedX, y: mark.minY - gap - size.height - distance, width: size.width, height: size.height)
            if fits(up) { result.append((up, 520 + distance * 10)) }
            distance += stepSize
        }
        if result.isEmpty {
            // A sheet too small for the label: as far inside as it goes.
            result.append((CGRect(x: alignedX, y: max(margin, min(mark.maxY + gap, bottom - size.height)),
                                  width: size.width, height: size.height), 0))
        }
        return result
    }
}

// MARK: - Cropping to the handwriting

/// Which rows of a sheet a picture of the handwriting shows: from the task heading above the ink (or a
/// fixed margin above it) to a small margin below it, in full width. Margins are given in pixels of the
/// sheet drawn with a long edge of 2000 px and scale with the sheet.
enum ReaderHandwritingCrop {
    static let referenceLongEdge: CGFloat = 2000
    /// Above the ink when no heading is found.
    static let marginAbove: CGFloat = 150
    /// Below the ink.
    static let marginBelow: CGFloat = 40
    /// Above a heading the picture starts with.
    static let marginAboveHeading: CGFloat = 10
    /// A heading is only looked for this far (share of the sheet height) above the ink.
    static let headingSearchShare: CGFloat = 0.35

    /// The rows as shares of the sheet height (0 = top, 1 = bottom). All lengths in one unit, measured from
    /// the sheet's top: the ink's extent, the sheet's height and long edge, and the tops of the lines that
    /// are task headings. `searchHeight`: what the heading search reaches is a share of (default: the
    /// sheet's height; a part of a divided page passes the page's). Nil for an empty or invalid ink extent.
    static func rows(inkTop: CGFloat, inkBottom: CGFloat, sheetHeight: CGFloat, longEdge: CGFloat,
                     headingTops: [CGFloat], searchHeight: CGFloat? = nil) -> ClosedRange<Double>? {
        guard sheetHeight > 0, longEdge > 0, inkTop.isFinite, inkBottom.isFinite, inkBottom >= inkTop else { return nil }
        let pixel = longEdge / referenceLongEdge
        let top = min(max(inkTop, 0), sheetHeight)
        let bottom = min(max(inkBottom, top), sheetHeight)
        let reach = searchHeight.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? sheetHeight
        let lowestAllowed = top - headingSearchShare * reach
        let heading = headingTops.filter { $0.isFinite && $0 <= top && $0 >= lowestAllowed }.max()
        let start = heading.map { $0 - marginAboveHeading * pixel } ?? top - marginAbove * pixel
        let end = bottom + marginBelow * pixel
        let first = Double(min(max(start, 0), sheetHeight) / sheetHeight)
        let last = Double(min(max(end, 0), sheetHeight) / sheetHeight)
        return first...max(first, last)
    }

    private static let keywordHeading = try? NSRegularExpression(
        pattern: #"^(?i:aufgabe|aufg\.?|beispiel|bsp\.?|übung|uebung|teil|task|problem|exercise)\s*(?i:nr\.?\s*)?(?:\d{1,3}(?:\.\d{1,3})*[a-z]?|(?<=\s)(?:[IVX]{1,4}|[A-Z]))(?=$|[^\p{L}\p{N}])"#)
    private static let numberedHeading = try? NSRegularExpression(
        pattern: #"^\d{1,2}\.(?:\d{1,2}\.?){0,3}\s+(\p{Lu}\p{L}*)"#)
    private static let months: Set<String> = [
        "januar", "jänner", "februar", "feber", "märz", "april", "mai", "juni", "juli", "august", "september",
        "oktober", "november", "dezember", "january", "february", "march", "may", "june", "july", "october", "december",
    ]

    /// Whether a line of a page's text heads a task: a task word with a number ("Aufgabe 1: Kräfte
    /// zerlegen", "Bsp. 2.3", "Übung 5 – Reibung", "Task 3", "Teil II") or a section number before a
    /// capitalised word ("3.1 Nahtstelle mit e^x", "3. Kinematik"; not "2.5 m", not "10. Juni").
    /// Subtask labels — "(a)", "a)", "(i)" — are not headings: they belong to the task above them, whose
    /// statement the picture should include. With `emphasized` (most of the line bold or larger than the
    /// page's text) a short line that starts with a capital or a digit counts too.
    static func isTaskHeading(_ line: String, emphasized: Bool = false) -> Bool {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        let range = NSRange(text.startIndex..., in: text)
        if keywordHeading?.firstMatch(in: text, range: range) != nil { return true }
        if let match = numberedHeading?.firstMatch(in: text, range: range),
           let wordRange = Range(match.range(at: 1), in: text) {
            return !months.contains(text[wordRange].lowercased())
        }
        guard emphasized, (2...60).contains(text.count), let first = text.first, first.isUppercase || first.isNumber else {
            return false
        }
        return text.split(separator: " ").count <= 8 && !text.hasPrefix("(") && !text.hasSuffix(".")
    }
}

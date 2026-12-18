//
//  ReaderReorder.swift
//  PenPDF
//
//  Moving sheets to another place in the column ("Seiten" → "Verschieben"), as a pure transformation of the
//  layout and a plan for the ink; Foundation only, so it can be checked off the device. The reader applies the
//  plan to its one drawing (ReaderStructure.moveSheets, ReaderModel.swift).
//
//  • Units: the parts of a divided page that stand next to each other move together, as one unit (so they can still
//    be joined); every other sheet — a blank sheet, a whole page, a part standing alone — is a unit of its own.
//    Moving a sheet moves its unit.
//  • A move takes the units holding the chosen sheets out, in their order, and puts them in at the target: the
//    start, the end, or before/after the unit of a sheet (which may be one that moves; the place is the gap in the
//    order before the move).
//  • Every sheet keeps its id, kind and group: review marks (anchored to sheet ids, in the sheet's own coordinates)
//    and the PDF page a sheet shows stay right without being touched. The export follows the new order.
//  • Ink belongs to the sheet nearest to its vertical centre (as ReaderGeometry.nearestSheet: a stroke in the gap
//    goes with the closer sheet) and moves exactly as far as that sheet's top: it keeps its place on the sheet. Ink
//    beyond the ends of the column (more than half a gap above the first sheet or below the last) stays where it is.
//

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum ReaderReorder {
    enum Target: Equatable {
        case start
        case end
        case before(String)
        case after(String)
    }

    /// The units of `layout`, in order: index ranges of sheets that move together.
    static func units(of layout: ReaderLayout) -> [Range<Int>] {
        var units: [Range<Int>] = []
        var index = 0
        let sheets = layout.sheets
        while index < sheets.count {
            var end = index + 1
            if let group = sheets[index].group {
                while end < sheets.count, sheets[end].group == group { end += 1 }
            }
            units.append(index..<end)
            index = end
        }
        return units
    }

    struct Plan {
        /// The layout after the move.
        let layout: ReaderLayout
        /// New position → index of the sheet before the move.
        let order: [Int]
        /// How far each sheet (by its index before the move) moved down, in layout units.
        let deltas: [CGFloat]
        /// The geometry before the move, which ink is assigned to sheets with.
        let geometry: ReaderGeometry

        /// How far ink centred at `y` (layout coordinates before the move) moves down. Ink beyond the column's ends
        /// (further than half a gap above the first sheet or below the last) stays: the document keeps its height,
        /// so it stays beyond them and never comes to lie over a sheet.
        func delta(forInkCenteredAt y: CGFloat) -> CGFloat {
            guard !deltas.isEmpty, y.isFinite, let first = geometry.frames.first?.frame, let last = geometry.frames.last?.frame,
                  y >= first.minY - ReaderLayoutMetrics.sheetGap / 2, y <= last.maxY + ReaderLayoutMetrics.sheetGap / 2 else { return 0 }
            let owner = geometry.nearestSheet(to: y)
            return owner >= 0 && owner < deltas.count ? deltas[owner] : 0
        }
    }

    /// The new order (new position → old index) when the units holding the sheets `ids` move to `target`, nil if
    /// nothing moves (no such sheet, an unknown target, or the order stays as it is).
    static func order(of layout: ReaderLayout, moving ids: Set<String>, to target: Target) -> [Int]? {
        let units = units(of: layout)
        let moving = units.indices.filter { unit in units[unit].contains { ids.contains(layout.sheets[$0].id) } }
        guard !moving.isEmpty else { return nil }
        // The gap (0…units.count) the moved units go into, counted in the order before the move.
        let gap: Int
        switch target {
        case .start:
            gap = 0
        case .end:
            gap = units.count
        case let .before(id), let .after(id):
            guard let sheet = layout.sheets.firstIndex(where: { $0.id == id }),
                  let unit = units.firstIndex(where: { $0.contains(sheet) }) else { return nil }
            if case .before = target { gap = unit } else { gap = unit + 1 }
        }
        let movingSet = Set(moving)
        let staying = units.indices.filter { !movingSet.contains($0) }
        let insertAt = staying.filter { $0 < gap }.count
        var unitOrder = staying
        unitOrder.insert(contentsOf: moving, at: insertAt)
        let order = unitOrder.flatMap { Array(units[$0]) }
        return order == Array(layout.sheets.indices) ? nil : order
    }

    /// The move as a plan: the new layout, and how far each sheet (and the ink on it) moves. `geometry` must be the
    /// layout's own. Nil if nothing moves.
    static func plan(layout: ReaderLayout, geometry: ReaderGeometry, moving ids: Set<String>, to target: Target) -> Plan? {
        guard geometry.frames.count == layout.sheets.count,
              let order = order(of: layout, moving: ids, to: target) else { return nil }
        var deltas = Array(repeating: CGFloat(0), count: order.count)
        var top: CGFloat = 0
        for old in order {
            let frame = geometry.frames[old].frame
            deltas[old] = top - frame.minY
            // As ReaderGeometry adds it up, so the new geometry has exactly these tops.
            top = top + frame.height + ReaderLayoutMetrics.sheetGap
        }
        let moved = ReaderLayout(sheets: order.map { layout.sheets[$0] })
        return Plan(layout: moved, order: order, deltas: deltas, geometry: geometry)
    }
}

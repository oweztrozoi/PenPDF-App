import Foundation

// MARK: Zoom out ("Weitestes Herauszoomen")

/// An iPad's reader as ReaderViewController measures it: fit zoom from the width, the height the sheets have.
private struct Screen {
    var width: CGFloat
    var height: CGFloat
    var fit: CGFloat { (width - 16) / ReaderLayoutMetrics.contentWidth }
    /// Height less the top inset (64) and the bottom margin (16).
    var viewport: CGFloat { height - 64 - 16 }
}

private let a4Height = ReaderLayoutMetrics.contentWidth * ReaderLayoutMetrics.a4.height / ReaderLayoutMetrics.a4.width
private let gap = ReaderLayoutMetrics.sheetGap

@MainActor
func phaseZoomOut() async throws {
    typealias Z = ReaderZoomOut
    let portrait = Screen(width: 834, height: 1194), landscape = Screen(width: 1194, height: 834)
    let small = Screen(width: 744, height: 1133), split = Screen(width: 320, height: 1194)

    // The standard is the old limit where that already shows a whole page.
    for screen in [portrait, small, split] {
        let minimum = Z.minimumZoom(fit: screen.fit, pages: 1, sheetHeight: a4Height, viewportHeight: screen.viewport, gap: gap)
        check(abs(minimum - screen.fit * 0.5) < 1e-9, "1 page in portrait \(screen.width)×\(screen.height): the old 0.5 × fit width (\(minimum))")
    }
    // In landscape it shows a whole A4 page, a little further than the old limit.
    let landscapeOne = Z.minimumZoom(fit: landscape.fit, pages: 1, sheetHeight: a4Height, viewportHeight: landscape.viewport, gap: gap)
    check(landscapeOne <= landscape.fit * 0.5 && landscapeOne * a4Height <= landscape.viewport + 1e-6
          && abs(landscapeOne * a4Height - landscape.viewport) < 1e-6, "1 page in landscape: exactly one A4 page high (\(landscapeOne))")

    // N pages: N sheets and their gaps fit into the height, never more than the old limit, smaller with more pages.
    for screen in [portrait, landscape, small, split] {
        var last = CGFloat.infinity
        for pages in Z.choices {
            let minimum = Z.minimumZoom(fit: screen.fit, pages: pages, sheetHeight: a4Height, viewportHeight: screen.viewport, gap: gap)
            let column = CGFloat(pages) * a4Height + CGFloat(pages - 1) * gap
            check(minimum * column <= screen.viewport + 1e-6, "\(pages) pages fit on \(screen.width)×\(screen.height)")
            check(minimum <= screen.fit * 0.5 + 1e-12 && minimum > 0, "\(pages) pages: never narrower than the old range")
            check(minimum <= last + 1e-12, "\(pages) pages: no less far out than fewer pages")
            if pages >= 2 { check(abs(minimum * column - screen.viewport) < 1e-6 || minimum == screen.fit * 0.5, "\(pages) pages: exactly as many as set") }
            last = minimum
        }
    }
    let ten = Z.minimumZoom(fit: portrait.fit, pages: 10, sheetHeight: a4Height, viewportHeight: portrait.viewport, gap: gap)
    check(ten * ReaderLayoutMetrics.contentWidth > 60 && ten * ReaderLayoutMetrics.contentWidth < 90,
          "10 A4 pages in portrait: a column about 77 pt wide (\(ten * ReaderLayoutMetrics.contentWidth))")

    // Odd sizes: landscape slides, a tall sheet, a strip, mixed documents (the median decides).
    let slide: CGFloat = 1000 * 9 / 16
    let slides = Z.minimumZoom(fit: portrait.fit, pages: 8, sheetHeight: slide, viewportHeight: portrait.viewport, gap: gap)
    check(abs(slides * (8 * slide + 7 * gap) - portrait.viewport) < 1e-6, "8 slides fit exactly")
    check(Z.minimumZoom(fit: portrait.fit, pages: 3, sheetHeight: slide, viewportHeight: portrait.viewport, gap: gap) == portrait.fit * 0.5,
          "3 slides: the old limit shows more already")
    check(Z.minimumZoom(fit: portrait.fit, pages: 1, sheetHeight: slide, viewportHeight: portrait.viewport, gap: gap) == portrait.fit * 0.5,
          "1 slide: the old limit (it showed more already)")
    let strip = Z.minimumZoom(fit: portrait.fit, pages: 2, sheetHeight: 40, viewportHeight: portrait.viewport, gap: gap)
    check(strip == portrait.fit * 0.5, "low sheets: the old limit, never a zoom-in")
    let tall = Z.minimumZoom(fit: portrait.fit, pages: 10, sheetHeight: 1_000_000, viewportHeight: portrait.viewport, gap: gap)
    check(tall == portrait.fit * Z.floorRelativeToFit, "an absurdly tall sheet: the floor of 1 % of fit width")
    check(Z.typicalHeight([a4Height, a4Height, slide, a4Height * 3, a4Height]) == a4Height, "median: a few odd sheets do not decide")
    check(Z.typicalHeight([100, 300]) == 200 && Z.typicalHeight([]) == a4Height && Z.typicalHeight([.nan, -1, 0]) == a4Height
          && Z.typicalHeight([.infinity, 500]) == 500, "median of two; nothing valid: A4")
    check(Z.minimumZoom(fit: portrait.fit, pages: 4, sheetHeight: a4Height, viewportHeight: 0, gap: gap) == portrait.fit * 0.5
          && Z.minimumZoom(fit: portrait.fit, pages: 4, sheetHeight: .nan, viewportHeight: portrait.viewport, gap: gap) == portrait.fit * 0.5
          && Z.minimumZoom(fit: 0, pages: 4, sheetHeight: a4Height, viewportHeight: portrait.viewport, gap: gap) == 0,
          "no height, no sheet, no width: the old limit")
    check(Z.minimumZoom(fit: portrait.fit, pages: 5, sheetHeight: a4Height, viewportHeight: portrait.viewport, gap: gap)
          == Z.minimumZoom(fit: portrait.fit, pages: 1, sheetHeight: a4Height, viewportHeight: portrait.viewport, gap: gap),
          "a value not offered counts as the standard")

    // The stored value.
    check(Z.pages(from: nil) == 1 && Z.pages(from: NSNumber(value: 4)) == 4 && Z.pages(from: 10) == 10 && Z.pages(from: 6.0) == 6,
          "valid values")
    check(Z.pages(from: 5) == 1 && Z.pages(from: 0) == 1 && Z.pages(from: -2) == 1 && Z.pages(from: 4.5) == 1 && Z.pages(from: "4") == 1
          && Z.pages(from: true) == 1 && Z.pages(from: NSNumber(value: true)) == 1 && Z.pages(from: Double.nan) == 1
          && Z.pages(from: 1e30) == 1, "anything else: the standard")
    for (json, expected) in [(#"{"settings":{"max_zoom_out":8}}"#, 8), (#"{"settings":{"max_zoom_out":true}}"#, 1),
                             (#"{"settings":{"max_zoom_out":7}}"#, 1), (#"{"settings":{"max_zoom_out":"10"}}"#, 1),
                             (#"{"settings":{"max_zoom_out":3.0}}"#, 3), (#"{"settings":{}}"#, 1)] {
        check(ConfigLogic.values(from: ConfigLogic.parse(Data(json.utf8)) ?? [:]).maxZoomOut == expected, "read from \(json)")
    }
    var values = ConfigValues()
    check(values.maxZoomOut == 1 && !values.freeMove, "defaults: 1 page, not free")
    values.maxZoomOut = 6
    values.freeMove = true
    let reread = ConfigLogic.parse(ConfigLogic.encode(ConfigLogic.compose(raw: [:], values: values, updatedAt: Date(), appVersion: "test")) ?? Data()) ?? [:]
    let settings = reread["settings"] as? [String: Any]
    check(settings?["max_zoom_out"] as? Int == 6 && settings?["free_move"] as? Bool == true
          && ConfigLogic.values(from: reread).maxZoomOut == 6 && ConfigLogic.values(from: reread).freeMove,
          "written as settings.max_zoom_out / free_move and read back")
    values.maxZoomOut = 7
    let invalid = ConfigLogic.compose(raw: [:], values: values, updatedAt: Date(), appVersion: "test")
    check((invalid["settings"] as? [String: Any])?["max_zoom_out"] as? Int == 1, "an invalid value is never written")
    check(!ConfigLogic.values(from: ConfigLogic.parse(Data(#"{"settings":{"free_move":1}}"#.utf8)) ?? [:]).freeMove,
          "free_move: only a real boolean counts")
    // An older file without the keys: no change of its own.
    let older = ConfigLogic.parse(Data(#"{"schema_version":2,"settings":{"scribble_erase":true}}"#.utf8)) ?? [:]
    check(ConfigLogic.baseline(older) == ConfigLogic.fingerprint(ConfigLogic.compose(raw: older, values: ConfigLogic.values(from: older),
                                                                                         updatedAt: Date(timeIntervalSince1970: 0), appVersion: "")),
          "an older file reads as unchanged")

    // Mirrored from the app's settings into penpdf-config.json.
    let store = ConfigStore(library: library)
    check(defaults.integer(forKey: ConfigStore.Key.maxZoomOut) == 1 && !defaults.bool(forKey: ConfigStore.Key.freeMove),
          "a new installation: 1 page, not free")
    defaults.set(10, forKey: ConfigStore.Key.maxZoomOut)
    defaults.set(true, forKey: ConfigStore.Key.freeMove)
    store.collect()
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PenPDF")
    let local = (try? Data(contentsOf: support.appendingPathComponent(ConfigLogic.fileName))).flatMap { ConfigLogic.parse($0) }
    let mirrored = local?["settings"] as? [String: Any]
    check(mirrored?["max_zoom_out"] as? Int == 10 && mirrored?["free_move"] as? Bool == true, "mirrored into penpdf-config.json")
    defaults.set(9, forKey: ConfigStore.Key.maxZoomOut)
    store.collect()
    let again = (try? Data(contentsOf: support.appendingPathComponent(ConfigLogic.fileName))).flatMap { ConfigLogic.parse($0) }
    check((again?["settings"] as? [String: Any])?["max_zoom_out"] as? Int == 1, "an invalid local value goes out as the standard")
}

// MARK: Free movement ("Frei bewegen")

@MainActor
func phaseFreeMove() async throws {
    typealias F = ReaderFreeMove
    let margin: CGFloat = 8
    for view in [CGFloat(834), 1194, 320, 744] {
        let fitWidth = view - 2 * margin
        var widths: [CGFloat] = []
        var width: CGFloat = 20
        while width <= view * 3 { widths.append(width); width += 3.7 }
        widths += [fitWidth, fitWidth - 0.001, fitWidth + 0.001, view, view / 2, view / 4]
        for column in widths.sorted() {
            let locked = F.horizontalInset(viewWidth: view, columnWidth: column, margin: margin, free: false)
            check(abs(locked - max(margin, (view - column) / 2)) < 1e-9, "off: as before (\(view), \(column))")
            let inset = F.horizontalInset(viewWidth: view, columnWidth: column, margin: margin, free: true)
            check(inset >= margin && inset >= locked - 1e-9, "on: never less room than off (\(view), \(column))")
            if column >= fitWidth { check(abs(inset - locked) < 1e-9, "at fit width and wider: the edges as without it (\(view), \(column))") }
            // Anywhere in the range the column covers the middle of the screen; it never leaves the screen.
            let range = F.offsetRange(viewWidth: view, columnWidth: column, inset: inset)
            for offset in stride(from: range.lowerBound, through: range.upperBound, by: max((range.upperBound - range.lowerBound) / 13, 0.5)) + [range.upperBound] {
                let left = -offset
                if column < fitWidth {
                    check(left <= view / 2 + 1e-9 && left + column >= view / 2 - 1e-9, "the column covers the centre line (\(view), \(column), \(offset))")
                }
                check(left + column > 0 && left < view, "never out of sight (\(view), \(column), \(offset))")
            }
            let centred = F.centredOffset(viewWidth: view, columnWidth: column)
            if column < fitWidth { check(range.contains(centred), "the centred position is allowed (\(view), \(column))") }
        }
        // Continuous in the width: no jump while pinching through fit width.
        let sorted = widths.sorted()
        for (a, b) in zip(sorted, sorted.dropFirst()) {
            let ia = F.horizontalInset(viewWidth: view, columnWidth: a, margin: margin, free: true)
            let ib = F.horizontalInset(viewWidth: view, columnWidth: b, margin: margin, free: true)
            check(abs(ia - ib) <= 1.5 * (b - a) + 1e-9, "no jump between \(a) and \(b) (\(view))")
        }
        // The narrower, the further: half a fit width narrower or more, the far edge reaches the middle.
        let half = F.horizontalInset(viewWidth: view, columnWidth: fitWidth / 2, margin: margin, free: true)
        check(abs(half - (view / 2)) < 1e-9, "half of fit width: may move until its edge is in the middle (\(view))")
        let travelNear = F.horizontalInset(viewWidth: view, columnWidth: fitWidth * 0.9, margin: margin, free: true)
            - F.horizontalInset(viewWidth: view, columnWidth: fitWidth * 0.9, margin: margin, free: false)
        let travelFar = F.horizontalInset(viewWidth: view, columnWidth: fitWidth * 0.6, margin: margin, free: true)
            - F.horizontalInset(viewWidth: view, columnWidth: fitWidth * 0.6, margin: margin, free: false)
        check(travelNear > 0 && travelFar > travelNear, "a narrower column travels further (\(view))")
        check(F.isNarrow(viewWidth: view, columnWidth: fitWidth - 1, margin: margin) && !F.isNarrow(viewWidth: view, columnWidth: fitWidth, margin: margin),
              "narrow: below fit width")
    }
    // Wider than the screen: the usual range of the zoomed-in page.
    let range = F.offsetRange(viewWidth: 834, columnWidth: 2000, inset: F.horizontalInset(viewWidth: 834, columnWidth: 2000, margin: margin, free: true))
    check(range == -8...(2000 + 8 - 834), "zoomed in: from margin to margin")
}

// MARK: Moving sheets

private let pageHeights: [Int: CGFloat] = [3: 595.28, 4: 1200]   // page 3 landscape, page 4 long; the rest A4
private func pageSize(_ index: Int) -> CGSize {
    CGSize(width: ReaderLayoutMetrics.a4.width, height: pageHeights[index] ?? ReaderLayoutMetrics.a4.height)
}

private func page(_ id: String, _ index: Int, group: String? = nil, segments: [ReaderSegment]? = nil) -> ReaderSheet {
    ReaderSheet(id: id, kind: .page(index: index, segments: segments ?? [.slice(top: 0, bottom: pageSize(index).height)]), group: group)
}

private func blank(_ id: String, height: CGFloat = ReaderLayoutMetrics.a4.height, group: String? = nil) -> ReaderSheet {
    ReaderSheet(id: id, kind: .blank(size: CGSize(width: ReaderLayoutMetrics.a4.width, height: height), fill: .white), group: group)
}

/// A stroke as far as the move cares: where it is (layout coordinates) and who it is.
private struct Ink: Equatable {
    var id: Int
    var rect: CGRect
}

/// Ink on every sheet (at its top, middle and bottom, across its right edge), in the gaps and outside the column.
private func ink(on geometry: ReaderGeometry) -> [Ink] {
    var strokes: [Ink] = []
    for frame in geometry.frames.map(\.frame) {
        for y in [frame.minY + 5, frame.midY, frame.maxY - 5] {
            strokes.append(Ink(id: strokes.count, rect: CGRect(x: 100 + CGFloat(strokes.count % 7) * 90, y: y - 4, width: 60, height: 8)))
        }
        strokes.append(Ink(id: strokes.count, rect: CGRect(x: 960, y: frame.midY - 30, width: 80, height: 60)))
        // In the gap below the sheet, nearer to it.
        strokes.append(Ink(id: strokes.count, rect: CGRect(x: 400, y: frame.maxY + 2, width: 30, height: 6)))
    }
    // Beyond the ends of the column.
    if let first = geometry.frames.first?.frame, let last = geometry.frames.last?.frame {
        strokes.append(Ink(id: strokes.count, rect: CGRect(x: 300, y: first.minY - 80, width: 40, height: 20)))
        strokes.append(Ink(id: strokes.count, rect: CGRect(x: 300, y: last.maxY + 60, width: 40, height: 20)))
    }
    return strokes
}

private func applied(_ plan: ReaderReorder.Plan, to strokes: [Ink]) -> [Ink] {
    strokes.map { stroke in
        var moved = stroke
        moved.rect = stroke.rect.offsetBy(dx: 0, dy: plan.delta(forInkCenteredAt: stroke.rect.midY))
        return moved
    }
}

/// Every invariant of a move; `what` names it in failures.
private func checkMove(_ layout: ReaderLayout, moving ids: Set<String>, to target: ReaderReorder.Target, _ what: String) -> ReaderReorder.Plan? {
    let geometry = ReaderGeometry(layout: layout, pageSize: pageSize)
    guard let plan = ReaderReorder.plan(layout: layout, geometry: geometry, moving: ids, to: target) else { return nil }
    let new = plan.layout
    let newGeometry = ReaderGeometry(layout: new, pageSize: pageSize)
    // Every sheet exactly once, unchanged.
    check(new.sheets.count == layout.sheets.count && Set(new.sheets.map(\.id)) == Set(layout.sheets.map(\.id))
          && plan.order.sorted() == Array(layout.sheets.indices), "\(what): every sheet exactly once")
    check(zip(plan.order, new.sheets).allSatisfy { layout.sheets[$0] == $1 }, "\(what): sheets keep id, kind and group")
    check(abs(newGeometry.contentHeight - geometry.contentHeight) < 1e-6, "\(what): the document keeps its height")
    // The deltas are exactly where the sheets now stand.
    for (position, old) in plan.order.enumerated() {
        check(abs(newGeometry.frames[position].frame.minY - (geometry.frames[old].frame.minY + plan.deltas[old])) < 1e-9,
              "\(what): sheet \(old) moves by its delta")
    }
    // Units stay together and in order; the moved ones are contiguous, in their order; the others keep theirs.
    let units = ReaderReorder.units(of: layout)
    let newPosition = Dictionary(uniqueKeysWithValues: plan.order.enumerated().map { ($1, $0) })
    for unit in units {
        let positions = unit.map { newPosition[$0]! }
        check(positions == Array(positions[0]..<(positions[0] + positions.count)), "\(what): unit \(unit) stays together")
    }
    let movedUnits = units.filter { unit in unit.contains { ids.contains(layout.sheets[$0].id) } }
    let movedSheets = movedUnits.flatMap { Array($0) }
    let movedPositions = movedSheets.map { newPosition[$0]! }
    check(movedPositions == Array(movedPositions[0]..<(movedPositions[0] + movedPositions.count)), "\(what): moved units contiguous, in order")
    let staying = plan.order.filter { !movedSheets.contains($0) }
    check(staying == staying.sorted(), "\(what): the others keep their order")
    // Ink: count kept, each stroke keeps its place on the sheet nearest to its centre.
    let strokes = ink(on: geometry)
    let moved = applied(plan, to: strokes)
    check(moved.count == strokes.count && moved.map(\.id) == strokes.map(\.id), "\(what): no stroke lost or added")
    let top = geometry.frames[0].frame.minY - gap / 2, bottom = geometry.frames[geometry.frames.count - 1].frame.maxY + gap / 2
    for (before, after) in zip(strokes, moved) {
        guard before.rect.midY >= top, before.rect.midY <= bottom else {
            check(after == before, "\(what): stroke \(before.id) beyond the column's ends stays")
            continue
        }
        let owner = geometry.nearestSheet(to: before.rect.midY)
        let oldTop = geometry.frames[owner].frame.minY, newTop = newGeometry.frames[newPosition[owner]!].frame.minY
        check(abs((after.rect.minY - newTop) - (before.rect.minY - oldTop)) < 1e-9 && after.rect.minX == before.rect.minX
              && after.rect.size == before.rect.size, "\(what): stroke \(before.id) keeps its place on sheet \(owner)")
        if let inside = geometry.sheet(containing: before.rect.midY) {
            check(newGeometry.sheet(containing: after.rect.midY) == newPosition[inside], "\(what): stroke \(before.id) still on its sheet")
        }
    }
    return plan
}

private func ids(_ layout: ReaderLayout) -> [String] { layout.sheets.map(\.id) }

@MainActor
func phaseReorder() async throws {
    typealias R = ReaderReorder
    // p0 … p6 pages (p3 landscape, p4 long), b1 a blank page, d/e the parts of a divided page 5 (d holds the top,
    // e the rest with some room), x/y the parts of a divided blank page, z a lone part of page 6 (its partner w
    // further down, behind a blank page).
    let layout = ReaderLayout(sheets: [
        page("p0", 0), page("p1", 1), blank("b1"), page("p2", 2), page("p3", 3), page("p4", 4),
        page("d", 5, group: "d", segments: [.slice(top: 0, bottom: 300)]),
        page("e", 5, group: "d", segments: [.slice(top: 300, bottom: 841.89), .space(height: 120, fill: .white)]),
        blank("x", height: 400, group: "x"), blank("y", height: 441.89, group: "x"),
        page("z", 6, group: "z", segments: [.slice(top: 0, bottom: 500)]), blank("b2"),
        page("w", 6, group: "z", segments: [.slice(top: 500, bottom: 841.89)]),
    ])
    let units = R.units(of: layout)
    check(units == [0..<1, 1..<2, 2..<3, 3..<4, 4..<5, 5..<6, 6..<8, 8..<10, 10..<11, 11..<12, 12..<13],
          "units: adjacent parts together, separated parts alone: \(units)")

    // Simple moves.
    if let plan = checkMove(layout, moving: ["p2"], to: .start, "p2 to the start") {
        check(Array(ids(plan.layout).prefix(4)) == ["p2", "p0", "p1", "b1"], "p2 first")
    } else { check(false, "p2 to the start moves") }
    if let plan = checkMove(layout, moving: ["p0"], to: .end, "p0 to the end") {
        check(ids(plan.layout).last == "p0" && ids(plan.layout).first == "p1", "p0 last")
    } else { check(false, "p0 to the end moves") }
    if let plan = checkMove(layout, moving: ["b1"], to: .after("p4"), "blank after p4") {
        check(Array(ids(plan.layout).prefix(6)) == ["p0", "p1", "p2", "p3", "p4", "b1"], "the blank page after p4")
    } else { check(false, "blank after p4 moves") }
    if let plan = checkMove(layout, moving: ["p4"], to: .before("p1"), "p4 before p1") {
        check(Array(ids(plan.layout).prefix(4)) == ["p0", "p4", "p1", "b1"], "p4 before p1")
    } else { check(false, "p4 before p1 moves") }

    // Parts of a divided page go together, whichever part is chosen, and stay joinable.
    for chosen in ["d", "e"] {
        if let plan = checkMove(layout, moving: [chosen], to: .start, "part \(chosen) to the start") {
            check(Array(ids(plan.layout).prefix(3)) == ["d", "e", "p0"], "both parts first, in their order (\(chosen))")
        } else { check(false, "part \(chosen) moves") }
    }
    if let plan = checkMove(layout, moving: ["p1"], to: .before("e"), "before a part") {
        let order = ids(plan.layout)
        check(order.firstIndex(of: "p1")! + 1 == order.firstIndex(of: "d")! && order.firstIndex(of: "d")! + 1 == order.firstIndex(of: "e")!,
              "before a part: before its unit, the parts not torn apart")
    } else { check(false, "before a part moves") }
    if let plan = checkMove(layout, moving: ["p1"], to: .after("d"), "after a part") {
        let order = ids(plan.layout)
        check(order.firstIndex(of: "e")! + 1 == order.firstIndex(of: "p1")!, "after a part: after its unit")
    } else { check(false, "after a part moves") }
    if let plan = checkMove(layout, moving: ["y"], to: .after("p0"), "divided blank page") {
        check(Array(ids(plan.layout).prefix(3)) == ["p0", "x", "y"], "a divided blank page moves whole")
    } else { check(false, "divided blank moves") }
    // A part standing alone moves alone.
    if let plan = checkMove(layout, moving: ["z"], to: .start, "lone part") {
        check(ids(plan.layout).first == "z" && ids(plan.layout).filter { $0 == "w" }.count == 1 && ids(plan.layout).last == "w",
              "a lone part moves alone")
    } else { check(false, "lone part moves") }
    if let plan = checkMove(layout, moving: ["b2"], to: .start, "joining the lone parts") {
        let order = ids(plan.layout)
        check(order.last == "w" && order[order.count - 2] == "z", "moving what stood between brings the parts together")
        check(R.units(of: plan.layout).last == (plan.layout.sheets.count - 2)..<plan.layout.sheets.count, "and they form one unit now")
    } else { check(false, "b2 moves") }

    // Several sheets at once, in their order, to a target inside the selection.
    if let plan = checkMove(layout, moving: ["p3", "p0", "x"], to: .end, "three to the end") {
        check(Array(ids(plan.layout).suffix(4)) == ["p0", "p3", "x", "y"], "in document order, units whole: \(ids(plan.layout))")
    } else { check(false, "three to the end move") }
    if let plan = checkMove(layout, moving: ["p1", "p3"], to: .before("p3"), "target inside the selection") {
        check(Array(ids(plan.layout).prefix(5)) == ["p0", "b1", "p2", "p1", "p3"], "into the gap before p3: \(ids(plan.layout))")
    } else { check(false, "target inside the selection moves") }

    // No-ops: nothing to move, nowhere new.
    let geometry = ReaderGeometry(layout: layout, pageSize: pageSize)
    check(R.plan(layout: layout, geometry: geometry, moving: [], to: .start) == nil, "nothing chosen: no step")
    check(R.plan(layout: layout, geometry: geometry, moving: ["nope"], to: .start) == nil, "unknown sheet: no step")
    check(R.plan(layout: layout, geometry: geometry, moving: ["p1"], to: .before("nope")) == nil, "unknown target: no step")
    check(R.plan(layout: layout, geometry: geometry, moving: ["p0"], to: .start) == nil
          && R.plan(layout: layout, geometry: geometry, moving: ["w"], to: .end) == nil, "already first / last: no step")
    for id in ["p2", "d", "e", "b1"] {
        check(R.plan(layout: layout, geometry: geometry, moving: [id], to: .before(id)) == nil
              && R.plan(layout: layout, geometry: geometry, moving: [id], to: .after(id)) == nil, "before/after itself: no step (\(id))")
    }
    check(R.plan(layout: layout, geometry: geometry, moving: ["p2"], to: .before("p3")) == nil
          && R.plan(layout: layout, geometry: geometry, moving: ["p2"], to: .after("b1")) == nil, "to where it stands: no step")
    check(R.plan(layout: layout, geometry: geometry, moving: ["e"], to: .after("p4")) == nil, "a part to where its unit stands: no step")
    check(R.plan(layout: layout, geometry: ReaderGeometry(layout: ReaderLayout(sheets: []), pageSize: pageSize), moving: ["p1"], to: .start) == nil,
          "a geometry of another layout: no step")
    let one = ReaderLayout(sheets: [page("only", 0)])
    check(R.plan(layout: one, geometry: ReaderGeometry(layout: one, pageSize: pageSize), moving: ["only"], to: .end) == nil, "one sheet: no step")
    check(ReaderReorder.plan(layout: one, geometry: ReaderGeometry(layout: one, pageSize: pageSize), moving: ["only"], to: .start) == nil
          && R.units(of: ReaderLayout(sheets: [])) == [], "empty and single")

    // There and back again is the identity, ink included.
    let strokes = ink(on: geometry)
    for (id, target, back) in [("p2", R.Target.start, R.Target.after("b1")), ("p0", .end, .before("p1")), ("d", .after("p0"), .after("p4")),
                               ("x", .start, .before("z")), ("p4", .start, .after("p3"))] {
        guard let there = checkMove(layout, moving: [id], to: target, "\(id) there"),
              let home = checkMove(there.layout, moving: [id], to: back, "\(id) back") else {
            check(false, "\(id): there and back moves")
            continue
        }
        check(home.layout == layout, "\(id): back again, the layout is as before")
        let returned = applied(home, to: applied(there, to: strokes))
        check(zip(returned, strokes).allSatisfy { abs($0.rect.minY - $1.rect.minY) < 1e-9 && $0.rect.minX == $1.rect.minX },
              "\(id): back again, every stroke where it was")
    }

    // Random documents, random moves: every invariant, and back again.
    var state: UInt64 = 0x9E3779B97F4A7C15
    for round in 0..<300 {
        var sheets: [ReaderSheet] = []
        let count = 1 + nextRandom(&state, 9)
        while sheets.count < count {
            switch nextRandom(&state, 4) {
            case 0: sheets.append(blank("r\(round)-\(sheets.count)", height: 200 + CGFloat(nextRandom(&state, 900))))
            case 1:
                let group = "g\(round)-\(sheets.count)"
                let cut = 100 + CGFloat(nextRandom(&state, 600))
                sheets.append(page("r\(round)-\(sheets.count)", 0, group: group, segments: [.slice(top: 0, bottom: cut)]))
                sheets.append(page("r\(round)-\(sheets.count)", 0, group: group, segments: [.slice(top: cut, bottom: 841.89)]))
            default: sheets.append(page("r\(round)-\(sheets.count)", nextRandom(&state, 7)))
            }
        }
        let doc = ReaderLayout(sheets: sheets)
        let all = doc.sheets.map(\.id)
        var chosen = Set<String>()
        for _ in 0...nextRandom(&state, 3) { chosen.insert(all[nextRandom(&state, all.count)]) }
        let targets: [R.Target] = [.start, .end, .before(all[nextRandom(&state, all.count)]), .after(all[nextRandom(&state, all.count)])]
        let target = targets[nextRandom(&state, targets.count)]
        let docGeometry = ReaderGeometry(layout: doc, pageSize: pageSize)
        guard let plan = R.plan(layout: doc, geometry: docGeometry, moving: chosen, to: target) else {
            // A no-op is one: the order computed is the order there was.
            check(R.order(of: doc, moving: chosen, to: target) == nil, "round \(round): no plan, no order")
            continue
        }
        _ = checkMove(doc, moving: chosen, to: target, "round \(round)")
        // Back: the moved units, in their order, to where the first of them stood.
        let units = R.units(of: doc)
        let moved = units.filter { $0.contains { chosen.contains(doc.sheets[$0].id) } }
        let first = moved[0].lowerBound
        let after = units.last(where: { $0.upperBound <= first && !moved.contains($0) })
        let backTarget: R.Target = after.map { .after(doc.sheets[$0.lowerBound].id) } ?? .start
        let movedIDs = Set(moved.flatMap { $0.map { doc.sheets[$0].id } })
        // Only a single block of units returns by one move.
        let contiguous = moved.flatMap { Array($0) } == Array(moved[0].lowerBound..<moved.last!.upperBound)
        if contiguous {
            let home = R.plan(layout: plan.layout, geometry: ReaderGeometry(layout: plan.layout, pageSize: pageSize), moving: movedIDs, to: backTarget)
            check(home?.layout == doc, "round \(round): back again")
        }
    }
}

/// Deterministic random numbers for the phase.
private func nextRandom(_ state: inout UInt64, _ bound: Int) -> Int {
    state = state &* 6364136223846793005 &+ 1442695040888963407
    return Int((state >> 33) % UInt64(max(bound, 1)))
}

// MARK: Names of exported pages

@MainActor
func phasePageNames() async throws {
    typealias N = ReaderPageNames
    check(N.ranges([3, 4, 5]) == "3–5" && N.ranges([7]) == "7" && N.ranges([]) == "" && N.ranges([1, 2]) == "1–2",
          "ranges: \(N.ranges([3, 4, 5])), \(N.ranges([1, 2]))")
    check(N.ranges([1, 3, 4, 5, 8]) == "1, 3–5, 8" && N.ranges([8, 5, 4, 3, 1, 4]) == "1, 3–5, 8" && N.ranges([2, 4, 6]) == "2, 4, 6",
          "lists compacted, any order, duplicates once: \(N.ranges([8, 5, 4, 3, 1, 4]))")
    check(N.exportFileName(document: "Analysis 1", numbers: [3, 4, 5]) == "Analysis 1 – Seiten 3–5.pdf", "a range")
    check(N.exportFileName(document: "Analysis 1", numbers: [3]) == "Analysis 1 – Seite 3.pdf", "one page")
    check(N.exportFileName(document: "Übung 4.pdf", numbers: [1, 3, 4]) == "Übung 4 – Seiten 1, 3–4.pdf", "a list; .pdf of the name dropped")
    check(N.exportFileName(document: "a/b: c", numbers: [2, 3]) == "a-b- c – Seiten 2–3.pdf", "no slashes or colons")
    check(N.exportFileName(document: "  ", numbers: [1]) == "Dokument – Seite 1.pdf"
          && N.exportFileName(document: "..", numbers: [1]) == "Dokument – Seite 1.pdf", "no name: Dokument")
    let scattered = Array(stride(from: 1, through: 60, by: 2))
    check(N.exportFileName(document: "Skript", numbers: scattered) == "Skript – 30 Seiten.pdf", "too long a list: the count")
    check(N.exportFileName(document: String(repeating: "x", count: 300), numbers: [1]).count < 160, "a long name is cut")
    // Within 255 bytes of UTF-8 (decomposed, as some file systems store it), whole characters, the pages kept.
    func fits(_ document: String, _ numbers: [Int], _ what: String) {
        let name = N.exportFileName(document: document, numbers: numbers)
        let pages = numbers.count == 1 ? " – Seite \(numbers[0]).pdf" : " – Seiten \(N.ranges(numbers)).pdf"
        let stem = String(name.dropLast(pages.count))
        check(name.utf8.count <= 255 && N.fileNameBytes(name) <= 255 && name.hasSuffix(pages)
              && (stem == "Dokument" || document.hasPrefix(stem)), "\(what): \(N.fileNameBytes(name)) bytes, \(stem.count) characters")
    }
    fits(String(repeating: "Ä", count: 200), [1], "umlauts")
    fits(String(repeating: "Übungsblatt ", count: 30), [3, 4, 5], "umlauts and spaces")
    fits(String(repeating: "数学分析", count: 50), [12], "CJK")
    fits(String(repeating: "📐👩‍👩‍👧‍👦", count: 60), [1, 2], "emoji (one of them seven code points)")
    fits(String(repeating: "한국어", count: 60), [7], "Hangul (decomposed three times the bytes)")
    fits(String(repeating: "x", count: 119) + "é", [1], "a short name with an accent at the cut")
    check(N.exportFileName(document: String(repeating: "x", count: 120), numbers: [1]) == String(repeating: "x", count: 120) + " – Seite 1.pdf",
          "120 plain characters stay whole")
    check(N.exportFileName(document: "e" + String(repeating: "\u{301}", count: 300), numbers: [1]) == "Dokument – Seite 1.pdf",
          "one character longer than the room: Dokument")
    let cjk = N.exportFileName(document: String(repeating: "数", count: 120), numbers: [1])
    check(cjk.hasPrefix(String(repeating: "数", count: 79)) && !cjk.hasPrefix(String(repeating: "数", count: 80)),
          "CJK cut to what fits: \(cjk.count) characters")
}

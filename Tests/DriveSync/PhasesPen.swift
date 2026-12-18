import Foundation

// MARK: Shapes held still at the end (InkShape.swift)

/// Deterministic noise for hand-drawn shapes.
private struct Wobble {
    var state: UInt64
    mutating func next() -> CGFloat {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat(Double(state >> 11) / Double(1 << 53)) * 2 - 1
    }
}

/// Straight pieces through `corners`, a point every `step`, with `jitter`, and the Pencil resting at the end.
private func drawn(_ corners: [CGPoint], step: CGFloat = 2, jitter: CGFloat = 0.8, seed: UInt64 = 5, rest: Int = 12) -> [CGPoint] {
    var noise = Wobble(state: seed)
    var points: [CGPoint] = []
    for k in 1..<corners.count {
        let a = corners[k - 1], b = corners[k]
        let pieces = max(Int(hypot(b.x - a.x, b.y - a.y) / step), 1)
        for i in (k == 1 ? 0 : 1)...pieces {
            let f = CGFloat(i) / CGFloat(pieces)
            points.append(CGPoint(x: a.x + f * (b.x - a.x) + noise.next() * jitter, y: a.y + f * (b.y - a.y) + noise.next() * jitter))
        }
    }
    if let last = corners.last {
        for _ in 0..<rest { points.append(CGPoint(x: last.x + noise.next() * 0.4, y: last.y + noise.next() * 0.4)) }
    }
    return points
}

/// A hand-drawn loop: radii `rx`, `ry`, turned by `angle`, `turns` times round (a little over 1 overshoots).
private func loop(center: CGPoint, rx: CGFloat, ry: CGFloat, angle: CGFloat = 0, turns: CGFloat = 1.05, wobble: CGFloat = 0.03,
                  seed: UInt64 = 9) -> [CGPoint] {
    var noise = Wobble(state: seed)
    let count = 160
    return (0...count).map { i in
        let t = CGFloat(i) / CGFloat(count) * turns * 2 * .pi
        let r = 1 + wobble * sin(t * 3 + 1) + noise.next() * wobble * 0.3
        let x = rx * r * cos(t), y = ry * r * sin(t)
        return CGPoint(x: center.x + x * cos(angle) - y * sin(angle), y: center.y + x * sin(angle) + y * cos(angle))
    }
}

@MainActor
func phaseInkShapes() async throws {
    typealias I = InkShape
    let zoom: CGFloat = 1

    // Lines.
    let flat = drawn([CGPoint(x: 100, y: 200), CGPoint(x: 400, y: 207)])
    if case let .line(a, b)? = I.recognize(flat, pointsPerUnit: zoom) {
        check(abs(a.y - b.y) < 0.001 && abs(a.x - 100) < 3 && abs(b.x - 400) < 3, "a nearly level line snaps level: \(a) \(b)")
    } else {
        check(false, "a nearly level line: \(String(describing: I.recognize(flat, pointsPerUnit: zoom)))")
    }
    let upright = drawn([CGPoint(x: 300, y: 100), CGPoint(x: 296, y: 380)])
    if case let .line(a, b)? = I.recognize(upright, pointsPerUnit: zoom) {
        check(abs(a.x - b.x) < 0.001 && a.y < b.y, "a nearly upright line snaps upright, in the drawn direction")
    } else {
        check(false, "a nearly upright line")
    }
    let slanted = drawn([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 260)])
    if case let .line(a, b)? = I.recognize(slanted, pointsPerUnit: zoom) {
        check(hypot(a.x - 100, a.y - 100) < 3 && hypot(b.x - 300, b.y - 260) < 3, "a slanted line keeps its ends")
    } else {
        check(false, "a slanted line")
    }
    let wavyLine = (0...150).map { i -> CGPoint in
        let f = CGFloat(i) / 150
        return CGPoint(x: 100 + 300 * f, y: 200 + 3 * sin(f * 18))
    }
    check(I.recognize(wavyLine, pointsPerUnit: zoom).map { if case .line = $0 { return true } else { return false } } == true,
          "a shaky line is a line")
    let bent = drawn([CGPoint(x: 100, y: 200), CGPoint(x: 250, y: 200), CGPoint(x: 300, y: 260)])
    check(I.recognize(bent, pointsPerUnit: zoom).map { if case .line = $0 { return true } else { return false } } != true,
          "a bent stroke is no line")
    check(I.recognize(drawn([CGPoint(x: 100, y: 100), CGPoint(x: 108, y: 102)]), pointsPerUnit: zoom) == nil, "a tick is too small")
    check(I.recognize(drawn([CGPoint(x: 100, y: 100), CGPoint(x: 108, y: 102)], step: 0.5, jitter: 0.15), pointsPerUnit: 4) != nil,
          "… but large enough zoomed in (the hand as steady on screen)")
    check(I.recognize([], pointsPerUnit: zoom) == nil && I.recognize([CGPoint(x: 1, y: 1)], pointsPerUnit: zoom) == nil
          && I.recognize(flat, pointsPerUnit: .nan) == nil && I.recognize(flat + [CGPoint(x: CGFloat.nan, y: 0)], pointsPerUnit: zoom) != nil,
          "degenerate input")

    // Circles and ellipses.
    if case let .ellipse(center, rx, ry, _)? = I.recognize(loop(center: CGPoint(x: 300, y: 300), rx: 80, ry: 76), pointsPerUnit: zoom) {
        check(rx == ry && abs(rx - 78) < 6 && hypot(center.x - 300, center.y - 300) < 4, "a round loop is a circle: \(center) \(rx)")
    } else {
        check(false, "a round loop: \(String(describing: I.recognize(loop(center: CGPoint(x: 300, y: 300), rx: 80, ry: 76), pointsPerUnit: zoom)))")
    }
    let shaky = loop(center: CGPoint(x: 300, y: 300), rx: 60, ry: 60, turns: 0.97, wobble: 0.06, seed: 4)
    check(I.recognize(shaky, pointsPerUnit: zoom)?.name == "Kreis", "a shaky circle not quite closed: \(String(describing: I.recognize(shaky, pointsPerUnit: zoom)))")
    if case let .ellipse(_, rx, ry, angle)? = I.recognize(loop(center: CGPoint(x: 300, y: 300), rx: 120, ry: 60, angle: 0.05), pointsPerUnit: zoom) {
        check(angle == 0 && abs(rx - 120) < 8 && abs(ry - 60) < 6, "a flat ellipse snaps level: \(rx) \(ry) \(angle)")
    } else {
        check(false, "a flat ellipse")
    }
    if case let .ellipse(_, rx, ry, angle)? = I.recognize(loop(center: CGPoint(x: 300, y: 300), rx: 120, ry: 50, angle: 0.6), pointsPerUnit: zoom) {
        check(abs(angle - 0.6) < 0.08 && rx > ry, "a turned ellipse keeps its turn: \(angle)")
    } else {
        check(false, "a turned ellipse")
    }
    let upright2 = I.recognize(loop(center: CGPoint(x: 300, y: 300), rx: 50, ry: 110), pointsPerUnit: zoom)
    if case let .ellipse(_, rx, ry, angle)? = upright2 {
        check(angle == 0 && ry > rx, "an upright ellipse: \(rx) \(ry) \(angle)")
    } else {
        check(false, "an upright ellipse: \(String(describing: upright2))")
    }
    let spiral = (0...200).map { i -> CGPoint in
        let t = CGFloat(i) / 200 * 2.2 * 2 * .pi
        let r = 30 + 40 * CGFloat(i) / 200
        return CGPoint(x: 300 + r * cos(t), y: 300 + r * sin(t))
    }
    check(I.recognize(spiral, pointsPerUnit: zoom) == nil, "a spiral is none: \(String(describing: I.recognize(spiral, pointsPerUnit: zoom)))")

    // Rectangles and triangles.
    let box = drawn([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 103), CGPoint(x: 302, y: 220), CGPoint(x: 98, y: 218), CGPoint(x: 101, y: 104)])
    if case let .polygon(corners)? = I.recognize(box, pointsPerUnit: zoom) {
        let xs = Set(corners.map { ($0.x * 10).rounded() }), ys = Set(corners.map { ($0.y * 10).rounded() })
        check(corners.count == 4 && xs.count == 2 && ys.count == 2 && hypot(corners[0].x - 100, corners[0].y - 100) < 6,
              "a rectangle drawn slightly askew stands straight, from its first corner: \(corners)")
    } else {
        check(false, "a rectangle: \(String(describing: I.recognize(box, pointsPerUnit: zoom)))")
    }
    let turnedBox = drawn([CGPoint(x: 200, y: 100), CGPoint(x: 300, y: 200), CGPoint(x: 230, y: 270), CGPoint(x: 130, y: 170), CGPoint(x: 200, y: 101)])
    if case let .polygon(corners)? = I.recognize(turnedBox, pointsPerUnit: zoom), corners.count == 4 {
        let side = atan2(corners[1].y - corners[0].y, corners[1].x - corners[0].x) * 180 / .pi
        check(abs(abs(side.truncatingRemainder(dividingBy: 90)) - 45) < 4, "a turned rectangle keeps its turn: \(side)")
    } else {
        check(false, "a turned rectangle: \(String(describing: I.recognize(turnedBox, pointsPerUnit: zoom)))")
    }
    let triangle = drawn([CGPoint(x: 100, y: 300), CGPoint(x: 200, y: 120), CGPoint(x: 300, y: 300), CGPoint(x: 103, y: 298)])
    if case let .polygon(corners)? = I.recognize(triangle, pointsPerUnit: zoom) {
        check(corners.count == 3, "a triangle: \(corners)")
    } else {
        check(false, "a triangle: \(String(describing: I.recognize(triangle, pointsPerUnit: zoom)))")
    }
    let rhombus = drawn([CGPoint(x: 200, y: 100), CGPoint(x: 260, y: 200), CGPoint(x: 200, y: 300), CGPoint(x: 140, y: 200), CGPoint(x: 200, y: 101)])
    check(I.recognize(rhombus, pointsPerUnit: zoom).map { if case .polygon = $0 { return true } else { return false } } != true,
          "a rhombus (no right angles) is no rectangle: \(String(describing: I.recognize(rhombus, pointsPerUnit: zoom)))")
    let star = drawn([CGPoint(x: 200, y: 100), CGPoint(x: 230, y: 190), CGPoint(x: 320, y: 190), CGPoint(x: 250, y: 240), CGPoint(x: 280, y: 330),
                      CGPoint(x: 200, y: 270), CGPoint(x: 120, y: 330), CGPoint(x: 150, y: 240), CGPoint(x: 80, y: 190), CGPoint(x: 170, y: 190),
                      CGPoint(x: 200, y: 102)])
    check(I.recognize(star, pointsPerUnit: zoom) == nil, "a star is none: \(String(describing: I.recognize(star, pointsPerUnit: zoom)))")

    // Arrows.
    let arrow = drawn([CGPoint(x: 100, y: 300), CGPoint(x: 400, y: 304), CGPoint(x: 370, y: 280), CGPoint(x: 400, y: 304), CGPoint(x: 372, y: 326)])
    if case let .arrow(from, to, left, right)? = I.recognize(arrow, pointsPerUnit: zoom) {
        let l = hypot(left.x - to.x, left.y - to.y), r = hypot(right.x - to.x, right.y - to.y)
        check(abs(from.y - to.y) < 0.001 && abs(l - r) < 0.01 && (left.y - to.y) * (right.y - to.y) < 0,
              "an arrow: level shaft, symmetric head on both sides: \(from) \(to) \(left) \(right)")
    } else {
        check(false, "an arrow: \(String(describing: I.recognize(arrow, pointsPerUnit: zoom)))")
    }
    let closedHead = drawn([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 260), CGPoint(x: 262, y: 255), CGPoint(x: 290, y: 225), CGPoint(x: 300, y: 260)])
    check(I.recognize(closedHead, pointsPerUnit: zoom)?.name == "Pfeil", "an arrow with its head drawn round: \(String(describing: I.recognize(closedHead, pointsPerUnit: zoom)))")
    let hook = drawn([CGPoint(x: 100, y: 300), CGPoint(x: 400, y: 300), CGPoint(x: 380, y: 270)])
    check(I.recognize(hook, pointsPerUnit: zoom)?.name != "Pfeil", "one barb is no arrow")
    let zigzag = drawn([CGPoint(x: 100, y: 300), CGPoint(x: 150, y: 250), CGPoint(x: 200, y: 300), CGPoint(x: 250, y: 250), CGPoint(x: 300, y: 300)])
    check(I.recognize(zigzag, pointsPerUnit: zoom) == nil, "a zigzag is none: \(String(describing: I.recognize(zigzag, pointsPerUnit: zoom)))")
    // Handwriting is none (a word held at its end stays as written).
    let handwriting = drawn([CGPoint(x: 100, y: 120), CGPoint(x: 105, y: 100), CGPoint(x: 112, y: 120), CGPoint(x: 118, y: 104), CGPoint(x: 126, y: 121),
                             CGPoint(x: 134, y: 101), CGPoint(x: 140, y: 120), CGPoint(x: 152, y: 112), CGPoint(x: 160, y: 121)])
    check(I.recognize(handwriting, pointsPerUnit: zoom) == nil, "a written word is none")

    // Outlines: corners kept sharp by repetition, ends where the shape is.
    let rectangle = I.Shape.polygon([CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 50), CGPoint(x: 0, y: 50)])
    let outline = rectangle.outline(step: 10, cornerRepeat: 3)
    check(outline.first == CGPoint(x: 0, y: 0) && outline.last == CGPoint(x: 0, y: 0)
          && outline.filter { $0 == CGPoint(x: 100, y: 0) }.count == 3, "a rectangle's outline: closed, corners thrice")
    let circle = I.Shape.ellipse(center: CGPoint(x: 0, y: 0), rx: 50, ry: 50, angle: 0).outline(step: 2)
    check(circle.count > 100 && circle.allSatisfy { abs(hypot($0.x, $0.y) - 50) < 0.01 }, "a circle's outline")
    check(I.Shape.line(CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)).outline(step: 10).count == 11, "a line's outline")

    // Holding still: 0.45 s within 4 pt, after the stroke travelled 24 pt.
    var hold = I.Hold(at: CGPoint(x: 0, y: 0), time: 0)
    hold.moved(to: CGPoint(x: 30, y: 0), time: 0.2)
    check(!hold.isHeld(at: 0.5) && hold.isHeld(at: 0.65), "held after 0.45 s still")
    hold.moved(to: CGPoint(x: 32, y: 1), time: 0.4)
    check(hold.isHeld(at: 0.65), "a tremor of 2 pt does not start the wait again")
    hold.moved(to: CGPoint(x: 40, y: 0), time: 0.6)
    check(!hold.isHeld(at: 0.9) && hold.isHeld(at: 1.05) && abs(hold.dueTime - 1.05) < 1e-9, "moving on starts it again")
    var short = I.Hold(at: CGPoint(x: 0, y: 0), time: 0)
    short.moved(to: CGPoint(x: 10, y: 0), time: 0.1)
    check(!short.isHeld(at: 5), "a dot held is no shape")
}

// MARK: Ruler and set square (RulerGeometry.swift)

@MainActor
func phaseRuler() async throws {
    typealias R = RulerGeometry
    // Formats from the sheet's size in points.
    check(PaperFormat.detect(CGSize(width: 595.28, height: 841.89))?.name == "A4", "A4 upright")
    check(PaperFormat.detect(CGSize(width: 842, height: 595))?.landscape == true && PaperFormat.detect(CGSize(width: 842, height: 595))?.name == "A4",
          "A4 across")
    check(PaperFormat.detect(CGSize(width: 612, height: 792))?.name == "Letter" && PaperFormat.detect(CGSize(width: 612, height: 1008))?.name == "Legal"
          && PaperFormat.detect(CGSize(width: 792, height: 1224))?.name == "Tabloid", "US Letter, Legal, Tabloid")
    check(PaperFormat.detect(CGSize(width: 419.53, height: 595.28))?.name == "A5" && PaperFormat.detect(CGSize(width: 1190.55, height: 1683.78))?.name == "A2"
          && PaperFormat.detect(CGSize(width: 2383.94, height: 3370.39))?.name == "A0" && PaperFormat.detect(CGSize(width: 297.64, height: 419.53))?.name == "A6"
          && PaperFormat.detect(CGSize(width: 498.9, height: 708.66))?.name == "B5", "A0–A6, B5")
    check(PaperFormat.detect(CGSize(width: 598, height: 845))?.name == "A4", "a scan a little off A4 (1 mm)")
    check(PaperFormat.detect(CGSize(width: 640, height: 842)) == nil && PaperFormat.detect(CGSize(width: 1024, height: 768)) == nil
          && PaperFormat.detect(CGSize(width: 595, height: 1400)) == nil, "slides and screenshots: unknown")
    check(PaperFormat.detect(CGSize(width: 0, height: 0)) == nil && PaperFormat.detect(CGSize(width: CGFloat.nan, height: 800)) == nil, "no size")
    // The scale follows the zoom: on A4 at zoom 1, 1000 units for 210 mm.
    let a4 = ReaderLayoutMetrics.a4
    check(abs((PaperFormat.pointsPerMillimeter(format: a4, zoom: 1) ?? 0) - 1000 / 210) < 0.0001
          && abs((PaperFormat.pointsPerMillimeter(format: a4, zoom: 2.5) ?? 0) - 2500 / 210) < 0.0001
          && PaperFormat.pointsPerMillimeter(format: CGSize(width: 1024, height: 768), zoom: 1) == nil
          && PaperFormat.pointsPerMillimeter(format: a4, zoom: 0) == nil, "points per millimetre")
    // A template's sheet is its own format (TemplateSpec gives blank sheets their size in points).
    let landscapeA5 = ReaderSheet(id: "t", kind: .blank(size: CGSize(width: 595.28, height: 419.53), fill: .white))
    check(PaperFormat.detect(landscapeA5.formatSize(pageSize: { _ in a4 }))?.name == "A5", "a template sheet A5 across")

    // Ticks: every millimetre while 3 pt apart, labels as room allows.
    let fine = R.ticks(length: 400, pointsPerMM: 4)
    check(fine.contains { $0.millimeters == 0 && $0.level == 2 && $0.label == "0" } && fine.contains { $0.millimeters == 1 && $0.level == 0 }
          && fine.contains { $0.millimeters == -10 && $0.label == "1" } && fine.contains { $0.millimeters == 5 && $0.level == 1 && $0.label == nil },
          "fine scale: mm, half and whole cm, labelled in cm both ways")
    check(fine.allSatisfy { abs($0.position) <= 200 } && fine.count == 2 * 50 + 1, "within the edge: \(fine.count)")
    let coarse = R.ticks(length: 400, pointsPerMM: 0.5)
    check(coarse.allSatisfy { $0.millimeters % 10 == 0 } && coarse.filter { $0.label != nil }.allSatisfy { $0.millimeters % 100 == 0 },
          "zoomed out: every cm, a label every 10 cm")
    check(R.ticks(length: 400, pointsPerMM: 0).isEmpty && R.ticks(length: 400, pointsPerMM: .nan).isEmpty && R.ticks(length: 400, pointsPerMM: 1e-9).isEmpty,
          "no scale")
    check(R.degreeMarks(radius: 200).count == 181 && R.degreeMarks(radius: 50).count == 37 && R.degreeMarks(radius: 200).filter { $0.level == 2 }.count == 19,
          "degree marks: every degree, or every 5 when small; long every 10")

    // Edges and snapping.
    let view = CGSize(width: 1024, height: 1366)
    let rulerSize = R.size(of: .ruler, viewSize: view)
    let level = R.Placement(center: CGPoint(x: 500, y: 600), angle: 0)
    check(R.edge(near: CGPoint(x: 500, y: 600 - 42 - 10), kind: .ruler, size: rulerSize, placement: level) == 0
          && R.edge(near: CGPoint(x: 500, y: 600 + 42 + 10), kind: .ruler, size: rulerSize, placement: level) == 1
          && R.edge(near: CGPoint(x: 500, y: 600 + 42 - 15), kind: .ruler, size: rulerSize, placement: level) == 1
          && R.edge(near: CGPoint(x: 500, y: 600 - 42 - 40), kind: .ruler, size: rulerSize, placement: level) == nil,
          "the ruler's two edges: just outside and just inside, not far off")
    let snapped = R.project(CGPoint(x: 300, y: 540), onEdge: 0, kind: .ruler, size: rulerSize, placement: level, offset: 2)
    check(abs(snapped.x - 300) < 0.001 && abs(snapped.y - (600 - 42 - 2)) < 0.001, "a stroke along the edge runs level, off it by the offset")
    let turned = R.Placement(center: CGPoint(x: 500, y: 600), angle: .pi / 4)
    let along = R.project(CGPoint(x: 600, y: 600), onEdge: 0, kind: .ruler, size: rulerSize, placement: turned, offset: 0)
    let local = turned.toLocal(along)
    check(abs(local.y + 42) < 0.001, "turned: the point lies on the turned edge")
    check(hypot(turned.toScreen(turned.toLocal(CGPoint(x: 123, y: 456))).x - 123, turned.toScreen(turned.toLocal(CGPoint(x: 123, y: 456))).y - 456) < 0.001,
          "screen and local coordinates round trip")
    let triangleSize = R.size(of: .triangle, viewSize: view)
    let half = triangleSize.width / 2
    let square = R.Placement(center: CGPoint(x: 500, y: 700), angle: 0)
    check(R.edge(near: CGPoint(x: 520, y: 710), kind: .triangle, size: triangleSize, placement: square) == 0, "set square: the long edge")
    check(R.edge(near: CGPoint(x: 500 - half / 2 - 10, y: 700 - half / 2 - 2), kind: .triangle, size: triangleSize, placement: square) == 1
          && R.edge(near: CGPoint(x: 500 + half / 2 + 10, y: 700 - half / 2 - 2), kind: .triangle, size: triangleSize, placement: square) == 2,
          "set square: both short edges")
    check(R.edge(near: CGPoint(x: 500, y: 700 - half / 2), kind: .triangle, size: triangleSize, placement: square) == nil,
          "set square: deep inside, a stroke is drawn freely")
    let leg = R.project(CGPoint(x: 400, y: 500), onEdge: 2, kind: .triangle, size: triangleSize, placement: square, offset: 0)
    check(abs((leg.x - 500) - (leg.y - 700) - half) < 0.01, "a stroke along a short edge runs at 45°: \(leg)")
    check(R.contains(CGPoint(x: 500, y: 690), kind: .triangle, size: triangleSize, placement: square)
          && !R.contains(CGPoint(x: 500, y: 760), kind: .triangle, size: triangleSize, placement: square)
          && !R.contains(CGPoint(x: 500 + half - 5, y: 700 - half + 5), kind: .triangle, size: triangleSize, placement: square)
          && R.contains(CGPoint(x: 500 + 300, y: 610), kind: .ruler, size: rulerSize, placement: level),
          "what lies on the tool")
    // Turning.
    check(R.snappedAngle(0.02) == 0 && abs(R.snappedAngle(.pi / 4 + 0.01) - .pi / 4) < 1e-9 && R.snappedAngle(0.2) == 0.2, "snaps to 45° steps within 2°")
    check(R.shownDegrees(0) == 0 && R.shownDegrees(-.pi / 6) == 30 && R.shownDegrees(.pi / 6) == 150 && R.shownDegrees(.pi) == 0
          && R.shownDegrees(.nan) == 0, "the angle shown, 0–179° against the clock")
    check(R.Kind.from(nil) == .ruler && R.Kind.from("triangle") == .triangle && R.Kind.from("x") == .ruler, "the kind as stored")
}

// MARK: Stickers of a size of their own

private func samplePNG(_ tag: UInt8) -> Data {
    Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: tag, count: 16)
}

@MainActor
func phaseStickerSizes() async throws {
    typealias G = ReaderStickerGeometry
    let a4 = ReaderLayoutMetrics.a4
    // 40 mm on A4 (210 mm wide): 40/210 of the width, aspect kept.
    let size = G.fixedSize(widthMM: 40, imageSize: CGSize(width: 200, height: 100), format: a4)
    check(abs(size.width - 40 / 210.0) < 0.001 && abs(size.height - 20 / 210.0) < 0.001, "40 mm on A4: \(size)")
    let onA5 = G.fixedSize(widthMM: 40, imageSize: CGSize(width: 200, height: 100), format: CGSize(width: 419.53, height: 595.28))
    check(abs(onA5.width - 40 / 148.0) < 0.001, "the same 40 mm on A5: a larger share of the narrower sheet")
    let huge = G.fixedSize(widthMM: 400, imageSize: CGSize(width: 100, height: 100), format: a4)
    check(huge.width <= 0.95 + 1e-9 && huge.height <= 0.95 * a4.height / a4.width + 1e-9, "never more than 95 % of the sheet")
    check(G.fixedWidth(nil) == nil && G.fixedWidth("40") == nil && G.fixedWidth(Double.nan) == nil && G.fixedWidth(0.0) == nil
          && G.fixedWidth(1.0) == 3 && G.fixedWidth(900.0) == 400 && G.fixedWidth(NSNumber(value: 25)) == 25, "stored widths clamped")
    let fallback = G.newSize(fixedWidthMM: nil, share: 0.03, imageSize: CGSize(width: 100, height: 100), format: a4)
    let standard = G.defaultSize(share: 0.03, imageSize: CGSize(width: 100, height: 100), format: a4)
    check(fallback == standard, "without a width of its own: the default size")
    check(G.newSize(fixedWidthMM: 40, share: 0.03, imageSize: CGSize(width: 200, height: 100), format: a4) == size, "with one: that")

    // In the pack: pack.json "sizes", kept through every change, into the zip and back, part of the fingerprint.
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("sizes-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    let store = StickerStore(directory: base)
    guard let pack = try? store.addPack(name: "Formen", images: [samplePNG(1), samplePNG(2)]) else { check(false, "a pack"); return }
    let first = pack.stickers[0], second = pack.stickers[1]
    let before = StickerStore.fingerprint(pack)
    check(pack.sizes.isEmpty, "no widths at first")
    try store.setSize(40, for: first, inPack: pack.id)
    var now = store.packs().first { $0.id == pack.id }
    check(now?.sizes == [first: 40] && StickerStore.fingerprint(now!) != before, "a width set: stored, a changed pack for Drive")
    let json = (try? Data(contentsOf: store.folder(pack.id).appendingPathComponent("pack.json")))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    check((json?["sizes"] as? [String: Any])?[first] as? Double == 40 && json?["order"] != nil, "pack.json: \"sizes\" beside the order")
    check(store.fixedWidth(forPictureAt: store.imageURL(pack: pack.id, name: first)) == 40
          && store.fixedWidth(forPictureAt: store.imageURL(pack: pack.id, name: second)) == nil
          && store.fixedWidth(forPictureAt: base.deletingLastPathComponent().appendingPathComponent(first)) == nil,
          "looked up by the picture's place")
    try store.rename(pack.id, to: "Formen 2")
    _ = try store.add(samplePNG(3), toPack: StickerStore.ownPack, name: "Eigene")
    check(store.packs().first { $0.id == pack.id }?.sizes == [first: 40], "kept when renamed")
    // Into the zip and back on another iPad.
    guard let zip = store.archive(pack.id), let unpacked = StickerStore.unpack(zip) else { check(false, "zip"); return }
    check(unpacked.sizes == [first: 40], "in the zip")
    let other = StickerStore(directory: base.appendingPathComponent("other"))
    try other.install(unpacked, id: pack.id, union: false)
    now = other.packs().first { $0.id == pack.id }
    check(now?.sizes == [first: 40] && now.map(StickerStore.fingerprint) == store.packs().first { $0.id == pack.id }.map(StickerStore.fingerprint),
          "installed from Drive: the same pack")
    // A fixed pack joined: the newer file's widths win, the others stay.
    try store.setSize(25, for: ReaderStickerFiles.name(for: samplePNG(3)), inPack: StickerStore.ownPack)
    guard let own = store.archive(StickerStore.ownPack), var ownUnpacked = StickerStore.unpack(own) else { check(false, "own zip"); return }
    _ = try other.add(samplePNG(4), toPack: StickerStore.ownPack, name: "Eigene")
    try other.setSize(60, for: ReaderStickerFiles.name(for: samplePNG(4)), inPack: StickerStore.ownPack)
    ownUnpacked.sizes[ReaderStickerFiles.name(for: samplePNG(3))] = 30
    try other.install(ownUnpacked, id: StickerStore.ownPack, union: true)
    check(other.packs().first { $0.id == StickerStore.ownPack }?.sizes
          == [ReaderStickerFiles.name(for: samplePNG(3)): 30, ReaderStickerFiles.name(for: samplePNG(4)): 60], "joined: both widths")
    // Back to the default; a picture deleted takes its width with it.
    try store.setSize(nil, for: first, inPack: pack.id)
    check(store.packs().first { $0.id == pack.id }?.sizes.isEmpty == true
          && StickerStore.fingerprint(store.packs().first { $0.id == pack.id }!) == StickerStore.fingerprint(StickerPack(id: pack.id, name: "Formen 2",
                                                                                                                        created: pack.created, stickers: pack.stickers)),
          "the default again: the fingerprint of a pack without widths")
    try store.setSize(50, for: second, inPack: pack.id)
    store.deleteSticker(second, inPack: pack.id)
    check(store.packs().first { $0.id == pack.id }?.sizes.isEmpty == true, "deleted with its picture")
    try store.setSize(50, for: "nicht.png", inPack: pack.id)
    try store.setSize(50, for: first, inPack: "..")
    check(store.packs().first { $0.id == pack.id }?.sizes.isEmpty == true, "no width for what is not there")
    // An older pack.json (no sizes) and a broken "sizes" read as none.
    try JSONSerialization.data(withJSONObject: ["name": "Alt", "order": [first], "sizes": ["x": 3, first: "viel"]])
        .write(to: store.folder(pack.id).appendingPathComponent("pack.json"))
    check(store.packs().first { $0.id == pack.id }.map { $0.sizes.isEmpty && $0.name == "Alt" && $0.stickers.first == first } == true,
          "a broken \"sizes\": none, name and order stay")
    try JSONSerialization.data(withJSONObject: ["name": "Alt", "order": [first], "sizes": [first: 33.5, "x": "y"]])
        .write(to: store.folder(pack.id).appendingPathComponent("pack.json"))
    check(store.packs().first { $0.id == pack.id }?.sizes == [first: 33.5], "of \"sizes\" what is a number")

    // The settings that go with the pen: synced, defaults as before.
#if !QUICK
    check(ConfigValues().shapeHold && ConfigValues().scribbleSensitivity == "normal"
          && ConfigLogic.values(from: [:]).shapeHold && ConfigLogic.values(from: [:]).scribbleSensitivity == "normal", "defaults")
    var values = ConfigValues()
    values.shapeHold = false
    values.scribbleSensitivity = "aggressive"
    let reread = ConfigLogic.parse(ConfigLogic.encode(ConfigLogic.compose(raw: [:], values: values, updatedAt: Date(), appVersion: "test")) ?? Data()) ?? [:]
    let settings = reread["settings"] as? [String: Any]
    check(settings?["shape_hold"] as? Bool == false && settings?["scribble_sensitivity"] as? String == "aggressive"
          && ConfigLogic.values(from: reread).scribbleSensitivity == "aggressive" && !ConfigLogic.values(from: reread).shapeHold,
          "written as settings.shape_hold and settings.scribble_sensitivity, read back")
    check(ConfigLogic.values(from: ["settings": ["scribble_sensitivity": "laut"]]).scribbleSensitivity == "normal", "an unknown level: normal")
#endif
}

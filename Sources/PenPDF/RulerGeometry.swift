import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

//  The reader's own ruler ("Lineal") and set square ("Geodreieck"): their shape, their scales and where a Pencil stroke
//  along one of their edges goes. Foundation only, so it is checked off the device; the view and the gestures are in
//  ReaderRuler.swift.
//
//  • Format: a sheet's format (PDF points, 1/72 inch: real sizes) is a known one when both sides lie within 1.5 %
//    (at least 3 mm) of DIN A0–A6, B5 (ISO and JIS), US Letter, Legal or Tabloid, upright or across. Only then the edges
//    carry a scale in real millimetres, labelled in centimetres; on any other sheet the ruler shows none, as before.
//  • Both lie on the screen (they stay put when the page scrolls) and keep their size there; their scale follows the
//    zoom and the sheet under their middle: screen points per millimetre = zoom × 1000 / (the format's width in mm).
//  • Lineal: a long bar, 0 in its middle, millimetres both ways along both long edges. Geodreieck: right-angled and
//    isosceles, the long edge (hypotenuse) below with millimetres both ways from 0 in its middle, the angle scale
//    0–180° in a half circle around that point (two rows, as on the one from school), the middle line up to the right
//    angle. Local coordinates: x along the long edge, y down, the origin in the middle of the long edge (Geodreieck) or
//    of the bar (Lineal); the tool turns about that point.
//  • A stroke begun within 24 pt outside an edge or inside the tool near it (along it, 8 pt beyond its ends at most)
//    runs straight along that edge, half its line width off it, from where it began to where the Pencil is.
//  • Turning snaps to multiples of 45° within 2°; the angle shown is that of the long edge, 0–179°.

enum PaperFormat {
    struct Known: Equatable {
        var name: String
        /// The sides of the format as the sheet stands (millimetres).
        var widthMM: CGFloat
        var heightMM: CGFloat
        var landscape: Bool
    }

    /// Name, short and long side in millimetres.
    static let formats: [(String, CGFloat, CGFloat)] = [
        ("A0", 841, 1189), ("A1", 594, 841), ("A2", 420, 594), ("A3", 297, 420), ("A4", 210, 297), ("A5", 148, 210),
        ("A6", 105, 148), ("B5", 176, 250), ("B5 (JIS)", 182, 257), ("Letter", 215.9, 279.4), ("Legal", 215.9, 355.6),
        ("Tabloid", 279.4, 431.8),
    ]
    static let relativeTolerance: CGFloat = 0.015
    static let absoluteToleranceMM: CGFloat = 3

    static func millimeters(points: CGFloat) -> CGFloat { points * 25.4 / 72 }

    /// The known format of a sheet `size` points large, nil if it is none.
    static func detect(_ size: CGSize) -> Known? {
        let w = millimeters(points: size.width), h = millimeters(points: size.height)
        guard w.isFinite, h.isFinite, w > 0, h > 0 else { return nil }
        func near(_ value: CGFloat, _ target: CGFloat) -> Bool {
            abs(value - target) <= max(relativeTolerance * target, absoluteToleranceMM)
        }
        var best: (Known, CGFloat)?
        for (name, short, long) in formats {
            for landscape in [false, true] {
                let fw = landscape ? long : short, fh = landscape ? short : long
                guard near(w, fw), near(h, fh) else { continue }
                let error = abs(w - fw) + abs(h - fh)
                if best.map({ error < $0.1 }) ?? true { best = (Known(name: name, widthMM: fw, heightMM: fh, landscape: landscape), error) }
            }
        }
        return best?.0
    }

    /// Screen points per millimetre on a sheet of `format` (PDF points) at `zoom` (screen points per layout unit, the
    /// sheet 1000 units wide); nil for an unknown format.
    static func pointsPerMillimeter(format: CGSize, zoom: CGFloat) -> CGFloat? {
        guard zoom.isFinite, zoom > 0, let known = detect(format) else { return nil }
        return zoom * 1000 / known.widthMM
    }
}

enum RulerGeometry {
    enum Kind: String, CaseIterable, Sendable {
        case ruler, triangle

        var label: String { self == .ruler ? tr("Lineal") : tr("Geodreieck") }

        static func from(_ value: Any?) -> Kind { (value as? String).flatMap(Kind.init(rawValue:)) ?? .ruler }
    }

    /// UserDefaults: which of the two the ruler button shows.
    static let kindKey = "rulerKind"

    static let rulerWidth: CGFloat = 84
    static let snapOutside: CGFloat = 24
    static let snapInside: CGFloat = 30
    static let snapBeyondEnds: CGFloat = 8
    static let angleSnapDegrees: CGFloat = 2

    /// The tool's size on screen: the bar longer than the screen's diagonal; the set square's long edge 80 % of the
    /// screen's shorter side, at most 640 pt. The set square's frame is a square around the middle of its long edge.
    static func size(of kind: Kind, viewSize: CGSize) -> CGSize {
        let w = max(viewSize.width, 100), h = max(viewSize.height, 100)
        switch kind {
        case .ruler: return CGSize(width: (w * w + h * h).squareRoot() * 1.3, height: rulerWidth)
        case .triangle:
            let long = min(0.8 * min(w, h), 640)
            return CGSize(width: long, height: long)
        }
    }

    /// The long edge's length (the set square's hypotenuse).
    static func length(of kind: Kind, size: CGSize) -> CGFloat { size.width }

    struct Edge: Equatable {
        var a: CGPoint
        var b: CGPoint
        /// Unit normal pointing away from the tool.
        var outward: CGPoint
    }

    /// The edges strokes run along, in local coordinates.
    static func edges(of kind: Kind, size: CGSize) -> [Edge] {
        let half = size.width / 2
        switch kind {
        case .ruler:
            let w = size.height / 2
            return [Edge(a: CGPoint(x: -half, y: -w), b: CGPoint(x: half, y: -w), outward: CGPoint(x: 0, y: -1)),
                    Edge(a: CGPoint(x: -half, y: w), b: CGPoint(x: half, y: w), outward: CGPoint(x: 0, y: 1))]
        case .triangle:
            let r = 1 / CGFloat(2).squareRoot()
            let apex = CGPoint(x: 0, y: -half)
            return [Edge(a: CGPoint(x: -half, y: 0), b: CGPoint(x: half, y: 0), outward: CGPoint(x: 0, y: 1)),
                    Edge(a: CGPoint(x: -half, y: 0), b: apex, outward: CGPoint(x: -r, y: -r)),
                    Edge(a: apex, b: CGPoint(x: half, y: 0), outward: CGPoint(x: r, y: -r))]
        }
    }

    /// The tool's outline in local coordinates (for drawing and touches).
    static func outline(of kind: Kind, size: CGSize) -> [CGPoint] {
        let half = size.width / 2
        switch kind {
        case .ruler:
            let w = size.height / 2
            return [CGPoint(x: -half, y: -w), CGPoint(x: half, y: -w), CGPoint(x: half, y: w), CGPoint(x: -half, y: w)]
        case .triangle:
            return [CGPoint(x: -half, y: 0), CGPoint(x: 0, y: -half), CGPoint(x: half, y: 0)]
        }
    }

    /// Where the tool lies on screen: its pivot (the local origin) and its turn (radians, clockwise on screen).
    struct Placement: Equatable {
        var center: CGPoint
        var angle: CGFloat

        func toScreen(_ local: CGPoint) -> CGPoint {
            let c = cos(angle), s = sin(angle)
            return CGPoint(x: center.x + local.x * c - local.y * s, y: center.y + local.x * s + local.y * c)
        }

        func toLocal(_ screen: CGPoint) -> CGPoint {
            let c = cos(angle), s = sin(angle)
            let dx = screen.x - center.x, dy = screen.y - center.y
            return CGPoint(x: dx * c + dy * s, y: -dx * s + dy * c)
        }

        func direction(_ local: CGPoint) -> CGPoint {
            let c = cos(angle), s = sin(angle)
            return CGPoint(x: local.x * c - local.y * s, y: local.x * s + local.y * c)
        }
    }

    /// Whether a screen point lies on the tool, with `margin` around it.
    static func contains(_ screen: CGPoint, kind: Kind, size: CGSize, placement: Placement, margin: CGFloat = 6) -> Bool {
        let p = placement.toLocal(screen)
        switch kind {
        case .ruler:
            return abs(p.x) <= size.width / 2 + margin && abs(p.y) <= size.height / 2 + margin
        case .triangle:
            let half = size.width / 2
            return p.y <= margin && p.y >= -half - margin && abs(p.x) <= half + p.y + margin * 1.5
        }
    }

    /// The edge a stroke begun at `screen` runs along, if any (the nearest of those whose band holds the point).
    static func edge(near screen: CGPoint, kind: Kind, size: CGSize, placement: Placement) -> Int? {
        let p = placement.toLocal(screen)
        var best: (Int, CGFloat)?
        for (index, edge) in edges(of: kind, size: size).enumerated() {
            let dx = edge.b.x - edge.a.x, dy = edge.b.y - edge.a.y
            let length = (dx * dx + dy * dy).squareRoot()
            guard length > 0 else { continue }
            let t = ((p.x - edge.a.x) * dx + (p.y - edge.a.y) * dy) / length
            guard t >= -snapBeyondEnds, t <= length + snapBeyondEnds else { continue }
            let d = (p.x - edge.a.x) * edge.outward.x + (p.y - edge.a.y) * edge.outward.y
            let inside = kind == .ruler ? min(snapInside, size.height / 2) : snapInside
            guard d <= snapOutside, d >= -inside else { continue }
            if best.map({ abs(d) < abs($0.1) }) ?? true { best = (index, d) }
        }
        return best?.0
    }

    /// The point on edge `index`, `offset` outside it (screen points), nearest to `screen`, in screen coordinates.
    static func project(_ screen: CGPoint, onEdge index: Int, kind: Kind, size: CGSize, placement: Placement,
                        offset: CGFloat) -> CGPoint {
        let all = edges(of: kind, size: size)
        guard all.indices.contains(index) else { return screen }
        let edge = all[index]
        let p = placement.toLocal(screen)
        let dx = edge.b.x - edge.a.x, dy = edge.b.y - edge.a.y
        let squared = dx * dx + dy * dy
        guard squared > 0 else { return screen }
        let f = ((p.x - edge.a.x) * dx + (p.y - edge.a.y) * dy) / squared
        let on = CGPoint(x: edge.a.x + f * dx + edge.outward.x * offset, y: edge.a.y + f * dy + edge.outward.y * offset)
        return placement.toScreen(on)
    }

    /// A turn snapped to the nearest multiple of 45° within `angleSnapDegrees`.
    static func snappedAngle(_ angle: CGFloat) -> CGFloat {
        guard angle.isFinite else { return 0 }
        let degrees = angle * 180 / .pi
        let nearest = (degrees / 45).rounded() * 45
        return abs(degrees - nearest) <= angleSnapDegrees ? nearest * .pi / 180 : angle
    }

    /// The angle of the long edge as shown (whole degrees, 0…179, counted against the clock as in school).
    static func shownDegrees(_ angle: CGFloat) -> Int {
        guard angle.isFinite else { return 0 }
        var degrees = Int((-angle * 180 / .pi).rounded()) % 180
        if degrees < 0 { degrees += 180 }
        return degrees
    }

    // MARK: Scales

    struct Tick: Equatable {
        /// Position along the edge from the zero (screen points; negative to the left).
        var position: CGFloat
        var millimeters: Int
        /// 0: a millimetre, 1: half a centimetre, 2: a centimetre.
        var level: Int
        /// The centimetres written at it, if any.
        var label: String?
    }

    /// The ticks of a millimetre scale `length` points long with its zero in the middle, at `pointsPerMM`: every
    /// millimetre while they stand 3 pt apart at least, else every 5 or 10; labels (whole centimetres, both ways
    /// counted up from 0) as often as 26 pt room allows them: every 1, 2, 5, 10 or 20 cm.
    static func ticks(length: CGFloat, pointsPerMM: CGFloat, minimumGap: CGFloat = 3, labelRoom: CGFloat = 26) -> [Tick] {
        guard pointsPerMM.isFinite, pointsPerMM > 0, length.isFinite, length > 0 else { return [] }
        let step = [1, 5, 10, 50, 100].first { CGFloat($0) * pointsPerMM >= minimumGap } ?? 100
        let labelStep = [10, 20, 50, 100, 200, 500].first { CGFloat($0) * pointsPerMM >= labelRoom } ?? 1000
        let reach = Int((length / 2 / pointsPerMM).rounded(.down))
        guard reach < 100_000 else { return [] }
        var ticks: [Tick] = []
        var mm = -(reach / step) * step
        while mm <= reach {
            let level = mm % 10 == 0 ? 2 : mm % 5 == 0 ? 1 : 0
            let label = mm % labelStep == 0 ? String(abs(mm) / 10) : nil
            ticks.append(Tick(position: CGFloat(mm) * pointsPerMM, millimeters: mm, level: level, label: label))
            mm += step
        }
        return ticks
    }

    /// The degree marks of the set square's half circle: every degree while they stand `minimumGap` apart on the
    /// arc of `radius`, else every 5; labels every 10°.
    static func degreeMarks(radius: CGFloat, minimumGap: CGFloat = 2.5) -> [(degrees: Int, level: Int)] {
        guard radius.isFinite, radius > 0 else { return [] }
        let step = radius * .pi / 180 >= minimumGap ? 1 : 5
        return stride(from: 0, through: 180, by: step).map { ($0, $0 % 10 == 0 ? 2 : $0 % 5 == 0 ? 1 : 0) }
    }
}

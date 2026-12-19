import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

//  "Halten für Formen" (as in Apple's Notes): a stroke whose Pencil rests still at its end for a moment becomes a clean
//  shape — a straight line, or if it clearly is one a circle or ellipse, a rectangle, a triangle or an arrow. Pure
//  decision, Foundation only, so it is checked off the device; the reader (ReaderInkShapes.swift) watches the Pencil,
//  hands over the stroke's points and puts the shape in its place.
//
//  Points are the drawing's (layout units); `pointsPerUnit` (the zoom) turns sizes of the hand's motion into screen
//  points. What is no clear shape stays as drawn (nil).
//  • Line: the path keeps within 6 % of its chord (at least 3 pt on screen) and goes back nowhere. Within 6° of the
//    horizontal or vertical it snaps there (around its middle); its ends are where the stroke began and ended.
//  • Closed (end within 25 % of the longest side of its box from the start, or the path comes back that close): an
//    ellipse if the points keep within 13 % of an ellipse through the centre of mass and its principal axes (a circle if
//    the axes differ by less than 15 %; axes within 8° of horizontal snap); else a polygon with the corners of the path
//    (Ramer–Douglas–Peucker, 10 % of the box's diagonal): 3 corners a triangle, 4 a rectangle if every corner is within
//    25° of a right angle (then the best rectangle along the first side, its sides snapped to the page within 6°).
//  • Arrow: a shaft (the first straight piece, at least 40 % of the path's length) and a head of two barbs, each at most
//    half the shaft long, 15°–75° off the shaft backwards, on both sides of it: a symmetric head, the shaft a line.
//  • Holding (Hold): the Pencil stayed within 4 pt on screen for 0.45 s after the stroke travelled at least 24 pt.

enum InkShape {
    enum Shape: Equatable {
        case line(CGPoint, CGPoint)
        /// Centre, half axes, angle of the first axis (radians).
        case ellipse(center: CGPoint, rx: CGFloat, ry: CGFloat, angle: CGFloat)
        /// A closed polygon (triangle, rectangle), corners in drawing order.
        case polygon([CGPoint])
        /// Shaft from `from` to the tip `to`, barbs ending at `left` and `right`.
        case arrow(from: CGPoint, to: CGPoint, left: CGPoint, right: CGPoint)

        var name: String {
            switch self {
            case .line: return tr("Linie")
            case let .ellipse(_, rx, ry, _): return abs(rx - ry) < 0.001 ? tr("Kreis") : tr("Ellipse")
            case let .polygon(corners): return corners.count == 3 ? tr("Dreieck") : corners.count == 4 ? tr("Rechteck") : tr("Vieleck")
            case .arrow: return tr("Pfeil")
            }
        }

        /// The shape as one path to draw (drawing coordinates), `step` apart at most along curves; corners appear
        /// `cornerRepeat` times (a B-spline through repeated points keeps the corner sharp).
        func outline(step: CGFloat, cornerRepeat: Int = 1) -> [CGPoint] {
            let step = max(step, 0.1)
            let repeatCount = max(cornerRepeat, 1)
            func straight(_ corners: [CGPoint]) -> [CGPoint] {
                var result: [CGPoint] = []
                for (k, corner) in corners.enumerated() {
                    if k > 0 {
                        let a = corners[k - 1]
                        let pieces = max(Int((hypot(corner.x - a.x, corner.y - a.y) / step).rounded(.up)), 1)
                        for i in 1..<pieces {
                            let f = CGFloat(i) / CGFloat(pieces)
                            result.append(CGPoint(x: a.x + f * (corner.x - a.x), y: a.y + f * (corner.y - a.y)))
                        }
                    }
                    result += Array(repeating: corner, count: k == 0 || k == corners.count - 1 ? 1 : repeatCount)
                }
                return result
            }
            switch self {
            case let .line(a, b):
                return straight([a, b])
            case let .polygon(corners):
                guard let first = corners.first else { return [] }
                var path = straight(corners + [first])
                // The start is a corner too.
                if repeatCount > 1 { path = Array(repeating: first, count: repeatCount - 1) + path + Array(repeating: first, count: repeatCount - 1) }
                return path
            case let .arrow(from, to, left, right):
                return straight([from, to, left, to, right])
            case let .ellipse(center, rx, ry, angle):
                let perimeter = 2 * CGFloat.pi * ((rx * rx + ry * ry) / 2).squareRoot()
                let count = min(max(Int((perimeter / step).rounded(.up)), 24), 2000)
                let c = cos(angle), s = sin(angle)
                return (0...count).map { i in
                    let t = CGFloat(i) / CGFloat(count) * 2 * .pi
                    let x = rx * cos(t), y = ry * sin(t)
                    return CGPoint(x: center.x + x * c - y * s, y: center.y + x * s + y * c)
                }
            }
        }
    }

    // MARK: Thresholds (the reasons are in the header)

    static let holdDuration: Double = 0.45
    static let holdTolerancePoints: CGFloat = 4
    static let holdMinimumTravelPoints: CGFloat = 24
    static let minimumSizePoints: CGFloat = 16
    static let lineDeviation: CGFloat = 0.06
    static let lineDeviationPoints: CGFloat = 3
    static let snapDegrees: CGFloat = 6
    static let closedShare: CGFloat = 0.25
    static let ellipseDeviation: CGFloat = 0.13
    static let circleRatio: CGFloat = 0.85
    static let ellipseSnapDegrees: CGFloat = 8
    static let cornerShare: CGFloat = 0.1
    static let rightAngleDegrees: CGFloat = 25
    static let polygonDeviation: CGFloat = 0.08
    static let shaftShare: CGFloat = 0.4
    static let barbShare: CGFloat = 0.5

    // MARK: Recognising

    /// The clean shape of the stroke `raw` (drawing coordinates), or nil if it is none of them clearly.
    static func recognize(_ raw: [CGPoint], pointsPerUnit: CGFloat) -> Shape? {
        guard pointsPerUnit.isFinite, pointsPerUnit > 0 else { return nil }
        // Without the tremor of the Pencil resting at the end (within the hold's tolerance of where it stopped).
        var points = deduplicated(raw.filter { $0.x.isFinite && $0.y.isFinite })
        let stopped = points.last
        if let last = points.last {
            let radius = holdTolerancePoints / pointsPerUnit
            var keep = points.count - 1
            while keep > 0, hypot(points[keep - 1].x - last.x, points[keep - 1].y - last.y) <= radius { keep -= 1 }
            points = Array(points[...keep])
        }
        guard points.count >= 2 else { return nil }
        let length = pathLength(points)
        let box = bounds(points)
        let size = max(box.width, box.height)
        guard length.isFinite, size * pointsPerUnit >= minimumSizePoints else { return nil }
        let even = resampled(points, count: 128)

        if let line = line(even, end: stopped, pointsPerUnit: pointsPerUnit) { return line }
        if isClosed(even, size: size) {
            if let ellipse = ellipse(even, size: size) { return ellipse }
            return polygon(even, box: box)
        }
        return arrow(points, length: length, pointsPerUnit: pointsPerUnit)
    }

    private static func line(_ points: [CGPoint], end stopped: CGPoint?, pointsPerUnit: CGFloat) -> Shape? {
        guard let a = points.first, let b = points.last else { return nil }
        let chord = hypot(b.x - a.x, b.y - a.y)
        guard chord > 0, chord * pointsPerUnit >= minimumSizePoints else { return nil }
        let limit = max(lineDeviation * chord, lineDeviationPoints / pointsPerUnit)
        guard points.allSatisfy({ distance($0, toSegment: a, b) <= limit }) else { return nil }
        // Going one way only: never back by more than the tolerance.
        let direction = CGPoint(x: (b.x - a.x) / chord, y: (b.y - a.y) / chord)
        var farthest = -CGFloat.infinity
        for p in points {
            let t = (p.x - a.x) * direction.x + (p.y - a.y) * direction.y
            if t < farthest - limit { return nil }
            farthest = max(farthest, t)
        }
        // It ends where the Pencil stopped (the resting tremor was left out of the test only).
        let end = stopped.map { s in CGPoint(x: a.x + direction.x * ((s.x - a.x) * direction.x + (s.y - a.y) * direction.y),
                                             y: a.y + direction.y * ((s.x - a.x) * direction.x + (s.y - a.y) * direction.y)) } ?? b
        let (from, to) = snappedLine(a, end)
        return .line(from, to)
    }

    /// Within `snapDegrees` of the horizontal or vertical: level, around the middle.
    static func snappedLine(_ a: CGPoint, _ b: CGPoint) -> (CGPoint, CGPoint) {
        let dx = b.x - a.x, dy = b.y - a.y
        let angle = abs(atan2(dy, dx)) * 180 / .pi
        let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let half = hypot(dx, dy) / 2
        if angle <= snapDegrees || angle >= 180 - snapDegrees {
            let sign: CGFloat = dx >= 0 ? 1 : -1
            return (CGPoint(x: mid.x - sign * half, y: mid.y), CGPoint(x: mid.x + sign * half, y: mid.y))
        }
        if abs(angle - 90) <= snapDegrees {
            let sign: CGFloat = dy >= 0 ? 1 : -1
            return (CGPoint(x: mid.x, y: mid.y - sign * half), CGPoint(x: mid.x, y: mid.y + sign * half))
        }
        return (a, b)
    }

    private static func isClosed(_ points: [CGPoint], size: CGFloat) -> Bool {
        guard let first = points.first, let last = points.last else { return false }
        let limit = closedShare * size
        if hypot(last.x - first.x, last.y - first.y) <= limit { return true }
        // Overshot: the path comes back near its start after going round.
        let total = pathLength(points)
        var travelled: CGFloat = 0
        for i in 1..<points.count {
            travelled += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
            if travelled > 0.6 * total, hypot(points[i].x - first.x, points[i].y - first.y) <= limit * 0.6 { return true }
        }
        return false
    }

    private static func ellipse(_ points: [CGPoint], size: CGFloat) -> Shape? {
        // The loop once round: up to where it comes back closest to its start after the first half.
        let loop = closedLoop(points)
        let n = CGFloat(loop.count)
        guard n >= 8 else { return nil }
        let mx = loop.reduce(0) { $0 + $1.x } / n, my = loop.reduce(0) { $0 + $1.y } / n
        var xx: CGFloat = 0, yy: CGFloat = 0, xy: CGFloat = 0
        for p in loop {
            xx += (p.x - mx) * (p.x - mx)
            yy += (p.y - my) * (p.y - my)
            xy += (p.x - mx) * (p.y - my)
        }
        var angle = 0.5 * atan2(2 * xy, xx - yy)
        let c = cos(angle), s = sin(angle)
        // Half axes from the extent along each axis (robust: the 5th to 95th percentile of the projections).
        let us = loop.map { ($0.x - mx) * c + ($0.y - my) * s }.sorted()
        let vs = loop.map { -($0.x - mx) * s + ($0.y - my) * c }.sorted()
        func half(_ sorted: [CGFloat]) -> CGFloat {
            let low = sorted[Int(CGFloat(sorted.count - 1) * 0.03)], high = sorted[Int(CGFloat(sorted.count - 1) * 0.97)]
            return (high - low) / 2
        }
        var rx = half(us), ry = half(vs)
        guard rx > 0, ry > 0, min(rx, ry) >= 0.12 * max(rx, ry) else { return nil }
        // Every point near the ellipse (radial error).
        var worst: CGFloat = 0, sum: CGFloat = 0
        for p in loop {
            let u = (p.x - mx) * c + (p.y - my) * s, v = -(p.x - mx) * s + (p.y - my) * c
            let r = ((u / rx) * (u / rx) + (v / ry) * (v / ry)).squareRoot()
            worst = max(worst, abs(r - 1))
            sum += abs(r - 1)
        }
        guard sum / n <= ellipseDeviation * 0.6, worst <= ellipseDeviation * 2 else { return nil }
        if min(rx, ry) / max(rx, ry) >= circleRatio {
            let r = (rx + ry) / 2
            return .ellipse(center: CGPoint(x: mx, y: my), rx: r, ry: r, angle: 0)
        }
        // Level within a few degrees: the axes along the page.
        var degrees = angle * 180 / .pi
        while degrees < 0 { degrees += 180 }
        while degrees >= 180 { degrees -= 180 }
        if degrees <= ellipseSnapDegrees || degrees >= 180 - ellipseSnapDegrees {
            angle = 0
        } else if abs(degrees - 90) <= ellipseSnapDegrees {
            angle = 0
            swap(&rx, &ry)
        }
        return .ellipse(center: CGPoint(x: mx, y: my), rx: rx, ry: ry, angle: angle)
    }

    private static func closedLoop(_ points: [CGPoint]) -> [CGPoint] {
        guard let first = points.first, points.count > 8 else { return points }
        var best = points.count - 1
        var bestDistance = CGFloat.infinity
        for i in (points.count / 2)..<points.count {
            let d = hypot(points[i].x - first.x, points[i].y - first.y)
            if d < bestDistance {
                bestDistance = d
                best = i
            }
        }
        return Array(points[...best])
    }

    private static func polygon(_ points: [CGPoint], box: CGRect) -> Shape? {
        let loop = closedLoop(points)
        guard loop.count >= 4 else { return nil }
        let diagonal = hypot(box.width, box.height)
        let closed = loop + [loop[0]]
        var corners = simplified(closed, epsilon: cornerShare * diagonal)
        corners.removeLast()
        corners = mergedCorners(corners, minimum: 0.12 * diagonal)
        guard corners.count == 3 || corners.count == 4 else { return nil }
        // Every point near the polygon.
        let edges = corners.indices.map { (corners[$0], corners[($0 + 1) % corners.count]) }
        let limit = polygonDeviation * diagonal
        guard loop.allSatisfy({ p in edges.contains { distance(p, toSegment: $0.0, $0.1) <= limit } }) else { return nil }
        if corners.count == 3 {
            let sides = edges.map { hypot($0.1.x - $0.0.x, $0.1.y - $0.0.y) }
            let perimeter = sides.reduce(0, +)
            guard sides.allSatisfy({ $0 >= 0.15 * perimeter }) else { return nil }
            return .polygon(corners)
        }
        for k in 0..<4 {
            let a = corners[(k + 3) % 4], b = corners[k], c = corners[(k + 1) % 4]
            let angle = InkShape.angle(at: b, a, c) * 180 / .pi
            guard abs(angle - 90) <= rightAngleDegrees else { return nil }
        }
        return .polygon(rectangle(corners))
    }

    /// The rectangle best fitting four corners: its direction that of the mean of the sides (snapped to the page),
    /// its extent that of the corners along it.
    private static func rectangle(_ corners: [CGPoint]) -> [CGPoint] {
        // Mean direction (mod 90°) of the four sides.
        var sx: CGFloat = 0, sy: CGFloat = 0
        for k in 0..<4 {
            let a = corners[k], b = corners[(k + 1) % 4]
            let theta = atan2(b.y - a.y, b.x - a.x) * 4
            sx += cos(theta)
            sy += sin(theta)
        }
        var angle = atan2(sy, sx) / 4
        if abs(angle) * 180 / .pi <= snapDegrees { angle = 0 }
        let c = cos(angle), s = sin(angle)
        let us = corners.map { $0.x * c + $0.y * s }, vs = corners.map { -$0.x * s + $0.y * c }
        // Mean of the two lowest and the two highest along each axis.
        let su = us.sorted(), sv = vs.sorted()
        let u0 = (su[0] + su[1]) / 2, u1 = (su[2] + su[3]) / 2, v0 = (sv[0] + sv[1]) / 2, v1 = (sv[2] + sv[3]) / 2
        var box = [(u0, v0), (u1, v0), (u1, v1), (u0, v1)].map { CGPoint(x: $0.0 * c - $0.1 * s, y: $0.0 * s + $0.1 * c) }
        // In the drawing's sense of turning, from the corner nearest to the first one drawn.
        if signedArea(box) * signedArea(corners) < 0 { box.reverse() }
        let start = box.indices.min { hypot(box[$0].x - corners[0].x, box[$0].y - corners[0].y)
            < hypot(box[$1].x - corners[0].x, box[$1].y - corners[0].y) } ?? 0
        return Array(box[start...] + box[..<start])
    }

    private static func arrow(_ points: [CGPoint], length: CGFloat, pointsPerUnit: CGFloat) -> Shape? {
        let box = bounds(points)
        let diagonal = hypot(box.width, box.height)
        let corners = simplified(points, epsilon: max(0.05 * diagonal, 2 / pointsPerUnit))
        guard corners.count >= 4, corners.count <= 7 else { return nil }
        let from = corners[0], tip = corners[1]
        let shaft = hypot(tip.x - from.x, tip.y - from.y)
        guard shaft >= shaftShare * length, shaft * pointsPerUnit >= 30 else { return nil }
        // The shaft itself is straight.
        guard let tipIndex = points.indices.min(by: { hypot(points[$0].x - tip.x, points[$0].y - tip.y) < hypot(points[$1].x - tip.x, points[$1].y - tip.y) }),
              points[...tipIndex].allSatisfy({ distance($0, toSegment: from, tip) <= max(0.06 * shaft, 3 / pointsPerUnit) })
        else { return nil }
        let head = Array(corners.dropFirst(2))
        guard head.allSatisfy({ hypot($0.x - tip.x, $0.y - tip.y) <= barbShare * shaft * 1.1 }) else { return nil }
        // Barbs: the head's corners away from the tip, on either side of the shaft.
        let back = CGPoint(x: (from.x - tip.x) / shaft, y: (from.y - tip.y) / shaft)
        var left: (CGPoint, CGFloat)?, right: (CGPoint, CGFloat)?
        for p in head {
            let d = hypot(p.x - tip.x, p.y - tip.y)
            guard d >= 0.08 * shaft else { continue }
            let cosine = ((p.x - tip.x) * back.x + (p.y - tip.y) * back.y) / d
            let angle = acos(min(max(cosine, -1), 1)) * 180 / .pi
            guard angle >= 15, angle <= 75 else { return nil }
            let side = back.x * (p.y - tip.y) - back.y * (p.x - tip.x)
            if side > 0 { if left == nil || d > left!.1 { left = (p, d) } } else if right == nil || d > right!.1 { right = (p, d) }
        }
        guard let l = left, let r = right else { return nil }
        // A symmetric head: mean length and angle, about the snapped shaft.
        let (a, b) = snappedLine(from, tip)
        let along = CGPoint(x: (a.x - b.x) / shaft, y: (a.y - b.y) / shaft)
        let barb = (l.1 + r.1) / 2
        let la = angle(at: tip, from, l.0), ra = angle(at: tip, from, r.0)
        let spread = (la + ra) / 2
        func rotated(_ v: CGPoint, _ by: CGFloat) -> CGPoint {
            CGPoint(x: v.x * cos(by) - v.y * sin(by), y: v.x * sin(by) + v.y * cos(by))
        }
        let lv = rotated(along, spread), rv = rotated(along, -spread)
        var leftEnd = CGPoint(x: b.x + lv.x * barb, y: b.y + lv.y * barb)
        var rightEnd = CGPoint(x: b.x + rv.x * barb, y: b.y + rv.y * barb)
        // Keep each barb on the side it was drawn.
        let sideOf: (CGPoint) -> CGFloat = { p in along.x * (p.y - b.y) - along.y * (p.x - b.x) }
        if (sideOf(leftEnd) > 0) != (sideOf(CGPoint(x: b.x + (l.0.x - tip.x), y: b.y + (l.0.y - tip.y))) > 0) { swap(&leftEnd, &rightEnd) }
        return .arrow(from: a, to: b, left: leftEnd, right: rightEnd)
    }

    // MARK: Holding still

    /// Watches the Pencil (screen points, seconds): held means it stayed within the tolerance for `holdDuration`
    /// after the stroke travelled far enough.
    struct Hold: Equatable {
        private(set) var anchor: CGPoint
        private(set) var anchorTime: Double
        private(set) var start: CGPoint
        private(set) var travel: CGFloat = 0

        init(at point: CGPoint, time: Double) {
            anchor = point
            anchorTime = time
            start = point
        }

        /// A new position; true if the Pencil left its resting place (the wait starts again).
        @discardableResult
        mutating func moved(to point: CGPoint, time: Double) -> Bool {
            guard point.x.isFinite, point.y.isFinite, time.isFinite else { return false }
            travel = max(travel, hypot(point.x - start.x, point.y - start.y))
            guard hypot(point.x - anchor.x, point.y - anchor.y) > InkShape.holdTolerancePoints else { return false }
            anchor = point
            anchorTime = time
            return true
        }

        /// When the hold is complete, if the Pencil does not move until then.
        var dueTime: Double { anchorTime + InkShape.holdDuration }

        func isHeld(at time: Double) -> Bool {
            travel >= InkShape.holdMinimumTravelPoints && time >= dueTime - 0.0001
        }
    }

    // MARK: Geometry

    static func pathLength(_ points: [CGPoint]) -> CGFloat {
        guard points.count > 1 else { return 0 }
        var length: CGFloat = 0
        for i in 1..<points.count { length += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y) }
        return length
    }

    private static func bounds(_ points: [CGPoint]) -> CGRect {
        points.reduce(CGRect.null) { $0.union(CGRect(x: $1.x, y: $1.y, width: 0, height: 0)) }
    }

    private static func deduplicated(_ points: [CGPoint]) -> [CGPoint] {
        var result: [CGPoint] = []
        for p in points where result.last.map({ hypot($0.x - p.x, $0.y - p.y) > 1e-6 }) ?? true { result.append(p) }
        return result
    }

    /// `count` points evenly along the path (ends included).
    static func resampled(_ points: [CGPoint], count: Int) -> [CGPoint] {
        let total = pathLength(points)
        guard total > 0, count >= 2 else { return points }
        let step = total / CGFloat(count - 1)
        var result = [points[0]]
        var carried: CGFloat = 0
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            let segment = hypot(b.x - a.x, b.y - a.y)
            guard segment > 0 else { continue }
            var position = step - carried
            while position <= segment + 1e-9, result.count < count - 1 {
                let f = position / segment
                result.append(CGPoint(x: a.x + f * (b.x - a.x), y: a.y + f * (b.y - a.y)))
                position += step
            }
            carried = segment - (position - step)
        }
        result.append(points[points.count - 1])
        return result
    }

    static func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let squared = dx * dx + dy * dy
        guard squared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let f = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / squared, 0), 1)
        return hypot(p.x - (a.x + f * dx), p.y - (a.y + f * dy))
    }

    /// Ramer–Douglas–Peucker: the corners of the path (ends included).
    static func simplified(_ points: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard points.count > 2 else { return points }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var stack = [(0, points.count - 1)]
        while let (first, last) = stack.popLast() {
            guard last > first + 1 else { continue }
            var worst = 0.0 as CGFloat, index = first
            for i in (first + 1)..<last {
                let d = distance(points[i], toSegment: points[first], points[last])
                if d > worst {
                    worst = d
                    index = i
                }
            }
            if worst > epsilon {
                keep[index] = true
                stack.append((first, index))
                stack.append((index, last))
            }
        }
        return points.indices.filter { keep[$0] }.map { points[$0] }
    }

    /// Corners closer than `minimum` to the one before become one (their middle), round the loop.
    private static func mergedCorners(_ corners: [CGPoint], minimum: CGFloat) -> [CGPoint] {
        var result = corners
        var changed = true
        while changed, result.count > 2 {
            changed = false
            for k in result.indices {
                let next = (k + 1) % result.count
                let a = result[k], b = result[next]
                if hypot(a.x - b.x, a.y - b.y) < minimum {
                    result[k] = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                    result.remove(at: next)
                    changed = true
                    break
                }
            }
        }
        // A corner on a straight run is none.
        var cleaned: [CGPoint] = []
        for k in result.indices {
            let a = result[(k + result.count - 1) % result.count], b = result[k], c = result[(k + 1) % result.count]
            if angle(at: b, a, c) * 180 / .pi < 160 { cleaned.append(b) }
        }
        return cleaned
    }

    /// The angle at `b` between the directions to `a` and to `c` (0…π).
    static func angle(at b: CGPoint, _ a: CGPoint, _ c: CGPoint) -> CGFloat {
        let v1 = CGPoint(x: a.x - b.x, y: a.y - b.y), v2 = CGPoint(x: c.x - b.x, y: c.y - b.y)
        let lengths = hypot(v1.x, v1.y) * hypot(v2.x, v2.y)
        guard lengths > 0 else { return 0 }
        return acos(min(max((v1.x * v2.x + v1.y * v2.y) / lengths, -1), 1))
    }

    private static func signedArea(_ points: [CGPoint]) -> CGFloat {
        guard points.count >= 3 else { return 0 }
        var area: CGFloat = 0
        for k in points.indices {
            let a = points[k], b = points[(k + 1) % points.count]
            area += a.x * b.y - b.x * a.y
        }
        return area / 2
    }
}

import Foundation

//  "Kritzeln zum Löschen" (as in GoodNotes): a quick back-and-forth scribble with a writing tool over the user's own
//  ink takes the ink it covers away, and itself with it. Pure decision, Foundation only, so it can be checked off the
//  device; the reader hands it the stroke that just ended and the strokes around it and does the erasing (Reader.swift).
//  Coordinates are the drawing's (layout units, a sheet is 1000 wide), times seconds since the stroke began;
//  `pointsPerUnit` (the zoom) turns sizes of the hand's motion into screen points.
//
//  A false positive destroys notes, so everything has to hold, or the stroke stays as drawn:
//  1. Swings. The path is projected onto both principal axes of its points; the axis with more reversals is the
//     swing axis u, the other the advance axis v. A reversal counts only after a swing of at least 40 % of the path's
//     extent along u (2nd–98th percentile), 16 pt on screen and 3 line widths (jitter and the turns of letters do not
//     count), and at least 5 reversals are needed (3 back-and-forths): ×, Σ, ∫, N, W, a zigzag arrow have 1–4.
//  2. Retracing. A scribble goes back over its own area: its mean advance per half-swing (extent along v / number of
//     half-swings) is at most 25 % of the median swing. A drawn zigzag advances with every swing: a resistor
//     (≈ 50–100 %), a wavy underline (≥ 100 %), most drawn springs (≥ 25 %). Dense springs, coils and "mmm" can
//     come in under it; they are told apart by 4–5 (they are drawn over empty paper or beside ink, not over it).
//     Together with 1 this makes the path at least 2.4 times longer than its box is wide and high.
//  3. Speed. At least 3 half-swings per second between the first and the last turn (a scribble is quick, 4–12 per
//     second; a zigzag drawn with care 1–2.5), and the stroke took at most 10 s.
//  4. Over ink. At least 30 % of the scribble's core lies within reach of existing ink (1.5 line widths, at least
//     4 pt on screen). The core is the path without its turns (the rim: 10 % of the swing at each end, at most 10 pt
//     on screen, at least 1.5 line widths) and without the band of its first and last swings (one mean advance): a
//     scribble crosses what it deletes all along (synthetic words: 43–85 %), while hatching an empty area or the
//     inside of a drawn shape meets the outline only at its turns and edges, also when it overshoots them (≤ 14 %),
//     circling a formula runs around it, a spring beside or over a little ink touches it here and there.
//  5. What goes: whole strokes of which at least half (by length) lies under the scribble. A point is under it when a
//     swing passes over it with the rim to spare on both sides — the turns at an outline do not cover it — and it
//     lies between swings or right under one, at most 1.25 mean advances (and 2 line widths) from the nearest. Never erased: a stroke whose box holds 80 % of the scribble's box (the
//     shape being shaded or filled, a frame around it), and a straight line (chord ≥ 90 % of its length) at least
//     1.5 swings long running within 30° of the advance axis (a spring's centre line, an axis, a table line the
//     scribble runs along). A line only crossed, an underline or arrow reaching out of the scribble, a word beside it
//     are less than half under it. If nothing qualifies, the scribble stays as drawn.
//
//  Shading a drawn shape: the outline is kept (rules 4 and 5), and so is the shading, unless the shading also runs
//  over ink inside the shape for at least 30 % of its path — then that ink is what the scribble crosses out.
//
//  Sensitivity ("Empfindlichkeit", setting `scribbleSensitivity`): the numbers above are "zurückhaltend" (gentle), as
//  up to 1.0.2. "Normal" (the default) and "aggressiv" need fewer swings, a shorter and slower scribble and less of it
//  over ink, and take more: a stroke goes once a smaller share of it lies under the scribble, and a point counts as
//  under it also just beyond its outermost swing (the ascenders and descenders of the letters crossed out). What
//  guards against handwriting and drawings stays: retracing (rule 2) and the exceptions of rule 5 for each level.
//
//    level        reversals  min. duration  rate  min. swing  over ink  covered  gap   beyond the edge
//    gentle       5          0.4 s          3/s   16 pt       30 %      50 %     1.25  –
//    normal       4          0.3 s          2.5/s 12 pt       25 %      35 %     1.5   2 widths, 6 pt
//    aggressive   3          0.25 s         2/s   12 pt       20 %      25 %     1.75  3 widths, 10 pt

enum ScribbleErase {
    /// "Empfindlichkeit" of the setting (UserDefaults `sensitivityKey`, synced as settings.scribble_sensitivity).
    enum Sensitivity: String, CaseIterable, Sendable {
        case gentle, normal, aggressive

        var label: String {
            switch self {
            case .gentle: return tr("Zurückhaltend")
            case .normal: return tr("Normal")
            case .aggressive: return tr("Aggressiv")
            }
        }

        /// A stored value; anything unknown is the default.
        static func from(_ value: Any?) -> Sensitivity {
            (value as? String).flatMap(Sensitivity.init(rawValue:)) ?? .normal
        }
    }

    static let sensitivityKey = "scribbleSensitivity"

    /// The thresholds that differ between the levels (the table in the header).
    struct Tuning: Equatable, Sendable {
        var minimumDuration: Double
        var minimumReversals: Int
        var minimumSwingRate: Double
        var minimumSwingPoints: CGFloat
        var minimumNearShare: CGFloat
        var minimumCoveredShare: CGFloat
        var gapAdvances: CGFloat
        /// How far beyond the outermost swing a point still counts as under the scribble (0: not at all).
        var edgeWidths: CGFloat
        var edgePoints: CGFloat

        static let gentle = Tuning(minimumDuration: 0.4, minimumReversals: 5, minimumSwingRate: 3, minimumSwingPoints: 16,
                                   minimumNearShare: 0.3, minimumCoveredShare: 0.5, gapAdvances: 1.25, edgeWidths: 0, edgePoints: 0)
        static let normal = Tuning(minimumDuration: 0.3, minimumReversals: 4, minimumSwingRate: 2.5, minimumSwingPoints: 12,
                                   minimumNearShare: 0.25, minimumCoveredShare: 0.35, gapAdvances: 1.5, edgeWidths: 2, edgePoints: 6)
        static let aggressive = Tuning(minimumDuration: 0.25, minimumReversals: 3, minimumSwingRate: 2, minimumSwingPoints: 12,
                                       minimumNearShare: 0.2, minimumCoveredShare: 0.25, gapAdvances: 1.75, edgeWidths: 3, edgePoints: 10)

        static func of(_ sensitivity: Sensitivity) -> Tuning {
            switch sensitivity {
            case .gentle: return .gentle
            case .normal: return .normal
            case .aggressive: return .aggressive
            }
        }

        /// The level set in `defaults`.
        static func current(_ defaults: UserDefaults = .standard) -> Tuning {
            of(Sensitivity.from(defaults.object(forKey: sensitivityKey)))
        }
    }

    /// One point of the scribble: drawing coordinates, seconds since the stroke began.
    struct Sample: Equatable {
        var x: CGFloat
        var y: CGFloat
        var t: Double
    }

    /// An existing stroke: its points in drawing coordinates and its rendered bounds.
    struct Ink {
        var points: [CGPoint]
        var bounds: CGRect
    }

    enum Verdict: Error, Equatable {
        /// Indices into `ink` of the strokes to erase (with the scribble).
        case erase([Int])
        /// The stroke is no scribble (the rule that failed).
        case notScribble(String)
        /// A scribble, but not over ink it covers: it stays as drawn.
        case keep(String)

        var erased: [Int] {
            if case let .erase(indices) = self { return indices }
            return []
        }
    }

    // MARK: Thresholds (the reasons are in the header; those of the levels are in Tuning)

    static let minimumPoints = 8
    /// By how much the time between a stroke's start and its end being reported may fall short of the stroke's own
    /// duration (the start is reported a little after the Pencil touched down).
    static let reportSlack: Double = 0.15
    static let swingShareOfExtent: CGFloat = 0.4
    static let minimumSwingWidths: CGFloat = 3
    static let maximumAdvanceRatio: CGFloat = 0.25
    static let maximumDuration: Double = 10
    static let nearWidths: CGFloat = 1.5
    static let nearPoints: CGFloat = 4
    static let rimShare: CGFloat = 0.1
    static let rimWidths: CGFloat = 1.5
    static let rimPoints: CGFloat = 10
    static let gapWidths: CGFloat = 2
    static let enclosingShare: CGFloat = 0.8
    static let lineStraightness: CGFloat = 0.9
    /// cos 30°: a line within 30° of the advance axis.
    static let lineAlignment: CGFloat = 0.866
    static let lineLengthSwings: CGFloat = 1.5

    // MARK: Decision

    /// What rules 1–3 measured of a stroke that has a scribble's shape and speed.
    struct Shape {
        fileprivate let path: [Sample]
        fileprivate let axis: CGPoint
        fileprivate let advanceAxis: CGPoint
        fileprivate let u: [CGFloat]
        fileprivate let v: [CGFloat]
        fileprivate let extremes: [Int]
        fileprivate let amplitude: CGFloat
        fileprivate let advance: CGFloat
        fileprivate let width: CGFloat
        fileprivate let pointsPerUnit: CGFloat
        fileprivate let tuning: Tuning
        /// The scribble's box (drawing coordinates, widened by half a line) and how far around it ink can matter:
        /// only strokes whose bounds meet `box` widened by `reach` need to be handed to `verdict(for:ink:)`.
        let box: CGRect
        let reach: CGFloat
    }

    /// Before anything of the drawing is read: whether a stroke whose start and end were reported `elapsed` seconds
    /// apart can have lasted long enough (most strokes, letters, end here).
    static func mayBeScribble(elapsed: Double, tuning: Tuning = .normal) -> Bool {
        elapsed.isFinite && elapsed >= tuning.minimumDuration - reportSlack
    }

    /// The finished stroke alone, before its shape is looked at: enough points, its own duration in range.
    static func mayBeScribble(points: Int, duration: Double, tuning: Tuning = .normal) -> Bool {
        points >= minimumPoints && duration.isFinite && duration >= tuning.minimumDuration && duration <= maximumDuration
    }

    /// Both stages at once.
    static func evaluate(scribble raw: [Sample], width: CGFloat, pointsPerUnit: CGFloat, ink: [Ink],
                         tuning: Tuning = .normal) -> Verdict {
        switch shape(of: raw, width: width, pointsPerUnit: pointsPerUnit, tuning: tuning) {
        case let .success(shape): return verdict(for: shape, ink: ink)
        case let .failure(verdict): return verdict
        }
    }

    /// Rules 1–3, from the stroke alone (cheap): the shape of a scribble, or why it is none.
    static func shape(of raw: [Sample], width rawWidth: CGFloat, pointsPerUnit: CGFloat,
                      tuning: Tuning = .normal) -> Result<Shape, Verdict> {
        guard pointsPerUnit.isFinite, pointsPerUnit > 0 else { return .failure(.notScribble("zoom")) }
        guard raw.count >= minimumPoints, raw.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.t.isFinite }) else {
            return .failure(.notScribble("points"))
        }
        let width = rawWidth.isFinite && rawWidth > 0 ? rawWidth : 1
        let duration = raw[raw.count - 1].t - raw[0].t
        guard duration > 0 else { return .failure(.notScribble("time")) }
        guard duration <= maximumDuration else { return .failure(.notScribble("duration")) }
        let path = resample(raw)
        guard path.count >= 8 else { return .failure(.notScribble("length")) }

        // 1. Swings along the principal axis with the most reversals.
        let axes = principalAxes(path)
        let minimumSwing = max(tuning.minimumSwingPoints / pointsPerUnit, minimumSwingWidths * width)
        var best: (axis: CGPoint, u: [CGFloat], extremes: [Int])?
        for axis in [axes.major, axes.minor] {
            let u = path.map { $0.x * axis.x + $0.y * axis.y }
            let extent = percentile(u, 0.98) - percentile(u, 0.02)
            let extremes = turns(u, threshold: max(swingShareOfExtent * extent, minimumSwing))
            if best == nil || extremes.count > best!.extremes.count { best = (axis, u, extremes) }
        }
        guard let swing = best, swing.extremes.count - 2 >= tuning.minimumReversals else {
            return .failure(.notScribble("reversals"))
        }
        let advanceAxis = CGPoint(x: -swing.axis.y, y: swing.axis.x)
        let u = swing.u
        let v = path.map { $0.x * advanceAxis.x + $0.y * advanceAxis.y }
        let extremes = swing.extremes
        let halfSwings = extremes.count - 1
        let amplitude = median((0..<halfSwings).map { abs(u[extremes[$0 + 1]] - u[extremes[$0]]) })
        guard amplitude > 0 else { return .failure(.notScribble("reversals")) }

        // 2. Retracing.
        let advance = (percentile(v, 0.98) - percentile(v, 0.02)) / CGFloat(halfSwings)
        guard advance <= maximumAdvanceRatio * amplitude else { return .failure(.notScribble("advance")) }

        // 3. Speed.
        let swingTime = path[extremes[halfSwings]].t - path[extremes[0]].t
        guard swingTime > 0, Double(halfSwings) / swingTime >= tuning.minimumSwingRate else { return .failure(.notScribble("slow")) }

        var box = CGRect.null
        for p in path { box = box.union(CGRect(x: p.x, y: p.y, width: 0, height: 0)) }
        return .success(Shape(path: path, axis: swing.axis, advanceAxis: advanceAxis, u: u, v: v, extremes: extremes,
                              amplitude: amplitude, advance: advance, width: width, pointsPerUnit: pointsPerUnit, tuning: tuning,
                              box: box.insetBy(dx: -width / 2, dy: -width / 2),
                              reach: max(nearWidths * width, nearPoints / pointsPerUnit)))
    }

    /// Rules 4–5: which of the strokes `ink` (those around the scribble) go with it.
    static func verdict(for shape: Shape, ink: [Ink]) -> Verdict {
        let (path, u, v, extremes, amplitude, advance, width) = (shape.path, shape.u, shape.v, shape.extremes, shape.amplitude,
                                                                shape.advance, shape.width)
        let halfSwings = extremes.count - 1
        let box = shape.box, reach = shape.reach

        // 4. Over ink: near ink along the scribble's core (its turns and its first and last swings left out).
        let rim = max(min(rimShare * amplitude, rimPoints / shape.pointsPerUnit), rimWidths * width)
        let nearBox = box.insetBy(dx: -reach, dy: -reach)
        // Only strokes near the scribble are looked at (the reader hands over those whose bounds meet it anyway).
        let inkPaths = ink.map { stroke -> [CGPoint] in
            guard stroke.bounds.isNull || stroke.bounds.intersects(nearBox),
                  stroke.points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return [] }
            return stroke.points
        }
        var grid = PointGrid(cell: reach)
        for points in inkPaths {
            for p in densified(points, step: reach / 2) where nearBox.contains(p) { grid.insert(p) }
        }
        guard !grid.isEmpty else { return .keep("no ink") }
        let band = max(advance, width)
        let (vLow, vHigh) = (percentile(v, 0.02) + band, percentile(v, 0.98) - band)
        var core = 0, near = 0
        for swing in 0..<halfSwings {
            let range = extremes[swing]..<extremes[swing + 1]
            let low = min(u[extremes[swing]], u[extremes[swing + 1]]) + rim
            let high = max(u[extremes[swing]], u[extremes[swing + 1]]) - rim
            for k in range where u[k] >= low && u[k] <= high && v[k] >= vLow && v[k] <= vHigh {
                core += 1
                if grid.hasPoint(near: CGPoint(x: path[k].x, y: path[k].y), within: reach) { near += 1 }
            }
        }
        let tuning = shape.tuning
        guard core > 0, CGFloat(near) >= tuning.minimumNearShare * CGFloat(core) else { return .keep("not over ink") }

        // 5. What goes.
        let edge = tuning.edgeWidths > 0 ? max(tuning.edgeWidths * width, tuning.edgePoints / shape.pointsPerUnit) : 0
        let cover = Cover(u: u, v: v, extremes: extremes, amplitude: amplitude, rim: rim,
                          gap: max(tuning.gapAdvances * advance, gapWidths * width), tolerance: max(width, 0.5), edge: edge)
        let axis = shape.axis, advanceAxis = shape.advanceAxis
        let boxArea = box.width * box.height
        var erased: [Int] = []
        for (index, stroke) in ink.enumerated() {
            let points = inkPaths[index]
            guard !points.isEmpty else { continue }
            let bounds = stroke.bounds.isNull ? boundsOf(points) : stroke.bounds
            let overlap = bounds.intersection(box)
            if !overlap.isNull, boxArea > 0, overlap.width * overlap.height >= enclosingShare * boxArea { continue }
            let length = pathLength(points)
            let even = length > 0 ? densified(points, step: max(length / 300, 0.5), evenly: true) : [points[0]]
            if length >= lineLengthSwings * amplitude, let first = even.first, let last = even.last {
                let chord = hypot(last.x - first.x, last.y - first.y)
                let along = abs((last.x - first.x) * advanceAxis.x + (last.y - first.y) * advanceAxis.y)
                if chord >= lineStraightness * length, along >= lineAlignment * chord { continue }
            }
            let covered = even.filter { p in
                cover.covers(u: p.x * axis.x + p.y * axis.y, v: p.x * advanceAxis.x + p.y * advanceAxis.y)
            }.count
            if CGFloat(covered) >= tuning.minimumCoveredShare * CGFloat(even.count) { erased.append(index) }
        }
        return erased.isEmpty ? .keep("nothing covered") : .erase(erased)
    }

    // MARK: Coverage

    /// Answers whether a point (in swing coordinates) lies under the scribble (rule 5).
    private struct Cover {
        let u: [CGFloat]
        let v: [CGFloat]
        let rim: CGFloat
        let gap: CGFloat
        let tolerance: CGFloat
        /// Beyond the outermost swing, a point this close to it still counts (0: only between swings).
        let edge: CGFloat
        /// u-range of each half-swing.
        private var ranges: [(low: CGFloat, high: CGFloat)] = []
        /// Segments (start index, half-swing) by u-bin.
        private var bins: [[(segment: Int, swing: Int)]] = []
        private var low: CGFloat = 0
        private var binWidth: CGFloat = 1

        init(u: [CGFloat], v: [CGFloat], extremes: [Int], amplitude: CGFloat, rim: CGFloat, gap: CGFloat,
             tolerance: CGFloat, edge: CGFloat) {
            self.u = u
            self.v = v
            self.rim = rim
            self.gap = gap
            self.tolerance = tolerance
            self.edge = edge
            let first = extremes[0], last = extremes[extremes.count - 1]
            low = u[first...last].min() ?? 0
            let high = u[first...last].max() ?? 0
            binWidth = max(amplitude / 40, (high - low) / 2000, 0.25)
            bins = Array(repeating: [], count: Int(saturating: (high - low) / binWidth) + 1)
            for swing in 0..<(extremes.count - 1) {
                let range = extremes[swing]...extremes[swing + 1]
                ranges.append((u[range].min() ?? 0, u[range].max() ?? 0))
                for segment in extremes[swing]..<extremes[swing + 1] {
                    let a = bin(min(u[segment], u[segment + 1])), b = bin(max(u[segment], u[segment + 1]))
                    for index in a...b { bins[index].append((segment, swing)) }
                }
            }
        }

        private func bin(_ value: CGFloat) -> Int {
            min(max(Int(saturating: (value - low) / binWidth), 0), bins.count - 1)
        }

        func covers(u q: CGFloat, v w: CGFloat) -> Bool {
            guard q.isFinite, w.isFinite, q >= low, !bins.isEmpty, Int(saturating: (q - low) / binWidth) < bins.count else { return false }
            var before = false, after = false
            var nearest = CGFloat.infinity
            for (segment, swing) in bins[bin(q)] {
                let range = ranges[swing]
                guard range.low <= q - rim, range.high >= q + rim else { continue }
                let u0 = u[segment], u1 = u[segment + 1]
                guard (u0 - q) * (u1 - q) <= 0 else { continue }
                let f = u1 == u0 ? 0.5 : (q - u0) / (u1 - u0)
                let crossing = v[segment] + f * (v[segment + 1] - v[segment])
                if crossing <= w + tolerance { before = true }
                if crossing >= w - tolerance { after = true }
                nearest = min(nearest, abs(crossing - w))
            }
            return before && after && nearest <= gap || nearest <= edge
        }
    }

    /// Points within `cell` of each other end up in the same or neighbouring cells.
    private struct PointGrid {
        let cell: CGFloat
        private var cells: [Int64: [CGPoint]] = [:]

        init(cell: CGFloat) { self.cell = max(cell, 0.01) }

        var isEmpty: Bool { cells.isEmpty }

        private func key(_ x: Int64, _ y: Int64) -> Int64 { (x << 32) ^ (y & 0xFFFF_FFFF) }

        private func index(_ value: CGFloat) -> Int64 {
            Int64(max(min((value / cell).rounded(.down), 1e9), -1e9))
        }

        mutating func insert(_ p: CGPoint) { cells[key(index(p.x), index(p.y)), default: []].append(p) }

        func hasPoint(near p: CGPoint, within distance: CGFloat) -> Bool {
            let x = index(p.x), y = index(p.y)
            for dx in -1...1 {
                for dy in -1...1 {
                    guard let points = cells[key(x + Int64(dx), y + Int64(dy))] else { continue }
                    if points.contains(where: { hypot($0.x - p.x, $0.y - p.y) <= distance }) { return true }
                }
            }
            return false
        }
    }

    // MARK: Geometry

    /// The path at even steps along its length (at most about 1500 points), times interpolated.
    static func resample(_ samples: [Sample]) -> [Sample] {
        var length: CGFloat = 0
        for i in 1..<samples.count { length += hypot(samples[i].x - samples[i - 1].x, samples[i].y - samples[i - 1].y) }
        guard length > 0, length.isFinite else { return [] }
        let step = max(length / 1500, 0.25)
        var result = [samples[0]]
        var carried: CGFloat = 0
        for i in 1..<samples.count {
            let a = samples[i - 1], b = samples[i]
            let segment = hypot(b.x - a.x, b.y - a.y)
            guard segment > 0 else { continue }
            var position = step - carried
            while position <= segment {
                let f = position / segment
                result.append(Sample(x: a.x + f * (b.x - a.x), y: a.y + f * (b.y - a.y), t: a.t + Double(f) * (b.t - a.t)))
                position += step
            }
            carried = segment - (position - step)
        }
        if let last = samples.last, let end = result.last, end != last { result.append(last) }
        return result
    }

    /// Indices of the turning points of `values` (first and last included): a turn counts once the values have
    /// gone back from it by `threshold`.
    static func turns(_ values: [CGFloat], threshold: CGFloat) -> [Int] {
        guard values.count >= 2, threshold > 0 else { return [] }
        var result: [Int] = []
        var direction = 0
        var low = 0, high = 0
        for i in 1..<values.count {
            let value = values[i]
            switch direction {
            case 0:
                if value < values[low] { low = i }
                if value > values[high] { high = i }
                if value - values[low] >= threshold {
                    result.append(low)
                    direction = 1
                    high = i
                } else if values[high] - value >= threshold {
                    result.append(high)
                    direction = -1
                    low = i
                }
            case 1:
                if value >= values[high] {
                    high = i
                } else if values[high] - value >= threshold {
                    result.append(high)
                    direction = -1
                    low = i
                }
            default:
                if value <= values[low] {
                    low = i
                } else if value - values[low] >= threshold {
                    result.append(low)
                    direction = 1
                    high = i
                }
            }
        }
        if direction == 1 { result.append(high) } else if direction == -1 { result.append(low) }
        return result
    }

    private static func principalAxes(_ path: [Sample]) -> (major: CGPoint, minor: CGPoint) {
        let n = CGFloat(path.count)
        let mx = path.reduce(0) { $0 + $1.x } / n, my = path.reduce(0) { $0 + $1.y } / n
        var xx: CGFloat = 0, yy: CGFloat = 0, xy: CGFloat = 0
        for p in path {
            xx += (p.x - mx) * (p.x - mx)
            yy += (p.y - my) * (p.y - my)
            xy += (p.x - mx) * (p.y - my)
        }
        let angle = 0.5 * atan2(2 * xy, xx - yy)
        let major = CGPoint(x: cos(angle), y: sin(angle))
        return (major, CGPoint(x: -major.y, y: major.x))
    }

    /// The polyline with no step longer than `step`; `evenly`: at even steps along it instead (ends included).
    static func densified(_ points: [CGPoint], step: CGFloat, evenly: Bool = false) -> [CGPoint] {
        guard points.count > 1, step > 0 else { return points }
        var result = [points[0]]
        var carried: CGFloat = 0
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            let segment = hypot(b.x - a.x, b.y - a.y)
            guard segment > 0, segment.isFinite else { continue }
            if evenly {
                var position = step - carried
                while position <= segment {
                    let f = position / segment
                    result.append(CGPoint(x: a.x + f * (b.x - a.x), y: a.y + f * (b.y - a.y)))
                    position += step
                }
                carried = segment - (position - step)
            } else {
                let pieces = min(Int(saturating: (segment / step).rounded(.up)), 10_000)
                for k in 1...max(pieces, 1) {
                    let f = CGFloat(k) / CGFloat(max(pieces, 1))
                    result.append(CGPoint(x: a.x + f * (b.x - a.x), y: a.y + f * (b.y - a.y)))
                }
            }
        }
        if evenly, let last = points.last, result.last != last { result.append(last) }
        return result
    }

    private static func pathLength(_ points: [CGPoint]) -> CGFloat {
        guard points.count > 1 else { return 0 }
        var length: CGFloat = 0
        for i in 1..<points.count { length += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y) }
        return length
    }

    private static func boundsOf(_ points: [CGPoint]) -> CGRect {
        points.reduce(CGRect.null) { $0.union(CGRect(x: $1.x, y: $1.y, width: 0, height: 0)) }
    }

    private static func percentile(_ values: [CGFloat], _ fraction: CGFloat) -> CGFloat {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[min(max(Int((CGFloat(sorted.count - 1) * fraction).rounded()), 0), sorted.count - 1)]
    }

    private static func median(_ values: [CGFloat]) -> CGFloat { percentile(values, 0.5) }
}

//  The reader's own undo steps for ink (Reader.swift, eraseScribble) as differences: which strokes go out of the
//  drawing or come back, and where; never a copy of the whole drawing. Generic over the stroke, so it is checked off
//  the device. Putting back never takes anything out, taking out only takes the very strokes the step names: a step
//  applied to a drawing that changed meanwhile can do too little, never wipe anything else.

enum InkDiff {
    /// Takes `wanted` out of `items`, each looked for at its index first, else anywhere (from the end), compared with
    /// `same`. Nil if one is missing (then nothing goes). The rest, and what went with its positions in `items`
    /// (ascending).
    static func remove<T>(_ wanted: [T], at indices: [Int], from items: [T], same: (T, T) -> Bool)
        -> (rest: [T], removed: [T], indices: [Int])? {
        guard wanted.count == indices.count, !wanted.isEmpty else { return nil }
        var taken = Set<Int>()
        for (k, element) in wanted.enumerated() {
            let hint = indices[k]
            if hint >= 0, hint < items.count, !taken.contains(hint), same(items[hint], element) {
                taken.insert(hint)
                continue
            }
            guard let found = items.indices.reversed().first(where: { !taken.contains($0) && same(items[$0], element) })
            else { return nil }
            taken.insert(found)
        }
        let positions = taken.sorted()
        var rest: [T] = []
        rest.reserveCapacity(items.count - positions.count)
        for (index, item) in items.enumerated() where !taken.contains(index) { rest.append(item) }
        return (rest, positions.map { items[$0] }, positions)
    }

    /// Puts `elements` back at `indices` (positions in the result, as `remove` returned them); a position beyond the
    /// end puts it at the end. The result, and the elements with the positions they got (ascending).
    static func insert<T>(_ elements: [T], at indices: [Int], into items: [T]) -> (result: [T], inserted: [T], indices: [Int]) {
        let pairs = zip(elements, indices).enumerated().sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }
        var result = items
        var inserted: [T] = [], used: [Int] = []
        for (_, (element, index)) in pairs {
            let at = min(max(index, 0), result.count)
            result.insert(element, at: at)
            inserted.append(element)
            used.append(at)
        }
        return (result, inserted, used)
    }

    /// What `current` holds after `base`, if `base` is its beginning unchanged (by `same`); nil if anything of `base`
    /// went, moved or changed.
    static func appended<T>(to base: [T], in current: [T], same: (T, T) -> Bool) -> [T]? {
        guard current.count >= base.count else { return nil }
        for index in base.indices where !same(base[index], current[index]) { return nil }
        return Array(current[base.count...])
    }
}

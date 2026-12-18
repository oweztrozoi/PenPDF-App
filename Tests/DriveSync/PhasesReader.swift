import Foundation

// MARK: Scribble to erase

/// Deterministic noise for sloppy strokes.
private struct Noise {
    var state: UInt64
    mutating func next() -> CGFloat {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat(Double(state >> 11) / Double(1 << 53)) * 2 - 1
    }
}

/// Ink as the reader hands it over: points and bounds widened by the line width.
private func ink(_ points: [CGPoint], width: CGFloat = 3) -> ScribbleErase.Ink {
    let box = points.reduce(CGRect.null) { $0.union(CGRect(x: $1.x, y: $1.y, width: 0, height: 0)) }
    return ScribbleErase.Ink(points: points, bounds: box.insetBy(dx: -width / 2, dy: -width / 2))
}

private func line(_ a: CGPoint, _ b: CGPoint, steps: Int = 20) -> [CGPoint] {
    (0...steps).map { k in
        let f = CGFloat(k) / CGFloat(steps)
        return CGPoint(x: a.x + f * (b.x - a.x), y: a.y + f * (b.y - a.y))
    }
}

/// Printed handwriting: one stroke per letter (loops, stems with ascenders, arches), x-height `h`, top of the
/// x-height at `y`.
private func word(x: CGFloat, y: CGFloat, letters: Int, h: CGFloat = 20, seed: UInt64 = 1) -> [ScribbleErase.Ink] {
    var noise = Noise(state: seed)
    var strokes: [ScribbleErase.Ink] = []
    var left = x
    for k in 0..<letters {
        let w = h * 0.7
        var points: [CGPoint] = []
        switch k % 4 {
        case 0: // o
            points = (0...24).map { i in
                let a = CGFloat(i) / 24 * 2 * .pi
                return CGPoint(x: left + w / 2 + w / 2 * cos(a), y: y + h / 2 + h / 2 * sin(a))
            }
        case 1: // l, with an ascender
            points = line(CGPoint(x: left + w / 2, y: y - 0.7 * h), CGPoint(x: left + w / 2, y: y + h), steps: 16)
                + [CGPoint(x: left + w * 0.8, y: y + h * 0.9)]
        case 2: // n
            points = line(CGPoint(x: left, y: y + h), CGPoint(x: left, y: y), steps: 8)
                + (1...12).map { i in
                    let a = CGFloat(i) / 12 * .pi
                    return CGPoint(x: left + w / 2 - w / 2 * cos(a), y: y + h * 0.35 - h * 0.35 * sin(a))
                }
                + line(CGPoint(x: left + w, y: y + h * 0.35), CGPoint(x: left + w, y: y + h), steps: 6)
        default: // e
            points = (0...22).map { i in
                let a = CGFloat(i) / 22 * 1.7 * .pi
                return CGPoint(x: left + w / 2 + w / 2 * cos(a), y: y + h / 2 - h / 2 * sin(a))
            }
        }
        strokes.append(ink(points.map { CGPoint(x: $0.x + noise.next() * 0.6, y: $0.y + noise.next() * 0.6) }))
        left += w + h * 0.2
    }
    return strokes
}

private func width(ofWord letters: Int, h: CGFloat = 20) -> CGFloat {
    CGFloat(letters) * h * 0.9 - h * 0.2
}

/// A back-and-forth scribble: `halfSwings` swings of `amplitude` along `angle` (radians from the x axis) around
/// `center`, drifting along the perpendicular as `drift(f)` (f: 0…1 of the stroke), `rate` half-swings per
/// second, sampled at 120 Hz like the Pencil, with `jitter`.
private func scribble(center: CGPoint, angle: CGFloat = 0, amplitude: CGFloat, halfSwings: Int, rate: Double = 8,
                      jitter: CGFloat = 0.5, amplitudeWobble: CGFloat = 0, seed: UInt64 = 7,
                      drift: (CGFloat) -> CGFloat) -> [ScribbleErase.Sample] {
    var noise = Noise(state: seed)
    let duration = Double(halfSwings) / rate
    let count = max(Int(duration * 120), 2)
    let c = cos(angle), s = sin(angle)
    return (0...count).map { i in
        let f = CGFloat(i) / CGFloat(count)
        let phase = f * CGFloat(halfSwings) * .pi
        let a = amplitude * (1 + amplitudeWobble * sin(phase * 0.37 + 1))
        let u = a / 2 * cos(phase) + noise.next() * jitter
        let v = drift(f) + noise.next() * jitter
        return ScribbleErase.Sample(x: center.x + u * c - v * s, y: center.y + u * s + v * c, t: Double(f) * duration)
    }
}

/// Loops round and round (a circular scribble, or circling something), drifting by `drift(f)` along x.
private func loops(center: CGPoint, radius: CGFloat, turns: Double, rate: Double = 4, jitter: CGFloat = 0.5,
                   radiusWobble: CGFloat = 0, seed: UInt64 = 11, drift: (CGFloat) -> CGFloat = { _ in 0 }) -> [ScribbleErase.Sample] {
    var noise = Noise(state: seed)
    let duration = turns / rate
    let count = max(Int(duration * 120), 2)
    return (0...count).map { i in
        let f = CGFloat(i) / CGFloat(count)
        let a = f * CGFloat(turns) * 2 * .pi
        let r = radius * (1 + radiusWobble * sin(a * 0.43))
        return ScribbleErase.Sample(x: center.x + drift(f) + r * cos(a) + noise.next() * jitter,
                                    y: center.y + r * 0.8 * sin(a) + noise.next() * jitter, t: Double(f) * duration)
    }
}

/// Straight pieces through `corners`, drawn at `speed` units per second, sampled at 120 Hz.
private func polyline(_ corners: [CGPoint], speed: Double, jitter: CGFloat = 0.3, seed: UInt64 = 3) -> [ScribbleErase.Sample] {
    var noise = Noise(state: seed)
    var samples: [ScribbleErase.Sample] = []
    var t = 0.0
    for k in 1..<corners.count {
        let a = corners[k - 1], b = corners[k]
        let length = Double(hypot(b.x - a.x, b.y - a.y))
        let steps = max(Int(length / speed * 120), 1)
        for i in (k == 1 ? 0 : 1)...steps {
            let f = CGFloat(i) / CGFloat(steps)
            samples.append(.init(x: a.x + f * (b.x - a.x) + noise.next() * jitter, y: a.y + f * (b.y - a.y) + noise.next() * jitter,
                                 t: t + Double(f) * length / speed))
        }
        t += length / speed
    }
    return samples
}

/// A drawn zigzag (spring, resistor): `peaks` turns of `amplitude` (across) advancing `pitch` per half-swing along x
/// from `start`, with straight leads of `lead` at both ends.
private func zigzag(start: CGPoint, amplitude: CGFloat, pitch: CGFloat, peaks: Int, lead: CGFloat = 0,
                    speed: Double) -> [ScribbleErase.Sample] {
    var corners = [start]
    var x = start.x + lead
    corners.append(CGPoint(x: x, y: start.y))
    for k in 0..<peaks {
        x += k == 0 ? pitch / 2 : pitch
        corners.append(CGPoint(x: x, y: start.y + (k % 2 == 0 ? -amplitude / 2 : amplitude / 2)))
    }
    x += pitch / 2
    corners.append(CGPoint(x: x, y: start.y))
    corners.append(CGPoint(x: x + lead, y: start.y))
    return polyline(corners, speed: speed)
}

/// Cursive arches ("mmm", "nnn") or valleys ("www", "uuu"): `humps` humps of width `w` and height `h`, written at
/// `rate` humps per second; stems retraced as in handwriting.
private func cursive(x: CGFloat, y: CGFloat, humps: Int, w: CGFloat, h: CGFloat, valleys: Bool, rate: Double) -> [ScribbleErase.Sample] {
    var corners: [CGPoint] = [CGPoint(x: x, y: y + h)]
    var left = x
    for _ in 0..<humps {
        if valleys {
            corners += [CGPoint(x: left + w * 0.25, y: y), CGPoint(x: left + w * 0.5, y: y + h), CGPoint(x: left + w * 0.75, y: y),
                        CGPoint(x: left + w, y: y + h)]
        } else {
            corners += [CGPoint(x: left, y: y), CGPoint(x: left + w * 0.5, y: y - h * 0.1), CGPoint(x: left + w, y: y),
                        CGPoint(x: left + w, y: y + h)]
        }
        left += w
    }
    let length = zip(corners, corners.dropFirst()).reduce(0.0) { $0 + Double(hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y)) }
    return polyline(corners, speed: length / (Double(humps) / rate))
}

private func indices(_ range: Range<Int>) -> [Int] { Array(range) }

@MainActor
func phaseScribble() async throws {
    typealias S = ScribbleErase
#if !QUICK
    // The setting: on unless switched off, synced as settings.scribble_erase.
    check(ConfigValues().scribbleErase && ConfigLogic.values(from: [:]).scribbleErase, "on unless switched off")
    var off = ConfigValues()
    off.scribbleErase = false
    let reread = ConfigLogic.parse(ConfigLogic.encode(ConfigLogic.compose(raw: [:], values: off, updatedAt: Date(), appVersion: "test")) ?? Data()) ?? [:]
    check((reread["settings"] as? [String: Any])?["scribble_erase"] as? Bool == false && !ConfigLogic.values(from: reread).scribbleErase,
          "written as settings.scribble_erase and read back")
    check(ConfigLogic.values(from: ConfigLogic.parse(Data(#"{"settings":{"scribble_erase":0}}"#.utf8)) ?? [:]).scribbleErase,
          "only a real boolean counts")
    let store = ConfigStore(library: library)
    check(defaults.object(forKey: ConfigStore.Key.scribbleErase) as? Bool == true, "on in a new installation")
    defaults.set(false, forKey: ConfigStore.Key.scribbleErase)
    store.collect()
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PenPDF")
    let local = (try? Data(contentsOf: support.appendingPathComponent(ConfigLogic.fileName))).flatMap { ConfigLogic.parse($0) }
    check((local?["settings"] as? [String: Any])?["scribble_erase"] as? Bool == false, "switched off: mirrored into penpdf-config.json")
#endif
    let zoom: CGFloat = 0.8
    let pen: CGFloat = 3
    let five = word(x: 100, y: 200, letters: 5)
    let fiveWidth = width(ofWord: 5)
    let mid = CGPoint(x: 100 + fiveWidth / 2, y: 210)
    let horizontal = scribble(center: mid, amplitude: fiveWidth + 24, halfSwings: 10) { -22 + 44 * $0 }
    let vertical = scribble(center: mid, angle: .pi / 2, amplitude: 50, halfSwings: 22, rate: 10) { -(fiveWidth / 2 + 6) + (fiveWidth + 12) * $0 }
    let diagonal = scribble(center: mid, angle: .pi / 7, amplitude: fiveWidth + 30, halfSwings: 12) { -28 + 56 * $0 }
    let upAndDown = scribble(center: mid, amplitude: fiveWidth + 24, halfSwings: 14, rate: 9) { f in -22 + 44 * (f < 0.5 ? 2 * f : 2 - 2 * f) }
    for (level, tuning) in [("zurückhaltend", S.Tuning.gentle), ("normal", S.Tuning.normal), ("aggressiv", S.Tuning.aggressive)] {
        func E(scribble: [S.Sample], width: CGFloat, pointsPerUnit: CGFloat, ink: [S.Ink]) -> S.Verdict {
            S.evaluate(scribble: scribble, width: width, pointsPerUnit: pointsPerUnit, ink: ink, tuning: tuning)
        }
        func c(_ ok: Bool, _ what: String) { check(ok, "[\(level)] " + what) }

        // Real scribbles over ink: the right strokes go.
        c(E(scribble: horizontal, width: pen, pointsPerUnit: zoom, ink: five) == .erase(indices(0..<5)),
              "a horizontal scribble over a word erases all its letters: \(E(scribble: horizontal, width: pen, pointsPerUnit: zoom, ink: five))")
        c(E(scribble: vertical, width: pen, pointsPerUnit: zoom, ink: five) == .erase(indices(0..<5)),
              "a dense up-and-down scribble along the word too: \(E(scribble: vertical, width: pen, pointsPerUnit: zoom, ink: five))")
        c(E(scribble: diagonal, width: pen, pointsPerUnit: zoom, ink: five) == .erase(indices(0..<5)),
              "a slanted scribble: \(E(scribble: diagonal, width: pen, pointsPerUnit: zoom, ink: five))")
        c(E(scribble: upAndDown, width: pen, pointsPerUnit: zoom, ink: five) == .erase(indices(0..<5)),
              "down over the word and back up: \(E(scribble: upAndDown, width: pen, pointsPerUnit: zoom, ink: five))")
        let sloppy = scribble(center: CGPoint(x: mid.x + 3, y: mid.y - 2), angle: 0.12, amplitude: fiveWidth + 26, halfSwings: 11,
                              rate: 7, jitter: 2.5, amplitudeWobble: 0.12, seed: 99) { f in -24 + 48 * f + 4 * sin(f * 9) }
        let sloppyErased = E(scribble: sloppy, width: pen, pointsPerUnit: zoom, ink: five).erased
        c(sloppyErased.count >= 4 && sloppyErased.allSatisfy { $0 < 5 }, "a sloppy scribble takes (nearly) the whole word: \(sloppyErased)")
        let round = loops(center: CGPoint(x: 100 + 14, y: 210), radius: 22, turns: 5, rate: 5, jitter: 1, radiusWobble: 0.3) { f in -8 + 16 * f }
        let rolling = loops(center: CGPoint(x: mid.x, y: 210), radius: 20, turns: 7, rate: 6, jitter: 1.5, radiusWobble: 0.1) { f in
            -(fiveWidth / 2 - 6) + (fiveWidth - 12) * f
        }
        c(E(scribble: rolling, width: pen, pointsPerUnit: zoom, ink: five) == .erase(indices(0..<5)),
              "loops rolling along a word: \(E(scribble: rolling, width: pen, pointsPerUnit: zoom, ink: five))")
        let two = word(x: 100, y: 200, letters: 2)
        c(E(scribble: round, width: pen, pointsPerUnit: zoom, ink: two) == .erase([0, 1]),
              "round and round over a short word (radius varying): \(E(scribble: round, width: pen, pointsPerUnit: zoom, ink: two))")
        let digit = [ink(line(CGPoint(x: 300, y: 300), CGPoint(x: 300, y: 330)) + [CGPoint(x: 295, y: 305)])]
        let overDigit = scribble(center: CGPoint(x: 300, y: 315), amplitude: 32, halfSwings: 12, rate: 11) { -19 + 38 * $0 }
        c(E(scribble: overDigit, width: pen, pointsPerUnit: zoom, ink: digit) == .erase([0]),
              "a small scribble over one digit: \(E(scribble: overDigit, width: pen, pointsPerUnit: zoom, ink: digit))")
        var paragraph: [S.Ink] = []
        for row in 0..<3 { paragraph += word(x: 100, y: 400 + CGFloat(row) * 40, letters: 12, seed: UInt64(row + 3)) }
        let paragraphWidth = width(ofWord: 12)
        let overParagraph = scribble(center: CGPoint(x: 100 + paragraphWidth / 2, y: 450), amplitude: paragraphWidth + 30,
                                     halfSwings: 24, rate: 5, jitter: 2) { -66 + 132 * $0 }
        c(E(scribble: overParagraph, width: pen, pointsPerUnit: zoom, ink: paragraph) == .erase(indices(0..<36)),
              "a large scribble over a paragraph: \(E(scribble: overParagraph, width: pen, pointsPerUnit: zoom, ink: paragraph))")
        let cursiveWord = [ink(cursive(x: 100, y: 200, humps: 5, w: 14, h: 20, valleys: false, rate: 3).map { CGPoint(x: $0.x, y: $0.y) })]
        let overCursive = scribble(center: CGPoint(x: 135, y: 210), amplitude: 90, halfSwings: 10) { -20 + 40 * $0 }
        c(E(scribble: overCursive, width: pen, pointsPerUnit: zoom, ink: cursiveWord) == .erase([0]),
              "a word written in one stroke: \(E(scribble: overCursive, width: pen, pointsPerUnit: zoom, ink: cursiveWord))")
        // Zoomed in, the same hand motion covers less of the sheet.
        let zoomedWord = word(x: 100, y: 200, letters: 3, h: 8)
        let overZoomed = scribble(center: CGPoint(x: 100 + width(ofWord: 3, h: 8) / 2, y: 204), amplitude: width(ofWord: 3, h: 8) + 8,
                                  halfSwings: 10, jitter: 0.3) { -9 + 18 * $0 }
        c(E(scribble: overZoomed, width: 1.2, pointsPerUnit: 3, ink: zoomedWord) == .erase([0, 1, 2]),
              "zoomed in: \(E(scribble: overZoomed, width: 1.2, pointsPerUnit: 3, ink: zoomedWord))")

        // Only what is under it.
        let pair = word(x: 100, y: 200, letters: 5) + word(x: 100 + fiveWidth + 25, y: 200, letters: 4, seed: 5)
        c(E(scribble: horizontal, width: pen, pointsPerUnit: zoom, ink: pair) == .erase(indices(0..<5)),
              "of two words only the covered one: \(E(scribble: horizontal, width: pen, pointsPerUnit: zoom, ink: pair))")
        let crossed = five + [ink(line(CGPoint(x: 40, y: 212), CGPoint(x: 420, y: 214), steps: 60)),
                              ink(line(CGPoint(x: 150, y: 120), CGPoint(x: 152, y: 330), steps: 60)),
                              ink(line(CGPoint(x: 60, y: 245), CGPoint(x: 400, y: 160), steps: 60) + [CGPoint(x: 390, y: 156), CGPoint(x: 400, y: 160), CGPoint(x: 392, y: 168)])]
        c(E(scribble: horizontal, width: pen, pointsPerUnit: zoom, ink: crossed) == .erase(indices(0..<5)),
              "a table line, a vertical line and a long arrow through the area stay: \(E(scribble: horizontal, width: pen, pointsPerUnit: zoom, ink: crossed))")
        let underlined = five + [ink(line(CGPoint(x: 98, y: 226), CGPoint(x: 100 + fiveWidth, y: 227), steps: 30))]
        c(E(scribble: horizontal, width: pen, pointsPerUnit: zoom, ink: underlined) == .erase(indices(0..<6)),
              "an underline as long as the word goes with it: \(E(scribble: horizontal, width: pen, pointsPerUnit: zoom, ink: underlined))")
        let elsewhere = five + word(x: 100, y: 1600, letters: 5, seed: 9) + word(x: 100, y: 262, letters: 5, seed: 4)
        c(E(scribble: horizontal, width: pen, pointsPerUnit: zoom, ink: elsewhere) == .erase(indices(0..<5)),
              "the line below and another sheet stay: \(E(scribble: horizontal, width: pen, pointsPerUnit: zoom, ink: elsewhere))")
        let boxed = five + [ink(line(CGPoint(x: 60, y: 160), CGPoint(x: 240, y: 160)) + line(CGPoint(x: 240, y: 160), CGPoint(x: 240, y: 260))
                                + line(CGPoint(x: 240, y: 260), CGPoint(x: 60, y: 260)) + line(CGPoint(x: 60, y: 260), CGPoint(x: 60, y: 160)))]
        c(E(scribble: horizontal, width: pen, pointsPerUnit: zoom, ink: boxed) == .erase(indices(0..<5)),
              "a frame around the word stays: \(E(scribble: horizontal, width: pen, pointsPerUnit: zoom, ink: boxed))")

        // Hatching a drawn rectangle: the outline stays, and the hatching with it.
        let rectangle = line(CGPoint(x: 300, y: 300), CGPoint(x: 420, y: 300)) + line(CGPoint(x: 420, y: 300), CGPoint(x: 420, y: 370))
            + line(CGPoint(x: 420, y: 370), CGPoint(x: 300, y: 370)) + line(CGPoint(x: 300, y: 370), CGPoint(x: 300, y: 300))
        let sides = [ink(line(CGPoint(x: 300, y: 300), CGPoint(x: 420, y: 300))), ink(line(CGPoint(x: 420, y: 300), CGPoint(x: 420, y: 370))),
                     ink(line(CGPoint(x: 420, y: 370), CGPoint(x: 300, y: 370))), ink(line(CGPoint(x: 300, y: 370), CGPoint(x: 300, y: 300)))]
        let hatch = scribble(center: CGPoint(x: 360, y: 335), amplitude: 122, halfSwings: 16, rate: 7, jitter: 1) { -33 + 66 * $0 }
        c(E(scribble: hatch, width: pen, pointsPerUnit: zoom, ink: [ink(rectangle)]).erased.isEmpty,
              "hatching inside a rectangle drawn in one stroke: \(E(scribble: hatch, width: pen, pointsPerUnit: zoom, ink: [ink(rectangle)]))")
        c(E(scribble: hatch, width: pen, pointsPerUnit: zoom, ink: sides).erased.isEmpty,
              "… and in four strokes: \(E(scribble: hatch, width: pen, pointsPerUnit: zoom, ink: sides))")
        let overshooting = scribble(center: CGPoint(x: 360, y: 335), amplitude: 140, halfSwings: 18, rate: 7, jitter: 2) { -40 + 80 * $0 }
        c(E(scribble: overshooting, width: pen, pointsPerUnit: zoom, ink: sides).erased.isEmpty,
              "… also hatched beyond the outline: \(E(scribble: overshooting, width: pen, pointsPerUnit: zoom, ink: sides))")
        let diagonalHatch = scribble(center: CGPoint(x: 360, y: 335), angle: .pi / 4, amplitude: 90, halfSwings: 16, rate: 6) { -40 + 80 * $0 }
        c(E(scribble: diagonalHatch, width: pen, pointsPerUnit: zoom, ink: [ink(rectangle)]).erased.isEmpty
              && E(scribble: diagonalHatch, width: pen, pointsPerUnit: zoom, ink: sides).erased.isEmpty,
              "… and slanted: \(E(scribble: diagonalHatch, width: pen, pointsPerUnit: zoom, ink: sides))")
        let label = word(x: 340, y: 325, letters: 2, h: 12, seed: 8)
        c(E(scribble: hatch, width: pen, pointsPerUnit: zoom, ink: [ink(rectangle)] + label).erased.isEmpty,
              "… with a small label inside: \(E(scribble: hatch, width: pen, pointsPerUnit: zoom, ink: [ink(rectangle)] + label))")
        let filled = word(x: 310, y: 315, letters: 5, seed: 12)
        let hatchFilled = E(scribble: hatch, width: pen, pointsPerUnit: zoom, ink: [ink(rectangle)] + filled)
        c(hatchFilled == .erase(indices(1..<6)), "hatching over a box full of writing takes the writing, the box stays: \(hatchFilled)")
        let node = (0...30).map { i -> CGPoint in
            let a = CGFloat(i) / 30 * 2 * .pi
            return CGPoint(x: 500 + 14 * cos(a), y: 500 + 14 * sin(a))
        }
        let fill = scribble(center: CGPoint(x: 500, y: 500), amplitude: 26, halfSwings: 12, rate: 12, jitter: 0.6) { -11 + 22 * $0 }
        c(E(scribble: fill, width: pen, pointsPerUnit: zoom, ink: [ink(node)]).erased.isEmpty,
              "filling a drawn circle: \(E(scribble: fill, width: pen, pointsPerUnit: zoom, ink: [ink(node)]))")

        // Nothing under it, or not a scribble.
        c(E(scribble: horizontal, width: pen, pointsPerUnit: zoom, ink: []) == .keep("no ink")
              && E(scribble: horizontal, width: pen, pointsPerUnit: zoom, ink: word(x: 100, y: 600, letters: 5)) == .keep("no ink"),
              "a scribble on empty paper stays as drawn")
        let emptyHatch = scribble(center: CGPoint(x: 600, y: 600), amplitude: 120, halfSwings: 20, rate: 6) { -40 + 80 * $0 }
        c(E(scribble: emptyHatch, width: pen, pointsPerUnit: zoom, ink: five).erased.isEmpty, "hatching an empty area")
        let slow = scribble(center: mid, amplitude: fiveWidth + 24, halfSwings: 10, rate: 1.5) { -22 + 44 * $0 }
        c(E(scribble: slow, width: pen, pointsPerUnit: zoom, ink: five) == .notScribble("slow"),
              "a slow, deliberate zigzag over a word: \(E(scribble: slow, width: pen, pointsPerUnit: zoom, ink: five))")
        let fewSwings = scribble(center: mid, amplitude: fiveWidth + 24, halfSwings: 5) { -22 + 44 * $0 }
        // Fewer swings: 2½ back-and-forths are no scribble only when gentle, 2 only up to normal.
        let fewVerdict = E(scribble: fewSwings, width: pen, pointsPerUnit: zoom, ink: five)
        c(tuning == .gentle ? fewVerdict == .notScribble("reversals") : fewVerdict == .erase(indices(0..<5)),
          "2½ back-and-forths: \(fewVerdict)")
        let fourSwings = scribble(center: mid, amplitude: fiveWidth + 24, halfSwings: 4, rate: 7) { -22 + 44 * $0 }
        let fourVerdict = E(scribble: fourSwings, width: pen, pointsPerUnit: zoom, ink: five)
        c(tuning == .aggressive ? fourVerdict == .erase(indices(0..<5)) : fourVerdict == .notScribble("reversals"),
          "2 back-and-forths: \(fourVerdict)")
        let threeSwings = scribble(center: mid, amplitude: fiveWidth + 24, halfSwings: 3, rate: 7) { -22 + 44 * $0 }
        c(E(scribble: threeSwings, width: pen, pointsPerUnit: zoom, ink: five) == .notScribble("reversals"),
          "1½ back-and-forths are never a scribble")
        if tuning != .gentle {
            // A quick, short scribble (under half a second) and one only over the x-height of the letters: the stems
            // reaching out of it go too.
            let quick = scribble(center: mid, amplitude: fiveWidth + 20, halfSwings: 6, rate: 13, jitter: 0.8) { -16 + 32 * $0 }
            c(E(scribble: quick, width: pen, pointsPerUnit: zoom, ink: five) == .erase(indices(0..<5)),
              "a quick scribble of half a second: \(E(scribble: quick, width: pen, pointsPerUnit: zoom, ink: five))")
            let low = scribble(center: CGPoint(x: mid.x, y: 212), amplitude: fiveWidth + 24, halfSwings: 10, rate: 8) { -8 + 16 * $0 }
            c(E(scribble: low, width: pen, pointsPerUnit: zoom, ink: five) == .erase(indices(0..<5)),
              "a flat scribble over the x-height takes the ascenders too: \(E(scribble: low, width: pen, pointsPerUnit: zoom, ink: five))")
            let slowish = scribble(center: mid, amplitude: fiveWidth + 24, halfSwings: 8, rate: 2.8) { -22 + 44 * $0 }
            c(E(scribble: slowish, width: pen, pointsPerUnit: zoom, ink: five) == .erase(indices(0..<5)),
              "a scribble at under 3 swings per second: \(E(scribble: slowish, width: pen, pointsPerUnit: zoom, ink: five))")
        }
        let circling = loops(center: mid, radius: fiveWidth / 2 + 14, turns: 3, rate: 3, jitter: 1)
        c(E(scribble: circling, width: pen, pointsPerUnit: zoom, ink: five).erased.isEmpty,
              "circling a word three times: \(E(scribble: circling, width: pen, pointsPerUnit: zoom, ink: five))")
        let tightCircling = loops(center: mid, radius: fiveWidth / 2 + 4, turns: 3, rate: 3, jitter: 1)
        c(E(scribble: tightCircling, width: pen, pointsPerUnit: zoom, ink: five).erased.isEmpty,
              "… tightly: \(E(scribble: tightCircling, width: pen, pointsPerUnit: zoom, ink: five))")

        // Handwriting and drawings with many turns.
        let following = word(x: 100, y: 200, letters: 4)
        for (name, stroke) in [("mmm", cursive(x: 180, y: 200, humps: 9, w: 9, h: 20, valleys: false, rate: 6)),
                               ("www", cursive(x: 180, y: 200, humps: 6, w: 16, h: 20, valleys: true, rate: 5)),
                               ("nnn", cursive(x: 180, y: 200, humps: 8, w: 12, h: 20, valleys: false, rate: 7))] {
            c(E(scribble: stroke, width: pen, pointsPerUnit: zoom, ink: following).erased.isEmpty,
                  "\(name) written after a word: \(E(scribble: stroke, width: pen, pointsPerUnit: zoom, ink: following))")
            c(E(scribble: stroke, width: pen, pointsPerUnit: zoom, ink: []).erased.isEmpty, "\(name) on empty paper")
        }
        let coil = loops(center: CGPoint(x: 200, y: 210), radius: 12, turns: 8, rate: 4, jitter: 0.5) { -60 + 120 * $0 }
        c(E(scribble: coil, width: pen, pointsPerUnit: zoom, ink: []).erased.isEmpty, "a coil on empty paper")
        let besideCoil = [ink(line(CGPoint(x: 100, y: 180), CGPoint(x: 100, y: 240))), ink(line(CGPoint(x: 100, y: 210), CGPoint(x: 140, y: 210))),
                          ink(line(CGPoint(x: 260, y: 190), CGPoint(x: 300, y: 190)) + line(CGPoint(x: 300, y: 190), CGPoint(x: 300, y: 230))
                              + line(CGPoint(x: 300, y: 230), CGPoint(x: 260, y: 230)) + line(CGPoint(x: 260, y: 230), CGPoint(x: 260, y: 190)))]
        c(E(scribble: coil, width: pen, pointsPerUnit: zoom, ink: besideCoil).erased.isEmpty,
              "a coil spring between a wall and a block: \(E(scribble: coil, width: pen, pointsPerUnit: zoom, ink: besideCoil))")
        let littleUnderCoil = [ink(line(CGPoint(x: 195, y: 200), CGPoint(x: 205, y: 220))), ink([CGPoint(x: 230, y: 212), CGPoint(x: 231, y: 213)])]
        c(E(scribble: coil, width: pen, pointsPerUnit: zoom, ink: littleUnderCoil).erased.isEmpty,
              "a coil over a tick and a dot: \(E(scribble: coil, width: pen, pointsPerUnit: zoom, ink: littleUnderCoil))")
        let axisUnderCoil = [ink(line(CGPoint(x: 130, y: 210), CGPoint(x: 270, y: 210), steps: 40))]
        c(E(scribble: coil, width: pen, pointsPerUnit: zoom, ink: axisUnderCoil).erased.isEmpty,
              "a coil around its axis line: \(E(scribble: coil, width: pen, pointsPerUnit: zoom, ink: axisUnderCoil))")

        for (name, spring) in [("spring", zigzag(start: CGPoint(x: 140, y: 210), amplitude: 24, pitch: 12, peaks: 10, lead: 10, speed: 300)),
                               ("dense spring", zigzag(start: CGPoint(x: 140, y: 210), amplitude: 24, pitch: 9, peaks: 12, lead: 10, speed: 400)),
                               ("resistor", zigzag(start: CGPoint(x: 140, y: 210), amplitude: 12, pitch: 10, peaks: 8, lead: 30, speed: 300))] {
            let length = CGFloat(spring.last!.x - spring.first!.x)
            c(E(scribble: spring, width: pen, pointsPerUnit: zoom, ink: []).erased.isEmpty, "a \(name) on empty paper")
            let beside = [ink(line(CGPoint(x: 135, y: 170), CGPoint(x: 135, y: 250))),
                          ink(line(CGPoint(x: 140 + length + 2, y: 190), CGPoint(x: 140 + length + 40, y: 190)) + line(CGPoint(x: 140 + length + 40, y: 190), CGPoint(x: 140 + length + 40, y: 230))
                              + line(CGPoint(x: 140 + length + 40, y: 230), CGPoint(x: 140 + length + 2, y: 230)) + line(CGPoint(x: 140 + length + 2, y: 230), CGPoint(x: 140 + length + 2, y: 190))),
                          ink(line(CGPoint(x: 160, y: 240), CGPoint(x: 168, y: 250))) ] + word(x: 160, y: 236, letters: 1, h: 10)
            c(E(scribble: spring, width: pen, pointsPerUnit: zoom, ink: beside).erased.isEmpty,
                  "a \(name) between wall and block, with a label below: \(E(scribble: spring, width: pen, pointsPerUnit: zoom, ink: beside))")
            let little = [ink(line(CGPoint(x: 170, y: 205), CGPoint(x: 176, y: 215))), ink([CGPoint(x: 200, y: 211), CGPoint(x: 201, y: 211)])]
            c(E(scribble: spring, width: pen, pointsPerUnit: zoom, ink: little).erased.isEmpty,
                  "a \(name) over a tick and a dot: \(E(scribble: spring, width: pen, pointsPerUnit: zoom, ink: little))")
            let label = word(x: 140 + length / 2 - 12, y: 203, letters: 2, h: 14, seed: 21)
            c(E(scribble: spring, width: pen, pointsPerUnit: zoom, ink: label).erased.isEmpty,
                  "a \(name) drawn over a short label: \(E(scribble: spring, width: pen, pointsPerUnit: zoom, ink: label))")
            let axis = [ink(line(CGPoint(x: 130, y: 210), CGPoint(x: 150 + length, y: 210), steps: 40))]
            c(E(scribble: spring, width: pen, pointsPerUnit: zoom, ink: axis).erased.isEmpty,
                  "a \(name) over its centre line: \(E(scribble: spring, width: pen, pointsPerUnit: zoom, ink: axis))")
        }
        let fastSpring = zigzag(start: CGPoint(x: 140, y: 210), amplitude: 24, pitch: 9, peaks: 12, lead: 10, speed: 900)
        let fastAxis = [ink(line(CGPoint(x: 130, y: 210), CGPoint(x: 270, y: 210), steps: 40)),
                        ink(line(CGPoint(x: 170, y: 205), CGPoint(x: 176, y: 215)))]
        c(E(scribble: fastSpring, width: pen, pointsPerUnit: zoom, ink: fastAxis).erased.isEmpty,
              "a spring dashed off fast over its centre line and a tick: \(E(scribble: fastSpring, width: pen, pointsPerUnit: zoom, ink: fastAxis))")
        let wavy = scribble(center: CGPoint(x: mid.x, y: 228), angle: .pi / 2, amplitude: 6, halfSwings: 16, rate: 8) { -fiveWidth / 2 + fiveWidth * $0 }
        c(E(scribble: wavy, width: pen, pointsPerUnit: zoom, ink: five).erased.isEmpty, "a wavy underline under a word")
        let shapes: [(String, [S.Sample])] = [
            ("×", polyline([CGPoint(x: 300, y: 300), CGPoint(x: 330, y: 330)], speed: 300)),
            ("zigzag arrow", polyline([CGPoint(x: 300, y: 300), CGPoint(x: 340, y: 320), CGPoint(x: 310, y: 340), CGPoint(x: 350, y: 360),
                                       CGPoint(x: 320, y: 380), CGPoint(x: 360, y: 400), CGPoint(x: 352, y: 390)], speed: 400)),
            ("Σ", polyline([CGPoint(x: 330, y: 300), CGPoint(x: 300, y: 300), CGPoint(x: 318, y: 320), CGPoint(x: 300, y: 340),
                            CGPoint(x: 332, y: 340)], speed: 300)),
            ("∫", (0...60).map { i in
                let f = CGFloat(i) / 60
                return S.Sample(x: 300 + 6 * sin(f * .pi * 2) + 4 * f, y: 300 + 50 * f, t: Double(f) * 0.4)
            }),
            ("N", polyline([CGPoint(x: 300, y: 340), CGPoint(x: 300, y: 300), CGPoint(x: 325, y: 340), CGPoint(x: 325, y: 300)], speed: 300)),
            ("W", polyline([CGPoint(x: 300, y: 300), CGPoint(x: 310, y: 330), CGPoint(x: 320, y: 305), CGPoint(x: 330, y: 330),
                            CGPoint(x: 340, y: 300)], speed: 300)),
        ]
        let underShapes = word(x: 300, y: 310, letters: 3, h: 14)
        let shapesMore: [(String, [S.Sample])] = [
            ("√", polyline([CGPoint(x: 296, y: 322), CGPoint(x: 302, y: 318), CGPoint(x: 309, y: 346), CGPoint(x: 318, y: 296),
                            CGPoint(x: 362, y: 296)], speed: 350)),
            ("∫ dashed off", (0...50).map { i in
                let f = CGFloat(i) / 50
                return S.Sample(x: 310 + 8 * sin(f * .pi * 2.2) + 6 * f, y: 296 + 54 * f, t: Double(f) * 0.25)
            }),
            ("double underline", polyline([CGPoint(x: 300, y: 330), CGPoint(x: 350, y: 331), CGPoint(x: 302, y: 334),
                                           CGPoint(x: 352, y: 335)], speed: 700)),
            ("triple underline", polyline([CGPoint(x: 300, y: 330), CGPoint(x: 350, y: 331), CGPoint(x: 302, y: 334),
                                           CGPoint(x: 352, y: 335), CGPoint(x: 301, y: 338)], speed: 700)),
            ("m", cursive(x: 300, y: 310, humps: 3, w: 9, h: 14, valleys: false, rate: 4)),
            ("w", cursive(x: 300, y: 310, humps: 2, w: 12, h: 14, valleys: true, rate: 4)),
            ("ww", cursive(x: 300, y: 310, humps: 4, w: 12, h: 14, valleys: true, rate: 5)),
        ]
        for (name, stroke) in shapesMore {
            c(E(scribble: stroke, width: pen, pointsPerUnit: zoom, ink: underShapes).erased.isEmpty,
              "\(name) drawn over ink: \(E(scribble: stroke, width: pen, pointsPerUnit: zoom, ink: underShapes))")
            c(E(scribble: stroke, width: pen, pointsPerUnit: zoom, ink: following).erased.isEmpty,
              "\(name) written after a word: \(E(scribble: stroke, width: pen, pointsPerUnit: zoom, ink: following))")
        }
        // Writing on right after a word, quickly: "m", "w", "www", "mm" touching its last letter.
        for (name, stroke) in [("m", cursive(x: 168, y: 200, humps: 3, w: 9, h: 20, valleys: false, rate: 5)),
                               ("w", cursive(x: 168, y: 200, humps: 2, w: 14, h: 20, valleys: true, rate: 5)),
                               ("www", cursive(x: 168, y: 200, humps: 6, w: 14, h: 20, valleys: true, rate: 7)),
                               ("mm", cursive(x: 168, y: 200, humps: 6, w: 9, h: 20, valleys: false, rate: 7))] {
            c(E(scribble: stroke, width: pen, pointsPerUnit: zoom, ink: following).erased.isEmpty,
              "\(name) written on against a word: \(E(scribble: stroke, width: pen, pointsPerUnit: zoom, ink: following))")
        }
        // Hatching beside a word (the shading of a figure next to a label) leaves the label.
        let besideHatch = scribble(center: CGPoint(x: 230, y: 210), amplitude: 70, halfSwings: 14, rate: 7, jitter: 1) { -30 + 60 * $0 }
        c(E(scribble: besideHatch, width: pen, pointsPerUnit: zoom, ink: following).erased.isEmpty,
          "hatching beside a word: \(E(scribble: besideHatch, width: pen, pointsPerUnit: zoom, ink: following))")
        for (name, stroke) in shapes {
            c(E(scribble: stroke, width: pen, pointsPerUnit: zoom, ink: underShapes).erased.isEmpty,
                  "\(name) drawn over ink: \(E(scribble: stroke, width: pen, pointsPerUnit: zoom, ink: underShapes))")
        }

        // Degenerate input.
        let point = S.Sample(x: 100, y: 100, t: 0)
        c(E(scribble: [], width: pen, pointsPerUnit: zoom, ink: five) == .notScribble("points")
              && E(scribble: [point], width: pen, pointsPerUnit: zoom, ink: five) == .notScribble("points")
              && E(scribble: [point, S.Sample(x: 120, y: 100, t: 0.1)], width: pen, pointsPerUnit: zoom, ink: five) == .notScribble("points"),
              "0, 1 and 2 points")
        var broken = horizontal
        broken[40].x = .nan
        c(E(scribble: broken, width: pen, pointsPerUnit: zoom, ink: five) == .notScribble("points"), "a NaN in the stroke")
        broken = horizontal
        broken[3].t = .infinity
        c(E(scribble: broken, width: pen, pointsPerUnit: zoom, ink: five) == .notScribble("points"), "an infinite time")
        c(E(scribble: horizontal.map { S.Sample(x: $0.x, y: $0.y, t: 0) }, width: pen, pointsPerUnit: zoom, ink: five)
              == .notScribble("time"), "no times (a pasted stroke)")
        c(E(scribble: Array(repeating: point, count: 50).enumerated().map { S.Sample(x: 100, y: 100, t: Double($0.offset) / 100) },
                         width: pen, pointsPerUnit: zoom, ink: five) == .notScribble("length"), "a dot held still")
        c(E(scribble: horizontal, width: pen, pointsPerUnit: .nan, ink: five) == .notScribble("zoom")
              && E(scribble: horizontal, width: pen, pointsPerUnit: 0, ink: five) == .notScribble("zoom"), "no zoom")
        c(E(scribble: horizontal, width: .nan, pointsPerUnit: zoom, ink: five) == .erase(indices(0..<5))
              && E(scribble: horizontal, width: 0, pointsPerUnit: zoom, ink: five) == .erase(indices(0..<5)),
              "no line width: one unit")
        var nanInk = five
        nanInk[2].points[3].y = .nan
        let nanVerdict = E(scribble: horizontal, width: pen, pointsPerUnit: zoom, ink: nanInk)
        c(nanVerdict.erased == [0, 1, 3, 4], "a stroke with a NaN point is left alone, the rest goes: \(nanVerdict)")
        c(E(scribble: horizontal, width: pen, pointsPerUnit: zoom,
                         ink: five + [S.Ink(points: [], bounds: .null), S.Ink(points: [CGPoint(x: 150, y: 210)], bounds: .null)]).erased
              == indices(0..<5) + [6], "empty strokes and single points")
        let long = scribble(center: mid, amplitude: fiveWidth + 24, halfSwings: 60, rate: 5) { -22 + 44 * $0 }
        c(E(scribble: long, width: pen, pointsPerUnit: zoom, ink: five) == .notScribble("duration"), "longer than 10 s")
    }

    // Cost: a big scribble over a crowded page.
    var crowded: [S.Ink] = []
    for row in 0..<30 { crowded += word(x: 60, y: 100 + CGFloat(row) * 30, letters: 40, h: 14, seed: UInt64(row)) }
    let big = scribble(center: CGPoint(x: 500, y: 550), amplitude: 800, halfSwings: 30, rate: 4, jitter: 3) { -440 + 880 * $0 }
    let started = Date()
    let crowdedVerdict = S.evaluate(scribble: big, width: pen, pointsPerUnit: zoom, ink: crowded)
    let elapsed = Date().timeIntervalSince(started)
    print("   (scribble over \(crowded.count) strokes: \(crowdedVerdict.erased.count) erased in \(Int(elapsed * 1000)) ms)")
    check(elapsed < 0.25 && crowdedVerdict.erased.count > 500, "a page-sized scribble over 1200 strokes stays fast")
    let small = scribble(center: CGPoint(x: 60 + width(ofWord: 5, h: 14) / 2, y: 107), amplitude: width(ofWord: 5, h: 14) + 20,
                         halfSwings: 10) { -14 + 28 * $0 }
    let smallStart = Date()
    var smallVerdict = S.Verdict.keep("")
    for _ in 0..<10 { smallVerdict = S.evaluate(scribble: small, width: pen, pointsPerUnit: zoom, ink: crowded) }
    let smallElapsed = Date().timeIntervalSince(smallStart) / 10
    print("   (a word-sized scribble among \(crowded.count) strokes: \(String(format: "%.2f", smallElapsed * 1000)) ms)")
    check(smallElapsed < 0.004 && smallVerdict.erased == indices(0..<5), "a word-sized scribble among them: \(smallVerdict)")

    // Before anything of the drawing is read: a stroke reported as shorter than a scribble can be is not looked at.
    check(!S.mayBeScribble(elapsed: 0.1, tuning: .gentle) && !S.mayBeScribble(elapsed: 0.2, tuning: .gentle)
          && S.mayBeScribble(elapsed: 0.3, tuning: .gentle) && !S.mayBeScribble(elapsed: 0.1) && S.mayBeScribble(elapsed: 0.2)
          && S.mayBeScribble(elapsed: 3) && !S.mayBeScribble(elapsed: .nan) && !S.mayBeScribble(elapsed: -1),
          "reported duration: letters out, a scribble in (the start is reported late)")
    check(!S.mayBeScribble(points: 7, duration: 1) && !S.mayBeScribble(points: 50, duration: 0.39, tuning: .gentle)
          && !S.mayBeScribble(points: 50, duration: 0.29) && S.mayBeScribble(points: 50, duration: 0.3)
          && S.mayBeScribble(points: 50, duration: 0.25, tuning: .aggressive)
          && !S.mayBeScribble(points: 50, duration: 10.5) && !S.mayBeScribble(points: 50, duration: .nan)
          && S.mayBeScribble(points: 8, duration: 0.4, tuning: .gentle), "the stroke itself: enough points, its own duration")
    // The setting: three levels, "normal" unless set; anything unknown is "normal".
    check(S.Sensitivity.from(nil) == .normal && S.Sensitivity.from("aggressive") == .aggressive && S.Sensitivity.from("gentle") == .gentle
          && S.Sensitivity.from("laut") == .normal && S.Sensitivity.from(3) == .normal, "the sensitivity as stored")
    defaults.set("aggressive", forKey: S.sensitivityKey)
    check(S.Tuning.current(defaults) == .aggressive, "the level set is the one used")
    defaults.removeObject(forKey: S.sensitivityKey)
    check(S.Tuning.current(defaults) == .normal, "normal unless set")
    for (samples, what) in [(horizontal, "horizontal"), (vertical, "vertical"), (diagonal, "slanted"), (upAndDown, "down and up")] {
        let duration = (samples.last?.t ?? 0) - (samples.first?.t ?? 0)
        check(S.mayBeScribble(points: samples.count, duration: duration) && S.mayBeScribble(elapsed: duration),
              "the \(what) scribble passes the cheap tests (\(samples.count) points, \(duration) s)")
    }
    let letter = polyline([CGPoint(x: 0, y: 0), CGPoint(x: 5, y: 20), CGPoint(x: 10, y: 0)], speed: 200)
    check(!S.mayBeScribble(points: letter.count, duration: (letter.last?.t ?? 0) - (letter.first?.t ?? 0)), "a quick letter does not")

    // Huge numbers in the ink (a broken drawing) neither stop nor hang the decision.
    let far = S.Ink(points: [CGPoint(x: -1e300, y: 210), CGPoint(x: 1e300, y: 210), CGPoint(x: 150, y: 1e300)], bounds: .null)
    _ = S.evaluate(scribble: horizontal, width: pen, pointsPerUnit: zoom, ink: five + [far])
    check(S.densified([CGPoint(x: -1.7e308, y: 0), CGPoint(x: 1.7e308, y: 0)], step: 1, evenly: true).count <= 2
          && S.densified([CGPoint(x: 0, y: 0), CGPoint(x: 1e300, y: 0)], step: 1e-3).count <= 10_001, "huge segments")

    // The undo steps of an erasing (InkDiff): differences that put back exactly what went.
    struct Stroke: Equatable { var id: Int; var moved = false }
    let same: (Stroke, Stroke) -> Bool = { $0 == $1 }
    let strokes = (0..<6).map { Stroke(id: $0) }
    let taken = InkDiff.remove([strokes[1], strokes[4]], at: [1, 4], from: strokes, same: same)
    check(taken?.rest.map(\.id) == [0, 2, 3, 5] && taken?.indices == [1, 4] && taken?.removed.map(\.id) == [1, 4], "take out by position")
    if let taken {
        let back = InkDiff.insert(taken.removed, at: taken.indices, into: taken.rest)
        check(back.result == strokes && back.indices == [1, 4], "put back where they were")
        let shuffled = InkDiff.insert([strokes[4], strokes[1]], at: [4, 1], into: taken.rest)
        check(shuffled.result == strokes && shuffled.inserted.map(\.id) == [1, 4], "in any order")
    }
    let shifted = InkDiff.remove([strokes[4]], at: [4], from: [strokes[0], strokes[2], strokes[3], strokes[4], strokes[5]], same: same)
    check(shifted?.indices == [3] && shifted?.rest.map(\.id) == [0, 2, 3, 5], "a stroke not at its place is found where it is")
    check(InkDiff.remove([strokes[1], Stroke(id: 9)], at: [1, 2], from: strokes, same: same) == nil
          && InkDiff.remove([Stroke(id: 1, moved: true)], at: [1], from: strokes, same: same) == nil,
          "a stroke that is gone or was moved: nothing goes")
    check(InkDiff.remove([strokes[1], strokes[1]], at: [1, 1], from: strokes, same: same) == nil, "the same stroke is taken only once")
    check(InkDiff.insert([strokes[5]], at: [9], into: Array(strokes.prefix(2))).result.map(\.id) == [0, 1, 5]
          && InkDiff.insert([strokes[5]], at: [9], into: Array(strokes.prefix(2))).indices == [2], "a position past the end: at the end")
    check(InkDiff.appended(to: Array(strokes.prefix(3)), in: strokes, same: same)?.map(\.id) == [3, 4, 5]
          && InkDiff.appended(to: strokes, in: strokes, same: same)?.isEmpty == true, "what was written since")
    check(InkDiff.appended(to: [strokes[0], strokes[2]], in: strokes, same: same) == nil
          && InkDiff.appended(to: strokes, in: Array(strokes.prefix(4)), same: same) == nil
          && InkDiff.appended(to: [strokes[0], Stroke(id: 1, moved: true)], in: strokes, same: same) == nil,
          "the drawing then changed (erased, moved): unknown")

    // The whole erasing, as Reader.eraseScribble registers it and undo and redo play it back: base 0–1, written since
    // 2–5, the scribble erases 1 and 4. Undo brings back 1 and 4, then takes back 5, 4, 3, 2 one by one; redo the same
    // way forward; the result is the drawing of each moment.
    let base = Array(strokes.prefix(2))
    let written = InkDiff.appended(to: base, in: strokes, same: same) ?? []
    let erasedAt = [1, 4]
    let after = strokes.enumerated().filter { !erasedAt.contains($0.offset) }.map(\.element)
    enum Step { case remove([Stroke], [Int]), insert([Stroke], [Int]) }
    var undo: [Step] = written.enumerated().map { .remove([$0.element], [base.count + $0.offset]) } + [.insert(erasedAt.map { strokes[$0] }, erasedAt)]
    var redo: [Step] = []
    var drawing = after
    var states: [[Int]] = [drawing.map(\.id)]
    func play(_ step: Step) -> Step? {
        switch step {
        case let .remove(wanted, at):
            guard let r = InkDiff.remove(wanted, at: at, from: drawing, same: same) else { return nil }
            drawing = r.rest
            return .insert(r.removed, r.indices)
        case let .insert(elements, at):
            let r = InkDiff.insert(elements, at: at, into: drawing)
            drawing = r.result
            return .remove(r.inserted, r.indices)
        }
    }
    while let step = undo.popLast() {
        guard let inverse = play(step) else { break }
        redo.append(inverse)
        states.append(drawing.map(\.id))
    }
    check(states == [[0, 2, 3, 5], [0, 1, 2, 3, 4, 5], [0, 1, 2, 3, 4], [0, 1, 2, 3], [0, 1, 2], [0, 1]],
          "undo: the erased strokes back, then the written ones one by one down to the base: \(states)")
    var forward: [[Int]] = []
    while let step = redo.popLast() {
        guard let inverse = play(step) else { break }
        undo.append(inverse)
        forward.append(drawing.map(\.id))
    }
    check(forward == [[0, 1, 2], [0, 1, 2, 3], [0, 1, 2, 3, 4], [0, 1, 2, 3, 4, 5], [0, 2, 3, 5]] && undo.count == 5,
          "redo: forward again to the erasing: \(forward)")
    // Meanwhile a stroke was added that has no step of its own any more (its PencilKit step went with an assignment):
    // the steps still do only what they name and leave it alone.
    drawing.append(Stroke(id: 7))
    var mixed: [[Int]] = []
    while let step = undo.popLast() {
        guard let inverse = play(step) else { break }
        _ = inverse
        mixed.append(drawing.map(\.id))
    }
    check(mixed.last == [0, 1, 7] && mixed.allSatisfy { $0.contains(7) }, "a stroke without a step stays: \(mixed)")
}

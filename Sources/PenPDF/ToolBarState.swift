import Foundation

//  What the app's own tool bar (ToolBar.swift) has selected, and the rules for the widths of its inks.
//  Foundation only, so it can be checked off the device: what PencilKit says about widths is handed in.
//
//  Stored as JSONEncoder writes it (UserDefaults "toolBarState"; in the configuration file as `tool_bar`):
//    {"kind":"pen","pixelEraser":false,"colors":[[r,g,b,a] × 6],
//     "inks":{"pen":{"rgba":[r,g,b,a],"level":1,"widths":[null,2.5,null]},"marker":{…},"pencil":{…}}}
//  `colors` is left out until one of the six colours was changed. `widths`: the width the user gave each of
//  the three levels, in points, null where a level has its usual width; left out while all three are usual,
//  and missing in states written before widths could be set. Versions before it skip the key and draw their
//  usual width for `level`. A width that is not a finite number counts as unset; one outside what PencilKit
//  allows is moved inside where it is used. The fourth number of a colour is its opacity (5…100 %; states written
//  before it could be set have 1 everywhere and read as before). `eraserWidth`: the pixel eraser's size in points,
//  left out while it has its usual 25 (EraserWidthLogic); versions before it skip the key and erase at 25.

/// What the app's own tool bar has selected: the tool, and for every kind of ink its own colour and width.
struct ToolBarState: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case pen, marker, pencil, eraser, lasso

        var ink: String? {
            switch self {
            case .pen: return "pen"
            case .marker: return "marker"
            case .pencil: return "pencil"
            case .eraser, .lasso: return nil
            }
        }

        var icon: String {
            switch self {
            case .pen: return "pencil.tip"
            case .marker: return "highlighter"
            case .pencil: return "pencil"
            case .eraser: return "eraser"
            case .lasso: return "lasso"
            }
        }

        var label: String {
            switch self {
            case .pen: return tr("Stift")
            case .marker: return tr("Marker")
            case .pencil: return tr("Bleistift")
            case .eraser: return tr("Radierer")
            case .lasso: return tr("Lasso")
            }
        }
    }

    struct Ink: Codable, Equatable {
        var rgba: [Double]
        var level: Int
        /// The widths the user gave thin, medium and thick, in points; nil where a level has its usual width,
        /// nil altogether while all have (see ToolWidthLogic).
        var widths: [Double?]? = nil
    }

    /// The least opacity a colour can be given: fainter does not show on paper.
    static let minAlpha = 0.05

    /// A colour as kept: four finite numbers, red, green and blue within 0…1, opacity within 5…100 %; nil if it is none.
    static func clampedRGBA(_ rgba: [Double]) -> [Double]? {
        guard rgba.count == 4, rgba.allSatisfy(\.isFinite) else { return nil }
        return rgba.prefix(3).map { min(max($0, 0), 1) } + [min(max(rgba[3], minAlpha), 1)]
    }

    static let defaultPalette: [[Double]] = [
        [0.07, 0.07, 0.08, 1], [0.05, 0.27, 0.80, 1], [0.85, 0.12, 0.12, 1],
        [0.10, 0.56, 0.26, 1], [0.96, 0.55, 0.05, 1], [1.00, 0.86, 0.10, 1],
    ]

    var kind: Kind = .pen
    var inks: [String: Ink] = [
        Kind.pen.rawValue: Ink(rgba: defaultPalette[1], level: 1),
        Kind.marker.rawValue: Ink(rgba: defaultPalette[5], level: 1),
        Kind.pencil.rawValue: Ink(rgba: defaultPalette[0], level: 1),
    ]
    /// The six colours offered in the bar; each can be changed.
    var colors: [[Double]]? = nil

    var palette: [[Double]] {
        get {
            let stored = (colors ?? []).compactMap(Self.clampedRGBA)
            return stored.count == Self.defaultPalette.count ? stored : Self.defaultPalette
        }
        set { colors = newValue }
    }
    /// The eraser rubs out pixels instead of removing whole strokes.
    var pixelEraser = false
    /// The pixel eraser's size in points; nil: the usual one (EraserWidthLogic). The stroke eraser has none.
    var eraserWidth: Double? = nil

    var ink: Ink? {
        get { inks[kind.rawValue] }
        set { if kind.ink != nil { inks[kind.rawValue] = newValue } }
    }

    /// The widths of an ink's three levels as they are drawn; `usual` and `range` as PencilKit has them for
    /// this ink (ToolBar.swift).
    func widths(of kind: Kind, usual: [Double], range: ClosedRange<Double>) -> [Double] {
        ToolWidthLogic.resolve(inks[kind.rawValue]?.widths, usual: usual, range: range)
    }

    /// Gives a level of an ink the width `width` (nil: back to its usual one) and selects that level. `base`:
    /// the ink's stored widths when the setting began (see ToolWidthLogic.set). Not for the eraser and lasso.
    mutating func setWidth(_ width: Double?, level: Int, of kind: Kind, from base: [Double?]?,
                           usual: [Double], range: ClosedRange<Double>) {
        guard kind.ink != nil, (0..<3).contains(level) else { return }
        var ink = inks[kind.rawValue] ?? Ink(rgba: Self.defaultPalette[0], level: 1)
        ink.widths = ToolWidthLogic.set(level, to: width, in: base, usual: usual, range: range)
        ink.level = level
        inks[kind.rawValue] = ink
    }
}

extension ToolBarState.Ink {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rgba = ToolBarState.clampedRGBA(try container.decode([Double].self, forKey: .rgba)) ?? ToolBarState.defaultPalette[0]
        level = try container.decode(Int.self, forKey: .level)
        // Leniently: a width that cannot be read leaves only its own level at the usual width, widths that
        // are no list at all only this ink's levels; the colours and the rest of the state stay.
        widths = (try? container.decodeIfPresent([StoredWidth].self, forKey: .widths))?.map(\.value)
    }

    /// One stored width: a finite number, else nil.
    private struct StoredWidth: Decodable {
        var value: Double?

        init(from decoder: Decoder) throws {
            value = (try? decoder.singleValueContainer().decode(Double.self)).flatMap { $0.isFinite ? $0 : nil }
        }
    }
}

/// The size of the pixel eraser ("Radierergröße"): within what PencilKit allows and what makes sense to erase with,
/// 25 points as it always was unless set. Whole strokes are erased without a size.
enum EraserWidthLogic {
    static let standard = 25.0
    static let smallest = 2.0
    static let largest = 100.0

    /// The least span of sizes worth a slider. A range PencilKit reports for the pixel eraser that leaves less
    /// (some systems report next to none for it, and PencilKit erases at other sizes all the same) is no limit.
    static let leastSpan = 8.0

    /// The sizes the slider offers, for an eraser PencilKit allows `allowed` for (nil: not known, or a range too
    /// narrow to choose from, see `leastSpan`: then 2…100).
    static func range(_ allowed: ClosedRange<Double>?) -> ClosedRange<Double> {
        let from = allowed?.lowerBound ?? smallest, to = allowed?.upperBound ?? largest
        let lower = from.isFinite ? min(max(from, smallest), largest) : smallest
        let upper = to.isFinite ? min(max(to, lower), largest) : largest
        return upper - lower < leastSpan ? smallest...largest : lower...upper
    }

    /// The size kept after the reader reported a pixel eraser of size `reported`. The app's bar decides the size:
    /// the reader only reports back what it was given (PencilKit may hand out another number for it, which once
    /// put every size back to 2). Only a size chosen in the system's own pen bar (`fromSystemBar`) is taken, and
    /// only one inside `range` that differs from the one set.
    static func adopted(_ reported: Double?, current: Double?, fromSystemBar: Bool, in range: ClosedRange<Double>) -> Double? {
        guard fromSystemBar, let reported, reported.isFinite,
              reported >= range.lowerBound - 0.05, reported <= range.upperBound + 0.05,
              abs(resolved(reported, in: range) - resolved(current, in: range)) > 0.05 else { return current }
        return stored(reported, in: range)
    }

    /// The size drawn: the one set (a finite number), else the usual one, inside `range`.
    static func resolved(_ width: Double?, in range: ClosedRange<Double>) -> Double {
        let value = width.flatMap { $0.isFinite ? $0 : nil } ?? standard
        return min(max(value, range.lowerBound), range.upperBound)
    }

    /// What is stored for a size chosen on the slider: nil when it is the usual one (so nothing is written).
    static func stored(_ width: Double, in range: ClosedRange<Double>) -> Double? {
        guard width.isFinite else { return nil }
        let value = (min(max(width, range.lowerBound), range.upperBound) * 10).rounded() / 10
        return abs(value - resolved(nil, in: range)) < 0.05 ? nil : value
    }

    /// The circle that shows the size in the bar, in points: from 6 to 22 on the same logarithmic scale.
    static func dotDiameter(for width: Double, in range: ClosedRange<Double>) -> Double {
        6 + 16 * ToolWidthLogic.position(of: resolved(width, in: range), in: range)
    }
}

/// The widths of an ink's three levels (thin, medium, thick). Each level has a usual width (PencilKit's step
/// for it, ReaderTools.swift `widthSteps`) and can be given another one.
///
/// Their order: the levels never cross, thin ≤ medium ≤ thick. A level gets exactly the width chosen; a
/// neighbour it passes is pushed along to the same width, and goes back as the slider goes back (as long as
/// the same panel is open, see `set`). So a dot never swaps place or meaning with another and the slider never
/// stops short — the least surprising of the rules: free values shown sorted would move the dot that is being
/// set, the neighbours as limits would block the slider halfway.
enum ToolWidthLogic {
    static var levelNames: [String] { [tr("Dünn"), tr("Mittel"), tr("Dick")] }

    /// Whatever PencilKit allows, a width stays within these: thinner than a tenth of a point does not show,
    /// wider than 50 points (a twentieth of a sheet's width) is no stroke to write or mark with.
    static let thinnest = 0.1
    static let widest = 50.0

    /// The widths a level can be given, for an ink PencilKit allows `allowed` for (nil: not known).
    static func usable(_ allowed: ClosedRange<Double>?) -> ClosedRange<Double> {
        let from = allowed?.lowerBound ?? 0.5, to = allowed?.upperBound ?? widest
        let lower = from.isFinite ? min(max(from, thinnest), widest) : thinnest
        let upper = to.isFinite ? min(max(to, lower), widest) : widest
        return lower...upper
    }

    private static func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }

    /// The width a level has while the user has set none: its step in `usual`, inside `range`.
    static func usualWidth(of level: Int, usual: [Double], range: ClosedRange<Double>) -> Double {
        if usual.indices.contains(level), usual[level].isFinite { return clamp(usual[level], range) }
        // No step known (not for an ink of the bar): evenly over the range.
        return range.lowerBound + (range.upperBound - range.lowerBound) * Double(min(max(level, 0), 2)) / 2
    }

    /// A level's stored width if it counts: a finite number, moved into `range`.
    private static func stored(_ widths: [Double?]?, _ level: Int, _ range: ClosedRange<Double>) -> Double? {
        guard let widths, widths.indices.contains(level), let value = widths[level], value.isFinite else { return nil }
        return clamp(value, range)
    }

    /// The three widths in use: the stored ones where set, the usual ones elsewhere, all inside `range` and in
    /// order. A set width wins over a usual one beside it, which is moved to fit (it can only be out of order
    /// when the widths were set on a system whose usual widths differ); set widths out of order (a file
    /// edited by hand) are raised to the one before.
    static func resolve(_ widths: [Double?]?, usual: [Double], range: ClosedRange<Double>) -> [Double] {
        var set = (0..<3).map { stored(widths, $0, range) }
        for level in 1..<3 {
            if let value = set[level], let before = set[..<level].compactMap({ $0 }).last, value < before { set[level] = before }
        }
        var result = (0..<3).map { level -> Double in
            if let value = set[level] { return value }
            let below = set[..<level].compactMap { $0 }.last ?? range.lowerBound
            let above = set[(level + 1)...].compactMap { $0 }.first ?? range.upperBound
            return min(max(usualWidth(of: level, usual: usual, range: range), below), above)
        }
        for level in 1..<3 { result[level] = max(result[level], result[level - 1]) }
        return result
    }

    /// The stored widths after `level` was given `width` (nil: its usual width again), worked out from
    /// `widths` as they were when the setting began: a neighbour the new width passes gets it too, one it no
    /// longer passes keeps what it had then. Nil when all levels are usual again.
    static func set(_ level: Int, to width: Double?, in widths: [Double?]?, usual: [Double],
                    range: ClosedRange<Double>) -> [Double?]? {
        guard (0..<3).contains(level) else { return widths }
        let shown = resolve(widths, usual: usual, range: range)
        // What was set stays set, as it was shown (a stored width out of order is put right by the way).
        var result: [Double?] = (0..<3).map { stored(widths, $0, range) == nil ? nil : shown[$0] }
        let chosen = width.flatMap { $0.isFinite ? clamp($0, range) : nil }
        result[level] = chosen
        let value = chosen ?? usualWidth(of: level, usual: usual, range: range)
        for other in 0..<3 {
            if other < level, shown[other] > value { result[other] = value }
            if other > level, shown[other] < value { result[other] = value }
        }
        return result.allSatisfy { $0 == nil } ? nil : result
    }

    /// The level whose width is closest to `width`; of equally close ones (levels pushed to the same width)
    /// `preferred` if it is one, else the first.
    static func nearestLevel(to width: Double, in widths: [Double], preferring preferred: Int? = nil) -> Int? {
        guard let nearest = widths.indices.min(by: { abs(widths[$0] - width) < abs(widths[$1] - width) }) else { return nil }
        if let preferred, widths.indices.contains(preferred), abs(widths[preferred] - width) <= abs(widths[nearest] - width) {
            return preferred
        }
        return nearest
    }

    // MARK: Slider

    /// Where a width sits on the slider, 0…1. Logarithmic: 1 to 2 points take as much of it as 10 to 20, so
    /// the thin widths of handwriting are not crammed into its first millimetres.
    static func position(of width: Double, in range: ClosedRange<Double>) -> Double {
        guard range.lowerBound > 0, range.upperBound > range.lowerBound, width.isFinite, width > 0 else { return 0 }
        return min(max(log(width / range.lowerBound) / log(range.upperBound / range.lowerBound), 0), 1)
    }

    /// The width at a place on the slider: to a tenth of a point (the ends exactly), inside `range`.
    static func width(at position: Double, in range: ClosedRange<Double>) -> Double {
        guard range.lowerBound > 0, range.upperBound > range.lowerBound, position.isFinite else { return range.lowerBound }
        if position <= 0 { return range.lowerBound }
        if position >= 1 { return range.upperBound }
        let exact = range.lowerBound * pow(range.upperBound / range.lowerBound, position)
        return clamp((exact * 10).rounded() / 10, range)
    }

    // MARK: Showing widths

    /// The diameter of a level's dot in the bar, in points. It grows with the width on one logarithmic scale
    /// for all inks (0.5 to 40 points), so thin, medium and thick look as different as they are; from 5, so
    /// the thinnest stays visible, to 22, so the thickest fits the bar's 27-point place.
    static func dotDiameter(for width: Double) -> Double {
        let smallest = 5.0, largest = 22.0
        guard width.isFinite, width > 0 else { return smallest }
        let share = log(width / 0.5) / log(40 / 0.5)
        return smallest + (largest - smallest) * min(max(share, 0), 1)
    }

    /// "2,5 pt": a width as the panel shows it.
    static func label(_ width: Double) -> String { "\(number(width)) pt" }

    /// "2,5 Punkt": a width as VoiceOver reads it.
    static func spoken(_ width: Double) -> String { tr("\(number(width)) Punkt") }

    /// To a hundredth, without trailing zeros, with a decimal comma.
    private static func number(_ value: Double) -> String {
        guard value.isFinite, value >= 0, value < 1_000_000 else { return "–" }
        let hundredths = Int((value * 100).rounded())
        let whole = hundredths / 100, part = hundredths % 100
        if part == 0 { return "\(whole)" }
        return part % 10 == 0 ? "\(whole),\(part / 10)" : "\(whole),\(part < 10 ? "0" : "")\(part)"
    }
}

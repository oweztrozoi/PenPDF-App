import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

//  layout.json as stored (conventions: ReaderModel.swift). Foundation only, so it is checked off the device.
//
//  Versions: every field after the first version is optional, so older files read as before. A blank sheet from a
//  template carries the template itself (`pattern`, the canonical JSON of TemplateSpec) and where the sheet lies in
//  the column of template pages (`patternTop`, `patternHeight`), so a document needs no template library. A pattern
//  that cannot be read leaves a plain blank sheet; it never makes the file unreadable. An older version of the app
//  decodes such a file (it ignores keys it does not know) and shows the sheet blank in its paper colour; it writes
//  only what it knows, so its next save of that document drops the pattern (the sheet stays, blank, ink untouched).
//  Stickers (`stickers`, StickerModel.swift) are optional the same way: an older version shows the sheet without them
//  and its next save of that document drops them.

struct ReaderLayoutFile: Codable {
    var version: Int
    var sheets: [Sheet]
    /// SHA-256 (hex) of ink.drawing as written together with this layout.
    var inkDigest: String?
    var strokeCount: Int?
    /// Whether the layout differs from one untouched sheet per page.
    var modified: Bool?

    struct Sheet: Codable {
        var id: String
        /// Original page index; nil for a blank page.
        var page: Int?
        /// Blank page size in points.
        var width: Double?
        var height: Double?
        /// Blank page fill.
        var fill: ReaderColor?
        var segments: [Segment]?
        /// Page breaks of an older version (layout units from the sheet's top); read, turned into splits,
        /// written only to keep a not yet converted pair as it is.
        var breaks: [Double]?
        /// A blank page's own format height in points; absent in older files.
        var format: Double?
        /// Parts of a split sheet share this; absent for whole sheets and in older files.
        var group: String?
        /// A blank page's template; absent for plain blank pages and in older files.
        var pattern: PatternBox?
        /// Points into the column of template pages where the sheet starts (the lower part of a divided sheet).
        var patternTop: LenientNumber?
        /// Height of one template page in points.
        var patternHeight: LenientNumber?
        /// Stickers on the sheet; absent when there are none and in older files.
        var stickers: StickerList?
    }

    /// A number that reads as nil when it is none (so it cannot make the file unreadable).
    struct LenientNumber: Codable {
        var value: Double?

        init(_ value: Double) { self.value = value }

        init(from decoder: Decoder) throws {
            value = (try? decoder.singleValueContainer().decode(Double.self)).flatMap { $0.isFinite ? $0 : nil }
        }

        func encode(to encoder: Encoder) throws {
            var single = encoder.singleValueContainer()
            try single.encode(value ?? 0)
        }
    }

    /// A template in the file: whatever is there, read without ever failing (nil spec when it is no template).
    struct PatternBox: Codable {
        var spec: TemplateSpec?

        init(spec: TemplateSpec?) { self.spec = spec }

        init(from decoder: Decoder) throws {
            if let value = try? JSONValue(from: decoder), case let .success(reading) = TemplateSpec.parse(value) {
                spec = reading.spec
            } else {
                spec = nil
            }
        }

        func encode(to encoder: Encoder) throws {
            try (spec?.json ?? .null).encode(to: encoder)
        }
    }

    /// Either a slice (`top`/`bottom`) or inserted room (`space` + `fill`).
    struct Segment: Codable {
        var top: Double?
        var bottom: Double?
        var space: Double?
        var fill: ReaderColor?
    }

    /// JSON cannot hold infinity or NaN, and one such number would make every save fail.
    private static func number(_ value: CGFloat) -> Double { value.isFinite ? Double(value) : 0 }

    init(layout: ReaderLayout, inkDigest: String, strokeCount: Int, modified: Bool) {
        version = 2
        self.inkDigest = inkDigest
        self.strokeCount = strokeCount
        self.modified = modified
        sheets = layout.sheets.map { sheet in
            var stored: Sheet
            switch sheet.kind {
            case let .blank(size, fill, pattern):
                stored = Sheet(id: sheet.id, page: nil, width: Self.number(size.width), height: Self.number(size.height),
                               fill: fill, segments: nil)
                stored.format = sheet.blankFormatHeight.flatMap { $0.isFinite ? Double($0) : nil }
                if let pattern {
                    stored.pattern = PatternBox(spec: pattern.spec)
                    stored.patternTop = LenientNumber(Self.number(pattern.top))
                    stored.patternHeight = LenientNumber(Self.number(pattern.pageHeight))
                }
            case let .page(index, segments):
                stored = Sheet(id: sheet.id, page: index, width: nil, height: nil, fill: nil,
                               segments: segments.map { segment in
                                   switch segment {
                                   case let .slice(top, bottom):
                                       return Segment(top: Self.number(top), bottom: Self.number(bottom), space: nil, fill: nil)
                                   case let .space(height, fill):
                                       return Segment(top: nil, bottom: nil, space: Self.number(height), fill: fill)
                                   }
                               })
            }
            // Absent unless there are any, so files without them stay as they were.
            stored.breaks = sheet.legacyBreaks.isEmpty ? nil : sheet.legacyBreaks.filter(\.isFinite).map(Double.init)
            stored.group = sheet.group
            stored.stickers = sheet.stickers.isEmpty ? nil : StickerList(sheet.stickers)
            return stored
        }
    }

    /// The largest size, room or position kept from a file (points, about 35 m): a broken number never reaches the
    /// layout, the drawing code or a conversion to whole numbers.
    static let maxPoints: Double = 100_000

    /// `value` within `low`…`maxPoints`, nil if it is none.
    private static func clamped(_ value: Double?, low: Double = 0) -> CGFloat? {
        guard let value, value.isFinite else { return nil }
        return CGFloat(min(max(value, low), maxPoints))
    }

    var layout: ReaderLayout {
        ReaderLayout(sheets: sheets.map { sheet in
            let breaks = (sheet.breaks ?? []).compactMap { Self.clamped($0) }.sorted()
            if let page = sheet.page {
                let segments: [ReaderSegment] = (sheet.segments ?? []).compactMap { segment in
                    if let space = segment.space {
                        return .space(height: Self.clamped(space) ?? 0, fill: segment.fill ?? .white)
                    }
                    if let top = Self.clamped(segment.top), let bottom = Self.clamped(segment.bottom) {
                        return .slice(top: top, bottom: bottom)
                    }
                    return nil
                }
                return ReaderSheet(id: sheet.id, kind: .page(index: page, segments: segments), group: sheet.group,
                                   legacyBreaks: breaks, stickers: sheet.stickers?.stickers ?? [])
            }
            // Too small a size stays as it is: it makes the pair unreadable (ReaderStorage) or is repaired (sanitized).
            let size = CGSize(width: Self.clamped(sheet.width, low: -Self.maxPoints) ?? ReaderLayoutMetrics.a4.width,
                              height: Self.clamped(sheet.height, low: -Self.maxPoints) ?? ReaderLayoutMetrics.a4.height)
            let format = sheet.format.flatMap { $0.isFinite && $0 >= 1 ? Self.clamped($0) : nil }
            let pattern = sheet.pattern?.spec.map { spec in
                ReaderPattern(spec: spec, top: Self.clamped(sheet.patternTop?.value) ?? 0,
                              pageHeight: Self.clamped(sheet.patternHeight?.value) ?? (format ?? size.height))
                    .sanitized(sheetHeight: format ?? size.height)
            }
            return ReaderSheet(id: sheet.id, kind: .blank(size: size, fill: sheet.fill ?? .white, pattern: pattern), group: sheet.group,
                               blankFormatHeight: format, legacyBreaks: breaks, stickers: sheet.stickers?.stickers ?? [])
        })
    }
}

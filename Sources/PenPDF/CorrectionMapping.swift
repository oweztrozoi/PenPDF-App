//
//  CorrectionMapping.swift
//  PenPDF
//
//  The Foundation-only half of Claude's corrections (moved out of ReaderReview.swift so it can be tested): the
//  review's picture types, the marks and the correction mode's regions as the reader keeps them (anchored to a
//  sheet id, in that sheet's layout coordinates), how both follow structural edits (CorrectionEdit), review.json,
//  and the mapping of a picture's 0…1000 coordinates back onto the sheets.
//

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - Public API

/// What a review looks at.
enum ReviewScope {
    /// Exactly the visible part of the document, as one picture.
    case visible
    /// Every sheet; a sheet taller than its format as several pictures of about that format.
    case document
}

/// One picture for the review.
struct ReviewImage: Sendable {
    /// 0-based, in the order sent.
    let index: Int
    /// The sheet the picture comes from (for the visible area: the one in its middle).
    let sheetIndex: Int
    let jpeg: Data
    let pixelSize: CGSize
    /// Where the picture came from: maps its coordinates back onto the sheets.
    let capture: ReaderReviewCapture
}

// MARK: - Marks as the reader keeps them

enum ReaderReviewKind: String, Sendable {
    case error, hint, ok

    /// Anything unknown counts as a hint.
    init(loose value: String) {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "error": self = .error
        case "ok": self = .ok
        default: self = .hint
        }
    }
}

struct ReaderReviewMark: Equatable, Sendable {
    var id: String
    var sheetID: String
    /// The sheet's layout coordinates: x 0…1000 from its left edge, y from its top edge.
    var rect: CGRect
    var kind: ReaderReviewKind
    var text: String

    /// Follows a structural edit the way the ink does.
    func following(_ edit: CorrectionEdit) -> ReaderReviewMark {
        var moved = self
        (moved.sheetID, moved.rect) = edit.apply(sheetID: sheetID, rect: rect, stretch: false)
        return moved
    }
}

/// A place the correction mode points at (an example, a section, a finding, a correct line): anchored to a sheet
/// like a mark, never drawn by itself.
struct CorrectionRegion: Equatable, Sendable {
    var id: String
    var sheetID: String
    /// The sheet's layout coordinates.
    var rect: CGRect

    func following(_ edit: CorrectionEdit) -> CorrectionRegion {
        var moved = self
        (moved.sheetID, moved.rect) = edit.apply(sheetID: sheetID, rect: rect)
        return moved
    }
}

/// A structural edit as marks and regions see it (ReaderStructure.Result without the ink): room inserted or
/// removed inside a sheet, a sheet split in two, two parts joined. Reordering and adding sheets change nothing
/// here, since everything is anchored to sheet ids.
struct CorrectionEdit: Equatable, Sendable {
    struct Shift: Equatable, Sendable { var sheetID: String; var threshold: CGFloat; var delta: CGFloat }
    struct Split: Equatable, Sendable { var sheetID: String; var newSheetID: String; var at: CGFloat }
    struct Merge: Equatable, Sendable { var upperID: String; var lowerID: String; var upperHeight: CGFloat }

    var shift: Shift?
    var split: Split?
    var merge: Merge?

    /// A mark follows by its centre: below the threshold it moves with the room; centred below a cut it goes to the
    /// lower part (keeping its whole box); on a joined lower part it moves into the upper one. A region (`stretch`)
    /// follows what it covers: starting at or below the threshold it moves; reaching over it, its top stays and it
    /// grows (or shrinks, never above the threshold) with the room — an example the room was made in stays whole.
    func apply(sheetID: String, rect: CGRect, stretch: Bool = true) -> (String, CGRect) {
        var id = sheetID, r = rect
        if let shift, shift.sheetID == id {
            if stretch {
                if r.minY >= shift.threshold {
                    r.origin.y += shift.delta
                } else if r.maxY > shift.threshold {
                    r.size.height = max(shift.threshold - r.minY, r.height + shift.delta)
                }
            } else if r.midY >= shift.threshold {
                r.origin.y += shift.delta
            }
        }
        if let split, split.sheetID == id, r.midY >= split.at {
            id = split.newSheetID
            r.origin.y -= split.at
        }
        if let merge, merge.lowerID == id {
            id = merge.upperID
            r.origin.y += merge.upperHeight
        }
        return (id, r)
    }
}

/// The correction mode's regions under undo. They belong to the rounds of feedback.json, which undo does not touch, so
/// an undo step never takes away a region a review put there (the mode would lose the example it stands on and blur the
/// whole screen): of the regions now, those the step left as they are go back to where they were before it (a
/// structural edit undone); any other stays as it is (added or moved since, or added by the step: a review). Regions
/// the step removed (a deleted sheet) come back.
enum CorrectionRegionUndo {
    static func restore(current: [CorrectionRegion], after: [CorrectionRegion], before: [CorrectionRegion]) -> [CorrectionRegion] {
        let afterByID = Dictionary(after.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let beforeByID = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result = current.map { region -> CorrectionRegion in
            guard afterByID[region.id] == region, let earlier = beforeByID[region.id] else { return region }
            return earlier
        }
        let present = Set(current.map(\.id))
        result += before.filter { afterByID[$0.id] == nil && !present.contains($0.id) }
        return result
    }
}

struct ReaderReviewState: Equatable, Sendable {
    /// The layer is shown (in the reader, the screenshot and the export).
    var visible = false
    var marks: [ReaderReviewMark] = []
    /// The correction mode's regions.
    var regions: [CorrectionRegion] = []
}

/// `review.json`: the visibility of the layer, the marks and the correction mode's regions, anchored to sheet ids of
/// layout.json.
enum ReaderReviewStore {
    static func url(in directory: URL) -> URL { directory.appendingPathComponent("review.json") }

    private struct File: Codable {
        var version: Int
        var visible: Bool
        var marks: [Mark]
        /// Since the correction mode; older files have none (and older versions ignore them).
        var regions: [Region]?

        struct Region: Codable {
            var id: String
            var sheet: String
            var x: Double
            var y: Double
            var width: Double
            var height: Double
        }

        struct Mark: Codable {
            var id: String
            var sheet: String
            var x: Double
            var y: Double
            var width: Double
            var height: Double
            var kind: String
            var text: String
        }
    }

    static func encode(_ state: ReaderReviewState) -> Data? {
        let file = File(version: 1, visible: state.visible, marks: state.marks.map { mark in
            File.Mark(id: mark.id, sheet: mark.sheetID, x: Double(mark.rect.minX), y: Double(mark.rect.minY),
                      width: Double(mark.rect.width), height: Double(mark.rect.height), kind: mark.kind.rawValue, text: mark.text)
        }, regions: state.regions.isEmpty ? nil : state.regions.map { region in
            File.Region(id: region.id, sheet: region.sheetID, x: Double(region.rect.minX), y: Double(region.rect.minY),
                        width: Double(region.rect.width), height: Double(region.rect.height))
        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(file)
    }

    static func decode(_ data: Data) -> ReaderReviewState? {
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { return nil }
        let marks = file.marks.compactMap { mark -> ReaderReviewMark? in
            guard [mark.x, mark.y, mark.width, mark.height].allSatisfy(\.isFinite), mark.width >= 0, mark.height >= 0 else { return nil }
            return ReaderReviewMark(id: mark.id, sheetID: mark.sheet,
                                    rect: CGRect(x: mark.x, y: mark.y, width: mark.width, height: mark.height),
                                    kind: ReaderReviewKind(loose: mark.kind), text: mark.text)
        }
        let regions = (file.regions ?? []).compactMap { region -> CorrectionRegion? in
            guard [region.x, region.y, region.width, region.height].allSatisfy(\.isFinite), region.width >= 0, region.height >= 0
            else { return nil }
            return CorrectionRegion(id: region.id, sheetID: region.sheet,
                                    rect: CGRect(x: region.x, y: region.y, width: region.width, height: region.height))
        }
        return ReaderReviewState(visible: file.visible, marks: marks, regions: regions)
    }

    /// Nil if there is no review.json or it cannot be read.
    static func read(directory: URL) -> ReaderReviewState? {
        guard let data = try? Data(contentsOf: url(in: directory)) else { return nil }
        return decode(data)
    }

    static func hasMarks(directory: URL) -> Bool {
        !(read(directory: directory)?.marks.isEmpty ?? true)
    }
}

// MARK: - Pictures → sheets

/// Where a review picture came from, as things were when it was taken.
struct ReaderReviewCapture: Sendable {
    /// The document directory (pictures of another document are ignored).
    let documentPath: String
    /// The rect of document layout coordinates the picture shows.
    let shown: CGRect
    /// The sheets in the picture.
    let regions: [Region]

    struct Region: Sendable {
        let sheetID: String
        let kind: ReaderSheetKind
        /// The sheet's frame in document layout coordinates.
        let frame: CGRect
        /// Layout units per point of the sheet.
        let scale: CGFloat
        /// The part of the sheet in the picture, in the sheet's layout coordinates.
        let covered: CGRect
        /// The sheet's group if it was a part of a split sheet.
        var group: String?
        /// The sheet's group as one sheet (its parts in a row, as segments of a page; nil for blank
        /// sheets) and where in it the sheet starts (points) — to find content again in parts made or
        /// joined after the picture was taken.
        var groupSegments: [ReaderContentMap.Segment]?
        var groupOffset: CGFloat = 0

        /// Sheet `index` of `layout` as it is now.
        init(layout: ReaderLayout, geometry: ReaderGeometry, index: Int, covered: CGRect) {
            let sheet = layout.sheets[index]
            let frame = geometry.frames[index]
            sheetID = sheet.id
            kind = sheet.kind
            self.frame = frame.frame
            scale = frame.scale
            self.covered = covered
            group = sheet.group
            groupSegments = sheet.contentSegments
            if sheet.group != nil {
                let parts = ReaderReviewConverter.parts(of: sheet.group, id: sheet.id, kind: sheet.kind, in: layout)
                    .filter { $0 < geometry.frames.count }
                groupOffset = parts.prefix { $0 < index }.reduce(0) { $0 + geometry.frames[$1].size.height }
                if sheet.contentSegments != nil {
                    groupSegments = parts.flatMap { layout.sheets[$0].contentSegments ?? [] }
                }
            }
        }
    }
}

enum ReaderReviewConverter {
    struct Outcome {
        var marks: [ReaderReviewMark] = []
        /// Per sheet id, the areas the pictures cover now (sheet layout coordinates).
        var covered: [String: [CGRect]] = [:]
    }

    /// Claude's marks as sheet marks of the current layout. Marks on pictures that are not in `images`
    /// (or belong to another document), and marks that are empty once clamped to their picture, are
    /// dropped. A mark belongs to the sheet under its centre (the nearest one if that is a gap) — or, if
    /// that sheet was divided or joined since the picture was taken, to the part that holds that content now.
    static func convert(_ marks: [ReviewMark], images: [ReviewImage], documentPath: String,
                        layout: ReaderLayout, geometry: ReaderGeometry) -> Outcome {
        var pictures: [Int: ReviewImage] = [:]
        for image in images where image.capture.documentPath == documentPath { pictures[image.index] = image }

        var outcome = Outcome()
        for image in pictures.values {
            for region in image.capture.regions {
                guard let holders = Holders(region: region, layout: layout, geometry: geometry) else { continue }
                let top = holders.virtualY(of: region.covered.minY)
                let bottom = holders.virtualY(of: region.covered.maxY)
                for part in holders.parts {
                    // The share of the covered range on this sheet (an empty range only where it lies).
                    let low = max(top, part.start), high = min(bottom, part.start + part.height)
                    guard high > low || (bottom <= top && top >= part.start && top <= part.start + part.height) else { continue }
                    outcome.covered[layout.sheets[part.index].id, default: []].append(
                        CGRect(x: region.covered.minX, y: (low - part.start) * part.scale, width: region.covered.width,
                               height: max(high - low, 0) * part.scale))
                }
            }
        }
        for mark in marks {
            guard let image = pictures[mark.image],
                  let box = ReaderReviewMapping.clampedBox(x: mark.x, y: mark.y, width: mark.width, height: mark.height)
            else { continue }
            let rect = ReaderReviewMapping.layoutRect(of: box, in: image.capture.shown)
            guard let region = region(under: rect, in: image.capture.regions),
                  let holders = Holders(region: region, layout: layout, geometry: geometry) else { continue }
            var local = rect.offsetBy(dx: -region.frame.minX, dy: -region.frame.minY)
            let place = holders.place(holders.virtualY(of: local.midY))
            let frame = geometry.frames[place.index]
            local.origin.y += place.y - local.midY
            let onSheet = local.intersection(CGRect(origin: .zero, size: frame.frame.size))
            guard !onSheet.isNull, onSheet.width > 0, onSheet.height > 0 else { continue }
            outcome.marks.append(ReaderReviewMark(id: UUID().uuidString, sheetID: layout.sheets[place.index].id, rect: onSheet,
                                                  kind: ReaderReviewKind(loose: mark.kind),
                                                  text: mark.text.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return outcome
    }

    /// The sheets of `layout` (indices, in order) that belong to the group `group` — or are the sheet
    /// `id` or the sheet the group is named after —, of the same page as `kind` (or blank like it).
    static func parts(of group: String?, id: String, kind: ReaderSheetKind, in layout: ReaderLayout) -> [Int] {
        layout.sheets.indices.filter { index in
            let sheet = layout.sheets[index]
            guard sheet.id == id || (group != nil && (sheet.group == group || sheet.id == group)) else { return false }
            switch (sheet.kind, kind) {
            case let (.page(a, _), .page(b, _)): return a == b
            case (.blank, .blank): return true
            default: return false
            }
        }
    }

    /// The sheets that hold now what a captured sheet showed — itself, the parts it was split into since,
    /// or the sheet it was joined into — taken as one sheet (their content in a row, in points), and how
    /// a y on the captured sheet maps onto it (identity unless room was inserted or resized meanwhile).
    struct Holders {
        struct Part {
            let index: Int
            /// Points from the top of the row.
            let start: CGFloat
            let height: CGFloat
            /// Layout units per point of the sheet.
            let scale: CGFloat
        }

        let parts: [Part]
        private let region: ReaderReviewCapture.Region
        private let segments: [ReaderContentMap.Segment]?

        init?(region: ReaderReviewCapture.Region, layout: ReaderLayout, geometry: ReaderGeometry) {
            let key = region.group ?? region.sheetID
            let indices = ReaderReviewConverter.parts(of: key, id: region.sheetID, kind: region.kind, in: layout)
                .filter { $0 < geometry.frames.count }
            guard !indices.isEmpty, region.scale > 0 else { return nil }
            var parts: [Part] = []
            var start: CGFloat = 0
            for index in indices {
                let frame = geometry.frames[index]
                parts.append(Part(index: index, start: start, height: frame.size.height, scale: frame.scale))
                start += frame.size.height
            }
            self.parts = parts
            self.region = region
            segments = region.groupSegments == nil ? nil : indices.flatMap { layout.sheets[$0].contentSegments ?? [] }
        }

        /// A y on the captured sheet (its layout units) → points on the row now.
        func virtualY(of y: CGFloat) -> CGFloat {
            let old = region.groupOffset + y / region.scale
            guard let before = region.groupSegments, let now = segments else { return old }
            return ReaderContentMap.map(old, from: before, to: now)
        }

        /// The sheet a point of the row lies on and its y there (layout units); the boundary between two
        /// parts belongs to the lower one.
        func place(_ y: CGFloat) -> (index: Int, y: CGFloat) {
            let part = parts.last { $0.start <= y } ?? parts[0]
            return (part.index, min(max(y - part.start, 0), part.height) * part.scale)
        }
    }

    private static func region(under rect: CGRect, in regions: [ReaderReviewCapture.Region]) -> ReaderReviewCapture.Region? {
        let y = rect.midY
        if let containing = regions.first(where: { $0.frame.minY <= y && y <= $0.frame.maxY }) { return containing }
        func distance(_ region: ReaderReviewCapture.Region) -> CGFloat {
            y < region.frame.minY ? region.frame.minY - y : y - region.frame.maxY
        }
        return regions.min { distance($0) < distance($1) }
    }
}


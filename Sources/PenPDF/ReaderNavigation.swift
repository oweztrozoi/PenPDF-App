//
//  ReaderNavigation.swift
//  PenPDF
//
//  How far the reader zooms out and how far the column of sheets moves sideways, and the names of exported
//  pages. Pure (Foundation only), so it can be checked off the device; the reader applies it (Reader.swift).
//
//  • "Weitestes Herauszoomen" (settings.max_zoom_out, 1/2/3/4/6/8/10): the smallest zoom is the lower of the old
//    limit (0.5 × fit width) and the zoom at which that many sheets of the document's typical height (the median)
//    stand one below the other in the screen's height. 1, the default, is the old limit in portrait and a whole
//    page in landscape: the setting only ever widens the range, never narrows it. The sheets stay in one column.
//  • "Frei bewegen" (settings.free_move, off by default): no directional lock, and a column narrower than fit
//    width can be dragged sideways — the narrower it is, the further: by up to the amount it is narrower than fit
//    width on each side, at most so far that its far edge reaches the middle of the screen (it always covers the
//    screen's vertical centre line, never leaves the screen). At fit width and wider the edges are as without it.
//    The column stands in the middle when a document is positioned and after a size change; the offset is not
//    stored (a reopened document is centred).
//

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum ReaderZoomOut {
    /// Sheets that fit into the screen's height at the smallest zoom.
    static let choices = [1, 2, 3, 4, 6, 8, 10]
    static let standard = 1
    /// The limit before the setting: half of fit width.
    static let relativeToFit: CGFloat = 0.5
    /// Never smaller than this share of fit width, whatever the sheets are like.
    static let floorRelativeToFit: CGFloat = 0.01

    /// The setting as stored (UserDefaults, the configuration file): one of `choices`; anything else (missing, a
    /// boolean, text, another number) is the standard.
    static func pages(from value: Any?) -> Int {
        guard let value else { return standard }
        var number: Double?
        if let int = value as? Int, !(value is Bool) {
            number = Double(int)
        }
        if let object = value as? NSNumber {
            number = CFGetTypeIDCompat.isBool(object) ? nil : object.doubleValue
        }
        guard let number, number.isFinite, number == number.rounded(), let pages = Int(exactly: number),
              choices.contains(pages) else { return standard }
        return pages
    }

    /// The height (layout units) the limit is worked out with: the median of the sheets' heights, so a few odd
    /// sheets (a part, a long sheet with room inserted) do not decide it; an A4 page without sheets.
    static func typicalHeight(_ heights: [CGFloat]) -> CGFloat {
        let valid = heights.filter { $0.isFinite && $0 > 0 }.sorted()
        guard !valid.isEmpty else { return 1000 * 841.89 / 595.28 }
        let middle = valid.count / 2
        return valid.count % 2 == 1 ? valid[middle] : (valid[middle - 1] + valid[middle]) / 2
    }

    /// The smallest zoom (points per layout unit): `fit` is the zoom at fit width, `sheetHeight` the typical
    /// height (layout units), `viewportHeight` the screen's height the sheets have (points), `gap` the layout gap
    /// between sheets.
    static func minimumZoom(fit: CGFloat, pages: Int, sheetHeight: CGFloat, viewportHeight: CGFloat,
                            gap: CGFloat) -> CGFloat {
        let old = fit * relativeToFit
        let count = CGFloat(choices.contains(pages) ? pages : standard)
        let content = count * sheetHeight + (count - 1) * max(gap, 0)
        guard fit > 0, fit.isFinite, content > 0, content.isFinite, viewportHeight > 0, viewportHeight.isFinite else { return old }
        return max(min(old, viewportHeight / content), fit * floorRelativeToFit)
    }
}

enum ReaderFreeMove {
    /// The horizontal content inset (each side, points) for a column `columnWidth` points wide on a screen
    /// `viewWidth` wide with the usual `margin`: centred while narrower than the screen, the margin when wider;
    /// with `free` the extra travel of a narrow column (see the top of this file) on top.
    static func horizontalInset(viewWidth: CGFloat, columnWidth: CGFloat, margin: CGFloat, free: Bool) -> CGFloat {
        let centred = (viewWidth - columnWidth) / 2
        guard free else { return max(margin, centred) }
        // How much narrower than fit width the column is; no extra travel at fit width and wider.
        let slack = max(0, viewWidth - 2 * margin - columnWidth)
        let travel = min(max(columnWidth, 0) / 2, slack)
        return max(margin, centred + travel)
    }

    /// The content offsets x a scroll view with this inset allows.
    static func offsetRange(viewWidth: CGFloat, columnWidth: CGFloat, inset: CGFloat) -> ClosedRange<CGFloat> {
        let minimum = -inset
        return minimum...max(minimum, columnWidth + inset - viewWidth)
    }

    /// The offset x at which the column stands in the middle of the screen.
    static func centredOffset(viewWidth: CGFloat, columnWidth: CGFloat) -> CGFloat {
        -(viewWidth - columnWidth) / 2
    }

    /// Whether the column is narrower than fit width (then it is centred when the document is positioned).
    static func isNarrow(viewWidth: CGFloat, columnWidth: CGFloat, margin: CGFloat) -> Bool {
        columnWidth < viewWidth - 2 * margin - 0.5
    }
}

enum ReaderPageNames {
    /// 1-based sheet numbers compacted: "3", "3–5", "1, 3–5, 8" (any order, duplicates count once).
    static func ranges(_ numbers: [Int]) -> String {
        let sorted = Array(Set(numbers)).sorted()
        var parts: [String] = []
        var index = 0
        while index < sorted.count {
            var end = index
            while end + 1 < sorted.count, sorted[end + 1] == sorted[end] + 1 { end += 1 }
            parts.append(end > index ? "\(sorted[index])–\(sorted[end])" : "\(sorted[index])")
            index = end + 1
        }
        return parts.joined(separator: ", ")
    }

    /// The longest file name the file systems take, in UTF-8 bytes.
    static let maxFileNameBytes = 255

    /// The file name of an export of some sheets: "<Dokument> – Seite 3.pdf", "<Dokument> – Seiten 3–5.pdf",
    /// "<Dokument> – Seiten 1, 3–5.pdf"; a list too long for a name becomes "<Dokument> – 12 Seiten.pdf".
    /// Characters a file name cannot hold become "-"; an empty name is "Dokument". The document's name is cut (whole
    /// characters, at most 120) so that the whole name stays within `maxFileNameBytes`, umlauts, CJK and emoji
    /// included.
    static func exportFileName(document: String, numbers: [Int]) -> String {
        var name = document.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".pdf") { name = String(name.dropLast(4)).trimmingCharacters(in: .whitespaces) }
        name = String(name.map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 })
        while name.hasPrefix(".") { name.removeFirst() }
        let count = Set(numbers).count
        let list = ranges(numbers)
        let pages: String
        if count == 1 {
            pages = tr("Seite \(list)")
        } else if list.count <= 40 {
            pages = tr("Seiten \(list)")
        } else {
            pages = tr("\(count) Seiten")
        }
        let suffix = " – \(pages).pdf"
        name = prefix(of: name, characters: 120, bytes: maxFileNameBytes - fileNameBytes(suffix)).trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = tr("Dokument") }
        return "\(name)\(suffix)"
    }

    /// Bytes of `text` in a file name: UTF-8, decomposed as some file systems store it (an umlaut takes 3, not 2).
    static func fileNameBytes(_ text: String) -> Int {
        text.decomposedStringWithCanonicalMapping.utf8.count
    }

    /// The longest beginning of `text` of whole characters within both limits.
    private static func prefix(of text: String, characters: Int, bytes: Int) -> String {
        var result = ""
        var used = 0
        for character in text.prefix(characters) {
            let size = fileNameBytes(String(character))
            guard used + size <= bytes else { break }
            used += size
            result.append(character)
        }
        return result
    }
}

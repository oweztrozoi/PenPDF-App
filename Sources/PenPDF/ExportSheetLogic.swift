import Foundation

//  The export sheet ("Exportieren …", ExportSheetView.swift) as data, Foundation only (checked off the device:
//  Tests/DriveSync, phase "export-logic"): what is exported (the whole document, sheets from–to, the sheets chosen in the
//  overview), as what (PDF with notes, PDF without notes, only the notes, pictures), with which parts, the file names,
//  and the options PDFExport.writeAnnotatedPDF draws with. The choices are remembered (UserDefaults "exportSettings").

/// What PDFExport.writeAnnotatedPDF draws. The default is everything, exactly as before (the copy with notes for Drive,
/// "Dokument teilen").
struct PDFExportOptions: Equatable, Sendable {
    /// The strokes.
    var ink = true
    /// The PDF pages, blank sheets and room as the document shows them; false: only what lies on them (`notesOnly`).
    var pageContent = true
    var stickers = true
    /// Claude's marks of a review (when they are shown).
    var reviewMarks = true
    /// Blank sheets and inserted room in their colour and with their template; false: white, no lines.
    var paper = true
    /// The table of contents as the PDF's bookmarks (outline.json, else the PDF's own outline).
    var bookmarks = true
    /// Without page content: the pages white (true) or left transparent.
    var whiteBackground = true
    /// Only the sheets at these positions (0-based); nil: all (or `sheetIDs` of the call).
    var sheetRange: ClosedRange<Int>?

    static let full = PDFExportOptions()
}

enum ExportFormat: String, CaseIterable, Codable, Sendable {
    case annotated, original, notesOnly, images

    var title: String {
        switch self {
        case .annotated: return tr("PDF mit Notizen")
        case .original: return tr("PDF ohne Notizen")
        case .notesOnly: return tr("Nur Notizen")
        case .images: return tr("Bilder")
        }
    }

    var detail: String {
        switch self {
        case .annotated: return tr("Die Seiten mit allem, was darauf geschrieben ist.")
        case .original: return tr("Die Seiten in der Reihenfolge des Dokuments, ohne Striche, Sticker und Markierungen.")
        case .notesOnly: return tr("Nur die Striche (und Sticker), ohne die Seiten darunter.")
        case .images: return tr("Ein Bild je Seite, mit Notizen.")
        }
    }

    var isPDF: Bool { self != .images }
}

enum ExportImageType: String, CaseIterable, Codable, Sendable {
    case png, jpeg

    var fileExtension: String { self == .png ? "png" : "jpg" }
    var title: String { self == .png ? "PNG" : "JPEG" }
}

/// What is exported.
enum ExportScope: Equatable, Sendable {
    case all
    /// Sheets from–to, 1-based as the overview numbers them.
    case range(ClosedRange<Int>)
    /// The sheets chosen in the overview (ids).
    case selection([String])
}

/// The choices of the sheet, remembered between exports.
struct ExportSettings: Codable, Equatable, Sendable {
    static let key = "exportSettings"
    static let resolutions = [72, 150, 300]

    var format: ExportFormat = .annotated
    var imageType: ExportImageType = .png
    /// Dots per inch of pictures.
    var resolution = 150
    var stickers = true
    var reviewMarks = true
    var paper = true
    var bookmarks = true
    /// "Nur Notizen": on white (else transparent).
    var whiteBackground = true

    init() {}

    private enum CodingKeys: String, CodingKey {
        case format, imageType, resolution, stickers, reviewMarks, paper, bookmarks, whiteBackground
    }

    /// Lenient: whatever does not read is the default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = ExportSettings()
        format = (try? c.decode(ExportFormat.self, forKey: .format)) ?? base.format
        imageType = (try? c.decode(ExportImageType.self, forKey: .imageType)) ?? base.imageType
        let dpi = (try? c.decode(Int.self, forKey: .resolution)) ?? base.resolution
        resolution = Self.resolutions.contains(dpi) ? dpi : base.resolution
        stickers = (try? c.decode(Bool.self, forKey: .stickers)) ?? base.stickers
        reviewMarks = (try? c.decode(Bool.self, forKey: .reviewMarks)) ?? base.reviewMarks
        paper = (try? c.decode(Bool.self, forKey: .paper)) ?? base.paper
        bookmarks = (try? c.decode(Bool.self, forKey: .bookmarks)) ?? base.bookmarks
        whiteBackground = (try? c.decode(Bool.self, forKey: .whiteBackground)) ?? base.whiteBackground
    }

    static func load(_ data: Data?) -> ExportSettings {
        guard let data, let settings = try? JSONDecoder().decode(ExportSettings.self, from: data) else { return ExportSettings() }
        return settings
    }

    var data: Data? { try? JSONEncoder().encode(self) }

    /// What the PDF is drawn with for `format` (pictures are drawn from a PDF with notes).
    func options(sheetRange: ClosedRange<Int>?) -> PDFExportOptions {
        var options = PDFExportOptions()
        options.sheetRange = sheetRange
        switch format {
        case .annotated, .images:
            options.stickers = stickers
            options.reviewMarks = reviewMarks
            options.paper = paper
            options.bookmarks = format == .annotated && bookmarks
        case .original:
            options.ink = false
            options.stickers = false
            options.reviewMarks = false
            options.paper = paper
            options.bookmarks = bookmarks
        case .notesOnly:
            options.pageContent = false
            options.paper = false
            options.stickers = stickers
            options.reviewMarks = reviewMarks
            options.whiteBackground = whiteBackground
            options.bookmarks = bookmarks
        }
        return options
    }

    /// Which switches mean something for the format.
    var offersStickers: Bool { format != .original }
    var offersReviewMarks: Bool { format != .original }
    var offersPaper: Bool { format != .notesOnly }
    var offersBookmarks: Bool { format.isPDF }
}

enum ExportRangeLogic {
    /// The sheets (0-based positions) of `scope` in a document of `count` sheets, nil when there are none. A range is
    /// clamped to the document; one that lies wholly outside it is none.
    static func positions(_ scope: ExportScope, count: Int, ids: [String] = []) -> [Int]? {
        guard count > 0 else { return nil }
        switch scope {
        case .all: return Array(0..<count)
        case let .range(range):
            let low = max(range.lowerBound, 1), high = min(range.upperBound, count)
            guard low <= high else { return nil }
            return Array((low - 1)...(high - 1))
        case let .selection(chosen):
            let set = Set(chosen)
            let found = ids.indices.filter { set.contains(ids[$0]) }
            return found.isEmpty ? nil : found
        }
    }

    /// "von" and "bis" as typed: numbers in any order, clamped to 1…count; nil when either is no number.
    static func range(from: String, to: String, count: Int) -> ClosedRange<Int>? {
        guard count > 0, let a = Int(from.trimmingCharacters(in: .whitespaces)), let b = Int(to.trimmingCharacters(in: .whitespaces)) else { return nil }
        let low = min(max(min(a, b), 1), count), high = min(max(max(a, b), 1), count)
        return low...high
    }
}

enum ExportNaming {
    /// Characters a file name cannot hold become "-", leading dots go, an empty name is `fallback`; cut to whole
    /// characters so that name and extension stay within the file systems' 255 bytes.
    static func clean(_ name: String, fallback: String = tr("Dokument"), reserve: Int = 0) -> String {
        var text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        text = String(text.map { "/:\\".contains($0) || $0.isNewline || $0 == "\0" ? "-" : $0 })
        while text.hasPrefix(".") { text.removeFirst() }
        let limit = max(ReaderPageNames.maxFileNameBytes - reserve, 20)
        var cut = ""
        for character in text {
            if cut.utf8.count + String(character).utf8.count > limit || cut.count >= 150 { break }
            cut.append(character)
        }
        cut = cut.trimmingCharacters(in: .whitespaces)
        return cut.isEmpty ? fallback : cut
    }

    /// The name without ".pdf" (any case) at its end.
    static func base(_ name: String) -> String {
        var text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        for ext in [".pdf", ".png", ".jpg", ".jpeg"] where text.lowercased().hasSuffix(ext) {
            text = String(text.dropLast(ext.count)).trimmingCharacters(in: .whitespaces)
        }
        return text
    }

    /// The name the sheet proposes (without extension): the document's, "– Seiten 3–5" for a part, "(Original)" or
    /// "(Notizen)" for those formats.
    static func suggested(document: String, numbers: [Int]?, total: Int, format: ExportFormat) -> String {
        var name: String
        if let numbers, !numbers.isEmpty, Set(numbers).count < total {
            name = base(ReaderPageNames.exportFileName(document: document, numbers: numbers))
        } else {
            name = clean(base(document), reserve: 30)
        }
        switch format {
        case .original: name += tr(" (ohne Notizen)")
        case .notesOnly: name += tr(" (nur Notizen)")
        case .annotated, .images: break
        }
        return name
    }

    /// The PDF's file name for what was typed (or proposed).
    static func pdfName(_ typed: String, fallback: String) -> String {
        clean(base(typed).isEmpty ? fallback : base(typed), reserve: 4) + ".pdf"
    }

    /// The picture of page `page` (1-based) of `pages`: "Name – Seite 03.png" (numbers as long as the largest).
    static func imageName(_ typed: String, page: Int, pages: Int, type: ExportImageType) -> String {
        let digits = String(max(pages, 1)).count
        let number = String(repeating: "0", count: max(0, digits - String(page).count)) + String(page)
        let suffix = pages > 1 ? tr(" – Seite \(number)") : ""
        return clean(base(typed), reserve: suffix.utf8.count + 5) + suffix + "." + type.fileExtension
    }

    /// `name` unless taken: "Name 2.pdf", "Name 3.pdf" … (case does not matter, as in the Files app).
    static func unique(_ name: String, taken: Set<String>) -> String {
        let lower = Set(taken.map { $0.lowercased() })
        guard lower.contains(name.lowercased()) else { return name }
        let dot = name.lastIndex(of: ".")
        let stem = dot.map { String(name[..<$0]) } ?? name
        let ext = dot.map { String(name[$0...]) } ?? ""
        var counter = 2
        while lower.contains("\(stem) \(counter)\(ext)".lowercased()) { counter += 1 }
        return "\(stem) \(counter)\(ext)"
    }
}

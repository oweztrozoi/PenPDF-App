import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

//  Stickers on sheets: the model, their size and place, how they follow structural edits, how layout.json carries them,
//  and their image files in the document directory. Foundation only, so it is checked off the device.
//
//  • A sticker belongs to one sheet (ReaderSheet.stickers, in drawing order: the last on top). Centre and size are
//    shares of the sheet's WIDTH, y from the sheet's top — the units the ink lives in (layout units / 1000), so a sticker
//    keeps its place and shape when room is inserted below or above it and the sheet's height changes.
//  • It follows its sheet as the ink does: moved with it (reorder), shifted by inserted or resized room when its centre
//    lies at or below the cut, into the lower part of a divided sheet when its centre lies below the cut (the rule of
//    the ink: the part its centre lies in), back when the parts are joined; gone with a deleted sheet (undo brings it).
//  • Its picture is a PNG in `<document>/stickers/<32 hex>.png`, named by its content (SHA-256), shared by identical
//    stickers. Pictures are never removed from a document (small; older copies of the notes may name them), so a copy
//    put back (NotesBackup) finds them. A missing picture draws nothing.
//  • Default size ("Sticker-Standardgröße"): a share of the sheet's area (width × height of its format), the
//    picture's aspect kept, so a sticker covers the same share of any format.

struct ReaderSticker: Equatable, Sendable {
    var id: String
    /// File name in the document's stickers folder.
    var image: String
    /// Centre and size in shares of the sheet's width (y from its top).
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    /// The correction mode's sketch it was laid from (CorrectionSketch.key): the card's button takes exactly this one
    /// off the sheet again. Nil for every other sticker (and for a duplicate of a sketch).
    var sketch: String? = nil

    /// Where it lies in layout coordinates, on a sheet at `frame`.
    func rect(in frame: CGRect) -> CGRect {
        let unit = Double(frame.width)
        return CGRect(x: Double(frame.minX) + (x - width / 2) * unit, y: Double(frame.minY) + (y - height / 2) * unit,
                      width: width * unit, height: height * unit)
    }
}

enum ReaderStickerGeometry {
    static let sizeKey = "stickerSize"
    /// Share of the sheet's area a new sticker takes, and its range.
    static let defaultShare = 0.03
    static let shareRange = 0.005...0.25
    /// Smallest and largest side, in shares of the sheet's width.
    static let minSide = 0.01
    static let maxSide = 2.0
    /// Most stickers on one sheet.
    static let maxPerSheet = 200
    /// Largest y kept from a file (shares of the width: a sheet 100 widths long).
    static let maxY = 100.0

    static func clampShare(_ value: Any?) -> Double {
        let number = (value as? Double) ?? (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
        guard let number, number.isFinite else { return defaultShare }
        return min(max(number, shareRange.lowerBound), shareRange.upperBound)
    }

    /// Width and height (shares of the sheet's width) of a picture of `imageSize` covering `share` of the sheet's area
    /// (`format`: width × height in points), its aspect kept; never more than 95 % of either side.
    static func defaultSize(share: Double, imageSize: CGSize, format: CGSize) -> (width: Double, height: Double) {
        let share = min(max(share.isFinite ? share : defaultShare, shareRange.lowerBound), shareRange.upperBound)
        let sheetWidth = max(Double(format.width), 1), sheetHeight = max(Double(format.height), 1)
        var aspect = Double(imageSize.width) / max(Double(imageSize.height), 1)
        if !aspect.isFinite || aspect <= 0 { aspect = 1 }
        aspect = min(max(aspect, 0.05), 20)
        let area = share * sheetWidth * sheetHeight
        var width = (area * aspect).squareRoot()
        var height = width / aspect
        let fit = min(1, 0.95 * sheetWidth / width, 0.95 * sheetHeight / height)
        width *= fit
        height *= fit
        return (max(width / sheetWidth, minSide), max(height / sheetWidth, minSide))
    }

    // MARK: A fixed size of its own ("Größe auf dem Blatt")

    /// A pack's picture may have a width on the sheet of its own, in millimetres (StickerStore, pack.json "sizes");
    /// without one it gets the default size above.
    static let fixedWidthRange = 3.0...400.0

    /// A stored width (millimetres), clamped; nil when there is none or it is no number.
    static func fixedWidth(_ value: Any?) -> Double? {
        let number = (value as? Double) ?? (value as? NSNumber)?.doubleValue
        guard let number, number.isFinite, number > 0 else { return nil }
        return min(max(number, fixedWidthRange.lowerBound), fixedWidthRange.upperBound)
    }

    /// Width and height (shares of the sheet's width) of a picture of `imageSize` that is `widthMM` wide on a sheet of
    /// `format` (points, 1/72 inch), its aspect kept; never more than 95 % of either side.
    static func fixedSize(widthMM: Double, imageSize: CGSize, format: CGSize) -> (width: Double, height: Double) {
        let mm = fixedWidth(widthMM) ?? 40
        let sheetWidth = max(Double(format.width), 1), sheetHeight = max(Double(format.height), 1)
        var aspect = Double(imageSize.width) / max(Double(imageSize.height), 1)
        if !aspect.isFinite || aspect <= 0 { aspect = 1 }
        aspect = min(max(aspect, 0.05), 20)
        var width = mm * 72 / 25.4
        var height = width / aspect
        let fit = min(1, 0.95 * sheetWidth / width, 0.95 * sheetHeight / height)
        width *= fit
        height *= fit
        return (max(width / sheetWidth, minSide), max(height / sheetWidth, minSide))
    }

    /// The size a new sticker gets: its own width if it has one, else the default share.
    static func newSize(fixedWidthMM: Double?, share: Double, imageSize: CGSize, format: CGSize) -> (width: Double, height: Double) {
        if let mm = fixedWidthMM.flatMap(fixedWidth) { return fixedSize(widthMM: mm, imageSize: imageSize, format: format) }
        return defaultSize(share: share, imageSize: imageSize, format: format)
    }

    /// The sticker with its centre on the sheet (`sheetHeight`: the sheet's height in shares of its width) and its sides
    /// in range, aspect kept.
    static func clamped(_ sticker: ReaderSticker, sheetHeight: Double) -> ReaderSticker {
        var s = sticker
        let height = max(sheetHeight.isFinite ? sheetHeight : 1, 0.01)
        if !(s.width.isFinite && s.width > 0) { s.width = 0.1 }
        if !(s.height.isFinite && s.height > 0) { s.height = 0.1 }
        let larger = max(s.width, s.height), smaller = min(s.width, s.height)
        var factor = 1.0
        if larger > maxSide { factor = maxSide / larger }
        if smaller * factor < minSide { factor = minSide / smaller }
        s.width = min(max(s.width * factor, minSide), maxSide)
        s.height = min(max(s.height * factor, minSide), maxSide)
        s.x = min(max(s.x.isFinite ? s.x : 0.5, 0), 1)
        s.y = min(max(s.y.isFinite ? s.y : 0, 0), height)
        return s
    }
}

/// Which placed sticker a touch is on, and the reader's conversion between screen and layout. Screen: the reader's view
/// in points; layout point p is on screen at p · zoom − offset (`offset`: the content offset from the layout origin).
enum ReaderStickerHit {
    /// Room around a sticker that still counts as on it (screen points).
    static let margin: CGFloat = 12
    /// A sticker smaller on screen than this is hit as if it were this large (screen points).
    static let minTarget: CGFloat = 44

    struct Sheet: Equatable {
        var frame: CGRect
        var stickers: [ReaderSticker]
    }

    static func layoutPoint(_ screen: CGPoint, zoom: CGFloat, offset: CGPoint) -> CGPoint {
        let zoom = zoom > 0 && zoom.isFinite ? zoom : 1
        return CGPoint(x: (screen.x + offset.x) / zoom, y: (screen.y + offset.y) / zoom)
    }

    static func screenRect(_ rect: CGRect, zoom: CGFloat, offset: CGPoint) -> CGRect {
        CGRect(x: rect.minX * zoom - offset.x, y: rect.minY * zoom - offset.y, width: rect.width * zoom, height: rect.height * zoom)
    }

    /// The sticker's touch area in layout coordinates at `zoom`.
    static func area(_ rect: CGRect, zoom: CGFloat) -> CGRect {
        let zoom = zoom > 0 && zoom.isFinite ? zoom : 1
        let dx = max(margin, (minTarget - rect.width * zoom) / 2) / zoom
        let dy = max(margin, (minTarget - rect.height * zoom) / 2) / zoom
        return rect.insetBy(dx: -dx, dy: -dy)
    }

    /// The sticker under `point` (layout coordinates): the topmost one it lies on (the last of its sheet), else the
    /// nearest whose touch area holds it (equally near: the topmost). Sheet index and sticker index.
    static func sticker(at point: CGPoint, sheets: [Sheet], zoom: CGFloat) -> (sheet: Int, sticker: Int)? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        var best: (sheet: Int, sticker: Int, distance: CGFloat)?
        for (index, sheet) in sheets.enumerated() {
            for position in sheet.stickers.indices.reversed() {
                let rect = sheet.stickers[position].rect(in: sheet.frame)
                if rect.contains(point) { return (index, position) }
                guard area(rect, zoom: zoom).contains(point) else { continue }
                let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
                let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
                let distance = (dx * dx + dy * dy).squareRoot()
                if best.map({ distance < $0.distance }) ?? true { best = (index, position, distance) }
            }
        }
        return best.map { ($0.sheet, $0.sticker) }
    }
}

/// What the app says after stickers were taken in: "Stickerpaket „Name“ importiert: 24 Sticker", what was skipped and
/// why, or why nothing came in. Foundation only, so it is checked off the device.
enum StickerImportReport {
    enum Failure: CaseIterable, Equatable, Sendable {
        case unreadable, notPicture, noPictures, noneReadable, encrypted, tooLarge, zip64, notZip, tooManyEntries, tooLargeUnpacked
    }

    /// Why a file in an archive was left out.
    enum Skip: Int, CaseIterable, Comparable, Sendable {
        case encrypted, method, tooLarge, damaged, notPicture

        static func < (a: Skip, b: Skip) -> Bool { a.rawValue < b.rawValue }

        var text: String {
            switch self {
            case .encrypted: return tr("verschlüsselt")
            case .method: return tr("unbekannte Kompression")
            case .tooLarge: return tr("zu groß")
            case .damaged: return tr("beschädigt")
            case .notPicture: return tr("kein lesbares Bild")
            }
        }
    }

    struct Pack: Equatable, Sendable {
        var id: String
        var name: String
        var count: Int
    }

    /// One file taken in (or not).
    struct File: Equatable, Sendable {
        var name: String
        var packs: [Pack] = []
        var skipped: [Skip: Int] = [:]
        var failure: Failure?
    }

    struct Message: Equatable, Sendable {
        var text: String
        /// What was skipped, and failures beside successes.
        var detail: String?
        /// Nothing came in.
        var failed: Bool
        /// The pack to show ("Anzeigen"): the first that came in.
        var pack: String?
    }

    static func reason(_ failure: Failure) -> String {
        switch failure {
        case .unreadable: return tr("Datei nicht lesbar")
        case .notPicture: return tr("Kein lesbares Bild")
        case .noPictures: return tr("Keine Bilder im Archiv gefunden")
        case .noneReadable: return tr("Kein Bild im Archiv ließ sich lesen")
        case .encrypted: return tr("Archiv ist verschlüsselt")
        case .tooLarge: return tr("Datei zu groß (höchstens 200 MB)")
        case .zip64: return tr("ZIP64 wird nicht unterstützt")
        case .notZip: return tr("Kein lesbares ZIP-Archiv")
        case .tooManyEntries: return tr("Zu viele Dateien im Archiv (höchstens 500)")
        case .tooLargeUnpacked: return tr("Entpackt zu groß (höchstens 200 MB)")
        }
    }

    /// "3 übersprungen (2 verschlüsselt, 1 zu groß)", nil when nothing was.
    static func skippedText(_ skipped: [Skip: Int]) -> String? {
        let total = skipped.values.reduce(0, +)
        guard total > 0 else { return nil }
        let parts = skipped.filter { $0.value > 0 }.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key.text)" }
        return tr("\(total) übersprungen (\(parts.joined(separator: ", ")))")
    }

    static func stickers(_ count: Int) -> String { count == 1 ? tr("1 Sticker") : tr("\(count) Sticker") }

    static func message(_ files: [File]) -> Message {
        // Single pictures all go to the same pack ("Eigene"): counted once.
        var packs: [Pack] = []
        for pack in files.flatMap(\.packs) where pack.count > 0 {
            if let index = packs.firstIndex(where: { $0.id == pack.id }) { packs[index].count += pack.count } else { packs.append(pack) }
        }
        let added = packs.reduce(0) { $0 + $1.count }
        var skipped: [Skip: Int] = [:]
        for file in files { skipped.merge(file.skipped, uniquingKeysWith: +) }
        let failures = files.filter { $0.failure != nil }
        var details: [String] = []
        if let line = skippedText(skipped) { details.append(line) }
        for file in failures {
            details.append(tr("„\(file.name)“: \(reason(file.failure ?? .unreadable))"))
        }
        guard added > 0 else {
            let text: String
            if failures.count == 1, let file = failures.first {
                text = tr("„\(file.name)“ nicht importiert: \(reason(file.failure ?? .unreadable))")
                details.removeLast()
            } else if failures.isEmpty {
                text = tr("Keine Sticker importiert: \(reason(.noPictures))")
            } else {
                text = tr("Keine Sticker importiert")
            }
            return Message(text: text, detail: details.isEmpty ? nil : details.joined(separator: " · "), failed: true, pack: nil)
        }
        let text = packs.count == 1 ? tr("Stickerpaket „\(packs[0].name)“ importiert: \(stickers(added))")
            : tr("\(packs.count) Pakete, \(stickers(added)) importiert")
        return Message(text: text, detail: details.isEmpty ? nil : details.joined(separator: " · "), failed: false, pack: packs.first?.id)
    }
}

/// How stickers follow the structural edits of ReaderStructure (units: layout units from the sheet's top, width 1000).
enum ReaderStickerMoves {
    private static var unit: Double { Double(ReaderLayoutMetrics.contentWidth) }

    /// Room inserted or resized: what is centred at or below `threshold` moves by `delta`.
    static func shifted(_ stickers: [ReaderSticker], threshold: CGFloat, delta: CGFloat) -> [ReaderSticker] {
        guard delta != 0, delta.isFinite else { return stickers }
        return stickers.map { sticker in
            guard sticker.y * unit >= Double(threshold) else { return sticker }
            var moved = sticker
            moved.y = max(0, sticker.y + Double(delta) / unit)
            return moved
        }
    }

    /// A sheet divided at `at`: stickers centred above stay, the others go to the lower part, as far higher up.
    static func split(_ stickers: [ReaderSticker], at: CGFloat) -> (upper: [ReaderSticker], lower: [ReaderSticker]) {
        var upper: [ReaderSticker] = [], lower: [ReaderSticker] = []
        let cut = Double(at) / unit
        for sticker in stickers {
            if sticker.y < cut {
                upper.append(sticker)
            } else {
                var moved = sticker
                moved.y = max(0, sticker.y - cut)
                lower.append(moved)
            }
        }
        return (upper, lower)
    }

    /// Two parts joined: the lower part's stickers below the upper part's, `upperHeight` further down, above them.
    static func joined(_ upper: [ReaderSticker], _ lower: [ReaderSticker], upperHeight: CGFloat) -> [ReaderSticker] {
        upper + lower.map { sticker in
            var moved = sticker
            moved.y = sticker.y + Double(upperHeight) / unit
            return moved
        }
    }
}

// MARK: - layout.json

extension ReaderLayoutFile {
    /// The stickers of a sheet as stored: read without ever failing; what cannot be a sticker is dropped, the rest clamped.
    struct StickerList: Codable {
        var stickers: [ReaderSticker]

        init(_ stickers: [ReaderSticker]) { self.stickers = stickers }

        struct Entry: Codable {
            var id: String?
            var image: String?
            var x: Double?
            var y: Double?
            var w: Double?
            var h: Double?
            var sketch: String?

            init(_ sticker: ReaderSticker) {
                id = sticker.id
                image = sticker.image
                x = Self.number(sticker.x)
                y = Self.number(sticker.y)
                w = Self.number(sticker.width)
                h = Self.number(sticker.height)
                sketch = sticker.sketch
            }

            private static func number(_ value: Double) -> Double { value.isFinite ? value : 0 }

            private enum CodingKeys: String, CodingKey { case id, image, x, y, w, h, sketch }

            init(from decoder: Decoder) throws {
                let c = try? decoder.container(keyedBy: CodingKeys.self)
                id = (try? c?.decode(String.self, forKey: .id)) ?? nil
                image = (try? c?.decode(String.self, forKey: .image)) ?? nil
                x = (try? c?.decode(Double.self, forKey: .x)) ?? nil
                y = (try? c?.decode(Double.self, forKey: .y)) ?? nil
                w = (try? c?.decode(Double.self, forKey: .w)) ?? nil
                h = (try? c?.decode(Double.self, forKey: .h)) ?? nil
                sketch = (try? c?.decode(String.self, forKey: .sketch)) ?? nil
            }

            var sticker: ReaderSticker? {
                guard let image, ReaderStickerFiles.isValidName(image),
                      let x, let y, let w, let h, x.isFinite, y.isFinite, w.isFinite, h.isFinite, w > 0, h > 0 else { return nil }
                let id = self.id.flatMap { $0.isEmpty || $0.count > 64 ? nil : $0 } ?? UUID().uuidString
                // A sketch's key: short, letters and digits only; anything else is no link (the sticker stays).
                let key = sketch.flatMap { key in
                    !key.isEmpty && key.count <= 64 && key.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.alphanumerics.contains($0) } ? key : nil
                }
                return ReaderStickerGeometry.clamped(ReaderSticker(id: id, image: image, x: x, y: y, width: w, height: h, sketch: key),
                                                     sheetHeight: ReaderStickerGeometry.maxY)
            }
        }

        init(from decoder: Decoder) throws {
            let entries = (try? decoder.singleValueContainer().decode([Entry?].self)) ?? []
            stickers = Array(entries.compactMap { $0?.sticker }.prefix(ReaderStickerGeometry.maxPerSheet))
        }

        func encode(to encoder: Encoder) throws {
            var single = encoder.singleValueContainer()
            try single.encode(stickers.map(Entry.init))
        }
    }
}

// MARK: - Picture files of a document

enum ReaderStickerFiles {
    static let folderName = "stickers"
    /// Most bytes of one picture, and most pictures carried in a copy with notes.
    static let maxBytes = 20 * 1024 * 1024
    static let maxFiles = 500

    static func folder(in directory: URL) -> URL { directory.appendingPathComponent(folderName, isDirectory: true) }

    static func url(_ name: String, in directory: URL) -> URL { folder(in: directory).appendingPathComponent(name) }

    /// 32 lower-case hex digits and ".png": the only names read or written.
    static func isValidName(_ name: String) -> Bool {
        guard name.count == 36, name.hasSuffix(".png") else { return false }
        return name.prefix(32).allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    static func name(for data: Data) -> String {
        GoogleAuth.sha256(data).prefix(16).map { String(format: "%02x", $0) }.joined() + ".png"
    }

    static func isPNG(_ data: Data) -> Bool {
        data.count > 8 && data.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    /// Puts a PNG into the document (once per content), with its animation when a pack has one. Returns its name.
    @discardableResult
    static func store(_ data: Data, in directory: URL, packs: StickerStore = .shared) throws -> String {
        let name = name(for: data)
        let target = url(name, in: directory)
        if !FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.createDirectory(at: folder(in: directory), withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
        }
        if let gif = StickerAnimation.name(forPNG: name), !FileManager.default.fileExists(atPath: url(gif, in: directory).path),
           let source = packs.animationURL(forPNG: name) {
            try? FileManager.default.copyItem(at: source, to: url(gif, in: directory))
        }
        return name
    }

    /// The picture names a layout.json names.
    static func referencedNames(inLayout data: Data) -> Set<String> {
        guard let file = try? JSONDecoder().decode(ReaderLayoutFile.self, from: data) else { return [] }
        return Set(file.sheets.flatMap { $0.stickers?.stickers ?? [] }.map(\.image))
    }

    /// The picture names a layout.json names, each once, in the order of its sheets and their stickers.
    static func orderedNames(inLayout data: Data) -> [String] {
        guard let file = try? JSONDecoder().decode(ReaderLayoutFile.self, from: data) else { return [] }
        var seen = Set<String>()
        return file.sheets.flatMap { $0.stickers?.stickers ?? [] }.map(\.image).filter { seen.insert($0).inserted }
    }

    /// Most bytes carried in a copy with notes, pictures and animations together.
    static let maxPayloadBytes = maxBytes * 10

    /// What a copy with notes carries, and what of the document did not fit.
    struct Payload {
        var files: [String: Data]?
        /// Pictures here that stay out (too many, too big, no room left): their stickers would be empty elsewhere.
        var missingPictures = 0
        /// Animations here that stay out: those stickers would be still elsewhere.
        var missingAnimations = 0

        var isComplete: Bool { missingPictures == 0 && missingAnimations == 0 }

        /// The words for the document's line when something stayed out.
        var warning: String? {
            if missingPictures > 0 {
                return tr("\(missingPictures) Bild(er) passten nicht in die Notizen-Kopie für Drive (zu groß). Diese Blätter wären nach dem Wiederherstellen leer.")
            }
            if missingAnimations > 0 {
                return tr("\(missingAnimations) Animation(en) passten nicht in die Notizen-Kopie für Drive; diese Sticker wären nach dem Wiederherstellen unbewegt.")
            }
            return nil
        }
    }

    /// The pictures a copy with notes carries: those the layout names that are here; nil when there are none.
    static func payload(layout: Data, directory: URL) -> [String: Data]? {
        payloadReport(layout: layout, directory: directory).files
    }

    /// The pictures first, in the order of the sheets (an earlier sheet before a later one), then their animations
    /// while there is room: an animation stays out before any picture does. What stays out is counted, never silent.
    static func payloadReport(layout: Data, directory: URL, limit: Int = maxPayloadBytes) -> Payload {
        var files: [String: Data] = [:]
        var report = Payload()
        var total = 0
        var carried: [String] = []
        for name in orderedNames(inLayout: layout) {
            guard let data = try? Data(contentsOf: url(name, in: directory)), isPNG(data) else { continue }
            guard data.count <= maxBytes, files.count < maxFiles, total + data.count <= limit else {
                report.missingPictures += 1
                continue
            }
            total += data.count
            files[name] = data
            carried.append(name)
        }
        for name in carried {
            guard let gif = StickerAnimation.name(forPNG: name), let animation = try? Data(contentsOf: url(gif, in: directory)),
                  StickerAnimation.isGIF(animation) else { continue }
            guard animation.count <= StickerAnimation.maxBytes, files.count < maxFiles, total + animation.count <= limit else {
                report.missingAnimations += 1
                continue
            }
            total += animation.count
            files[gif] = animation
        }
        report.files = files.isEmpty ? nil : files
        return report
    }

    /// Writes the pictures of a copy with notes into the document: only valid names, only PNGs, bounded. The number
    /// written.
    @discardableResult
    static func restore(_ files: [String: Data]?, into directory: URL) -> Int {
        var written = 0
        for (name, data) in (files ?? [:]).sorted(by: { $0.key < $1.key }).prefix(maxFiles) {
            guard isValidName(name) && isPNG(data) && data.count <= maxBytes
                    || StickerAnimation.isValidName(name) && StickerAnimation.isGIF(data) && data.count <= StickerAnimation.maxBytes else { continue }
            let target = url(name, in: directory)
            if FileManager.default.fileExists(atPath: target.path) { continue }
            do {
                try FileManager.default.createDirectory(at: folder(in: directory), withIntermediateDirectories: true)
                try data.write(to: target, options: .atomic)
                written += 1
            } catch {
                continue
            }
        }
        return written
    }
}

// MARK: - Recently used

enum StickerRecent {
    static let key = "stickerRecent"
    static let limit = 24

    /// `item` ("pack/file") in front, once, at most `limit`.
    static func noting(_ item: String, in list: [String]) -> [String] {
        Array(([item] + list.filter { $0 != item }).prefix(limit))
    }
}

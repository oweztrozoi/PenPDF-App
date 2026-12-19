import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

//  Taking stickers in (into StickerStore) and drawing them (ReaderSheetPainter, the reader's sheet views).
//
//  • Accepted: a .zip of pictures (PNG, JPEG, WebP, GIF, HEIC, SVG; a pack per folder when there are several, else one
//    named after the archive), a WhatsApp pack (.wastickers: a zip of WebP stickers with title.txt, author.txt and a
//    small tray PNG, which is left out), and single pictures or .svg files (pack "Eigene"). Animated WebP/GIF: the
//    first frame. Limits: StickerZip's (500 entries, 20 MB a picture, 200 MB unpacked), files up to 200 MB, pictures
//    up to 100 megapixels.
//  • Every picture is stored as PNG, longest edge at most 1024 px, transparency kept; an SVG (StickerSVG.swift) is drawn
//    at that size.

enum StickerImport {
    static let maxLongEdge = 1024
    static let maxFileBytes = 200 * 1024 * 1024
    static let maxPixels = 100_000_000

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "bmp", "tif", "tiff"]
    static let archiveExtensions: Set<String> = ["zip", "wastickers"]

    static let wastickersType = UTType("at.penpdf.wastickers") ?? UTType(filenameExtension: "wastickers", conformingTo: .zip) ?? .zip
    /// What the sticker importer offers in the Files app.
    static var contentTypes: [UTType] { [.zip, wastickersType, .image, .png, .jpeg, .webP, .gif, .svg] }

    typealias Report = StickerImportReport

    static func isStickerFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return imageExtensions.contains(ext) || archiveExtensions.contains(ext) || ext == "svg"
    }

    // MARK: Pictures

    /// A picture as stored: PNG, first frame, longest edge at most 1024 px, transparency kept. Nil if it is none.
    static func normalizedPNG(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return nil }
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            guard width > 0, height > 0, width.multipliedReportingOverflow(by: height).partialValue <= maxPixels else { return nil }
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxLongEdge,
                                        kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return png(of: image)
    }

    /// The animation of a GIF or animated WebP as a GIF within StickerAnimation's bounds: the original bytes when
    /// they fit, else drawn anew (frames picked, at most `maxEdge`); nil for a still picture or one that stays too large.
    static func animatedGIF(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count >= 2 else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        guard width > 0, height > 0, width.multipliedReportingOverflow(by: height).partialValue <= maxPixels else { return nil }
        if StickerAnimation.isGIF(data), StickerAnimation.fits(bytes: data.count, frames: count, width: width, height: height) { return data }
        let kept = StickerAnimation.keptFrames(count)
        let delays = StickerAnimation.keptDelays((0..<count).map { frameDelay(source, $0) }, kept: kept)
        let size = StickerAnimation.scaled(width: width, height: height)
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.gif.identifier as CFString, kept.count, nil) else { return nil }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: max(size.width, size.height)]
        for (index, frame) in kept.enumerated() {
            let added: Bool = autoreleasepool {
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, frame, options as CFDictionary) else { return false }
                let delay = delays[index]
                CGImageDestinationAddImage(destination, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay,
                                                                                                  kCGImagePropertyGIFUnclampedDelayTime: delay]] as CFDictionary)
                return true
            }
            guard added else { return nil }
        }
        guard CGImageDestinationFinalize(destination), output.length <= StickerAnimation.maxBytes else { return nil }
        return output as Data
    }

    /// One frame's time in a GIF or WebP.
    static func frameDelay(_ source: CGImageSource, _ index: Int) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        if let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
            return StickerAnimation.delay(unclamped: (gif[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber)?.doubleValue,
                                          clamped: (gif[kCGImagePropertyGIFDelayTime] as? NSNumber)?.doubleValue)
        }
        if let webp = properties?[kCGImagePropertyWebPDictionary] as? [CFString: Any] {
            return StickerAnimation.delay(unclamped: (webp[kCGImagePropertyWebPUnclampedDelayTime] as? NSNumber)?.doubleValue,
                                          clamped: (webp[kCGImagePropertyWebPDelayTime] as? NSNumber)?.doubleValue)
        }
        return StickerAnimation.defaultDelay
    }

    static func png(of image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// Pixel size of a picture, without decoding it.
    static func pixelSize(_ data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    /// An SVG drawn into a transparent picture, longest edge `longEdge`.
    static func rasterize(_ picture: SVGPicture, longEdge: Int = maxLongEdge) -> CGImage? {
        let box = picture.viewBox
        guard box.width > 0, box.height > 0 else { return nil }
        let scale = Double(longEdge) / max(box.width, box.height)
        let width = max(1, Int((box.width * scale).rounded())), height = max(1, Int((box.height * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // viewBox, y down, onto the bitmap (y up).
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        context.translateBy(x: -CGFloat(box.x), y: -CGFloat(box.y))
        for (index, shape) in picture.shapes.enumerated() {
            // Texts written before this shape (CorrectionSketchView.swift).
            for text in picture.texts where text.order == index { drawText(text, in: context) }
            let path = CGMutablePath()
            var open = false
            for segment in shape.segments {
                switch segment {
                case let .move(p):
                    path.move(to: CGPoint(x: p.x, y: p.y))
                    open = true
                case let .line(p):
                    if open { path.addLine(to: CGPoint(x: p.x, y: p.y)) }
                case let .quad(a, p):
                    if open { path.addQuadCurve(to: CGPoint(x: p.x, y: p.y), control: CGPoint(x: a.x, y: a.y)) }
                case let .cubic(a, b, p):
                    if open {
                        path.addCurve(to: CGPoint(x: p.x, y: p.y), control1: CGPoint(x: a.x, y: a.y), control2: CGPoint(x: b.x, y: b.y))
                    }
                case .close:
                    if open { path.closeSubpath() }
                }
            }
            if let fill = shape.fill {
                context.setFillColor(CGColor(srgbRed: fill.red, green: fill.green, blue: fill.blue, alpha: fill.alpha))
                context.addPath(path)
                context.fillPath(using: shape.evenOdd ? .evenOdd : .winding)
            }
            if let stroke = shape.stroke {
                context.setStrokeColor(CGColor(srgbRed: stroke.red, green: stroke.green, blue: stroke.blue, alpha: stroke.alpha))
                context.setLineWidth(CGFloat(min(shape.strokeWidth, max(box.width, box.height))))
                context.setLineCap(shape.lineCap == "round" ? .round : shape.lineCap == "square" ? .square : .butt)
                context.setLineJoin(shape.lineJoin == "round" ? .round : shape.lineJoin == "bevel" ? .bevel : .miter)
                context.setLineDash(phase: 0, lengths: shape.dash.map { CGFloat($0) })
                context.addPath(path)
                context.strokePath()
            }
        }
        for text in picture.texts where text.order >= picture.shapes.count { drawText(text, in: context) }
        return context.makeImage()
    }

    static func svgPNG(_ text: String) -> Data? {
        guard let picture = StickerSVG.parse(text), let image = rasterize(picture) else { return nil }
        return png(of: image)
    }

    // MARK: Files

    /// Takes a file in: what came in, what was skipped and why, or why nothing did. Any thread (the store locks itself).
    static func importFile(at url: URL, into store: StickerStore = .shared) -> Report.File {
        let ext = url.pathExtension.lowercased()
        let name = url.deletingPathExtension().lastPathComponent
        var file = Report.File(name: url.lastPathComponent)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maxFileBytes else {
            file.failure = .tooLarge
            return file
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            file.failure = .unreadable
            return file
        }
        guard data.count <= maxFileBytes else {
            file.failure = .tooLarge
            return file
        }
        if archiveExtensions.contains(ext) || (data.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]) && !imageExtensions.contains(ext)) {
            importArchive(data, name: name, whatsApp: ext == "wastickers", into: store, file: &file)
            return file
        }
        let png = ext == "svg" ? svgPNG(String(decoding: data.prefix(StickerSVG.maxBytes), as: UTF8.self)) : normalizedPNG(data)
        let animation = ext == "gif" || ext == "webp" ? animatedGIF(data) : nil
        guard let png, (try? store.add(png, toPack: StickerStore.ownPack, name: "Eigene", animation: animation)) != nil else {
            file.failure = .notPicture
            return file
        }
        file.packs = [Report.Pack(id: StickerStore.ownPack, name: tr("Eigene"), count: 1)]
        return file
    }

    private static func importArchive(_ data: Data, name: String, whatsApp: Bool, into store: StickerStore, file: inout Report.File) {
        let archive: StickerZip.Archive
        do {
            archive = try StickerZip.Archive(data: data)
        } catch {
            switch error as? StickerZip.Failure {
            case .zip64?: file.failure = .zip64
            case .tooManyEntries?: file.failure = .tooManyEntries
            case .tooLarge?: file.failure = .tooLargeUnpacked
            default: file.failure = .notZip
            }
            return
        }
        var title = StickerStore.cleanName(name)
        if let item = archive.items.first(where: { $0.components.last?.lowercased() == "title.txt" }),
           let text = try? archive.extract(item, maxBytes: 4096) {
            let clean = StickerStore.cleanName(String(decoding: text, as: UTF8.self))
            if !clean.isEmpty { title = clean }
        }
        let pictures = archive.items.filter { item in
            let ext = item.pathExtension
            let last = item.components.last ?? ""
            // macOS leaves "._name" files and a __MACOSX folder in zips.
            return (imageExtensions.contains(ext) || ext == "svg") && !last.hasPrefix(".") && !item.components.contains("__MACOSX")
        }
        guard !pictures.isEmpty else {
            file.failure = .noPictures
            return
        }
        let hasWebP = pictures.contains { $0.pathExtension == "webp" }
        // One pack per folder when the pictures lie in several, else one named after the archive.
        let folders = Dictionary(grouping: pictures) { $0.components.dropLast().joined(separator: "/") }
        let keys = folders.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var skipped: [Report.Skip: Int] = [:]
        for key in keys {
            let items = (folders[key] ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let packName = keys.count > 1 ? (StickerStore.cleanName(key.split(separator: "/").last.map(String.init) ?? "").nonEmpty ?? title) : title
            let packID = UUID().uuidString
            let now = Date()
            var added = 0
            for item in items {
                autoreleasepool {
                    let raw: Data
                    do {
                        raw = try archive.extract(item)
                    } catch {
                        let reason: Report.Skip
                        switch error as? StickerZip.Skip {
                        case .encrypted?: reason = .encrypted
                        case .method?: reason = .method
                        case .tooLarge?: reason = .tooLarge
                        default: reason = .damaged
                        }
                        skipped[reason, default: 0] += 1
                        return
                    }
                    let ext = item.pathExtension
                    if whatsApp || hasWebP, ext == "png" {
                        // The tray icon of a WhatsApp pack: small, beside the WebP stickers, or named so.
                        let small = pixelSize(raw).map { max($0.width, $0.height) <= 128 } ?? false
                        if small || (item.components.last?.lowercased().contains("tray") ?? false) { return }
                    }
                    let png = ext == "svg" ? svgPNG(String(decoding: raw.prefix(StickerSVG.maxBytes), as: UTF8.self)) : normalizedPNG(raw)
                    let animation = ext == "gif" || ext == "webp" ? animatedGIF(raw) : nil
                    guard let png, (try? store.add(png, toPack: packID, name: packName, now: now, notify: false, animation: animation)) != nil else {
                        skipped[.notPicture, default: 0] += 1
                        return
                    }
                    added += 1
                }
            }
            if added > 0 { file.packs.append(Report.Pack(id: packID, name: packName, count: added)) }
        }
        store.notify()
        file.skipped = skipped
        if file.packs.isEmpty {
            let encrypted = skipped[.encrypted] ?? 0
            file.failure = encrypted > 0 && encrypted == skipped.values.reduce(0, +) ? .encrypted : .noneReadable
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Drawing placed stickers

/// The pictures of placed stickers, decoded once (the same picture object for every sticker showing it, so a PDF
/// holds it once).
enum ReaderStickerArt {
    private final class Box {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()

    /// A sticker's picture (`name` in the document `directory`), nil if it is missing or unreadable.
    static func image(_ name: String, in directory: URL) -> CGImage? {
        guard ReaderStickerFiles.isValidName(name) else { return nil }
        let url = ReaderStickerFiles.url(name, in: directory)
        let key = url.path as NSString
        if let box = cache.object(forKey: key) { return box.image }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        cache.setObject(Box(image), forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    /// A sticker's picture turned dark as the dark sheet is (a scanned page on a dark sheet, ReaderInvert.stickerIsPage),
    /// kept beside the light one in the cache. Nil if it is missing or unreadable.
    static func darkImage(_ name: String, in directory: URL, tint: Double) -> CGImage? {
        guard let light = image(name, in: directory) else { return nil }
        let key = (ReaderStickerFiles.url(name, in: directory).path + "#dark-\(tint)") as NSString
        if let box = cache.object(forKey: key) { return box.image }
        guard let dark = ReaderInvertImage.darkened(light, photos: [], pointSize: CGSize(width: light.width, height: light.height), tint: tint)
        else { return nil }
        cache.setObject(Box(dark), forKey: key, cost: dark.bytesPerRow * dark.height)
        return dark
    }

    struct Placed {
        /// In sheet points (y down from the sheet's top).
        let rect: CGRect
        let image: CGImage
    }

    /// The stickers of `sheet` (`size`: the sheet in points) as they are drawn; missing pictures left out.
    static func placed(_ sheet: ReaderSheet, size: CGSize, directory: URL?) -> [Placed] {
        guard let directory, !sheet.stickers.isEmpty else { return [] }
        let unit = Double(size.width)
        return sheet.stickers.compactMap { sticker in
            guard let image = image(sticker.image, in: directory) else { return nil }
            let rect = CGRect(x: (sticker.x - sticker.width / 2) * unit, y: (sticker.y - sticker.height / 2) * unit,
                              width: sticker.width * unit, height: sticker.height * unit)
            return Placed(rect: rect, image: image)
        }
    }

    /// Draws them into `context`, whose space is the sheet in points, y down.
    static func draw(_ stickers: [Placed], in context: CGContext, clip: CGRect) {
        for sticker in stickers where sticker.rect.intersects(clip) {
            context.saveGState()
            context.interpolationQuality = .high
            // An image is drawn with its top row at the rect's larger y: flipped, so that it lands upright in y down.
            context.translateBy(x: sticker.rect.minX, y: sticker.rect.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(sticker.image, in: CGRect(origin: .zero, size: sticker.rect.size))
            context.restoreGState()
        }
    }
}

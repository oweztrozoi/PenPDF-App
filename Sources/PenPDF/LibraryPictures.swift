import Foundation
import ImageIO
import PencilKit
import SwiftUI
import UIKit

//  The library's pictures, never read in a view's body: each picture view asks for its picture in a task, the file
//  is read and scaled down to the size shown off the main thread (ImageIO, decoded at once), and kept in memory with
//  a limit. The cards of "Weitermachen" show the page last seen, drawn with its ink like the tile's picture
//  (PDFExport.thumbnail), one after the other and only for those three; until it is there, the tile's picture.
//  Nothing here writes a file.

enum LibraryPictures {
    /// Decoded pictures by file, date and size; the system empties it when memory runs low.
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 48 << 20
        return cache
    }()
    /// The last picture of a file at a size, whatever its date: shown at once while the current one is looked up.
    private static let last: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 24 << 20
        return cache
    }()

    /// The picture last shown for `url` at `pixels`, without reading anything.
    static func remembered(_ url: URL, pixels: Int) -> UIImage? {
        last.object(forKey: "\(url.path)#\(pixels)" as NSString)
    }

    /// The picture at `url`, its longer side at most `pixels`; nil when there is none. Off the main thread.
    static func load(_ url: URL, pixels: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let date = attributes[.modificationDate] as? Date else { return nil }
            let key = "\(url.path)#\(date.timeIntervalSince1970)#\(pixels)" as NSString
            if let image = cache.object(forKey: key) { return image }
            guard let image = downsampled(url, pixels: pixels) else { return nil }
            let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
            cache.setObject(image, forKey: key, cost: cost)
            last.setObject(image, forKey: "\(url.path)#\(pixels)" as NSString, cost: cost)
            return image
        }.value
    }

    private static func downsampled(_ url: URL, pixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(16, pixels),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    // MARK: The page last seen

    private static let pages: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 16 << 20
        return cache
    }()

    /// The sheet the reader opens on, with its ink, `width` points wide; nil when it cannot be drawn (then the tile's
    /// picture stands in). Drawn once per state of the document (`key`), one at a time.
    static func page(_ files: DocFiles, sheet: Int, key: String, width: CGFloat, scale: CGFloat) async -> UIImage? {
        let cacheKey = "\(key)#\(Int(width))" as NSString
        if let image = pages.object(forKey: cacheKey) { return image }
        guard let image = await PagePainter.shared.draw(files, sheet: sheet, width: width, scale: scale) else { return nil }
        pages.setObject(image, forKey: cacheKey, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
        return image
    }

    /// One drawing at a time: three large PDFs opened together would slow the start.
    private actor PagePainter {
        static let shared = PagePainter()

        func draw(_ files: DocFiles, sheet index: Int, width: CGFloat, scale: CGFloat) -> UIImage? {
            guard width >= 1, !Task.isCancelled, let source = try? ReaderPDFSource(url: files.original) else { return nil }
            let sizes = (0..<source.pageCount).map { source.displaySize(ofPage: $0) }
            let pageSize: (Int) -> CGSize = { index in index >= 0 && index < sizes.count ? sizes[index] : ReaderLayoutMetrics.a4 }
            guard let snapshot = try? ReaderStorage.read(directory: files.dir, pageCount: source.pageCount, pageSize: pageSize,
                                                         requireConsistency: true),
                  let drawing = snapshot.drawing,
                  index >= 0, index < snapshot.layout.sheets.count else { return nil }
            let geometry = ReaderGeometry(layout: snapshot.layout, pageSize: pageSize)
            guard index < geometry.frames.count else { return nil }
            let frame = geometry.frames[index]
            let sheet = snapshot.layout.sheets[index]
            return ReaderSheetImageRenderer.image(painter: ReaderSheetPainter(sheet: sheet, size: frame.size, source: source, directory: files.dir),
                                                  frame: frame,
                                                  strokes: ReaderInkEditor.strokes(of: drawing, intersecting: frame.frame),
                                                  width: width.rounded(.down), scale: scale > 0 ? scale : 2)
        }
    }
}

// MARK: Views

/// A document's picture (its tile's thumb.png), letterboxed; a page symbol until it is there.
struct LibraryThumbnail: View {
    @Environment(\.appLanguage) private var appLanguage
    let url: URL
    /// The longer side in points, as shown.
    let points: CGFloat
    /// LibraryIndex.pictures: a change looks again.
    let revision: Int
    @State private var image: UIImage?

    init(url: URL, points: CGFloat, revision: Int) {
        self.url = url
        self.points = points
        self.revision = revision
        _image = State(initialValue: LibraryPictures.remembered(url, pixels: Self.pixels(points)))
    }

    /// Every iPad draws at twice the points.
    static func pixels(_ points: CGFloat) -> Int { max(16, Int((points * 2).rounded(.up))) }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "doc.text")
                    .font(.system(size: max(14, points * 0.22)))
                    .foregroundStyle(.tertiary)
            }
        }
        .task(id: "\(url.path)#\(revision)") {
            if let loaded = await LibraryPictures.load(url, pixels: Self.pixels(points)) {
                image = loaded
            }
        }
        .accessibilityHidden(true)
    }
}

/// The page the reader opens on, for a card of "Weitermachen": drawn anew when the page or the notes changed; until
/// then, and when it cannot be drawn, the document's tile picture.
struct LibraryPagePicture: View {
    @Environment(\.appLanguage) private var appLanguage
    let doc: Doc
    let files: DocFiles
    let points: CGFloat
    let revision: Int
    @Environment(\.displayScale) private var displayScale
    @State private var page: UIImage?
    @State private var shownKey = ""

    private var key: String {
        "\(doc.id.uuidString)#\(doc.lastPage)#\(doc.changeCounter)#\(doc.lastChanged?.timeIntervalSince1970 ?? 0)"
    }

    var body: some View {
        ZStack {
            if let page, shownKey == key {
                Image(uiImage: page).resizable().scaledToFit()
            } else {
                LibraryThumbnail(url: files.thumbnail, points: points, revision: revision)
            }
        }
        .task(id: key) {
            // The first sheet is the tile's picture already.
            guard doc.lastPage > 0 else { return }
            let wanted = key
            if let image = await LibraryPictures.page(files, sheet: doc.lastPage, key: wanted, width: points * 0.75, scale: displayScale) {
                page = image
                shownKey = wanted
            }
        }
        .accessibilityHidden(true)
    }
}

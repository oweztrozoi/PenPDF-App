import CoreGraphics
import Foundation
import UIKit

//  What a scan session hands out: one PDF for a new document (each page its picture, JPEG or 1 bit, and the pages set
//  anew as text), or PNGs for sheets laid into an open document. Page by page, each inside an autorelease pool; the
//  file is written to a place of its own and only handed on when it is complete.

enum ScanExport {
    enum Problem: LocalizedError {
        case unreadablePage(Int)
        case unwritable

        var errorDescription: String? {
            switch self {
            case let .unreadablePage(number): return tr("Seite \(number) ließ sich nicht lesen. Lösche sie oder nimm sie neu auf.")
            case .unwritable: return tr("Das PDF konnte nicht geschrieben werden (Speicher voll?).")
            }
        }
    }

    /// Writes the PDF to `url`. `progress` hears of each page done (on this thread). Throws, leaving no file behind.
    static func writePDF(_ pages: [ScanPage], folder: URL, crop: Bool, format: ScanPageFormat, placement: RewritePlacement,
                         title: String, to url: URL, progress: (Int, Int) -> Void = { _, _ in }) throws {
        var box = CGRect(origin: .zero, size: ScanGeometry.a4)
        let info: [CFString: Any] = [kCGPDFContextTitle: title, kCGPDFContextCreator: "PenPDF"]
        guard let context = CGContext(url as CFURL, mediaBox: &box, info as CFDictionary) else { throw Problem.unwritable }
        let outputs = ScanPageList.outputs(pages, placement: placement)
        var closed = false
        do {
            for (done, output) in outputs.enumerated() {
                try autoreleasepool {
                    switch output {
                    case let .picture(index):
                        guard let rendered = ScanImaging.render(pages[index], folder: folder, crop: crop),
                              let image = rendered.cgImage else { throw Problem.unreadablePage(index + 1) }
                        let size = rendered.size
                        let place = ScanGeometry.page(width: size.width, height: size.height, format: format)
                        var media = CGRect(origin: .zero, size: place.page)
                        context.beginPDFPage([kCGPDFContextMediaBox: NSData(bytes: &media, length: MemoryLayout<CGRect>.size)] as CFDictionary)
                        if format == .a4 {
                            context.setFillColor(UIColor.white.cgColor)
                            context.fill(media)
                        }
                        // y down → the PDF's y up.
                        let rect = CGRect(x: place.image.minX, y: place.page.height - place.image.maxY, width: place.image.width, height: place.image.height)
                        context.interpolationQuality = .high
                        context.draw(image, in: rect)
                        context.endPDFPage()
                    case let .rewrite(index):
                        for page in RewriteRender.pages(pages[index].rewrite ?? []) {
                            var media = CGRect(origin: .zero, size: RewriteRender.page)
                            context.beginPDFPage([kCGPDFContextMediaBox: NSData(bytes: &media, length: MemoryLayout<CGRect>.size)] as CFDictionary)
                            context.saveGState()
                            context.translateBy(x: 0, y: media.height)
                            context.scaleBy(x: 1, y: -1)
                            RewriteRender.draw(page, in: context)
                            context.restoreGState()
                            context.endPDFPage()
                        }
                    }
                }
                progress(done + 1, outputs.count)
            }
            context.closePDF()
            closed = true
        } catch {
            if !closed { context.closePDF() }
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        guard (LibraryStore.fileSize(url) ?? 0) > 0 else {
            try? FileManager.default.removeItem(at: url)
            throw Problem.unwritable
        }
    }

    /// A sheet for an open document: its PNG, the sheet's size in points, and where the picture covers it (y down).
    struct Sheet {
        var png: URL
        var size: CGSize
        var picture: CGRect
    }

    /// The pages' pictures alone (cut out, turned, in their mode; no page around them, nothing set anew) as PNGs in
    /// `out`, for laying onto the sheet one is on: at most ScanGeometry.onSheetLongEdge, never the camera's size.
    static func pictures(_ pages: [ScanPage], folder: URL, crop: Bool, into out: URL,
                         progress: (Int, Int) -> Void = { _, _ in }) throws -> [URL] {
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var urls: [URL] = []
        for (index, page) in pages.enumerated() {
            try autoreleasepool {
                guard let rendered = ScanImaging.render(page, folder: folder, crop: crop, longEdge: ScanGeometry.onSheetLongEdge(for: page.mode)),
                      let png = rendered.png else { throw Problem.unreadablePage(index + 1) }
                let url = out.appendingPathComponent(UUID().uuidString + ".png")
                try png.write(to: url, options: .atomic)
                urls.append(url)
            }
            progress(index + 1, pages.count)
        }
        return urls
    }

    /// The pages as PNGs in `out` (one file per sheet; pages set anew as pictures of their A4 pages). A tall picture
    /// goes onto A4 (a sheet with its picture is at most ScanGeometry.maxSheetAspect widths tall).
    static func sheets(_ pages: [ScanPage], folder: URL, crop: Bool, format: ScanPageFormat, placement: RewritePlacement,
                       into out: URL, progress: (Int, Int) -> Void = { _, _ in }) throws -> [Sheet] {
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let outputs = ScanPageList.outputs(pages, placement: placement)
        var sheets: [Sheet] = []
        for (done, output) in outputs.enumerated() {
            try autoreleasepool {
                switch output {
                case let .picture(index):
                    guard let rendered = ScanImaging.render(pages[index], folder: folder, crop: crop, longEdge: ScanGeometry.insertLongEdge(for: pages[index].mode)),
                          let png = rendered.png else { throw Problem.unreadablePage(index + 1) }
                    let size = rendered.size
                    let place = ScanGeometry.page(width: size.width, height: size.height, format: format, maxAspect: ScanGeometry.maxSheetAspect)
                    let url = out.appendingPathComponent(UUID().uuidString + ".png")
                    try png.write(to: url, options: .atomic)
                    sheets.append(Sheet(png: url, size: place.page, picture: place.image))
                case let .rewrite(index):
                    for image in RewriteRender.images(pages[index].rewrite ?? []) {
                        guard let png = ScanImaging.png(image) else { throw Problem.unwritable }
                        let url = out.appendingPathComponent(UUID().uuidString + ".png")
                        try png.write(to: url, options: .atomic)
                        sheets.append(Sheet(png: url, size: RewriteRender.page, picture: CGRect(origin: .zero, size: RewriteRender.page)))
                    }
                }
            }
            progress(done + 1, outputs.count)
        }
        return sheets
    }
}

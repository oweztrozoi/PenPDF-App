import CoreImage
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers
import Vision

//  The pictures of a scan session (ScanLogic.swift): taken in from the camera, the photo library or the Files app as
//  JPEGs of at most ScanGeometry.maxLongEdge on disk (read through ImageIO's thumbnails, so a 48-megapixel photo is
//  never decoded whole), the document found in a photo (Vision) and straightened (Core Image), turned, filtered
//  (ScanFilter on a grey copy), and handed out as what a PDF page or a sheet in the reader takes. One page at a time,
//  each inside an autorelease pool: 50 and more pages never sit in memory together.

enum ScanImaging {
    enum Problem: LocalizedError {
        case unreadable(String)
        case unwritable

        var errorDescription: String? {
            switch self {
            case let .unreadable(name): return tr("„\(name)“ ist kein Bild, das sich lesen lässt.")
            case .unwritable: return tr("Das Bild konnte nicht zwischengespeichert werden (Speicher voll?).")
            }
        }
    }

    // MARK: Taking pictures in

    /// A picture file (photo library, Files app; HEIC, JPEG, PNG …) as a JPEG in `folder`, upright (its EXIF
    /// orientation applied), longest edge at most `longEdge`. The file's name and the pixel size.
    static func ingest(fileAt url: URL, into folder: URL, longEdge: Int = ScanGeometry.maxLongEdge) throws -> (file: String, width: Int, height: Int) {
        let shown = url.lastPathComponent
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { throw Problem.unreadable(shown) }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: longEdge]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw Problem.unreadable(shown) }
        return try store(image, in: folder)
    }

    /// A page of the document camera (a UIImage, often 3000 pixels and more) brought down and stored.
    static func ingest(_ image: UIImage, into folder: URL, longEdge: Int = ScanGeometry.maxLongEdge) throws -> (file: String, width: Int, height: Int) {
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let target = ScanGeometry.scaled(width: Int(pixels.width), height: Int(pixels.height), longEdge: longEdge)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: target.width, height: target.height)
        let drawn = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let cgImage = drawn.cgImage else { throw Problem.unwritable }
        return try store(cgImage, in: folder)
    }

    private static func store(_ image: CGImage, in folder: URL) throws -> (file: String, width: Int, height: Int) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = UUID().uuidString + ".jpg"
        guard let data = jpeg(image, quality: 0.9) else { throw Problem.unwritable }
        try data.write(to: folder.appendingPathComponent(name), options: .atomic)
        return (name, image.width, image.height)
    }

    static func load(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    // MARK: Finding the document

    /// The document in a photo (Vision's document segmentation, else its rectangle detection): nil when none is found
    /// clearly or it fills nearly the whole picture anyway.
    static func detectDocument(in image: CGImage) -> ScanQuad? {
        func quad(_ observation: VNRectangleObservation?) -> ScanQuad? {
            guard let o = observation, o.confidence >= 0.5 else { return nil }
            let found = ScanQuad(topLeft: [Double(o.topLeft.x), Double(o.topLeft.y)], topRight: [Double(o.topRight.x), Double(o.topRight.y)],
                                 bottomRight: [Double(o.bottomRight.x), Double(o.bottomRight.y)],
                                 bottomLeft: [Double(o.bottomLeft.x), Double(o.bottomLeft.y)])
            return found.isValid && found.area >= 0.15 && found.area <= 0.97 ? found : nil
        }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let segmentation = VNDetectDocumentSegmentationRequest()
        if (try? handler.perform([segmentation])) != nil, let found = quad(segmentation.results?.first) { return found }
        let rectangles = VNDetectRectanglesRequest()
        rectangles.minimumAspectRatio = 0.3
        rectangles.maximumAspectRatio = 1
        rectangles.minimumSize = 0.3
        rectangles.maximumObservations = 1
        if (try? handler.perform([rectangles])) != nil, let found = quad(rectangles.results?.first) { return found }
        return nil
    }

    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    /// The part inside `quad` straightened (Core Image's perspective correction). Vision's corners are shares with y
    /// up, as Core Image counts.
    static func straightened(_ image: CGImage, quad: ScanQuad) -> CGImage? {
        guard quad.isValid, let filter = CIFilter(name: "CIPerspectiveCorrection") else { return nil }
        let w = Double(image.width), h = Double(image.height)
        func point(_ p: [Double]) -> CIVector { CIVector(x: p[0] * w, y: p[1] * h) }
        filter.setValue(CIImage(cgImage: image), forKey: kCIInputImageKey)
        filter.setValue(point(quad.topLeft), forKey: "inputTopLeft")
        filter.setValue(point(quad.topRight), forKey: "inputTopRight")
        filter.setValue(point(quad.bottomRight), forKey: "inputBottomRight")
        filter.setValue(point(quad.bottomLeft), forKey: "inputBottomLeft")
        guard let output = filter.outputImage, output.extent.width >= 16, output.extent.height >= 16,
              output.extent.width.isFinite, output.extent.height.isFinite else { return nil }
        return ciContext.createCGImage(output, from: output.extent.integral)
    }

    // MARK: Turning, filtering

    /// Turned by quarter turns clockwise.
    static func turned(_ image: CGImage, turns: Int) -> CGImage? {
        let turns = ((turns % 4) + 4) % 4
        guard turns != 0 else { return image }
        let w = image.width, h = image.height
        let (outW, outH) = turns % 2 == 0 ? (w, h) : (h, w)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        // Core Graphics counts y up: a clockwise turn on screen is a turn by -90° here.
        context.translateBy(x: CGFloat(outW) / 2, y: CGFloat(outH) / 2)
        context.rotate(by: -CGFloat(turns) * .pi / 2)
        context.draw(image, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)))
        return context.makeImage()
    }

    /// A grey copy (8 bits, row after row from the top).
    static func gray(_ image: CGImage) -> ScanGray? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = context.data else { return nil }
        let stride = context.bytesPerRow
        let bytes = data.bindMemory(to: UInt8.self, capacity: stride * h)
        var pixels = [UInt8](repeating: 0, count: w * h)
        pixels.withUnsafeMutableBufferPointer { out in
            for y in 0..<h {
                // The bitmap's first row is the picture's top.
                for x in 0..<w { out[y * w + x] = bytes[y * stride + x] }
            }
        }
        return ScanGray(width: w, height: h, pixels: pixels)
    }

    static func image(_ gray: ScanGray) -> CGImage? {
        guard gray.width > 0, gray.height > 0, let provider = CGDataProvider(data: Data(gray.pixels) as CFData) else { return nil }
        return CGImage(width: gray.width, height: gray.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: gray.width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Black and white as 1 bit per pixel: what a PDF keeps of it is a few dozen kilobytes a page.
    static func bitImage(_ gray: ScanGray) -> CGImage? {
        let packed = ScanFilter.packedBits(gray)
        guard gray.width > 0, gray.height > 0, let provider = CGDataProvider(data: Data(packed.data) as CFData) else { return nil }
        return CGImage(width: gray.width, height: gray.height, bitsPerComponent: 1, bitsPerPixel: 1, bytesPerRow: packed.bytesPerRow,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    static func jpeg(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    static func png(_ image: CGImage) -> Data? { StickerImport.png(of: image) }

    // MARK: A page as it goes out

    /// A page ready for a PDF or a sheet.
    enum Rendered {
        /// Colour or grey as JPEG bytes (a PDF keeps them as they are).
        case jpeg(Data, width: Int, height: Int)
        /// Grey filtered (aufgehellt, Schwarz-Weiß): the grey picture, written by the PDF as 8 or 1 bit.
        case gray(ScanGray, bits: Bool)

        var size: (width: Int, height: Int) {
            switch self {
            case let .jpeg(_, width, height): return (width, height)
            case let .gray(gray, _): return (gray.width, gray.height)
            }
        }

        var cgImage: CGImage? {
            switch self {
            case let .jpeg(data, _, _):
                guard let provider = CGDataProvider(data: data as CFData) else { return nil }
                return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            case let .gray(gray, bits): return bits ? ScanImaging.bitImage(gray) : ScanImaging.image(gray)
            }
        }

        /// As a PNG for a sheet in the reader: grey as 8-bit grey, black and white as 1 bit (a few hundred KB a page;
        /// 8-bit grey when that cannot be written).
        var png: Data? {
            switch self {
            case .jpeg: return cgImage.flatMap(ScanImaging.png)
            case let .gray(gray, bits):
                if bits, let png = ScanImaging.bitImage(gray).flatMap(ScanImaging.png) { return png }
                return ScanImaging.image(gray).flatMap(ScanImaging.png)
            }
        }
    }

    /// The page's picture: straightened when `crop` and it has a document found, turned, at most `longEdge`, in its
    /// mode. Nil when its file cannot be read.
    static func render(_ page: ScanPage, folder: URL, crop: Bool, longEdge: Int = ScanGeometry.maxLongEdge) -> Rendered? {
        autoreleasepool { () -> Rendered? in
            guard var image = load(folder.appendingPathComponent(page.file)) else { return nil }
            if crop, page.source == .photo, let quad = page.quad, let cut = straightened(image, quad: quad) { image = cut }
            if page.turns % 4 != 0, let turned = turned(image, turns: page.turns) { image = turned }
            let target = ScanGeometry.scaled(width: image.width, height: image.height, longEdge: longEdge)
            if target.width != image.width || target.height != image.height, let smaller = scaled(image, to: target) { image = smaller }
            switch page.mode {
            case .color:
                return jpeg(image, quality: 0.72).map { .jpeg($0, width: image.width, height: image.height) }
            case .gray:
                guard let grey = gray(image), let back = self.image(grey) else { return nil }
                return jpeg(back, quality: 0.7).map { .jpeg($0, width: grey.width, height: grey.height) }
            case .grayLight, .blackWhite:
                guard let grey = gray(image) else { return nil }
                return .gray(ScanFilter.apply(page.mode, to: grey), bits: page.mode == .blackWhite)
            }
        }
    }

    static func scaled(_ image: CGImage, to size: (width: Int, height: Int)) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        return context.makeImage()
    }

    /// The grid's preview of a page as it will come out (small: filtered at preview size, quick).
    static func preview(_ page: ScanPage, folder: URL, crop: Bool, edge: Int = ScanGeometry.previewEdge) -> UIImage? {
        autoreleasepool { () -> UIImage? in
            let url = folder.appendingPathComponent(page.file)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            // Cut out from a picture a little larger, so the cut-out part is still sharp enough.
            let sourceEdge = crop && page.quad != nil ? edge * 2 : edge
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceThumbnailMaxPixelSize: sourceEdge]
            guard var image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            if crop, page.source == .photo, let quad = page.quad, let cut = straightened(image, quad: quad) { image = cut }
            if page.turns % 4 != 0, let turned = turned(image, turns: page.turns) { image = turned }
            switch page.mode {
            case .color: break
            case .gray, .grayLight, .blackWhite:
                guard let grey = gray(image), let back = self.image(ScanFilter.apply(page.mode, to: grey)) else { break }
                image = back
            }
            return UIImage(cgImage: image)
        }
    }
}

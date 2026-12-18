//
//  ReaderInvertScan.swift
//  PenPDF
//
//  Finds the photos of a PDF page for "Dunkles Blatt im Dunkelmodus" (ReaderInvertLogic.swift): the page's content
//  stream is read with Core Graphics' scanner, the transformation matrix followed through q/Q/cm, and every image
//  XObject drawn with Do noted as the unit square under the matrix — also inside form XObjects (to a few levels).
//  Image masks (stencils, which paint in the fill colour like text) and one-bit images (scanned text and line art) are
//  not photos and are inverted with the page; inline images too (mostly small). Nothing is drawn; a page is read once
//  and its result kept (ReaderPDFSource.keptPhotos). Any thread.
//

import CoreGraphics
import Foundation

enum ReaderInvertScan {
    /// Form XObjects inside form XObjects are followed this deep.
    private static let maximumDepth = 6
    /// After this many images or operators of interest the page counts as one that keeps no photos.
    private static let maximumEvents = 200_000

    private final class State {
        var ctm = ReaderInvert.Matrix.identity
        var stack: [ReaderInvert.Matrix] = []
        /// The matrix of every image drawn (it maps the image's unit square onto the page).
        var images: [ReaderInvert.Matrix] = []
        var depth = 0
        var events = 0
        var gaveUp = false
        /// Form XObjects being read (by stream address), so that a form drawing itself does not loop.
        var forms: Set<Int> = []
        var table: CGPDFOperatorTableRef?
    }

    /// The images drawn on `page`: the matrix of each, which maps its unit square into the page's own PDF space. Nil
    /// when the page could not be read through.
    static func imageBoundsInPageSpace(_ page: CGPDFPage) -> [ReaderInvert.Matrix]? {
        guard let table = CGPDFOperatorTableCreate() else { return nil }
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            guard let state = info.map({ Unmanaged<State>.fromOpaque($0).takeUnretainedValue() }) else { return }
            state.stack.append(state.ctm)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            guard let state = info.map({ Unmanaged<State>.fromOpaque($0).takeUnretainedValue() }) else { return }
            if let last = state.stack.popLast() { state.ctm = last }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            guard let state = info.map({ Unmanaged<State>.fromOpaque($0).takeUnretainedValue() }) else { return }
            var values = [CGPDFReal](repeating: 0, count: 6)
            for index in (0..<6).reversed() {
                var value: CGPDFReal = 0
                guard CGPDFScannerPopNumber(scanner, &value) else { return }
                values[index] = value
            }
            let m = ReaderInvert.Matrix(a: Double(values[0]), b: Double(values[1]), c: Double(values[2]), d: Double(values[3]),
                                        tx: Double(values[4]), ty: Double(values[5]))
            state.ctm = m.then(state.ctm)
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            guard let state = info.map({ Unmanaged<State>.fromOpaque($0).takeUnretainedValue() }) else { return }
            ReaderInvertScan.draw(scanner: scanner, state: state)
        }
        let state = State()
        state.table = table
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        let info = Unmanaged.passUnretained(state).toOpaque()
        let scanner = CGPDFScannerCreate(stream, table, info)
        defer { CGPDFScannerRelease(scanner) }
        let ok = withExtendedLifetime(state) { CGPDFScannerScan(scanner) }
        if state.gaveUp || (!ok && state.images.isEmpty) { return nil }
        return state.images
    }

    /// `Do`: an image is noted, a form is read with its own matrix and resources.
    private static func draw(scanner: CGPDFScannerRef, state: State) {
        state.events += 1
        if state.events > maximumEvents {
            state.gaveUp = true
            CGPDFScannerStop(scanner)
            return
        }
        var namePointer: UnsafePointer<CChar>?
        guard CGPDFScannerPopName(scanner, &namePointer), let name = namePointer else { return }
        let content = CGPDFScannerGetContentStream(scanner)
        guard let object = CGPDFContentStreamGetResource(content, "XObject", name) else { return }
        var streamRef: CGPDFStreamRef?
        guard CGPDFObjectGetValue(object, .stream, &streamRef), let stream = streamRef,
              let dictionary = CGPDFStreamGetDictionary(stream) else { return }
        var subtypePointer: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtypePointer), let subtype = subtypePointer else { return }
        switch String(cString: subtype) {
        case "Image":
            var mask: CGPDFBoolean = 0
            if CGPDFDictionaryGetBoolean(dictionary, "ImageMask", &mask), mask != 0 { return }
            var bits: CGPDFInteger = 8
            if CGPDFDictionaryGetInteger(dictionary, "BitsPerComponent", &bits), bits == 1 { return }
            state.images.append(state.ctm)
        case "Form":
            guard state.depth < maximumDepth, let table = state.table else { return }
            let key = unsafeBitCast(stream, to: Int.self)
            guard !state.forms.contains(key) else { return }
            var matrix = ReaderInvert.Matrix.identity
            var arrayRef: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(dictionary, "Matrix", &arrayRef), let array = arrayRef, CGPDFArrayGetCount(array) == 6 {
                var values = [Double](repeating: 0, count: 6)
                for index in 0..<6 {
                    var value: CGPDFReal = 0
                    if CGPDFArrayGetNumber(array, index, &value) { values[index] = Double(value) }
                }
                matrix = ReaderInvert.Matrix(a: values[0], b: values[1], c: values[2], d: values[3], tx: values[4], ty: values[5])
            }
            var resourcesRef: CGPDFDictionaryRef?
            // A form without resources of its own uses its parent's: its own dictionary (which names none) stands in,
            // and the lookup falls through to the parent.
            let resources = CGPDFDictionaryGetDictionary(dictionary, "Resources", &resourcesRef) ? (resourcesRef ?? dictionary) : dictionary
            let saved = state.ctm, savedStack = state.stack
            state.ctm = matrix.then(state.ctm)
            state.depth += 1
            state.forms.insert(key)
            let inner = CGPDFContentStreamCreateWithStream(stream, resources, content)
            let info = Unmanaged.passUnretained(state).toOpaque()
            let nested = CGPDFScannerCreate(inner, table, info)
            _ = CGPDFScannerScan(nested)
            CGPDFScannerRelease(nested)
            CGPDFContentStreamRelease(inner)
            state.forms.remove(key)
            state.depth -= 1
            state.ctm = saved
            state.stack = savedStack
            if state.gaveUp { CGPDFScannerStop(scanner) }
        default:
            return
        }
    }

    /// The photos of `page` that keep their colours on the displayed page (points, y down): `display` maps the page's
    /// PDF space to the displayed page with y up (ReaderPDFSource.displayTransform), `size` is the displayed size.
    /// Empty when there are none, when the page is a scan, or when it could not be read.
    static func keptPhotos(page: CGPDFPage, display: CGAffineTransform, size: CGSize) -> [CGRect] {
        guard let images = imageBoundsInPageSpace(page) else { return [] }
        let toDisplay = ReaderInvert.Matrix(a: Double(display.a), b: Double(display.b), c: Double(display.c), d: Double(display.d),
                                            tx: Double(display.tx), ty: Double(display.ty))
        let rects = images.map { ReaderInvert.displayedRect(ctm: $0, display: toDisplay, height: Double(size.height)) }
            .filter { !$0.isNull }
        return ReaderInvert.keptPhotos(rects, page: size)
    }
}

/// A picture of a sheet as the dark sheet shows it (the reader's page overview). Any thread.
enum ReaderInvertImage {
    /// `image` turned dark (ReaderInvert), except inside `photos` (the picture's own points, y down, the picture
    /// `pointSize` points large).
    static func darkened(_ image: CGImage, photos: [CGRect], pointSize: CGSize, tint: Double) -> CGImage? {
        let width = image.width, height = image.height
        guard width > 0, height > 0, pointSize.width > 0, pointSize.height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        // The bitmap's first row in memory is the picture's top.
        let keep = ReaderInvert.pixelRects(photos, clip: CGRect(origin: .zero, size: pointSize), width: width, height: height)
        ReaderInvert.Table(tint: tint).apply(to: data, width: width, height: height, bytesPerRow: context.bytesPerRow,
                                             order: .rgba, keep: keep)
        return context.makeImage()
    }
}

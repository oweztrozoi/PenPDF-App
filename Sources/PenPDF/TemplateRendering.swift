import CoreGraphics
import CoreText
import Foundation
import UIKit

//  Drawing templates: the primitives of TemplateGeometry.swift stroked and filled with Core Graphics (vectors in a PDF,
//  text as text), used by ReaderSheetPainter for every blank sheet with a template — screen tiles, thumbnails,
//  screenshots, the review's pictures and the export — and for new documents. Pictures for the template lists go
//  through ReaderSheetPainter too, so what a preview shows is what a page gets.

enum TemplatePainter {
    /// Draws one template page into `context`, whose current space is the page in points (origin top left, y down).
    /// Only what meets `clip` (same space) is drawn.
    static func draw(_ drawing: TemplateDrawing, in context: CGContext, clip: CGRect) {
        guard !clip.isNull, clip.width > 0, clip.height > 0 else { return }
        context.saveGState()
        context.setShouldAntialias(true)
        for item in drawing.items {
            switch item {
            case let .stroke(color, width, segments):
                let pad = CGFloat(width)
                let area = clip.insetBy(dx: -pad, dy: -pad)
                context.beginPath()
                var any = false
                for s in segments {
                    let box = CGRect(x: min(s.x1, s.x2), y: min(s.y1, s.y2), width: abs(s.x2 - s.x1), height: abs(s.y2 - s.y1))
                    guard box.insetBy(dx: -0.01, dy: -0.01).intersects(area) else { continue }
                    context.move(to: CGPoint(x: s.x1, y: s.y1))
                    context.addLine(to: CGPoint(x: s.x2, y: s.y2))
                    any = true
                }
                guard any else { continue }
                context.setLineCap(.butt)
                context.setLineWidth(pad)
                context.setStrokeColor(color.cgColor)
                context.strokePath()
            case let .dots(color, radius, centers):
                let r = CGFloat(radius)
                let area = clip.insetBy(dx: -r, dy: -r)
                context.beginPath()
                var any = false
                for c in centers where area.contains(CGPoint(x: c.x, y: c.y)) {
                    // A round-capped stroke a hair long: a dot that costs a few bytes in a PDF.
                    context.move(to: CGPoint(x: c.x, y: c.y))
                    context.addLine(to: CGPoint(x: c.x + 0.01, y: c.y))
                    any = true
                }
                guard any else { continue }
                context.setLineCap(.round)
                context.setLineWidth(2 * r)
                context.setStrokeColor(color.cgColor)
                context.strokePath()
            case let .box(x, y, w, h, fill, stroke, width):
                let rect = CGRect(x: x, y: y, width: w, height: h)
                guard rect.insetBy(dx: -CGFloat(width), dy: -CGFloat(width)).intersects(clip) else { continue }
                if let fill {
                    context.setFillColor(fill.cgColor)
                    context.fill(rect)
                }
                if let stroke {
                    // Inside the rectangle, so a frame at the page's edge shows whole.
                    let inset = rect.insetBy(dx: CGFloat(width) / 2, dy: CGFloat(width) / 2)
                    guard inset.width > 0, inset.height > 0 else { continue }
                    context.setStrokeColor(stroke.cgColor)
                    context.setLineWidth(CGFloat(width))
                    context.setLineJoin(.miter)
                    context.stroke(inset)
                }
            case let .label(x, y, size, color, text, bold):
                let bounds = CGRect(x: x, y: y, width: size * Double(text.count), height: size * 1.4)
                guard bounds.intersects(clip) else { continue }
                drawLabel(text, x: CGFloat(x), y: CGFloat(y), size: CGFloat(size), color: color, bold: bold, in: context)
            }
        }
        context.restoreGState()
    }

    private static func drawLabel(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat, color: ReaderColor, bold: Bool,
                                  in context: CGContext) {
        let font = UIFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular) as CTFont
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.saveGState()
        context.setFillColor(color.cgColor)
        // y down: glyphs flipped upright, the baseline one ascent below the top.
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: x, y: y + CTFontGetAscent(font))
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

// MARK: - Pictures

enum TemplatePreview {
    /// The sheet a page from `spec` becomes, at its own format.
    static func sheet(_ spec: TemplateSpec) -> (kind: ReaderSheetKind, size: CGSize) {
        let size = CGSize(width: spec.pointSize.width, height: spec.pointSize.height)
        return (.blank(size: size, fill: spec.paper, pattern: ReaderPattern(spec: spec, top: 0, pageHeight: size.height)), size)
    }

    /// A picture of a template page `width` points wide, drawn by the reader's own painter.
    static func image(_ spec: TemplateSpec, width: CGFloat, scale: CGFloat = 0) -> UIImage {
        let sheet = sheet(spec)
        let painter = ReaderSheetPainter(kind: sheet.kind, size: sheet.size, source: nil)
        let factor = width / max(sheet.size.width, 1)
        let format = UIGraphicsImageRendererFormat.default()
        if scale > 0 { format.scale = scale }
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: sheet.size.height * factor), format: format)
        return renderer.image { context in
            // UIKit's context is y down already.
            context.cgContext.scaleBy(x: factor, y: factor)
            painter.draw(in: context.cgContext, clip: CGRect(origin: .zero, size: sheet.size), annotations: false)
        }
    }

    /// A picture of page `index` of a PDF template, `width` points wide; nil if it cannot be read.
    static func image(pdf url: URL, page index: Int, width: CGFloat) -> UIImage? {
        guard let document = CGPDFDocument(url as CFURL), let page = document.page(at: index + 1) else { return nil }
        let size = TemplatePDF.displaySize(of: page)
        let factor = width / max(size.width, 1)
        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: size.height * factor), format: format)
        return renderer.image { context in
            let cg = context.cgContext
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: width, height: size.height * factor))
            cg.scaleBy(x: factor, y: factor)
            // PDF space is y up.
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: 1, y: -1)
            TemplatePDF.drawPage(page, size: size, in: cg)
        }
    }
}

// MARK: - New documents

enum TemplatePDF {
    enum Problem: LocalizedError {
        case unreadable
        case locked
        case cannotWrite

        var errorDescription: String? {
            switch self {
            case .unreadable: return tr("Das PDF der Vorlage lässt sich nicht lesen.")
            case .locked: return tr("Das PDF ist mit einem Passwort geschützt und kann nicht als Vorlage dienen.")
            case .cannotWrite: return tr("Das neue Dokument konnte nicht geschrieben werden.")
            }
        }
    }

    /// The page's size as shown (crop box, turned by its rotation).
    static func displaySize(of page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.cropBox)
        let turned = abs(page.rotationAngle) % 180 == 90
        return turned ? CGSize(width: box.height, height: box.width) : box.size
    }

    /// Draws `page` filling a page of `size` (its display size) in PDF space (y up).
    static func drawPage(_ page: CGPDFPage, size: CGSize, in context: CGContext) {
        context.saveGState()
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0,
                                                     preserveAspectRatio: true))
        context.clip(to: page.getBoxRect(.cropBox))
        context.drawPDFPage(page)
        context.restoreGState()
    }

    /// Pages of a PDF that can be a template; throws if it cannot.
    static func pageCount(of url: URL) throws -> Int {
        guard let document = CGPDFDocument(url as CFURL) else { throw Problem.unreadable }
        if document.isEncrypted && !document.isUnlocked { throw Problem.locked }
        guard document.numberOfPages > 0 else { throw Problem.unreadable }
        return document.numberOfPages
    }

    /// The document info of a new document: its title, and a mark of its own, so no two new documents are the same
    /// PDF (the import would open the earlier one instead).
    private static func info(title: String) -> CFDictionary {
        [kCGPDFContextTitle as String: title, kCGPDFContextCreator as String: "PenPDF",
         kCGPDFContextKeywords as String: "PenPDF \(UUID().uuidString)"] as CFDictionary
    }

    /// Writes `pages` pages of `spec` to `url`: vectors, the same drawing as in the reader. Any thread.
    static func write(spec: TemplateSpec, pages: Int, title: String, to url: URL) throws {
        let size = CGSize(width: spec.pointSize.width, height: spec.pointSize.height)
        var box = CGRect(origin: .zero, size: size)
        guard let context = CGContext(url as CFURL, mediaBox: &box, info(title: title)) else { throw Problem.cannotWrite }
        let drawing = TemplateDrawing.cached(spec: spec, width: Double(size.width), height: Double(size.height))
        for _ in 0..<TemplateNewDocument.clampPages(pages) {
            autoreleasepool {
                context.beginPDFPage(nil)
                context.saveGState()
                context.translateBy(x: 0, y: size.height)
                context.scaleBy(x: 1, y: -1)
                context.setFillColor(spec.paper.cgColor)
                context.fill(CGRect(origin: .zero, size: size))
                TemplatePainter.draw(drawing, in: context, clip: CGRect(origin: .zero, size: size))
                context.restoreGState()
                context.endPDFPage()
            }
        }
        context.closePDF()
        guard let written = CGPDFDocument(url as CFURL), written.numberOfPages == TemplateNewDocument.clampPages(pages) else {
            throw Problem.cannotWrite
        }
    }

    /// Writes the pages `pages` (0-based, repeats allowed) of the PDF at `source` to `url`, each at its own size.
    static func write(pdf source: URL, pages: [Int], title: String, to url: URL) throws {
        guard let document = CGPDFDocument(source as CFURL) else { throw Problem.unreadable }
        if document.isEncrypted && !document.isUnlocked { throw Problem.locked }
        var box = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        guard let context = CGContext(url as CFURL, mediaBox: &box, info(title: title)) else { throw Problem.cannotWrite }
        var written = 0
        for index in pages {
            guard let page = document.page(at: index + 1) else { continue }
            autoreleasepool {
                var media = CGRect(origin: .zero, size: displaySize(of: page))
                let data = withUnsafeBytes(of: &media) { Data($0) } as CFData
                context.beginPDFPage([kCGPDFContextMediaBox as String: data] as CFDictionary)
                drawPage(page, size: media.size, in: context)
                context.endPDFPage()
            }
            written += 1
        }
        context.closePDF()
        guard written > 0, let result = CGPDFDocument(url as CFURL), result.numberOfPages == written else { throw Problem.cannotWrite }
    }
}

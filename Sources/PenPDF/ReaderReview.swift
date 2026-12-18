//
//  ReaderReview.swift
//  PenPDF
//
//  Claude's corrections on the sheets. The types, review.json and the mapping of pictures onto the sheets are in
//  CorrectionMapping.swift (Foundation only); here:
//  • how marks follow ReaderStructure's edits (through CorrectionEdit, like the correction mode's regions),
//  • the pictures themselves and the drawing of marks: shape layers on screen (vectors, sharp at every
//    zoom), Core Graphics and Core Text for the snapshot and the PDF export (where the text stays text).
//

import CoreText
import Foundation
import PencilKit
import UIKit

// MARK: - Structural edits

extension CorrectionEdit {
    init(_ result: ReaderStructure.Result) {
        self.init(shift: result.shift.map { .init(sheetID: $0.sheetID, threshold: $0.threshold, delta: $0.delta) },
                  split: result.split.map { .init(sheetID: $0.sheetID, newSheetID: $0.newSheetID, at: $0.at) },
                  merge: result.merge.map { .init(upperID: $0.upperID, lowerID: $0.lowerID, upperHeight: $0.upperHeight) })
    }
}

extension ReaderReviewMark {
    /// Follows a split of an older file's page breaks (legacy) the way the ink does.
    func split(by split: ReaderSheetSplit?) -> ReaderReviewMark {
        following(CorrectionEdit(split: split.map { .init(sheetID: $0.sheetID, newSheetID: $0.newSheetID, at: $0.at) }))
    }

    /// Follows any structural edit.
    func following(_ result: ReaderStructure.Result) -> ReaderReviewMark { following(CorrectionEdit(result)) }
}

// MARK: - Pictures

enum ReaderReviewImageRenderer {
    /// Longest edge of a picture in pixels.
    static let maximumPixels: CGFloat = 2000
    static let quality: CGFloat = 0.8

    /// A JPEG of the layout rect `shown`: the sheets in it and the ink, on white, nothing else (no
    /// marks, no controls, square corners). Any thread (vector ink, no GPU).
    static func jpeg(shown: CGRect, sheets: [(painter: ReaderSheetPainter, frame: ReaderSheetFrame)],
                     strokes: [PKStroke]) -> (data: Data, pixelSize: CGSize)? {
        guard shown.width > 0, shown.height > 0, shown.width.isFinite, shown.height.isFinite else { return nil }
        let scale = maximumPixels / max(shown.width, shown.height)
        let pixelSize = CGSize(width: max(1, (shown.width * scale).rounded()), height: max(1, (shown.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: pixelSize, format: format).image { rendererContext in
            let context = rendererContext.cgContext
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(origin: .zero, size: pixelSize))
            // Layout coordinates of `shown` onto the picture.
            context.scaleBy(x: pixelSize.width / shown.width, y: pixelSize.height / shown.height)
            context.translateBy(x: -shown.minX, y: -shown.minY)
            for (painter, frame) in sheets {
                let visible = frame.frame.intersection(shown)
                guard !visible.isNull, visible.width > 0, visible.height > 0, frame.scale > 0 else { continue }
                context.saveGState()
                context.clip(to: visible)
                context.translateBy(x: frame.frame.minX, y: frame.frame.minY)
                context.scaleBy(x: frame.scale, y: frame.scale)
                let clip = CGRect(x: (visible.minX - frame.frame.minX) / frame.scale, y: (visible.minY - frame.frame.minY) / frame.scale,
                                  width: visible.width / frame.scale, height: visible.height / frame.scale)
                painter.draw(in: context, clip: clip, annotations: true)
                context.restoreGState()
            }
            if !strokes.isEmpty {
                context.saveGState()
                context.clip(to: shown)
                ReaderInkPainter.draw(strokes, in: context)
                context.restoreGState()
            }
        }
        guard let data = image.jpegData(compressionQuality: quality) else { return nil }
        return (data, pixelSize)
    }

    /// The picture for a chat (copy and paste): its number in the upper left corner and the 0…1000 scale along the
    /// edges drawn over it (CorrectionChatPicture), the size and so the coordinates unchanged. The plain picture if it
    /// cannot be drawn.
    static func chatJPEG(_ picture: ReviewImage) -> Data {
        guard let image = UIImage(data: picture.jpeg), let cgImage = image.cgImage else { return picture.jpeg }
        let size = CGSize(width: cgImage.width, height: cgImage.height)
        guard size.width > 1, size.height > 1 else { return picture.jpeg }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let fontSize = CGFloat(CorrectionChatPicture.fontSize(width: size.width, height: size.height))
        let tick = fontSize * 0.7
        let ink = UIColor(red: 0.1, green: 0.25, blue: 0.75, alpha: 0.9)
        let font = UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold)
        let halo = UIColor.white.withAlphaComponent(0.8)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
        func text(_ string: String, at point: CGPoint, anchorX: CGFloat, anchorY: CGFloat, in context: CGContext) {
            let attributed = NSAttributedString(string: string, attributes: attributes)
            let textSize = attributed.size()
            var origin = CGPoint(x: point.x - textSize.width * anchorX, y: point.y - textSize.height * anchorY)
            origin.x = min(max(origin.x, 0), size.width - textSize.width)
            origin.y = min(max(origin.y, 0), size.height - textSize.height)
            context.setFillColor(halo.cgColor)
            context.fill(CGRect(origin: origin, size: textSize).insetBy(dx: -2, dy: -1))
            attributed.draw(at: origin)
        }
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { rendererContext in
            let context = rendererContext.cgContext
            image.draw(in: CGRect(origin: .zero, size: size))
            context.setStrokeColor(ink.cgColor)
            context.setLineWidth(max(1, fontSize * 0.12))
            for mark in CorrectionChatPicture.ticks(length: Double(size.width)) {
                let x = CGFloat(mark.position)
                context.strokeLineSegments(between: [CGPoint(x: x, y: 0), CGPoint(x: x, y: tick),
                                                     CGPoint(x: x, y: size.height), CGPoint(x: x, y: size.height - tick)])
            }
            for mark in CorrectionChatPicture.ticks(length: Double(size.height)) {
                let y = CGFloat(mark.position)
                context.strokeLineSegments(between: [CGPoint(x: 0, y: y), CGPoint(x: tick, y: y),
                                                     CGPoint(x: size.width, y: y), CGPoint(x: size.width - tick, y: y)])
            }
            for mark in CorrectionChatPicture.ticks(length: Double(size.width)) where mark.labelled {
                text("\(mark.value)", at: CGPoint(x: CGFloat(mark.position), y: tick), anchorX: 0.5, anchorY: 0, in: context)
            }
            for mark in CorrectionChatPicture.ticks(length: Double(size.height)) where mark.labelled {
                text("\(mark.value)", at: CGPoint(x: tick + 2, y: CGFloat(mark.position)), anchorX: 0, anchorY: 0.5, in: context)
            }
            // The number below the scale's band, clear of the first numbers along both edges.
            let label = NSAttributedString(string: CorrectionChatPicture.label(picture.index),
                                           attributes: [.font: UIFont.systemFont(ofSize: fontSize * 1.6, weight: .bold),
                                                        .foregroundColor: UIColor.white])
            let labelSize = label.size()
            let box = CGRect(x: tick + fontSize * 3, y: tick + fontSize * 1.8, width: labelSize.width + fontSize, height: labelSize.height + fontSize * 0.4)
            context.setFillColor(ink.cgColor)
            context.addPath(UIBezierPath(roundedRect: box, cornerRadius: fontSize * 0.4).cgPath)
            context.fillPath()
            label.draw(at: CGPoint(x: box.minX + fontSize / 2, y: box.minY + fontSize * 0.2))
        }
        return rendered.jpegData(compressionQuality: quality) ?? picture.jpeg
    }
}

// MARK: - Drawing marks

extension ReaderOccupancyGrid {
    /// Cell size of the maps labels are placed with (layout units).
    static let labelCellSize: CGFloat = 6

    /// Where the ink of `strokes` (document layout coordinates) lies on the sheet with frame `sheetFrame`:
    /// the cells under the strokes' paths, sampled every few units with the nib's size. Any thread.
    static func ink(of strokes: [PKStroke], sheetFrame: CGRect, cellSize: CGFloat = labelCellSize) -> ReaderOccupancyGrid {
        var grid = ReaderOccupancyGrid(size: sheetFrame.size, cellSize: cellSize)
        for stroke in strokes where stroke.renderBounds.intersects(sheetFrame) {
            let transform = stroke.transform
            let scale = max(abs(transform.a * transform.d - transform.b * transform.c).squareRoot(), 0.01)
            for point in stroke.path.interpolatedPoints(in: nil, by: .distance(3)) {
                let location = point.location.applying(transform)
                let radius = max(point.size.width, point.size.height, 1) / 2 * scale
                grid.mark(CGRect(x: location.x - sheetFrame.minX - radius, y: location.y - sheetFrame.minY - radius,
                                 width: 2 * radius, height: 2 * radius))
            }
        }
        return grid
    }
}

/// One mark laid out for drawing, in its sheet's layout coordinates (y down).
struct ReaderReviewFigure {
    let kind: ReaderReviewKind
    /// A frame, an underline or a tick, stroked.
    let outline: CGPath
    let outlineWidth: CGFloat
    let label: Label?

    struct Label {
        /// The light box behind the text.
        let frame: CGRect
        /// The text box (top-left corner, size) inside it.
        let textFrame: CGRect
        let text: CTFrame
    }
}

enum ReaderReviewPainter {
    /// In layout units (a sheet is 1000 wide): about 9 pt on an A4 page, 12–20 pt on screen at fit width.
    static let fontSize: CGFloat = 15
    static let padding = CGSize(width: 6, height: 3.5)
    static let maximumLabelWidth: CGFloat = 440
    static let sheetMargin: CGFloat = 6
    static let maximumTextLength = 600

    static func strokeColor(_ kind: ReaderReviewKind) -> CGColor {
        switch kind {
        case .error: return CGColor(srgbRed: 0.89, green: 0.17, blue: 0.16, alpha: 1)
        case .hint: return CGColor(srgbRed: 0.95, green: 0.55, blue: 0.0, alpha: 1)
        case .ok: return CGColor(srgbRed: 0.16, green: 0.62, blue: 0.29, alpha: 1)
        }
    }

    static func textColor(_ kind: ReaderReviewKind) -> CGColor {
        switch kind {
        case .error: return CGColor(srgbRed: 0.62, green: 0.07, blue: 0.06, alpha: 1)
        case .hint: return CGColor(srgbRed: 0.52, green: 0.28, blue: 0.0, alpha: 1)
        case .ok: return CGColor(srgbRed: 0.07, green: 0.40, blue: 0.16, alpha: 1)
        }
    }

    static let labelFill = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.9)

    /// The marks of one sheet with their labels placed (ReaderReviewPlacement): away from the marks and
    /// other labels and, as far as possible, from what `occupied` marks (ink, printed content);
    /// `sheetSize` in layout units. Any thread.
    static func figures(for marks: [ReaderReviewMark], sheetSize: CGSize,
                        occupied: ReaderOccupancyGrid? = nil) -> [ReaderReviewFigure] {
        guard !marks.isEmpty, sheetSize.width > 0, sheetSize.height > 0 else { return [] }
        let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        let textWidth = max(40, min(maximumLabelWidth, sheetSize.width - 2 * sheetMargin) - 2 * padding.width)
        var texts: [(frame: CTFrame, size: CGSize)?] = []
        var sizes: [CGSize] = []
        for mark in marks {
            var text = mark.text
            if text.count > maximumTextLength { text = String(text.prefix(maximumTextLength)) + "…" }
            guard !text.isEmpty else {
                texts.append(nil)
                sizes.append(.zero)
                continue
            }
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): textColor(mark.kind),
            ]
            let string = NSAttributedString(string: text, attributes: attributes)
            let setter = CTFramesetterCreateWithAttributedString(string as CFAttributedString)
            let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
                setter, CFRange(location: 0, length: 0), nil,
                CGSize(width: textWidth, height: .greatestFiniteMagnitude), nil)
            let size = CGSize(width: min(textWidth, suggested.width.rounded(.up) + 1), height: suggested.height.rounded(.up) + 1)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0),
                                                 CGPath(rect: CGRect(origin: .zero, size: size), transform: nil), nil)
            texts.append((frame, size))
            sizes.append(CGSize(width: size.width + 2 * padding.width, height: size.height + 2 * padding.height))
        }
        // What each mark draws (frame, underline or tick) together with the marked spot: labels keep off it.
        let outlines = marks.enumerated().map { index, mark in
            outline(for: mark, sheetSize: sheetSize, hasLabel: texts[index] != nil)
        }
        let anchors = zip(marks, outlines).map { mark, outline in
            outline.path.boundingBoxOfPath.insetBy(dx: -outline.width / 2, dy: -outline.width / 2)
                .union(mark.rect.insetBy(dx: -3, dy: -3))
        }
        let frames = ReaderReviewPlacement.labelFrames(marks: anchors, sizes: sizes, sheetSize: sheetSize,
                                                        occupied: occupied, margin: sheetMargin)
        return marks.enumerated().map { index, mark in
            var label: ReaderReviewFigure.Label?
            if let text = texts[index], let frame = frames[index] {
                label = ReaderReviewFigure.Label(frame: frame,
                                                 textFrame: CGRect(origin: CGPoint(x: frame.minX + padding.width, y: frame.minY + padding.height),
                                                                   size: text.size),
                                                 text: text.frame)
            }
            return ReaderReviewFigure(kind: mark.kind, outline: outlines[index].path, outlineWidth: outlines[index].width,
                                      label: label)
        }
    }

    /// A tick for "ok" without text; an underline for a flat mark; otherwise a frame around it.
    private static func outline(for mark: ReaderReviewMark, sheetSize: CGSize, hasLabel: Bool) -> (path: CGPath, width: CGFloat) {
        let rect = mark.rect
        if mark.kind == .ok, !hasLabel {
            let size: CGFloat = 20
            let x = rect.maxX + 4 + size <= sheetSize.width - sheetMargin ? rect.maxX + 4 : max(sheetMargin, rect.maxX - size)
            let y = min(max(rect.midY - size / 2, sheetMargin), max(sheetMargin, sheetSize.height - sheetMargin - size))
            let path = CGMutablePath()
            path.move(to: CGPoint(x: x + 0.12 * size, y: y + 0.55 * size))
            path.addLine(to: CGPoint(x: x + 0.40 * size, y: y + 0.85 * size))
            path.addLine(to: CGPoint(x: x + 0.92 * size, y: y + 0.15 * size))
            return (path, 3)
        }
        if rect.height < 14 {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY + 2.5))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY + 2.5))
            return (path, 2.4)
        }
        let frame = rect.insetBy(dx: -3, dy: -3)
        let radius = min(5, frame.width / 2, frame.height / 2)
        return (CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil), 2.2)
    }

    private static func labelPath(_ frame: CGRect) -> CGPath {
        CGPath(roundedRect: frame, cornerWidth: 4, cornerHeight: 4, transform: nil)
    }

    /// Draws into `context`, whose CTM maps the sheet's layout coordinates (y down). Any thread.
    static func draw(_ figures: [ReaderReviewFigure], in context: CGContext) {
        for figure in figures {
            context.saveGState()
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setStrokeColor(strokeColor(figure.kind))
            context.setLineWidth(figure.outlineWidth)
            context.addPath(figure.outline)
            context.strokePath()
            if let label = figure.label {
                context.setFillColor(labelFill)
                context.addPath(labelPath(label.frame))
                context.fillPath()
                context.setStrokeColor(strokeColor(figure.kind).copy(alpha: 0.6) ?? strokeColor(figure.kind))
                context.setLineWidth(1)
                context.addPath(labelPath(label.frame))
                context.strokePath()
                // Core Text draws with y up: flip around the text box.
                context.saveGState()
                context.textMatrix = .identity
                context.translateBy(x: label.textFrame.minX, y: label.textFrame.maxY)
                context.scaleBy(x: 1, y: -1)
                CTFrameDraw(label.text, context)
                context.restoreGState()
            }
            context.restoreGState()
        }
    }

    /// The same as shape layers, for a container in the sheet's layout coordinates: vector geometry
    /// (the text as glyph outlines), so it stays sharp at every zoom. Main thread.
    static func layers(for figures: [ReaderReviewFigure]) -> [CALayer] {
        var result: [CALayer] = []
        for figure in figures {
            let outline = CAShapeLayer()
            outline.path = figure.outline
            outline.fillColor = nil
            outline.strokeColor = strokeColor(figure.kind)
            outline.lineWidth = figure.outlineWidth
            outline.lineCap = .round
            outline.lineJoin = .round
            result.append(outline)
            guard let label = figure.label else { continue }
            let background = CAShapeLayer()
            background.path = labelPath(label.frame)
            background.fillColor = labelFill
            background.strokeColor = strokeColor(figure.kind).copy(alpha: 0.6)
            background.lineWidth = 1
            result.append(background)
            let text = CAShapeLayer()
            text.path = glyphPath(of: label.text, in: label.textFrame)
            text.fillColor = textColor(figure.kind)
            text.strokeColor = nil
            result.append(text)
        }
        return result
    }

    /// The glyph outlines of a laid-out text placed in `box` (y down).
    private static func glyphPath(of frame: CTFrame, in box: CGRect) -> CGPath {
        let path = CGMutablePath()
        let lines = (CTFrameGetLines(frame) as? [CTLine]) ?? []
        guard !lines.isEmpty else { return path }
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        for (line, origin) in zip(lines, origins) {
            for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
                let count = CTRunGetGlyphCount(run)
                guard count > 0, let font = font(of: run) else { continue }
                var glyphs = [CGGlyph](repeating: 0, count: count)
                var positions = [CGPoint](repeating: .zero, count: count)
                CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
                for index in 0..<count {
                    guard let glyph = CTFontCreatePathForGlyph(font, glyphs[index], nil) else { continue }
                    // Glyph space is y up from the baseline; the box is y down from its top.
                    let transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1,
                                                      tx: box.minX + origin.x + positions[index].x,
                                                      ty: box.minY + box.height - (origin.y + positions[index].y))
                    path.addPath(glyph, transform: transform)
                }
            }
        }
        return path
    }

    private static func font(of run: CTRun) -> CTFont? {
        let attributes = CTRunGetAttributes(run) as NSDictionary
        guard let value = attributes[kCTFontAttributeName as String] else { return nil }
        let object = value as AnyObject
        guard CFGetTypeID(object) == CTFontGetTypeID() else { return nil }
        return (object as! CTFont)
    }
}

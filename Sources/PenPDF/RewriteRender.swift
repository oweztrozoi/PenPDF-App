import CoreText
import Foundation
import UIKit

//  "Sauber neu setzen" drawn (RewriteFormat.swift): the blocks set on A4 pages with Core Text, formulas with the
//  correction mode's formula setting (MathBox, CorrectionMathView.swift), sketches with its SVG drawing
//  (CorrectionSketchArt). The lines are measured here and broken over pages by RewriteFormat.paginate; the same
//  pages go into a PDF (text stays text) or become pictures for a sheet in an open document.

enum RewriteRender {
    static let page = ScanGeometry.a4
    /// About 2 cm on each side.
    static let margin: CGFloat = 56
    static var textWidth: CGFloat { page.width - 2 * margin }
    static var textHeight: CGFloat { page.height - 2 * margin }

    static let bodySize: CGFloat = 11.5
    static let formulaSize: CGFloat = 14
    static let ink = UIColor(white: 0.08, alpha: 1).cgColor

    /// A line of a block: its height and how it is drawn at a top-left point (y down).
    struct Line {
        var height: CGFloat
        var draw: (CGContext, CGPoint) -> Void
    }

    struct Block {
        var lines: [Line]
        var spaceBefore: CGFloat
        var keepWithNext = false
    }

    // MARK: Laying out

    static func layout(_ blocks: [RewriteBlock], width: CGFloat = textWidth) -> [Block] {
        var out: [Block] = []
        for block in blocks {
            switch block {
            case let .heading(text, level):
                let size: CGFloat = level == 1 ? 18 : level == 2 ? 15 : 13
                let font = UIFont.systemFont(ofSize: size, weight: .semibold)
                out.append(Block(lines: paragraphLines(text, font: font, width: width), spaceBefore: level == 1 ? 16 : 12, keepWithNext: true))
            case let .paragraph(text):
                out.append(Block(lines: paragraphLines(text, font: UIFont.systemFont(ofSize: bodySize), width: width), spaceBefore: 7))
            case let .formula(latex):
                out.append(Block(lines: [formulaLine(latex, width: width)], spaceBefore: 8))
            case let .list(items, numbered):
                for (index, item) in items.enumerated() {
                    let font = UIFont.systemFont(ofSize: bodySize)
                    let marker = numbered ? "\(index + 1)." : "•"
                    let indent: CGFloat = numbered ? 22 : 16
                    var lines = paragraphLines(item, font: font, width: width - indent).map { line in
                        Line(height: line.height) { cg, at in line.draw(cg, CGPoint(x: at.x + indent, y: at.y)) }
                    }
                    if let first = lines.first {
                        let markerLine = textLine(marker, font: font)
                        lines[0] = Line(height: first.height) { cg, at in
                            first.draw(cg, at)
                            draw(markerLine, in: cg, at: CGPoint(x: at.x + 2, y: at.y + font.ascender + 2))
                        }
                    }
                    out.append(Block(lines: lines, spaceBefore: index == 0 ? 7 : 3))
                }
            case let .sketch(svg, caption):
                var lines: [Line] = []
                if let image = CorrectionSketchArt.image(svg, longEdge: CorrectionSketchArt.placedEdge)?.cgImage {
                    let aspect = CGFloat(image.height) / CGFloat(max(image.width, 1))
                    var w = min(width * 0.75, 380)
                    var h = w * aspect
                    if h > 300 { h = 300; w = h / max(aspect, 0.01) }
                    lines.append(Line(height: h + 4) { cg, at in
                        let rect = CGRect(x: at.x + (width - w) / 2, y: at.y + 2, width: w, height: h)
                        cg.saveGState()
                        // The picture upright in a context with y down.
                        cg.translateBy(x: rect.minX, y: rect.maxY)
                        cg.scaleBy(x: 1, y: -1)
                        cg.interpolationQuality = .high
                        cg.draw(image, in: CGRect(origin: .zero, size: rect.size))
                        cg.restoreGState()
                    })
                }
                if let caption, !caption.isEmpty {
                    let font = UIFont.italicSystemFont(ofSize: bodySize - 1.5)
                    lines += paragraphLines(caption, font: font, width: width, centred: true)
                }
                if !lines.isEmpty { out.append(Block(lines: lines, spaceBefore: 10)) }
            }
        }
        return out
    }

    /// The pages: per page the lines with their tops (from the text area's top).
    static func pages(_ blocks: [RewriteBlock]) -> [[(line: Line, y: CGFloat)]] {
        let laid = layout(blocks)
        let items = laid.map { RewriteFormat.FlowItem(lines: $0.lines.map { Double($0.height) }, spaceBefore: Double($0.spaceBefore), keepWithNext: $0.keepWithNext) }
        return RewriteFormat.paginate(items, height: Double(textHeight)).map { placed in
            placed.flatMap { part -> [(line: Line, y: CGFloat)] in
                var y = CGFloat(part.y)
                return part.lines.map { index in
                    let line = laid[part.item].lines[index]
                    defer { y += line.height }
                    return (line, y)
                }
            }
        }
    }

    /// One page drawn into a context with y down, the page's top-left at the origin.
    static func draw(_ page: [(line: Line, y: CGFloat)], in cg: CGContext) {
        cg.setFillColor(UIColor.white.cgColor)
        cg.fill(CGRect(origin: .zero, size: self.page))
        cg.setFillColor(ink)
        cg.setStrokeColor(ink)
        for (line, y) in page { line.draw(cg, CGPoint(x: margin, y: margin + y)) }
    }

    /// The pages as pictures (white, 8-bit grey would lose coloured sketches: RGB), `scale` pixels per point.
    static func images(_ blocks: [RewriteBlock], scale: CGFloat = 2.5) -> [CGImage] {
        pages(blocks).compactMap { lines in
            autoreleasepool { () -> CGImage? in
                let format = UIGraphicsImageRendererFormat()
                format.scale = scale
                format.opaque = true
                return UIGraphicsImageRenderer(size: page, format: format).image { renderer in draw(lines, in: renderer.cgContext) }.cgImage
            }
        }
    }

    // MARK: Lines

    private enum Piece {
        case word(CTLine, width: CGFloat, ascent: CGFloat, descent: CGFloat)
        case formula(MathBox)

        var width: CGFloat {
            switch self {
            case let .word(_, width, _, _): return width
            case let .formula(box): return box.width
            }
        }
        var ascent: CGFloat {
            switch self {
            case let .word(_, _, ascent, _): return ascent
            case let .formula(box): return box.ascent
            }
        }
        var descent: CGFloat {
            switch self {
            case let .word(_, _, _, descent): return descent
            case let .formula(box): return box.descent
            }
        }
    }

    static func textLine(_ string: String, font: UIFont) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [.font: font,
                                                         NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
        return CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
    }

    /// A Core Text line at its baseline's left end, in a context with y down.
    static func draw(_ line: CTLine, in cg: CGContext, at baseline: CGPoint) {
        cg.saveGState()
        cg.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        cg.textPosition = baseline
        CTLineDraw(line, cg)
        cg.restoreGState()
    }

    /// Running text with $…$ formulas, broken into lines of `width`; each "\n" starts a new line, a line that is one
    /// formula is set as a formula line.
    static func paragraphLines(_ text: String, font: UIFont, width: CGFloat, centred: Bool = false) -> [Line] {
        var lines: [Line] = []
        let space = CGFloat(CTLineGetTypographicBounds(textLine(" ", font: font), nil, nil, nil))
        let leading = font.pointSize * 0.32
        for block in CorrectionMath.blocks(text) {
            switch block {
            case let .display(node):
                lines.append(formulaLine(node: node, width: width))
            case let .paragraph(runs):
                var pieces: [(Piece, spaceBefore: Bool)] = []
                for run in runs {
                    switch run {
                    case let .text(string):
                        var first = true
                        let startsWithSpace = string.first?.isWhitespace ?? false
                        for word in string.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
                            let line = textLine(String(word), font: font)
                            let w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                            pieces.append((Piece.word(line, width: w, ascent: font.ascender, descent: -font.descender),
                                           spaceBefore: first ? startsWithSpace : true))
                            first = false
                        }
                    case let .formula(node):
                        // A formula after a word without space ("($x$)") stays close.
                        pieces.append((Piece.formula(MathBox.layout(node, size: font.pointSize * 1.05, display: false)), spaceBefore: true))
                    }
                }
                // Greedy breaking.
                var current: [(Piece, CGFloat)] = []
                var x: CGFloat = 0
                func flush() {
                    guard !current.isEmpty else { return }
                    let ascent = max(font.ascender, current.map { $0.0.ascent }.max() ?? 0)
                    let descent = max(-font.descender, current.map { $0.0.descent }.max() ?? 0)
                    let placed = current
                    let used = (current.last.map { $0.1 + $0.0.width } ?? 0)
                    let shift = centred ? max(0, (width - used) / 2) : 0
                    lines.append(Line(height: ascent + descent + leading) { cg, at in
                        let baseline = at.y + ascent
                        for (piece, offset) in placed {
                            let point = CGPoint(x: at.x + shift + offset, y: baseline)
                            switch piece {
                            case let .word(line, _, _, _): draw(line, in: cg, at: point)
                            case let .formula(box): box.draw(in: cg, at: point, color: ink)
                            }
                        }
                    })
                    current = []
                    x = 0
                }
                for (piece, spaceBefore) in pieces {
                    let gap = current.isEmpty ? 0 : (spaceBefore ? space : 0)
                    if !current.isEmpty, x + gap + piece.width > width { flush() }
                    let start = current.isEmpty ? 0 : x + gap
                    current.append((piece, start))
                    x = start + piece.width
                }
                flush()
            }
        }
        return lines
    }

    static func formulaLine(_ latex: String, width: CGFloat) -> Line {
        formulaLine(node: CorrectionMath.parse(latex), width: width)
    }

    /// A formula line, centred, made smaller when it is wider than the text.
    static func formulaLine(node: MathNode, width: CGFloat) -> Line {
        let box = MathBox.layout(node, size: formulaSize, display: true)
        let factor = box.width > width ? width / max(box.width, 1) : 1
        let height = (box.ascent + box.descent) * factor + 8
        return Line(height: height) { cg, at in
            cg.saveGState()
            let left = at.x + (width - box.width * factor) / 2
            cg.translateBy(x: left, y: at.y + 4 + box.ascent * factor)
            cg.scaleBy(x: factor, y: factor)
            box.draw(in: cg, at: .zero, color: ink)
            cg.restoreGState()
        }
    }
}

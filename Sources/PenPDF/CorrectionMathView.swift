//
//  CorrectionMathView.swift
//  PenPDF
//
//  The correction card's texts with mathematics (CorrectionMath reads them): paragraphs with room between them, lines
//  that are one formula centred and larger, laid out natively. Simple inline formulas (symbols, scripts) become
//  Text with raised and lowered runs and wrap with the sentence; a fraction, root or big operator inside a sentence
//  is drawn by the renderer in a flow of words (MathFlow). The renderer: boxes with width, ascent and descent
//  (MathBox), stacked fractions with a rule, smaller scripts, limits above and below in display lines, a drawn
//  radical, delimiters as tall as their content; italic variables, upright numbers and names, in New York (serif).
//

import CoreText
import SwiftUI
import UIKit

/// A text of the card. The text runs take the environment's font; formulas are set at `size`.
struct MathRichText: View {
    @Environment(\.appLanguage) private var appLanguage
    let text: String
    let size: CGFloat
    /// The formulas' colour; dynamic colours (`.label`) are taken in the appearance shown. White when dark, black when
    /// light by default, as the text around them.
    var color: UIColor = .label

    var body: some View {
        let blocks = CorrectionMath.blocks(text)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case let .display(node):
                    ViewThatFits(in: .horizontal) {
                        MathView(node: node, size: size * 1.15, display: true, color: color)
                        MathView(node: node, size: size, display: false, color: color)
                        MathView(node: node, size: size * 0.8, display: false, color: color)
                    }
                    .frame(maxWidth: .infinity)
                case let .paragraph(runs):
                    paragraph(runs)
                }
            }
        }
    }

    @ViewBuilder
    private func paragraph(_ runs: [MathInline]) -> some View {
        let simple = runs.allSatisfy { run in
            if case let .formula(node) = run { return node.isSimple }
            return true
        }
        if simple {
            runs.reduce(Text("")) { (text: Text, run: MathInline) -> Text in
                switch run {
                case let .text(string): return text + Text(string)
                case let .formula(node): return text + MathText.text(node, size: size)
                }
            }
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            MathFlow(space: size * 0.28, lineSpacing: 5) {
                ForEach(Array(Self.pieces(runs).enumerated()), id: \.offset) { _, piece in
                    Group {
                        switch piece.content {
                        case let .text(word): Text(word)
                        case let .formula(node):
                            if node.isSimple {
                                MathText.text(node, size: size)
                            } else {
                                MathView(node: node, size: size, display: false, color: color)
                            }
                        }
                    }
                    .layoutValue(key: SpaceBefore.self, value: piece.spaceBefore)
                }
            }
        }
    }

    /// The runs as words and formulas, each knowing whether a space comes before it.
    static func pieces(_ runs: [MathInline]) -> [(content: MathInline, spaceBefore: Bool)] {
        var pieces: [(content: MathInline, spaceBefore: Bool)] = []
        var space = false
        for run in runs {
            switch run {
            case let .text(string):
                var word = ""
                for char in string {
                    if char == " " {
                        if !word.isEmpty { pieces.append((.text(word), space)); word = "" }
                        space = true
                    } else {
                        if word.isEmpty, pieces.isEmpty { space = false }
                        word.append(char)
                    }
                }
                if !word.isEmpty { pieces.append((.text(word), space)); space = false }
            case .formula:
                pieces.append((run, space && !pieces.isEmpty))
                space = false
            }
        }
        return pieces
    }
}

private struct SpaceBefore: LayoutValueKey {
    static let defaultValue = true
}

/// Words and formulas in lines as wide as offered, on a common baseline per line.
struct MathFlow: Layout {
    var space: CGFloat
    var lineSpacing: CGFloat

    private struct Line {
        var items: [(index: Int, x: CGFloat, baseline: CGFloat)] = []
        var width: CGFloat = 0, ascent: CGFloat = 0, descent: CGFloat = 0, y: CGFloat = 0
    }

    private func lines(width: CGFloat, subviews: Subviews) -> [Line] {
        var lines: [Line] = [Line()]
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            let dimensions = subview.dimensions(in: .unspecified)
            let baseline = dimensions[.firstTextBaseline]
            let gap = subview[SpaceBefore.self] && !lines[lines.count - 1].items.isEmpty ? space : 0
            if !lines[lines.count - 1].items.isEmpty, lines[lines.count - 1].width + gap + size.width > width {
                lines.append(Line())
            }
            var line = lines[lines.count - 1]
            let x = line.items.isEmpty ? 0 : line.width + gap
            line.items.append((index, x, baseline))
            line.width = x + size.width
            line.ascent = max(line.ascent, baseline)
            line.descent = max(line.descent, size.height - baseline)
            lines[lines.count - 1] = line
        }
        var y: CGFloat = 0
        for index in lines.indices {
            lines[index].y = y
            y += lines[index].ascent + lines[index].descent + lineSpacing
        }
        return lines
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = lines(width: proposal.width ?? .infinity, subviews: subviews)
        let height = lines.last.map { $0.y + $0.ascent + $0.descent } ?? 0
        return CGSize(width: proposal.width ?? lines.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for line in lines(width: bounds.width, subviews: subviews) {
            for item in line.items {
                subviews[item.index].place(at: CGPoint(x: bounds.minX + item.x, y: bounds.minY + line.y + line.ascent - item.baseline),
                                           proposal: .unspecified)
            }
        }
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout ()) -> CGFloat? {
        guard guide == .firstTextBaseline, let first = lines(width: bounds.width, subviews: subviews).first else { return nil }
        return bounds.minY + first.ascent
    }
}

/// Simple formulas as Text: serif, italic variables, scripts raised and lowered.
enum MathText {
    static func text(_ node: MathNode, size: CGFloat, shift: CGFloat = 0) -> Text {
        switch node {
        case let .row(items):
            var text = Text("")
            for (index, item) in items.enumerated() {
                text = text + self.text(item, size: size, shift: shift)
                if case .symbol(_, .function) = item, index + 1 < items.count { text = text + Text("\u{2009}") }
            }
            return text
        case let .symbol(string, kind):
            let font = Font.system(size: size, design: .serif)
            let glyph = Text(string).font(kind == .variable ? font.italic() : font).baselineOffset(shift)
            switch kind {
            case .op, .relation: return Text("\u{2009}") + glyph + Text("\u{2009}")
            default: return glyph
            }
        case let .scripts(base, sub, sup):
            let small = max(size * 0.7, 9)
            var text = self.text(base, size: size, shift: shift)
            if let sub { text = text + self.text(sub, size: small, shift: shift - size * 0.2) }
            if let sup { text = text + self.text(sup, size: small, shift: shift + size * 0.38) }
            return text
        case let .fenced(left, content, right):
            let font = Font.system(size: size, design: .serif)
            return Text(left).font(font).baselineOffset(shift) + self.text(content, size: size, shift: shift)
                + Text(right).font(font).baselineOffset(shift)
        case let .text(string):
            return Text(string).font(.system(size: size, design: .serif)).baselineOffset(shift)
        case let .space(em):
            return em >= 0.25 ? Text(" ") : (em > 0 ? Text("\u{2009}") : Text(""))
        case .fraction, .radical, .bigOp:
            return Text(node.plain).font(.system(size: size, design: .serif)).baselineOffset(shift)
        }
    }
}

/// One formula drawn by the renderer; its baseline is the text baseline.
struct MathView: View {
    @Environment(\.appLanguage) private var appLanguage
    let node: MathNode
    let size: CGFloat
    var display = false
    var color: UIColor = .label
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let box = MathBox.layout(node, size: size, display: display)
        // Resolved here, so a change of appearance draws the formula anew in the other colour.
        let shown = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)).cgColor
        Canvas { context, _ in
            context.withCGContext { cg in box.draw(in: cg, at: CGPoint(x: 0, y: box.ascent), color: shown) }
        }
        .frame(width: max(box.width, 1), height: max(box.ascent + box.descent, 1))
        .alignmentGuide(.firstTextBaseline) { _ in box.ascent }
        .alignmentGuide(.lastTextBaseline) { _ in box.ascent }
        .accessibilityElement()
        .accessibilityLabel(node.plain)
    }
}

/// A laid-out formula: its parts relative to its baseline's left end (y down).
struct MathBox {
    enum Part {
        case glyph(CTLine, CGPoint)
        case rule(CGRect)
        case stroke(CGPath, CGFloat)
    }

    var width: CGFloat = 0
    var ascent: CGFloat = 0
    var descent: CGFloat = 0
    var parts: [Part] = []

    mutating func add(_ box: MathBox, at offset: CGPoint) {
        for part in box.parts {
            switch part {
            case let .glyph(line, point): parts.append(.glyph(line, CGPoint(x: point.x + offset.x, y: point.y + offset.y)))
            case let .rule(rect): parts.append(.rule(rect.offsetBy(dx: offset.x, dy: offset.y)))
            case let .stroke(path, width):
                var move = CGAffineTransform(translationX: offset.x, y: offset.y)
                parts.append(.stroke(path.copy(using: &move) ?? path, width))
            }
        }
    }

    func draw(in cg: CGContext, at origin: CGPoint, color: CGColor) {
        cg.saveGState()
        cg.setFillColor(color)
        cg.setStrokeColor(color)
        cg.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for part in parts {
            switch part {
            case let .glyph(line, point):
                cg.textPosition = CGPoint(x: origin.x + point.x, y: origin.y + point.y)
                CTLineDraw(line, cg)
            case let .rule(rect):
                cg.fill(rect.offsetBy(dx: origin.x, dy: origin.y))
            case let .stroke(path, width):
                cg.saveGState()
                cg.translateBy(x: origin.x, y: origin.y)
                cg.addPath(path)
                cg.setLineWidth(width)
                cg.setLineCap(.round)
                cg.setLineJoin(.round)
                cg.strokePath()
                cg.restoreGState()
            }
        }
        cg.restoreGState()
    }

    // MARK: Layout

    static func font(_ size: CGFloat, italic: Bool = false) -> UIFont {
        var descriptor = UIFont.systemFont(ofSize: size).fontDescriptor
        descriptor = descriptor.withDesign(.serif) ?? descriptor
        if italic { descriptor = descriptor.withSymbolicTraits(.traitItalic) ?? descriptor }
        return UIFont(descriptor: descriptor, size: size)
    }

    static func glyph(_ string: String, font: UIFont) -> MathBox {
        let attributes: [NSAttributedString.Key: Any] = [.font: font,
                                                         NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        return MathBox(width: width, ascent: font.ascender, descent: -font.descender, parts: [.glyph(line, .zero)])
    }

    /// A glyph centred on the math axis (big operators, tall delimiters), its box its ink.
    static func centred(_ string: String, font: UIFont, axis: CGFloat) -> MathBox {
        var box = glyph(string, font: font)
        guard case let .glyph(line, _) = box.parts[0] else { return box }
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        guard ink.height > 0 else { return box }
        let baseline = ink.midY - axis
        box.parts = [.glyph(line, CGPoint(x: 0, y: baseline))]
        box.ascent = ink.maxY - baseline
        box.descent = baseline - ink.minY
        return box
    }

    static func row(_ boxes: [MathBox]) -> MathBox {
        var row = MathBox()
        for box in boxes {
            row.add(box, at: CGPoint(x: row.width, y: 0))
            row.width += box.width
            row.ascent = max(row.ascent, box.ascent)
            row.descent = max(row.descent, box.descent)
        }
        return row
    }

    static func space(_ width: CGFloat) -> MathBox { MathBox(width: width) }

    static func layout(_ node: MathNode, size: CGFloat, display: Bool, depth: Int = 0) -> MathBox {
        let axis = size * 0.27
        let thickness = max(1, size * 0.055)
        let small = max(size * 0.7, 8)
        guard depth < 40 else { return glyph(node.plain, font: font(size)) }
        func sub(_ node: MathNode, _ size: CGFloat, _ display: Bool) -> MathBox {
            layout(node, size: size, display: display, depth: depth + 1)
        }
        switch node {
        case let .row(items):
            var boxes: [MathBox] = []
            var previous: MathNode.Kind?
            for item in items {
                var kind: MathNode.Kind?
                if case let .symbol(_, itemKind) = item { kind = itemKind }
                // Room around operators and relations, not for a leading sign or in scripts.
                let binary = previous != nil && previous != .op && previous != .relation && previous != .open && previous != .punct
                let pad: CGFloat
                switch kind {
                case .relation?: pad = size * 0.28
                case .op?: pad = binary ? size * 0.22 : 0
                default: pad = 0
                }
                let scale: CGFloat = size < 12 ? 0.5 : 1
                if previous == .function, kind != .open { boxes.append(space(size * 0.17)) }
                if previous == .punct, items.count > 1 { boxes.append(space(size * 0.12)) }
                if pad > 0 { boxes.append(space(pad * scale)) }
                boxes.append(sub(item, size, display))
                if pad > 0 { boxes.append(space(pad * scale)) }
                previous = kind ?? .upright
            }
            return row(boxes)
        case let .symbol(string, kind):
            var box = glyph(string, font: font(size, italic: kind == .variable))
            if kind == .variable { box.width += size * 0.04 }
            return box
        case let .text(string):
            return glyph(string, font: font(size))
        case let .space(em):
            return space(CGFloat(em) * size)
        case let .fraction(num, den):
            let childSize = display ? size : max(size * 0.78, 8)
            let top = sub(num, childSize, false), bottom = sub(den, childSize, false)
            let gap = size * 0.12, pad = size * 0.1
            let width = max(top.width, bottom.width) + 2 * pad
            var box = MathBox(width: width + size * 0.16)
            let ruleY = -axis - thickness / 2
            let topBaseline = ruleY - gap - top.descent
            let bottomBaseline = -axis + thickness / 2 + gap + bottom.ascent
            box.add(top, at: CGPoint(x: size * 0.08 + (width - top.width) / 2, y: topBaseline))
            box.add(bottom, at: CGPoint(x: size * 0.08 + (width - bottom.width) / 2, y: bottomBaseline))
            box.parts.append(.rule(CGRect(x: size * 0.08, y: ruleY, width: width, height: thickness)))
            box.ascent = -topBaseline + top.ascent
            box.descent = bottomBaseline + bottom.descent
            return box
        case let .scripts(base, lowerScript, upperScript):
            let baseBox = sub(base, size, display)
            var box = baseBox
            var extra: CGFloat = 0
            if let upperScript {
                let up = sub(upperScript, small, false)
                let shift = max(size * 0.4, baseBox.ascent - size * 0.55)
                box.add(up, at: CGPoint(x: baseBox.width, y: -shift))
                box.ascent = max(box.ascent, shift + up.ascent)
                extra = max(extra, up.width)
            }
            if let lowerScript {
                let down = sub(lowerScript, small, false)
                let shift = max(size * 0.2, baseBox.descent - size * 0.1)
                box.add(down, at: CGPoint(x: baseBox.width, y: shift))
                box.descent = max(box.descent, shift + down.descent)
                extra = max(extra, down.width)
            }
            box.width = baseBox.width + extra + size * 0.03
            return box
        case let .radical(content, index):
            let inner = sub(content, size, display)
            let gap = size * 0.1, sign = size * 0.55
            let top = -(inner.ascent + gap), bottom = inner.descent
            var indexBox: MathBox?
            var lead: CGFloat = 0
            if let index {
                let box = sub(index, max(size * 0.5, 7), false)
                lead = max(0, box.width - sign * 0.45)
                indexBox = box
            }
            let path = CGMutablePath()
            let start = CGPoint(x: lead, y: bottom - (bottom - top) * 0.42)
            path.move(to: start)
            path.addLine(to: CGPoint(x: lead + sign * 0.22, y: start.y - size * 0.05))
            path.addLine(to: CGPoint(x: lead + sign * 0.5, y: bottom))
            path.addLine(to: CGPoint(x: lead + sign, y: top))
            path.addLine(to: CGPoint(x: lead + sign + inner.width + size * 0.08, y: top))
            var box = MathBox(width: lead + sign + inner.width + size * 0.14)
            box.add(inner, at: CGPoint(x: lead + sign + size * 0.04, y: 0))
            box.parts.append(.stroke(path, thickness))
            box.ascent = -top + thickness
            box.descent = bottom + thickness
            if let indexBox {
                let baseline = start.y - size * 0.12
                box.add(indexBox, at: CGPoint(x: max(0, lead + sign * 0.45 - indexBox.width), y: baseline))
                box.ascent = max(box.ascent, -baseline + indexBox.ascent)
            }
            return box
        case let .bigOp(name, lower, upper):
            let word = name.contains(where: \.isLetter)
            let integral = "∫∬∮".contains(name)
            let op = word ? glyph(name, font: font(size))
                : centred(name, font: font(size * (display ? (integral ? 1.9 : 1.55) : 1.2)), axis: axis)
            if display, !integral {
                let below = lower.map { sub($0, small, false) }, above = upper.map { sub($0, small, false) }
                let width = max(op.width, below?.width ?? 0, above?.width ?? 0)
                let gap = size * 0.12
                var box = MathBox(width: width + size * 0.17)
                box.add(op, at: CGPoint(x: (width - op.width) / 2, y: 0))
                box.ascent = op.ascent
                box.descent = op.descent
                if let above {
                    let baseline = -op.ascent - gap - above.descent
                    box.add(above, at: CGPoint(x: (width - above.width) / 2, y: baseline))
                    box.ascent = -baseline + above.ascent
                }
                if let below {
                    let baseline = op.descent + gap + below.ascent
                    box.add(below, at: CGPoint(x: (width - below.width) / 2, y: baseline))
                    box.descent = baseline + below.descent
                }
                return box
            }
            // Beside: as scripts, the integral's at its top and foot.
            var box = op
            var extra: CGFloat = 0
            if let upper {
                let up = sub(upper, small, false)
                let shift = integral ? op.ascent - up.ascent * 0.6 : max(size * 0.4, op.ascent - size * 0.5)
                box.add(up, at: CGPoint(x: op.width + (integral ? size * 0.05 : 0), y: -shift))
                box.ascent = max(box.ascent, shift + up.ascent)
                extra = max(extra, up.width)
            }
            if let lower {
                let down = sub(lower, small, false)
                let shift = integral ? op.descent - down.descent * 0.4 : max(size * 0.2, op.descent - size * 0.1)
                box.add(down, at: CGPoint(x: op.width - (integral ? size * 0.12 : 0), y: shift))
                box.descent = max(box.descent, shift + down.descent)
                extra = max(extra, down.width)
            }
            box.width = op.width + extra + size * 0.17
            return box
        case let .fenced(left, content, right):
            let inner = sub(content, size, display)
            let half = max(inner.ascent - axis, inner.descent + axis)
            func delimiter(_ string: String) -> MathBox {
                guard !string.isEmpty else { return MathBox() }
                let plain = glyph(string, font: font(size))
                guard half * 2 > size * 1.15 else { return plain }
                let probe = centred(string, font: font(size), axis: axis)
                let inkHeight = probe.ascent + probe.descent
                guard inkHeight > 0 else { return plain }
                return centred(string, font: font(min(size * 6, size * half * 2.1 / inkHeight)), axis: axis)
            }
            return row([delimiter(left), space(size * 0.04), inner, space(size * 0.04), delimiter(right)])
        }
    }
}

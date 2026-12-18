import Foundation

//  The SVG subset stickers are made from (imported .svg files, Claude's answers), read into absolute path segments with
//  their paint; drawn and turned into a PNG on the device (StickerImport.swift). Foundation only, so it is checked off
//  the device.
//
//  Read: <svg> (viewBox, else width/height), <g>, <path d> (M L H V C S Q T A Z, absolute and relative; arcs become
//  cubic curves), <rect> (rx/ry), <circle>, <ellipse>, <line>, <polyline>, <polygon>, <text> with <tspan> (x, y, dx, dy,
//  font-size, font-weight, font-style, text-anchor, dominant-baseline; a positioned tspan starts a run of its own);
//  transform (translate, scale, rotate with or without centre, matrix, skewX, skewY) on any of them; fill, stroke,
//  stroke-width, stroke-dasharray, opacity, fill-opacity, stroke-opacity, fill-rule, stroke-linecap, stroke-linejoin as
//  attributes or in style="…", inherited through groups; marker-start/marker-end with any url(…) draw a plain arrowhead
//  in the stroke's colour (the <marker> itself is not read); colours as #rgb, #rgba, #rrggbb, #rrggbbaa, rgb()/rgba()
//  and basic names. Skipped with what is inside them: gradients, patterns, filters, masks, clip paths, <style>, <defs>,
//  <use>, images, everything unknown. Bounded: input size, elements, nesting, segments, texts; numbers clamped. Nothing
//  in an input makes it fail other than "nothing to draw". Texts are drawn on the device (StickerImport.rasterize).

struct SVGPoint: Equatable {
    var x: Double
    var y: Double
}

enum SVGSegment: Equatable {
    case move(SVGPoint)
    case line(SVGPoint)
    case quad(SVGPoint, SVGPoint)
    case cubic(SVGPoint, SVGPoint, SVGPoint)
    case close
}

struct SVGColor: Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double = 1
}

struct SVGShape: Equatable {
    var segments: [SVGSegment]
    /// nil: not filled.
    var fill: SVGColor?
    /// nil: not stroked.
    var stroke: SVGColor?
    var strokeWidth: Double
    var evenOdd = false
    /// "butt", "round", "square".
    var lineCap = "butt"
    /// "miter", "round", "bevel".
    var lineJoin = "miter"
    /// stroke-dasharray (even count, already scaled by the transform); empty: solid.
    var dash: [Double] = []
}

/// One run of text: drawn at (x, y) — the baseline's start, middle or end by `anchor` — in `transform`, with the
/// system font at `fontSize`, after the shapes before `order` (the index of the first shape drawn after it).
struct SVGText: Equatable {
    var text: String
    var x: Double
    var y: Double
    var fontSize: Double
    var bold = false
    var italic = false
    /// "start", "middle", "end".
    var anchor = "start"
    /// "auto", "middle" (centred on y), "hanging" (top at y).
    var baseline = "auto"
    var fill: SVGColor
    var transform: SVGTransform
    var order: Int
}

struct SVGBox: Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

struct SVGPicture: Equatable {
    var viewBox: SVGBox
    var shapes: [SVGShape]
    var texts: [SVGText] = []
}

/// An affine transform, as SVG writes it: (a b c d e f).
struct SVGTransform: Equatable {
    var a = 1.0, b = 0.0, c = 0.0, d = 1.0, e = 0.0, f = 0.0

    static let identity = SVGTransform()

    func apply(_ p: SVGPoint) -> SVGPoint {
        SVGPoint(x: a * p.x + c * p.y + e, y: b * p.x + d * p.y + f)
    }

    /// `self` then `other` inside it: self × other.
    func concatenating(_ o: SVGTransform) -> SVGTransform {
        SVGTransform(a: a * o.a + c * o.b, b: b * o.a + d * o.b, c: a * o.c + c * o.d, d: b * o.c + d * o.d,
                     e: a * o.e + c * o.f + e, f: b * o.e + d * o.f + f)
    }

    var scale: Double { abs(a * d - b * c).squareRoot() }
}

enum StickerSVG {
    static let maxBytes = 2_000_000
    static let maxElements = 5_000
    static let maxDepth = 64
    static let maxSegments = 200_000
    static let maxNumber = 1e6
    static let maxTexts = 500
    static let maxTextLength = 300

    // MARK: Document

    private struct Style {
        var fill: SVGColor? = SVGColor(red: 0, green: 0, blue: 0)
        var stroke: SVGColor?
        var strokeWidth = 1.0
        var opacity = 1.0
        var fillOpacity = 1.0
        var strokeOpacity = 1.0
        var evenOdd = false
        var lineCap = "butt"
        var lineJoin = "miter"
        var hidden = false
        var dash: [Double] = []
        var markerStart = false
        var markerEnd = false
        var fontSize = 16.0
        var bold = false
        var italic = false
        var anchor = "start"
        var baseline = "auto"
    }

    private struct Frame {
        var name: String
        var style: Style
        var transform: SVGTransform
        var skipping: Bool
    }

    private static let drawn: Set<String> = ["path", "rect", "circle", "ellipse", "line", "polyline", "polygon"]
    private static let containers: Set<String> = ["svg", "g", "a", "switch"]

    /// The picture in `text`, nil if there is no <svg> or nothing to draw.
    static func parse(_ text: String) -> SVGPicture? {
        let bytes = Array(text.utf8.prefix(maxBytes))
        var stack: [Frame] = []
        var shapes: [SVGShape] = []
        var texts: [SVGText] = []
        var segmentTotal = 0
        var viewBox: SVGBox?
        var sawSVG = false
        var elements = 0
        var i = 0
        let n = bytes.count

        func find(_ pattern: [UInt8], from start: Int) -> Int? {
            guard !pattern.isEmpty, start <= n - pattern.count else { return nil }
            var at = start
            while at <= n - pattern.count {
                if bytes[at] == pattern[0], Array(bytes[at..<(at + pattern.count)]) == pattern { return at }
                at += 1
            }
            return nil
        }
        func starts(_ pattern: String, at: Int) -> Bool {
            let p = Array(pattern.utf8)
            return at + p.count <= n && Array(bytes[at..<(at + p.count)]) == p
        }

        while i < n, elements < maxElements {
            guard bytes[i] == UInt8(ascii: "<") else { i += 1; continue }
            if starts("<!--", at: i) {
                guard let end = find(Array("-->".utf8), from: i + 4) else { break }
                i = end + 3
                continue
            }
            if starts("<![CDATA[", at: i) {
                guard let end = find(Array("]]>".utf8), from: i + 9) else { break }
                i = end + 3
                continue
            }
            if starts("<?", at: i) || starts("<!", at: i) {
                guard let end = find([UInt8(ascii: ">")], from: i + 2) else { break }
                i = end + 1
                continue
            }
            if starts("</", at: i) {
                guard let end = find([UInt8(ascii: ">")], from: i + 2) else { break }
                let name = localName(String(decoding: bytes[(i + 2)..<end], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
                if let index = stack.lastIndex(where: { $0.name == name }) { stack.removeSubrange(index...) }
                i = end + 1
                continue
            }
            // An opening tag: name, attributes (quoted values may hold ">"), then ">" or "/>".
            var j = i + 1
            var quote: UInt8?
            while j < n {
                let byte = bytes[j]
                if let q = quote {
                    if byte == q { quote = nil }
                } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                    quote = byte
                } else if byte == UInt8(ascii: ">") {
                    break
                }
                j += 1
            }
            guard j < n else { break }
            var inner = String(decoding: bytes[(i + 1)..<j], as: UTF8.self)
            let selfClosing = inner.hasSuffix("/")
            if selfClosing { inner.removeLast() }
            i = j + 1
            elements += 1
            let (rawName, attributes) = tag(inner)
            let name = localName(rawName)
            guard !name.isEmpty else { continue }

            let parent = stack.last
            var style = parent?.style ?? Style()
            var transform = parent?.transform ?? .identity
            var skipping = parent?.skipping ?? false
            if !skipping, stack.count >= maxDepth { skipping = true }
            if !skipping, !drawn.contains(name), !containers.contains(name), name != "text" { skipping = true }
            if !skipping {
                apply(attributes, to: &style)
                if let value = attributes["transform"] { transform = transform.concatenating(parseTransform(value)) }
                if name == "svg" {
                    if !sawSVG {
                        sawSVG = true
                        viewBox = box(attributes)
                    } else {
                        // A nested <svg> is read as a group at its x/y.
                        let x = length(attributes["x"]) ?? 0, y = length(attributes["y"]) ?? 0
                        transform = transform.concatenating(SVGTransform(e: x, f: y))
                    }
                }
                if style.hidden { skipping = true }
            }
            if name == "text", !selfClosing {
                // Its content up to </text> is read here, tspans included; nothing inside becomes a frame.
                let end = find(Array("</text>".utf8), from: i) ?? n
                if !skipping, sawSVG, texts.count < maxTexts {
                    let content = String(decoding: bytes[i..<end], as: UTF8.self)
                    for run in textRuns(content, attributes: attributes, style: style, transform: transform, order: shapes.count) {
                        guard texts.count < maxTexts else { break }
                        texts.append(run)
                    }
                    elements += content.filter { $0 == "<" }.count
                }
                i = min(end + 7, n)
                continue
            }
            if !skipping, sawSVG, drawn.contains(name), segmentTotal < maxSegments {
                var segments = geometry(of: name, attributes)
                if !segments.isEmpty {
                    segments = segments.map { transformed($0, by: transform) }
                    segmentTotal += segments.count
                    // A line has no inside.
                    let fill = name == "line" ? nil : style.fill
                    var shape = SVGShape(segments: segments,
                                         fill: fill.map { faded($0, by: style.opacity * style.fillOpacity) },
                                         stroke: style.stroke.map { faded($0, by: style.opacity * style.strokeOpacity) },
                                         strokeWidth: style.strokeWidth * transform.scale, evenOdd: style.evenOdd,
                                         lineCap: style.lineCap, lineJoin: style.lineJoin)
                    if shape.strokeWidth <= 0 || !shape.strokeWidth.isFinite { shape.stroke = nil }
                    if shape.stroke != nil, !style.dash.isEmpty {
                        shape.dash = style.dash.map { $0 * transform.scale }
                    }
                    var heads: [SVGShape] = []
                    if let color = shape.stroke, style.markerStart || style.markerEnd {
                        heads = arrowheads(&shape.segments, start: style.markerStart, end: style.markerEnd,
                                           width: shape.strokeWidth).map { SVGShape(segments: $0, fill: color, stroke: nil, strokeWidth: 0) }
                    }
                    if shape.fill != nil || shape.stroke != nil { shapes.append(shape) }
                    shapes += heads
                }
            }
            if !selfClosing {
                stack.append(Frame(name: name, style: style, transform: transform, skipping: skipping))
            }
        }
        guard sawSVG, !shapes.isEmpty || !texts.isEmpty else { return nil }
        let frame = viewBox ?? bounds(of: shapes + texts.map(textBox))
        guard frame.width > 0, frame.height > 0 else { return nil }
        return SVGPicture(viewBox: frame, shapes: shapes, texts: texts)
    }

    private static func faded(_ color: SVGColor, by opacity: Double) -> SVGColor {
        var color = color
        color.alpha = min(max(color.alpha * opacity, 0), 1)
        return color
    }

    private static func localName(_ name: String) -> String {
        let lower = name.lowercased()
        if let colon = lower.lastIndex(of: ":") { return String(lower[lower.index(after: colon)...]) }
        return lower
    }

    /// Name and attributes of the inside of a tag.
    private static func tag(_ inner: String) -> (String, [String: String]) {
        let chars = Array(inner.unicodeScalars)
        var i = 0
        while i < chars.count, !isSpace(chars[i]) { i += 1 }
        let name = String(String.UnicodeScalarView(chars[0..<i]))
        var attributes: [String: String] = [:]
        while i < chars.count, attributes.count < 200 {
            while i < chars.count, isSpace(chars[i]) { i += 1 }
            let start = i
            while i < chars.count, chars[i] != "=", !isSpace(chars[i]) { i += 1 }
            let key = String(String.UnicodeScalarView(chars[start..<i])).lowercased()
            while i < chars.count, isSpace(chars[i]) { i += 1 }
            guard i < chars.count, chars[i] == "=" else {
                if i == start { i += 1 }
                continue
            }
            i += 1
            while i < chars.count, isSpace(chars[i]) { i += 1 }
            guard i < chars.count else { break }
            var value = ""
            if chars[i] == "\"" || chars[i] == "'" {
                let quote = chars[i]
                i += 1
                let valueStart = i
                while i < chars.count, chars[i] != quote { i += 1 }
                value = String(String.UnicodeScalarView(chars[valueStart..<min(i, chars.count)]))
                i += 1
            } else {
                let valueStart = i
                while i < chars.count, !isSpace(chars[i]) { i += 1 }
                value = String(String.UnicodeScalarView(chars[valueStart..<i]))
            }
            if !key.isEmpty, attributes[key] == nil { attributes[key] = unescaped(value) }
        }
        return (name, attributes)
    }

    private static func isSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\n" || c == "\r" || c == "\t" }

    static func unescaped(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            guard let semi = after.prefix(12).firstIndex(of: ";") else { out += "&"; rest = after; continue }
            let name = String(after[..<semi])
            var scalar: Unicode.Scalar?
            switch name {
            case "lt": scalar = "<"
            case "gt": scalar = ">"
            case "quot": scalar = "\""
            case "apos": scalar = "'"
            case "amp": scalar = "&"
            case "nbsp": scalar = " "
            default:
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    scalar = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init)
                } else if name.hasPrefix("#") {
                    scalar = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init)
                }
            }
            if let scalar, scalar.value != 0 {
                out.unicodeScalars.append(scalar)
                rest = after[after.index(after: semi)...]
            } else {
                out += "&"
                rest = after
            }
        }
        return out + rest
    }

    private static func box(_ attributes: [String: String]) -> SVGBox? {
        if let text = attributes["viewbox"] {
            let numbers = numberList(text)
            if numbers.count == 4, numbers[2] > 0, numbers[3] > 0 {
                return SVGBox(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
            }
        }
        if let width = length(attributes["width"]), let height = length(attributes["height"]), width > 0, height > 0 {
            return SVGBox(x: 0, y: 0, width: width, height: height)
        }
        return nil
    }

    private static func bounds(of shapes: [SVGShape]) -> SVGBox {
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for shape in shapes {
            for segment in shape.segments {
                let points: [SVGPoint]
                switch segment {
                case let .move(p), let .line(p): points = [p]
                case let .quad(a, b): points = [a, b]
                case let .cubic(a, b, c): points = [a, b, c]
                case .close: points = []
                }
                for p in points {
                    minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y)
                }
            }
        }
        guard minX.isFinite, maxX > minX, maxY > minY else { return SVGBox(x: 0, y: 0, width: 0, height: 0) }
        return SVGBox(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    // MARK: Style

    private static func apply(_ attributes: [String: String], to style: inout Style) {
        var properties = attributes
        // style="…" wins over the attributes.
        if let inline = attributes["style"] {
            for declaration in inline.split(separator: ";") {
                let parts = declaration.split(separator: ":", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
                properties[key] = parts[1].replacingOccurrences(of: "!important", with: "").trimmingCharacters(in: .whitespaces)
            }
        }
        if let value = properties["fill"] { style.fill = paint(value, current: style.fill) }
        if let value = properties["stroke"] { style.stroke = paint(value, current: style.stroke) }
        if let value = length(properties["stroke-width"]) { style.strokeWidth = max(0, value) }
        if let value = fraction(properties["opacity"]) { style.opacity *= value }
        if let value = fraction(properties["fill-opacity"]) { style.fillOpacity = value }
        if let value = fraction(properties["stroke-opacity"]) { style.strokeOpacity = value }
        if let value = properties["fill-rule"]?.lowercased() { style.evenOdd = value == "evenodd" }
        if let value = properties["stroke-linecap"]?.lowercased(), ["butt", "round", "square"].contains(value) { style.lineCap = value }
        if let value = properties["stroke-linejoin"]?.lowercased(), ["miter", "round", "bevel"].contains(value) { style.lineJoin = value }
        if properties["display"]?.lowercased() == "none" || properties["visibility"]?.lowercased() == "hidden" { style.hidden = true }
        if let value = properties["stroke-dasharray"] { style.dash = dashes(value) }
        if let value = properties["marker-start"] { style.markerStart = value.lowercased().contains("url(") }
        if let value = properties["marker-end"] { style.markerEnd = value.lowercased().contains("url(") }
        if let value = properties["font-size"], let size = fontSize(value, inherited: style.fontSize) { style.fontSize = size }
        if let value = properties["font-weight"]?.lowercased() {
            style.bold = value == "bold" || value == "bolder" || (Double(value).map { $0 >= 600 } ?? false)
        }
        if let value = properties["font-style"]?.lowercased() { style.italic = value == "italic" || value == "oblique" }
        if let value = properties["text-anchor"]?.lowercased(), ["start", "middle", "end"].contains(value) { style.anchor = value }
        if let value = (properties["dominant-baseline"] ?? properties["alignment-baseline"])?.lowercased() {
            switch value {
            case "middle", "central": style.baseline = "middle"
            case "hanging", "text-before-edge", "text-top": style.baseline = "hanging"
            default: style.baseline = "auto"
            }
        }
    }

    /// stroke-dasharray: an even list of lengths (an odd one twice, as SVG says); empty for none or nonsense.
    static func dashes(_ text: String) -> [Double] {
        let values = numberList(text).prefix(20).map { $0 }
        guard !values.isEmpty, values.allSatisfy({ $0 >= 0 }), values.reduce(0, +) > 0 else { return [] }
        return values.count % 2 == 1 ? values + values : values
    }

    /// A font size: a number (units ignored), or em / % of the inherited size; within 1…1000.
    private static func fontSize(_ text: String, inherited: Double) -> Double? {
        let value = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard let number = numberList(value).first, number > 0 else { return nil }
        let size = value.hasSuffix("em") && !value.hasSuffix("rem") ? number * inherited : value.hasSuffix("%") ? number / 100 * inherited : number
        return min(max(size, 1), 1000)
    }

    private static func fraction(_ text: String?) -> Double? {
        guard var text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        var percent = false
        if text.hasSuffix("%") { text.removeLast(); percent = true }
        guard let value = Double(text), value.isFinite else { return nil }
        return min(max(percent ? value / 100 : value, 0), 1)
    }

    /// A length: its number, units ignored ("12px" is 12).
    static func length(_ text: String?) -> Double? {
        guard let text else { return nil }
        return numberList(text).first
    }

    /// A paint: nil for none (and for what this subset does not draw: gradients without a fallback colour).
    static func paint(_ text: String, current: SVGColor?) -> SVGColor? {
        let value = text.trimmingCharacters(in: .whitespaces)
        let lower = value.lowercased()
        if lower == "inherit" { return current }
        if lower.hasPrefix("url(") {
            // "url(#g) red": the fallback colour.
            guard let close = lower.firstIndex(of: ")") else { return nil }
            let rest = lower[lower.index(after: close)...].trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? nil : color(rest)
        }
        return color(lower)
    }

    static func color(_ text: String) -> SVGColor? {
        let value = text.trimmingCharacters(in: .whitespaces).lowercased()
        if value == "none" || value == "transparent" || value.isEmpty { return nil }
        if value == "currentcolor" { return SVGColor(red: 0, green: 0, blue: 0) }
        if value.hasPrefix("#") {
            let hex = Array(value.dropFirst())
            guard hex.allSatisfy(\.isHexDigit) else { return nil }
            func digit(_ i: Int) -> Double { Double(Int(String(hex[i]), radix: 16) ?? 0) }
            switch hex.count {
            case 3, 4:
                return SVGColor(red: digit(0) * 17 / 255, green: digit(1) * 17 / 255, blue: digit(2) * 17 / 255,
                                alpha: hex.count == 4 ? digit(3) * 17 / 255 : 1)
            case 6, 8:
                func pair(_ i: Int) -> Double { (digit(i) * 16 + digit(i + 1)) / 255 }
                return SVGColor(red: pair(0), green: pair(2), blue: pair(4), alpha: hex.count == 8 ? pair(6) : 1)
            default:
                return nil
            }
        }
        if value.hasPrefix("rgb") {
            guard let open = value.firstIndex(of: "("), let close = value.lastIndex(of: ")"), open < close else { return nil }
            let parts = value[value.index(after: open)..<close].split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" })
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard parts.count >= 3 else { return nil }
            func channel(_ part: String) -> Double {
                if part.hasSuffix("%") { return min(max((Double(part.dropLast()) ?? 0) / 100, 0), 1) }
                return min(max((Double(part) ?? 0) / 255, 0), 1)
            }
            let alpha = parts.count >= 4 ? (fraction(parts[3]) ?? 1) : 1
            return SVGColor(red: channel(parts[0]), green: channel(parts[1]), blue: channel(parts[2]), alpha: alpha)
        }
        guard let hex = namedColors[value] else { return nil }
        return color(hex)
    }

    private static let namedColors: [String: String] = [
        "black": "#000000", "white": "#ffffff", "red": "#ff0000", "green": "#008000", "blue": "#0000ff", "yellow": "#ffff00",
        "orange": "#ffa500", "purple": "#800080", "pink": "#ffc0cb", "gray": "#808080", "grey": "#808080", "brown": "#a52a2a",
        "cyan": "#00ffff", "aqua": "#00ffff", "magenta": "#ff00ff", "fuchsia": "#ff00ff", "lime": "#00ff00", "navy": "#000080",
        "teal": "#008080", "maroon": "#800000", "olive": "#808000", "silver": "#c0c0c0", "gold": "#ffd700",
        "lightgray": "#d3d3d3", "lightgrey": "#d3d3d3", "darkgray": "#a9a9a9", "darkgrey": "#a9a9a9", "lightblue": "#add8e6",
        "darkblue": "#00008b", "darkgreen": "#006400", "lightgreen": "#90ee90", "skyblue": "#87ceeb", "beige": "#f5f5dc",
        "coral": "#ff7f50", "salmon": "#fa8072", "tomato": "#ff6347", "violet": "#ee82ee", "indigo": "#4b0082",
        "turquoise": "#40e0d0", "khaki": "#f0e68c", "crimson": "#dc143c", "chocolate": "#d2691e", "tan": "#d2b48c",
        "orangered": "#ff4500", "hotpink": "#ff69b4", "deeppink": "#ff1493", "steelblue": "#4682b4", "royalblue": "#4169e1",
        "forestgreen": "#228b22", "seagreen": "#2e8b57", "goldenrod": "#daa520", "sienna": "#a0522d", "peru": "#cd853f",
        "lavender": "#e6e6fa", "ivory": "#fffff0", "wheat": "#f5deb3", "plum": "#dda0dd", "orchid": "#da70d6",
        "slategray": "#708090", "dimgray": "#696969", "whitesmoke": "#f5f5f5", "lightyellow": "#ffffe0", "lightpink": "#ffb6c1",
    ]

    // MARK: Transforms

    static func parseTransform(_ text: String) -> SVGTransform {
        var result = SVGTransform.identity
        var rest = Substring(text.lowercased())
        var count = 0
        while let open = rest.firstIndex(of: "("), let close = rest[open...].firstIndex(of: ")"), count < 50 {
            count += 1
            let name = rest[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " ,\t\n\r"))
            let v = numberList(String(rest[rest.index(after: open)..<close]))
            rest = rest[rest.index(after: close)...]
            var t = SVGTransform.identity
            switch name {
            case "matrix" where v.count == 6:
                t = SVGTransform(a: v[0], b: v[1], c: v[2], d: v[3], e: v[4], f: v[5])
            case "translate" where !v.isEmpty:
                t = SVGTransform(e: v[0], f: v.count > 1 ? v[1] : 0)
            case "scale" where !v.isEmpty:
                t = SVGTransform(a: v[0], d: v.count > 1 ? v[1] : v[0])
            case "rotate" where !v.isEmpty:
                let angle = v[0] * .pi / 180
                let r = SVGTransform(a: cos(angle), b: sin(angle), c: -sin(angle), d: cos(angle))
                if v.count >= 3 {
                    t = SVGTransform(e: v[1], f: v[2]).concatenating(r).concatenating(SVGTransform(e: -v[1], f: -v[2]))
                } else {
                    t = r
                }
            case "skewx" where !v.isEmpty:
                t = SVGTransform(c: tan(v[0] * .pi / 180))
            case "skewy" where !v.isEmpty:
                t = SVGTransform(b: tan(v[0] * .pi / 180))
            default:
                continue
            }
            result = result.concatenating(t)
        }
        return result
    }

    private static func transformed(_ segment: SVGSegment, by t: SVGTransform) -> SVGSegment {
        guard t != .identity else { return segment }
        switch segment {
        case let .move(p): return .move(t.apply(p))
        case let .line(p): return .line(t.apply(p))
        case let .quad(a, b): return .quad(t.apply(a), t.apply(b))
        case let .cubic(a, b, c): return .cubic(t.apply(a), t.apply(b), t.apply(c))
        case .close: return .close
        }
    }

    // MARK: Shapes

    private static func geometry(of name: String, _ a: [String: String]) -> [SVGSegment] {
        func number(_ key: String) -> Double { length(a[key]) ?? 0 }
        switch name {
        case "path":
            return pathSegments(a["d"] ?? "")
        case "rect":
            let x = number("x"), y = number("y"), w = number("width"), h = number("height")
            guard w > 0, h > 0 else { return [] }
            var rx = length(a["rx"]), ry = length(a["ry"])
            if rx == nil { rx = ry }
            if ry == nil { ry = rx }
            let cx = min(max(rx ?? 0, 0), w / 2), cy = min(max(ry ?? 0, 0), h / 2)
            if cx <= 0 || cy <= 0 {
                return [.move(SVGPoint(x: x, y: y)), .line(SVGPoint(x: x + w, y: y)), .line(SVGPoint(x: x + w, y: y + h)),
                        .line(SVGPoint(x: x, y: y + h)), .close]
            }
            let k = 0.552_284_75
            let p = { (px: Double, py: Double) in SVGPoint(x: px, y: py) }
            return [.move(p(x + cx, y)), .line(p(x + w - cx, y)),
                    .cubic(p(x + w - cx + k * cx, y), p(x + w, y + cy - k * cy), p(x + w, y + cy)),
                    .line(p(x + w, y + h - cy)),
                    .cubic(p(x + w, y + h - cy + k * cy), p(x + w - cx + k * cx, y + h), p(x + w - cx, y + h)),
                    .line(p(x + cx, y + h)),
                    .cubic(p(x + cx - k * cx, y + h), p(x, y + h - cy + k * cy), p(x, y + h - cy)),
                    .line(p(x, y + cy)),
                    .cubic(p(x, y + cy - k * cy), p(x + cx - k * cx, y), p(x + cx, y)), .close]
        case "circle":
            let r = number("r")
            return ellipse(cx: number("cx"), cy: number("cy"), rx: r, ry: r)
        case "ellipse":
            return ellipse(cx: number("cx"), cy: number("cy"), rx: number("rx"), ry: number("ry"))
        case "line":
            return [.move(SVGPoint(x: number("x1"), y: number("y1"))), .line(SVGPoint(x: number("x2"), y: number("y2")))]
        case "polyline", "polygon":
            let v = numberList(a["points"] ?? "")
            guard v.count >= 4 else { return [] }
            var segments: [SVGSegment] = [.move(SVGPoint(x: v[0], y: v[1]))]
            var i = 2
            while i + 1 < v.count, segments.count < maxSegments {
                segments.append(.line(SVGPoint(x: v[i], y: v[i + 1])))
                i += 2
            }
            if name == "polygon" { segments.append(.close) }
            return segments
        default:
            return []
        }
    }

    private static func ellipse(cx: Double, cy: Double, rx: Double, ry: Double) -> [SVGSegment] {
        guard rx > 0, ry > 0 else { return [] }
        let k = 0.552_284_75
        let p = { (x: Double, y: Double) in SVGPoint(x: x, y: y) }
        return [.move(p(cx + rx, cy)),
                .cubic(p(cx + rx, cy + k * ry), p(cx + k * rx, cy + ry), p(cx, cy + ry)),
                .cubic(p(cx - k * rx, cy + ry), p(cx - rx, cy + k * ry), p(cx - rx, cy)),
                .cubic(p(cx - rx, cy - k * ry), p(cx - k * rx, cy - ry), p(cx, cy - ry)),
                .cubic(p(cx + k * rx, cy - ry), p(cx + rx, cy - k * ry), p(cx + rx, cy)), .close]
    }

    // MARK: Text

    /// The runs of a <text> element's content (`content`: what lies between its tags): its own text and that of its
    /// tspans, white space collapsed; a tspan with x, y, dx or dy starts a new run there (dy and dx may be in em).
    private static func textRuns(_ content: String, attributes: [String: String], style: Style, transform: SVGTransform,
                                 order: Int) -> [SVGText] {
        var runs: [SVGText] = []
        var x = length(attributes["x"]) ?? 0, y = length(attributes["y"]) ?? 0
        x += offset(attributes["dx"], fontSize: style.fontSize)
        y += offset(attributes["dy"], fontSize: style.fontSize)
        var runStyle = style
        var runX = x, runY = y
        var text = ""
        func flush() {
            let collapsed = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" }).joined(separator: " ")
            text = ""
            guard !collapsed.isEmpty, let fill = runStyle.fill, !runStyle.hidden else { return }
            runs.append(SVGText(text: String(collapsed.prefix(maxTextLength)), x: runX, y: runY, fontSize: runStyle.fontSize,
                                bold: runStyle.bold, italic: runStyle.italic, anchor: runStyle.anchor, baseline: runStyle.baseline,
                                fill: faded(fill, by: runStyle.opacity * runStyle.fillOpacity), transform: transform, order: order))
        }
        var rest = Substring(content)
        var guardCount = 0
        while !rest.isEmpty, guardCount < 2_000 {
            guardCount += 1
            guard let open = rest.firstIndex(of: "<") else {
                text += unescaped(String(rest))
                break
            }
            text += unescaped(String(rest[..<open]))
            guard let close = rest[open...].firstIndex(of: ">") else { break }
            var inner = String(rest[rest.index(after: open)..<close])
            rest = rest[rest.index(after: close)...]
            if inner.hasPrefix("/") || inner.hasPrefix("!") || inner.hasPrefix("?") { continue }
            if inner.hasSuffix("/") { inner.removeLast() }
            let (rawName, tspan) = tag(inner)
            guard localName(rawName) == "tspan" else { continue }
            let positioned = ["x", "y", "dx", "dy"].contains { tspan[$0] != nil }
            guard positioned else { continue }
            flush()
            var own = style
            apply(tspan, to: &own)
            if let value = length(tspan["x"]) { x = value }
            if let value = length(tspan["y"]) { y = value }
            x += offset(tspan["dx"], fontSize: own.fontSize)
            y += offset(tspan["dy"], fontSize: own.fontSize)
            runStyle = own
            runX = x
            runY = y
        }
        flush()
        return runs
    }

    /// dx or dy: its first number, in em when it says so.
    private static func offset(_ text: String?, fontSize: Double) -> Double {
        guard let text, let number = numberList(text).first else { return 0 }
        return text.lowercased().contains("em") ? number * fontSize : number
    }

    /// A rough box around a run (only for a picture without viewBox and size): 0.6 em a character.
    private static func textBox(_ text: SVGText) -> SVGShape {
        let width = Double(text.text.count) * text.fontSize * 0.6
        let left = text.anchor == "middle" ? text.x - width / 2 : text.anchor == "end" ? text.x - width : text.x
        let top = text.y - text.fontSize
        let corners = [SVGPoint(x: left, y: top), SVGPoint(x: left + width, y: top), SVGPoint(x: left + width, y: text.y + text.fontSize * 0.3),
                       SVGPoint(x: left, y: text.y + text.fontSize * 0.3)].map(text.transform.apply)
        return SVGShape(segments: [.move(corners[0])] + corners.dropFirst().map { .line($0) }, fill: nil, stroke: nil, strokeWidth: 0)
    }

    // MARK: Markers

    /// Arrowheads at the start and/or end of each open subpath (pointing outwards), as filled triangles; the line is
    /// pulled back under the head so its blunt end does not show at the tip. `width`: the stroke's width.
    private static func arrowheads(_ segments: inout [SVGSegment], start: Bool, end: Bool, width: Double) -> [[SVGSegment]] {
        let length = max(4 * width + 4, 6)
        var heads: [[SVGSegment]] = []
        func head(tip: SVGPoint, from: SVGPoint) -> SVGPoint? {
            let dx = tip.x - from.x, dy = tip.y - from.y
            let norm = (dx * dx + dy * dy).squareRoot()
            guard norm > 1e-9, norm.isFinite else { return nil }
            let ux = dx / norm, uy = dy / norm
            let base = SVGPoint(x: tip.x - ux * length, y: tip.y - uy * length)
            let half = length * 0.45
            heads.append([.move(tip), .line(SVGPoint(x: base.x - uy * half, y: base.y + ux * half)),
                          .line(SVGPoint(x: base.x + uy * half, y: base.y - ux * half)), .close])
            // Pulled back by at most half the last piece.
            let back = min(length * 0.6, norm / 2)
            return SVGPoint(x: tip.x - ux * back, y: tip.y - uy * back)
        }
        func endPoint(_ segment: SVGSegment) -> SVGPoint? {
            switch segment {
            case let .move(p), let .line(p), let .quad(_, p), let .cubic(_, _, p): return p
            case .close: return nil
            }
        }
        // Subpaths: from each move to the next; closed ones get no heads.
        var index = 0
        while index < segments.count, heads.count < 400 {
            guard case let .move(origin) = segments[index] else { index += 1; continue }
            var last = index
            while last + 1 < segments.count, !isMove(segments[last + 1]) { last += 1 }
            let closed = segments[index...last].contains(.close)
            if !closed, last > index {
                if end, let tip = endPoint(segments[last]) {
                    let previous = last - 1 >= index ? endPoint(segments[last - 1]) ?? origin : origin
                    let from: SVGPoint
                    switch segments[last] {
                    case let .cubic(a, b, p): from = b != p ? b : (a != p ? a : previous)
                    case let .quad(a, p): from = a != p ? a : previous
                    default: from = previous
                    }
                    if let pulled = head(tip: tip, from: from) {
                        switch segments[last] {
                        case .line: segments[last] = .line(pulled)
                        case let .quad(a, _): segments[last] = .quad(a, pulled)
                        case let .cubic(a, b, _): segments[last] = .cubic(a, b, pulled)
                        default: break
                        }
                    }
                }
                if start {
                    let from: SVGPoint?
                    switch segments[index + 1] {
                    case let .line(p): from = p
                    case let .quad(a, p): from = a != origin ? a : p
                    case let .cubic(a, b, p): from = a != origin ? a : (b != origin ? b : p)
                    default: from = nil
                    }
                    if let from, let pulled = head(tip: origin, from: from) { segments[index] = .move(pulled) }
                }
            }
            index = last + 1
        }
        return heads
    }

    private static func isMove(_ segment: SVGSegment) -> Bool {
        if case .move = segment { return true }
        return false
    }

    // MARK: Numbers and path data

    private struct Scanner {
        let chars: [UInt8]
        var i = 0

        var atEnd: Bool { i >= chars.count }

        mutating func skipSeparators() {
            while i < chars.count, chars[i] == 32 || chars[i] == 44 || chars[i] == 9 || chars[i] == 10 || chars[i] == 13 { i += 1 }
        }

        /// A number at the cursor (after separators), clamped; nil (cursor unmoved) if there is none.
        mutating func number() -> Double? {
            skipSeparators()
            let start = i
            var j = i
            if j < chars.count, chars[j] == 43 || chars[j] == 45 { j += 1 }
            var digits = 0
            while j < chars.count, chars[j] >= 48 && chars[j] <= 57 { j += 1; digits += 1 }
            if j < chars.count, chars[j] == 46 {
                j += 1
                while j < chars.count, chars[j] >= 48 && chars[j] <= 57 { j += 1; digits += 1 }
            }
            guard digits > 0 else { return nil }
            if j < chars.count, chars[j] == 101 || chars[j] == 69 {
                var k = j + 1
                if k < chars.count, chars[k] == 43 || chars[k] == 45 { k += 1 }
                let exponentStart = k
                while k < chars.count, chars[k] >= 48 && chars[k] <= 57 { k += 1 }
                if k > exponentStart { j = k }
            }
            i = j
            let text = String(decoding: chars[start..<j], as: UTF8.self)
            guard let value = Double(text) else { return 0 }
            if value.isNaN { return 0 }
            return min(max(value, -StickerSVG.maxNumber), StickerSVG.maxNumber)
        }

        /// An arc flag: a single 0 or 1, separators optional.
        mutating func flag() -> Double? {
            skipSeparators()
            guard i < chars.count, chars[i] == 48 || chars[i] == 49 else { return nil }
            defer { i += 1 }
            return chars[i] == 49 ? 1 : 0
        }

        mutating func command() -> UInt8? {
            skipSeparators()
            guard i < chars.count else { return nil }
            let c = chars[i]
            if (c >= 65 && c <= 90) || (c >= 97 && c <= 122) {
                i += 1
                return c
            }
            return nil
        }
    }

    static func numberList(_ text: String) -> [Double] {
        var scanner = Scanner(chars: Array(text.utf8.prefix(maxBytes)))
        var values: [Double] = []
        while !scanner.atEnd, values.count < maxSegments * 2 {
            if let value = scanner.number() {
                values.append(value)
            } else {
                // Skip what is no number (a unit, a stray letter).
                scanner.i += 1
            }
        }
        return values
    }

    /// Path data as absolute segments (arcs as cubic curves). Reading stops at the first error, keeping what came before.
    static func pathSegments(_ d: String) -> [SVGSegment] {
        var s = Scanner(chars: Array(d.utf8.prefix(maxBytes)))
        var out: [SVGSegment] = []
        var current = SVGPoint(x: 0, y: 0)
        var start = current
        var lastControl: SVGPoint?
        var lastQuad: SVGPoint?
        var command: UInt8 = 0
        var hasStart = false

        while !s.atEnd, out.count < maxSegments {
            if let c = s.command() {
                command = c
            } else if command == 0 || command == UInt8(ascii: "Z") || command == UInt8(ascii: "z") {
                break
            }
            let relative = command >= 97
            let upper = relative ? command - 32 : command
            let base = relative ? current : SVGPoint(x: 0, y: 0)
            func point() -> SVGPoint? {
                guard let x = s.number(), let y = s.number() else { return nil }
                return SVGPoint(x: base.x + x, y: base.y + y)
            }
            var control: SVGPoint?
            var quad: SVGPoint?
            switch upper {
            case UInt8(ascii: "M"):
                guard let p = point() else { return out }
                out.append(.move(p))
                current = p
                start = p
                hasStart = true
                // Further pairs are lines.
                command = relative ? UInt8(ascii: "l") : UInt8(ascii: "L")
            case UInt8(ascii: "L"):
                guard let p = point() else { return out }
                if !hasStart { out.append(.move(current)); hasStart = true }
                out.append(.line(p))
                current = p
            case UInt8(ascii: "H"):
                guard let x = s.number() else { return out }
                if !hasStart { out.append(.move(current)); hasStart = true }
                current = SVGPoint(x: (relative ? current.x : 0) + x, y: current.y)
                out.append(.line(current))
            case UInt8(ascii: "V"):
                guard let y = s.number() else { return out }
                if !hasStart { out.append(.move(current)); hasStart = true }
                current = SVGPoint(x: current.x, y: (relative ? current.y : 0) + y)
                out.append(.line(current))
            case UInt8(ascii: "C"):
                guard let a = point(), let b = point(), let p = point() else { return out }
                if !hasStart { out.append(.move(current)); hasStart = true }
                out.append(.cubic(a, b, p))
                control = b
                current = p
            case UInt8(ascii: "S"):
                guard let b = point(), let p = point() else { return out }
                if !hasStart { out.append(.move(current)); hasStart = true }
                let a = lastControl.map { SVGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                out.append(.cubic(a, b, p))
                control = b
                current = p
            case UInt8(ascii: "Q"):
                guard let a = point(), let p = point() else { return out }
                if !hasStart { out.append(.move(current)); hasStart = true }
                out.append(.quad(a, p))
                quad = a
                current = p
            case UInt8(ascii: "T"):
                guard let p = point() else { return out }
                if !hasStart { out.append(.move(current)); hasStart = true }
                let a = lastQuad.map { SVGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                out.append(.quad(a, p))
                quad = a
                current = p
            case UInt8(ascii: "A"):
                guard let rx = s.number(), let ry = s.number(), let rotation = s.number(),
                      let large = s.flag(), let sweep = s.flag(), let p = point() else { return out }
                if !hasStart { out.append(.move(current)); hasStart = true }
                out.append(contentsOf: arc(from: current, rx: rx, ry: ry, rotation: rotation, large: large != 0, sweep: sweep != 0, to: p))
                current = p
            case UInt8(ascii: "Z"):
                if hasStart { out.append(.close) }
                current = start
                hasStart = false
            default:
                // An unknown command ends the path data, as in browsers.
                return out
            }
            lastControl = control
            lastQuad = quad
        }
        return out
    }

    /// An elliptical arc as cubic curves (SVG 1.1, appendix F.6).
    static func arc(from p0: SVGPoint, rx: Double, ry: Double, rotation: Double, large: Bool, sweep: Bool,
                    to p: SVGPoint) -> [SVGSegment] {
        if p0 == p { return [] }
        var rx = abs(rx), ry = abs(ry)
        guard rx > 0, ry > 0 else { return [.line(p)] }
        let phi = rotation * .pi / 180
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let dx2 = (p0.x - p.x) / 2, dy2 = (p0.y - p.y) / 2
        let x1 = cosPhi * dx2 + sinPhi * dy2
        let y1 = -sinPhi * dx2 + cosPhi * dy2
        let lambda = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry)
        if lambda > 1 {
            rx *= lambda.squareRoot()
            ry *= lambda.squareRoot()
        }
        let numerator = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1
        guard denominator > 0 else { return [.line(p)] }
        let coefficient = (large == sweep ? -1.0 : 1.0) * max(0, numerator / denominator).squareRoot()
        let cxp = coefficient * rx * y1 / ry
        let cyp = -coefficient * ry * x1 / rx
        let cx = cosPhi * cxp - sinPhi * cyp + (p0.x + p.x) / 2
        let cy = sinPhi * cxp + cosPhi * cyp + (p0.y + p.y) / 2
        func angle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
            atan2(ux * vy - uy * vx, ux * vx + uy * vy)
        }
        let theta = angle(1, 0, (x1 - cxp) / rx, (y1 - cyp) / ry)
        var delta = angle((x1 - cxp) / rx, (y1 - cyp) / ry, (-x1 - cxp) / rx, (-y1 - cyp) / ry)
        if !sweep, delta > 0 { delta -= 2 * .pi }
        if sweep, delta < 0 { delta += 2 * .pi }
        guard delta.isFinite, theta.isFinite else { return [.line(p)] }
        let count = max(1, min(8, Int((abs(delta) / (.pi / 2)).rounded(.up))))
        let step = delta / Double(count)
        let alpha = 4.0 / 3.0 * tan(step / 4)
        func map(_ ux: Double, _ uy: Double) -> SVGPoint {
            SVGPoint(x: cx + rx * ux * cosPhi - ry * uy * sinPhi, y: cy + rx * ux * sinPhi + ry * uy * cosPhi)
        }
        var out: [SVGSegment] = []
        var t1 = theta
        for index in 0..<count {
            let t2 = t1 + step
            let a = map(cos(t1) - alpha * sin(t1), sin(t1) + alpha * cos(t1))
            let b = map(cos(t2) + alpha * sin(t2), sin(t2) - alpha * cos(t2))
            // The last end exactly where the path goes on.
            let end = index == count - 1 ? p : map(cos(t2), sin(t2))
            out.append(.cubic(a, b, end))
            t1 = t2
        }
        return out
    }

    // MARK: Chat answers

    /// The first <svg …>…</svg> in a text (a chat answer with prose and code fences around it), nil if there is none.
    static func extract(from text: String) -> String? {
        guard text.utf8.count <= maxBytes * 2 else { return nil }
        guard let open = text.range(of: "<svg", options: .caseInsensitive),
              let close = text.range(of: "</svg>", options: [.caseInsensitive, .backwards]),
              open.lowerBound < close.lowerBound else { return nil }
        let svg = String(text[open.lowerBound..<close.upperBound])
        // "<svg" must start a tag, not a word like "<svgfoo".
        let after = svg.dropFirst(4).first
        guard after == nil || after == ">" || after == " " || after == "\n" || after == "\t" || after == "\r" || after == "/" else { return nil }
        return svg
    }
}

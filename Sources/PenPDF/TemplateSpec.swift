import Foundation

//  Page templates ("Vorlagen") as data: a small JSON text that describes one page (format, paper, a few layers of
//  a fixed vocabulary), read strictly — every value clamped to a safe range, unknown keys and layers ignored, counts
//  bounded — so that a template from another device, from a chat with an AI or typed by hand can neither hang the
//  drawing nor break a document. Foundation only, so it is checked off the device. What a template draws, as
//  plain numbers: TemplateGeometry.swift; the drawing itself: TemplateRendering.swift.

// MARK: - JSON as a value

/// Any JSON value, objects with their keys in order (for a template text a person can read). Decoding never fails
/// on valid JSON, whatever it holds.
indirect enum JSONValue: Equatable, Codable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([JSONMember])

    init(from decoder: Decoder) throws {
        if var list = try? decoder.unkeyedContainer() {
            var items: [JSONValue] = []
            while !list.isAtEnd { items.append((try? list.decode(JSONValue.self)) ?? .null) }
            self = .array(items)
            return
        }
        if let keyed = try? decoder.container(keyedBy: JSONKey.self) {
            self = .object(keyed.allKeys.sorted { $0.stringValue < $1.stringValue }.map { key in
                JSONMember(key.stringValue, (try? keyed.decode(JSONValue.self, forKey: key)) ?? .null)
            })
            return
        }
        let single = try decoder.singleValueContainer()
        if single.decodeNil() { self = .null }
        else if let value = try? single.decode(Bool.self) { self = .bool(value) }
        else if let value = try? single.decode(Double.self) { self = .number(value) }
        else if let value = try? single.decode(String.self) { self = .string(value) }
        else { self = .null }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .null:
            var single = encoder.singleValueContainer()
            try single.encodeNil()
        case let .bool(value):
            var single = encoder.singleValueContainer()
            try single.encode(value)
        case let .number(value):
            var single = encoder.singleValueContainer()
            try single.encode(value.isFinite ? value : 0)
        case let .string(value):
            var single = encoder.singleValueContainer()
            try single.encode(value)
        case let .array(items):
            var list = encoder.unkeyedContainer()
            for item in items { try list.encode(item) }
        case let .object(members):
            var keyed = encoder.container(keyedBy: JSONKey.self)
            for member in members { try keyed.encode(member.value, forKey: JSONKey(member.key)) }
        }
    }

    /// From what JSONSerialization hands out (the configuration file); nil for anything else.
    init?(any: Any?) {
        guard let any else { return nil }
        if any is NSNull { self = .null; return }
        if let text = any as? String { self = .string(text); return }
        if let number = any as? NSNumber {
            self = CFGetTypeIDCompat.isBool(number) ? .bool(number.boolValue) : .number(number.doubleValue)
            return
        }
        if let list = any as? [Any] { self = .array(list.map { JSONValue(any: $0) ?? .null }); return }
        if let object = any as? [String: Any] {
            self = .object(object.keys.sorted().map { JSONMember($0, JSONValue(any: object[$0]) ?? .null) })
            return
        }
        return nil
    }

    /// For JSONSerialization (the configuration file).
    var any: Any {
        switch self {
        case .null: return NSNull()
        case let .bool(value): return value
        case let .number(value): return value.isFinite ? value : 0
        case let .string(value): return value
        case let .array(items): return items.map(\.any)
        case let .object(members):
            var result: [String: Any] = [:]
            for member in members { result[member.key] = member.value.any }
            return result
        }
    }

    subscript(_ key: String) -> JSONValue? {
        guard case let .object(members) = self else { return nil }
        return members.first { $0.key == key }?.value
    }

    /// The first of `keys` the object has (a template written by hand or by an AI may use another word).
    func first(_ keys: [String]) -> JSONValue? {
        guard case let .object(members) = self else { return nil }
        for key in keys {
            if let found = members.first(where: { $0.key.lowercased() == key }) { return found.value }
        }
        return nil
    }

    /// The text, keys in the order they were given, numbers without needless digits.
    func text(pretty: Bool, indent: String = "") -> String {
        let inner = indent + "  "
        switch self {
        case .null: return "null"
        case let .bool(value): return value ? "true" : "false"
        case let .number(value): return Self.numberText(value)
        case let .string(value): return Self.quoted(value)
        case let .array(items):
            guard !items.isEmpty else { return "[]" }
            // Arrays of objects one per line; anything else on one line.
            if pretty, items.contains(where: { if case .object = $0 { return true }; return false }) {
                return "[\n" + items.map { inner + $0.text(pretty: false) }.joined(separator: ",\n") + "\n\(indent)]"
            }
            return "[" + items.map { $0.text(pretty: false) }.joined(separator: ", ") + "]"
        case let .object(members):
            guard !members.isEmpty else { return "{}" }
            if pretty {
                return "{\n" + members.map { inner + Self.quoted($0.key) + ": " + $0.value.text(pretty: true, indent: inner) }
                    .joined(separator: ",\n") + "\n\(indent)}"
            }
            return "{" + members.map { Self.quoted($0.key) + ": " + $0.value.text(pretty: false) }.joined(separator: ", ") + "}"
        }
    }

    static func numberText(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        var text = String(format: "%.4f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    static func quoted(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default:
                if scalar.value < 0x20 { result += String(format: "\\u%04x", scalar.value) } else { result.unicodeScalars.append(scalar) }
            }
        }
        return result + "\""
    }
}

struct JSONMember: Equatable, Sendable {
    var key: String
    var value: JSONValue
    init(_ key: String, _ value: JSONValue) {
        self.key = key
        self.value = value
    }
}

struct JSONKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

// MARK: - Colours

extension ReaderColor {
    /// "#RRGGBB" (also "#RGB", without "#", either case); nil for anything else.
    init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 { text = text.map { "\($0)\($0)" }.joined() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }

    var hex: String {
        func byte(_ component: Double) -> Int { Int((min(max(component.isFinite ? component : 1, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    /// The same colour as the stored text gives it back (8 bits per channel).
    var quantized: ReaderColor { ReaderColor(hex: hex) ?? .white }
}

// MARK: - The template

/// A part of the page, in millimetres from its top left corner or in percent of its width and height.
struct TemplateArea: Equatable, Hashable, Sendable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var percent = false

    /// In points on a page of `width` × `height` points, cut to the page.
    func rect(width: Double, height: Double) -> (x: Double, y: Double, w: Double, h: Double) {
        let sx = percent ? width / 100 : TemplateSpec.pointsPerMM
        let sy = percent ? height / 100 : TemplateSpec.pointsPerMM
        let left = min(max(x * sx, 0), width), top = min(max(y * sy, 0), height)
        let right = min(max((x + w) * sx, left), width), bottom = min(max((y + h) * sy, top), height)
        return (left, top, right - left, bottom - top)
    }
}

/// One layer. One struct for all kinds; each kind reads only its fields (see `TemplateSpec.description`).
struct TemplateLayer: Equatable, Hashable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case lines, grid, dots, margin, line, rect, text
    }

    enum Side: String, CaseIterable, Sendable {
        case left, right, top, bottom
    }

    var kind: Kind
    /// lines, grid, dots: distance in mm.
    var spacing = 5.0
    /// Stroke width in mm (all but dots and text).
    var width = 0.25
    var color = TemplateSpec.lineBlue
    /// grid: every n-th line heavier (0: none).
    var majorEvery = 0
    var majorWidth = 0.5
    var majorColor = TemplateSpec.lineBlue
    /// dots: radius in mm.
    var radius = 0.35
    /// lines, grid, dots: the part the pattern fills (nil: the page); rect: the rectangle itself.
    var area: TemplateArea?
    /// margin.
    var side = Side.left
    var at = 25.0
    /// line: from (x1, y1) to (x2, y2); text: (x1, y1) is its top left corner. In mm, or percent with `percent`.
    var x1 = 0.0, y1 = 0.0, x2 = 0.0, y2 = 0.0
    var percent = false
    /// rect.
    var stroke: ReaderColor?
    var fill: ReaderColor?
    /// text.
    var text = ""
    var size = 4.0
    var bold = false
}

struct TemplateSpec: Equatable, Hashable, Sendable {
    static let version = 1
    static let pointsPerMM = 72 / 25.4
    static let maxLayers = 24
    static let maxNameLength = 60
    static let maxTextLength = 80
    /// Longest text read at all (a pasted chat answer included).
    static let maxInputBytes = 256 * 1024
    /// Deepest nesting of brackets read.
    static let maxDepth = 32
    static let sizeRange = 50.0...600.0
    static let spacingRange = 2.0...100.0
    static let widthRange = 0.05...3.0
    static let radiusRange = 0.05...2.0
    static let textSizeRange = 2.0...20.0

    static let lineBlue = ReaderColor(hex: "#A9BCD6")!
    static let marginRed = ReaderColor(hex: "#E07A7A")!
    static let dotGrey = ReaderColor(hex: "#8E99A8")!

    var name: String
    /// Width and height in mm, as the page stands (landscape: width > height).
    var width: Double
    var height: Double
    var paper: ReaderColor
    var layers: [TemplateLayer]

    /// The page in points.
    var pointSize: (width: Double, height: Double) { (width * Self.pointsPerMM, height * Self.pointsPerMM) }
    var isLandscape: Bool { width > height }

    // MARK: Formats

    struct Format: Equatable, Sendable {
        var id: String
        var name: String
        /// Portrait, mm.
        var width: Double
        var height: Double
    }

    static var formats: [Format] { [
        Format(id: "A4", name: "A4", width: 210, height: 297),
        Format(id: "A5", name: "A5", width: 148, height: 210),
        Format(id: "A3", name: "A3", width: 297, height: 420),
        Format(id: "Letter", name: tr("US Letter"), width: 215.9, height: 279.4),
        Format(id: "16:9", name: tr("Folie 16:9"), width: 142.88, height: 254),
    ] }

    /// The preset these sizes are (either way round), if any.
    static func format(width: Double, height: Double) -> Format? {
        let short = min(width, height), long = max(width, height)
        return formats.first { abs($0.width - short) < 0.6 && abs($0.height - long) < 0.6 }
    }

    // MARK: Text

    /// The canonical JSON: what is stored, synced, copied and put into documents.
    var json: JSONValue {
        var members: [JSONMember] = [JSONMember("penpdf_template", .number(Double(Self.version))), JSONMember("name", .string(name))]
        if let format = Self.format(width: width, height: height) {
            members.append(JSONMember("format", .string(format.id)))
        } else {
            members.append(JSONMember("format", .object([JSONMember("width", .number(width)), JSONMember("height", .number(height))])))
        }
        members.append(JSONMember("orientation", .string(isLandscape ? "landscape" : "portrait")))
        members.append(JSONMember("paper", .string(paper.hex)))
        members.append(JSONMember("layers", .array(layers.map(Self.json))))
        return .object(members)
    }

    /// The template as text, for the clipboard.
    var text: String { json.text(pretty: true) }

    private static func json(_ layer: TemplateLayer) -> JSONValue {
        var m: [JSONMember] = [JSONMember("type", .string(layer.kind.rawValue))]
        func add(_ key: String, _ value: Double) { m.append(JSONMember(key, .number(value))) }
        func add(_ key: String, _ value: ReaderColor?) { m.append(JSONMember(key, value.map { .string($0.hex) } ?? .null)) }
        func area(_ area: TemplateArea) -> JSONValue {
            .object([JSONMember("x", .number(area.x)), JSONMember("y", .number(area.y)), JSONMember("w", .number(area.w)),
                     JSONMember("h", .number(area.h)), JSONMember("unit", .string(area.percent ? "%" : "mm"))])
        }
        switch layer.kind {
        case .lines, .grid, .dots:
            add("spacing", layer.spacing)
            if layer.kind == .dots { add("radius", layer.radius) } else { add("width", layer.width) }
            add("color", layer.color)
            if layer.kind == .grid {
                add("major_every", Double(layer.majorEvery))
                if layer.majorEvery > 0 {
                    add("major_width", layer.majorWidth)
                    add("major_color", layer.majorColor)
                }
            }
            if let value = layer.area { m.append(JSONMember("area", area(value))) }
        case .margin:
            m.append(JSONMember("side", .string(layer.side.rawValue)))
            add("at", layer.at)
            add("width", layer.width)
            add("color", layer.color)
        case .line:
            add("x1", layer.x1); add("y1", layer.y1); add("x2", layer.x2); add("y2", layer.y2)
            m.append(JSONMember("unit", .string(layer.percent ? "%" : "mm")))
            add("width", layer.width)
            add("color", layer.color)
        case .rect:
            let value = layer.area ?? TemplateArea(x: 0, y: 0, w: 0, h: 0)
            add("x", value.x); add("y", value.y); add("w", value.w); add("h", value.h)
            m.append(JSONMember("unit", .string(value.percent ? "%" : "mm")))
            add("stroke", layer.stroke)
            add("fill", layer.fill)
            add("width", layer.width)
        case .text:
            add("x", layer.x1); add("y", layer.y1)
            m.append(JSONMember("unit", .string(layer.percent ? "%" : "mm")))
            add("size", layer.size)
            add("color", layer.color)
            m.append(JSONMember("text", .string(layer.text)))
            m.append(JSONMember("bold", .bool(layer.bold)))
        }
        return .object(m)
    }

    /// The spec as reading its own text gives it (colours to 8 bits, lengths to 0.01 mm): what the editor makes is
    /// passed through this, so what is saved is exactly what is shown.
    var normalized: TemplateSpec {
        if case let .success(result) = Self.parse(json) { return result.spec }
        return self
    }
}

// MARK: - Reading

enum TemplateProblem: LocalizedError, Equatable {
    /// No JSON object found (or too deeply nested).
    case notJSON
    /// JSON, but no template.
    case notATemplate
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .notJSON: return tr("Im Text steht kein lesbares JSON-Objekt. Erwartet wird die Vorlage als JSON (in geschweiften Klammern).")
        case .notATemplate: return tr("Das JSON beschreibt keine Vorlage: Es fehlen „layers“, „format“ und „paper“.")
        case .tooLarge: return tr("Der Text ist zu lang für eine Vorlage (mehr als 256 KB).")
        }
    }
}

extension TemplateSpec {
    struct Reading: Equatable {
        var spec: TemplateSpec
        /// What had to be changed or left out, in words (shown under the preview).
        var notes: [String]
    }

    /// Reads a template from any text: the JSON alone, or a chat answer with prose and code fences around it.
    static func parse(text: String) -> Result<Reading, TemplateProblem> {
        guard text.utf8.count <= maxInputBytes else { return .failure(.tooLarge) }
        let candidates = TemplateText.candidates(in: text)
        guard !candidates.isEmpty else { return .failure(.notJSON) }
        var sawObject = false
        for candidate in candidates {
            guard let value = TemplateText.decode(candidate) else { continue }
            sawObject = true
            if case let .success(reading) = parse(value) { return .success(reading) }
        }
        return .failure(sawObject ? .notATemplate : .notJSON)
    }

    /// Reads a template from a JSON value: clamped, defaults for what is missing, unknown keys ignored.
    static func parse(_ value: JSONValue) -> Result<Reading, TemplateProblem> {
        var root = value
        // Wrapped by an AI ({"template": {…}}) or a list of one.
        if case let .array(items) = root, let first = items.first { root = first }
        if root.first(["layers", "format", "paper", "penpdf_template"]) == nil,
           let inner = root.first(["template", "vorlage", "spec", "penpdf"]) { root = inner }
        guard case .object = root, root.first(["layers", "format", "paper", "penpdf_template"]) != nil else {
            return .failure(.notATemplate)
        }
        var notes = TemplateNotes()
        if let version = TemplateRead.number(root.first(["penpdf_template", "version"])), version > Double(Self.version) {
            notes.add(tr("Die Vorlage stammt aus einer neueren Version von PenPDF; was diese Version nicht kennt, fehlt."))
        }
        let name = TemplateRead.cleanText(TemplateRead.string(root["name"]) ?? "", limit: maxNameLength)
        var spec = TemplateSpec(name: name.isEmpty ? tr("Eigene Vorlage") : name, width: 210, height: 297, paper: .white, layers: [])

        // Format and orientation.
        let format = root.first(["format", "size", "page"])
        var portraitDefault = true
        switch format {
        case let .string(text)?:
            let key = text.trimmingCharacters(in: .whitespaces).lowercased()
            if let preset = formats.first(where: { $0.id.lowercased() == key || $0.name.lowercased() == key }) {
                spec.width = preset.width
                spec.height = preset.height
            } else {
                notes.add(tr("Format „\(TemplateRead.cleanText(text, limit: 20))“ unbekannt: A4 genommen."))
            }
        case .object?:
            let w = TemplateRead.number(format?.first(["width", "w"]))
            let h = TemplateRead.number(format?.first(["height", "h"]))
            if let w, let h {
                spec.width = notes.clamp(w, sizeRange, tr("Seitenbreite"))
                spec.height = notes.clamp(h, sizeRange, tr("Seitenhöhe"))
                portraitDefault = false
            } else {
                notes.add(tr("Format ohne Breite und Höhe: A4 genommen."))
            }
        case nil:
            break
        default:
            notes.add(tr("Format nicht lesbar: A4 genommen."))
        }
        let orientation = TemplateRead.string(root.first(["orientation", "ausrichtung"]))?.lowercased()
        let landscape: Bool? = orientation.flatMap { ["landscape", "quer", "querformat", "horizontal"].contains($0) ? true
            : ["portrait", "hoch", "hochformat", "vertical"].contains($0) ? false : nil }
        if let landscape {
            let short = min(spec.width, spec.height), long = max(spec.width, spec.height)
            (spec.width, spec.height) = landscape ? (long, short) : (short, long)
        } else if portraitDefault, spec.width > spec.height {
            swap(&spec.width, &spec.height)
        }
        spec.width = TemplateRead.round(spec.width)
        spec.height = TemplateRead.round(spec.height)
        spec.paper = notes.color(root.first(["paper", "background", "papier"]), .white, tr("Papierfarbe"))

        // Layers.
        if let layers = root.first(["layers", "ebenen"]) {
            guard case let .array(items) = layers else {
                notes.add(tr("„layers“ ist keine Liste: keine Ebenen übernommen."))
                return .success(Reading(spec: spec, notes: notes.list))
            }
            var unknown = 0, dropped = 0
            // A few hundred looked at at most, however long the list.
            for item in items.prefix(400) {
                guard spec.layers.count < maxLayers else { dropped += 1; continue }
                switch layer(item, page: spec, notes: &notes) {
                case let .some(layer): spec.layers.append(layer)
                case .none: unknown += 1
                }
            }
            dropped += max(0, items.count - 400)
            if unknown > 0 { notes.add(unknown == 1 ? tr("1 Ebene unbekannter Art oder ohne Inhalt weggelassen.") : tr("\(unknown) Ebenen unbekannter Art oder ohne Inhalt weggelassen.")) }
            if dropped > 0 { notes.add(tr("Mehr als \(maxLayers) Ebenen: \(dropped) weggelassen.")) }
        }
        return .success(Reading(spec: spec, notes: notes.list))
    }

    private static func layer(_ value: JSONValue, page: TemplateSpec, notes: inout TemplateNotes) -> TemplateLayer? {
        guard case .object = value, let type = TemplateRead.string(value.first(["type", "kind", "art"]))?.lowercased() else { return nil }
        let kinds: [String: TemplateLayer.Kind] = [
            "lines": .lines, "line_pattern": .lines, "ruled": .lines, "lined": .lines, "linien": .lines,
            "grid": .grid, "squares": .grid, "karo": .grid, "kariert": .grid,
            "dots": .dots, "dot": .dots, "dotgrid": .dots, "dot_grid": .dots, "punkte": .dots,
            "margin": .margin, "margin_line": .margin, "rand": .margin,
            "line": .line, "segment": .line, "strich": .line,
            "rect": .rect, "rectangle": .rect, "box": .rect, "area": .rect, "rechteck": .rect,
            "text": .text, "label": .text, "beschriftung": .text,
        ]
        guard let kind = kinds[type] else { return nil }
        var layer = TemplateLayer(kind: kind)
        let r = TemplateRead.self
        func num(_ keys: [String]) -> Double? { r.number(value.first(keys)) }
        func percentUnit() -> Bool { (r.string(value.first(["unit", "einheit"])) ?? "").contains("%") || r.string(value.first(["unit"]))?.lowercased() == "percent" }
        let strokeName = tr("Strichstärke")
        switch kind {
        case .lines, .grid, .dots:
            let fallback = kind == .lines ? 8.0 : 5.0
            layer.spacing = notes.clamp(num(["spacing", "abstand", "size"]) ?? fallback, spacingRange, tr("Abstand"))
            if kind == .dots {
                layer.radius = notes.clamp(num(["radius", "r"]) ?? (num(["size", "diameter"]).map { $0 / 2 }) ?? 0.35, radiusRange, tr("Punktgröße"))
                layer.radius = min(layer.radius, r.round(layer.spacing / 2))
                layer.color = notes.color(value.first(["color", "colour", "farbe"]), dotGrey, tr("Farbe"))
            } else {
                layer.width = notes.clamp(num(["width", "line_width", "stroke_width"]) ?? (kind == .grid ? 0.2 : 0.25), widthRange, strokeName)
                layer.color = notes.color(value.first(["color", "colour", "farbe"]), lineBlue, tr("Farbe"))
            }
            if kind == .grid {
                let every = num(["major_every", "major", "every"]) ?? 0
                layer.majorEvery = Int(min(max(every.rounded(), 0), 50))
                layer.majorWidth = notes.clamp(num(["major_width"]) ?? max(layer.width * 2, 0.4), widthRange, strokeName)
                layer.majorColor = notes.color(value.first(["major_color"]), layer.color, tr("Farbe"))
            }
            if let area = value.first(["area", "bereich", "region"]) {
                guard let parsed = Self.area(area, page: page, notes: &notes) else { return nil }
                layer.area = parsed
            }
        case .margin:
            let side = r.string(value.first(["side", "seite", "position"]))?.lowercased() ?? "left"
            let sides: [String: TemplateLayer.Side] = ["left": .left, "links": .left, "right": .right, "rechts": .right,
                                                       "top": .top, "oben": .top, "bottom": .bottom, "unten": .bottom]
            layer.side = sides[side] ?? .left
            let extent = layer.side == .left || layer.side == .right ? page.width : page.height
            layer.at = notes.clamp(num(["at", "offset", "distance", "x", "y", "position_mm"]) ?? 25, 0...extent, tr("Randabstand"))
            layer.width = notes.clamp(num(["width", "line_width"]) ?? 0.4, widthRange, strokeName)
            layer.color = notes.color(value.first(["color", "colour", "farbe"]), marginRed, tr("Farbe"))
        case .line:
            layer.percent = percentUnit()
            let maxX = layer.percent ? 100 : page.width, maxY = layer.percent ? 100 : page.height
            guard let x1 = num(["x1"]), let y1 = num(["y1"]), let x2 = num(["x2"]), let y2 = num(["y2"]) else { return nil }
            layer.x1 = notes.clamp(x1, 0...maxX, tr("Position"))
            layer.y1 = notes.clamp(y1, 0...maxY, tr("Position"))
            layer.x2 = notes.clamp(x2, 0...maxX, tr("Position"))
            layer.y2 = notes.clamp(y2, 0...maxY, tr("Position"))
            layer.width = notes.clamp(num(["width", "line_width"]) ?? 0.3, widthRange, strokeName)
            layer.color = notes.color(value.first(["color", "colour", "farbe"]), lineBlue, tr("Farbe"))
        case .rect:
            guard let area = Self.area(value, page: page, notes: &notes) else { return nil }
            layer.area = area
            layer.stroke = notes.optionalColor(value.first(["stroke", "border", "rahmen", "color"]), tr("Rahmenfarbe"))
            layer.fill = notes.optionalColor(value.first(["fill", "background", "füllung"]), tr("Füllfarbe"))
            if layer.stroke == nil, layer.fill == nil { layer.stroke = lineBlue }
            layer.width = notes.clamp(num(["width", "stroke_width", "line_width"]) ?? 0.3, widthRange, strokeName)
        case .text:
            let text = r.cleanText(r.string(value.first(["text", "label", "content", "inhalt"])) ?? "", limit: maxTextLength)
            guard !text.isEmpty else { return nil }
            layer.text = text
            layer.percent = percentUnit()
            let maxX = layer.percent ? 100 : page.width, maxY = layer.percent ? 100 : page.height
            layer.x1 = notes.clamp(num(["x"]) ?? 10, 0...maxX, tr("Position"))
            layer.y1 = notes.clamp(num(["y"]) ?? 10, 0...maxY, tr("Position"))
            layer.size = notes.clamp(num(["size", "font_size", "height", "größe"]) ?? 4, textSizeRange, tr("Schriftgröße"))
            layer.color = notes.color(value.first(["color", "colour", "farbe"]), dotGrey, tr("Farbe"))
            if case let .bool(bold)? = value.first(["bold", "fett"]) { layer.bold = bold }
        }
        return layer
    }

    /// x, y, w, h (mm or %); nil when it has no size left on the page.
    private static func area(_ value: JSONValue, page: TemplateSpec, notes: inout TemplateNotes) -> TemplateArea? {
        let r = TemplateRead.self
        let unit = (r.string(value.first(["unit", "einheit"])) ?? "").lowercased()
        let percent = unit.contains("%") || unit == "percent"
        let maxX = percent ? 100 : page.width, maxY = percent ? 100 : page.height
        let x = notes.clamp(r.number(value.first(["x", "left"])) ?? 0, 0...maxX, tr("Position"))
        let y = notes.clamp(r.number(value.first(["y", "top"])) ?? 0, 0...maxY, tr("Position"))
        let w = notes.clamp(r.number(value.first(["w", "width"])) ?? (maxX - x), 0...(maxX - x), tr("Breite"))
        let h = notes.clamp(r.number(value.first(["h", "height"])) ?? (maxY - y), 0...(maxY - y), tr("Höhe"))
        guard w > 0, h > 0 else { return nil }
        return TemplateArea(x: x, y: y, w: w, h: h, percent: percent)
    }
}

/// What reading changed, each in words once.
struct TemplateNotes {
    private(set) var list: [String] = []

    mutating func add(_ note: String) {
        if !list.contains(note), list.count < 12 { list.append(note) }
    }

    /// `value` in `range`, rounded to 0.01; a note when it had to move.
    mutating func clamp(_ value: Double, _ range: ClosedRange<Double>, _ what: String) -> Double {
        guard value.isFinite else {
            add(tr("\(what): kein gültiger Wert, \(JSONValue.numberText(range.lowerBound)) genommen."))
            return range.lowerBound
        }
        let clamped = TemplateRead.round(min(max(value, range.lowerBound), range.upperBound))
        if value < range.lowerBound - 0.005 || value > range.upperBound + 0.005 {
            add("\(what) auf \(JSONValue.numberText(clamped)) gesetzt (erlaubt \(JSONValue.numberText(range.lowerBound))–\(JSONValue.numberText(range.upperBound))).")
        }
        return clamped
    }

    mutating func color(_ value: JSONValue?, _ fallback: ReaderColor, _ what: String) -> ReaderColor {
        guard let value, value != .null else { return fallback }
        if let text = TemplateRead.string(value), let color = ReaderColor(hex: text) { return color }
        add(tr("\(what) nicht lesbar (erwartet „#RRGGBB“): Standard genommen."))
        return fallback
    }

    /// A colour, or nil for null, "none", "transparent" or nothing.
    mutating func optionalColor(_ value: JSONValue?, _ what: String) -> ReaderColor? {
        guard let value, value != .null else { return nil }
        if case .bool(false) = value { return nil }
        guard let text = TemplateRead.string(value) else { return nil }
        if ["", "none", "transparent", "keine", "null"].contains(text.lowercased()) { return nil }
        if let color = ReaderColor(hex: text) { return color }
        add(tr("\(what) nicht lesbar (erwartet „#RRGGBB“): weggelassen."))
        return nil
    }
}

enum TemplateRead {
    /// A number, also written as text ("5", "5 mm", "0,5"); nil for anything else (NaN and infinity included).
    static func number(_ value: JSONValue?) -> Double? {
        switch value {
        case let .number(number)?: return number.isFinite ? number : nil
        case let .string(text)?:
            var digits = ""
            for character in text.trimmingCharacters(in: .whitespaces) {
                if character.isNumber || character == "." || character == "-" || character == "+" || character == "e" || character == "E" {
                    digits.append(character)
                } else if character == "," {
                    digits.append(".")
                } else {
                    break
                }
            }
            guard digits.count <= 30, let number = Double(digits), number.isFinite else { return nil }
            return number
        default: return nil
        }
    }

    static func string(_ value: JSONValue?) -> String? {
        if case let .string(text)? = value { return text }
        return nil
    }

    /// One line, no control characters, at most `limit` characters.
    static func cleanText(_ text: String, limit: Int) -> String {
        let flat = String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) ? " " : scalar
        }))
        let trimmed = flat.trimmingCharacters(in: .whitespaces)
        return String(trimmed.prefix(limit)).trimmingCharacters(in: .whitespaces)
    }

    static func round(_ value: Double) -> Double { (value * 100).rounded() / 100 }
}

// MARK: - Finding the JSON in a chat answer

enum TemplateText {
    /// Pieces of `text` that may be the JSON object, the likeliest first: the contents of code fences, then every
    /// outermost {…} (balanced, strings respected), the longest first.
    static func candidates(in text: String) -> [String] {
        var result: [String] = []
        var fenced: [String] = []
        let parts = text.components(separatedBy: "```")
        if parts.count >= 3 {
            for index in stride(from: 1, to: parts.count - 1, by: 2) {
                var body = parts[index]
                // The language word after the opening fence ("json").
                if let newline = body.firstIndex(of: "\n") {
                    let head = body[..<newline].trimmingCharacters(in: .whitespaces)
                    if !head.contains("{") { body = String(body[body.index(after: newline)...]) }
                }
                fenced.append(body)
            }
        }
        for piece in fenced { result += objects(in: piece) }
        result += objects(in: text).sorted { $0.count > $1.count }
        var seen = Set<String>()
        return result.filter { seen.insert($0).inserted }
    }

    /// The outermost balanced {…} in `text`; nothing nested deeper than `TemplateSpec.maxDepth`.
    static func objects(in text: String) -> [String] {
        var found: [String] = []
        var depth = 0, inString = false, escaped = false, tooDeep = false
        var start: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if inString {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
            } else {
                switch character {
                case "\"" where depth > 0: inString = true
                case "{", "[":
                    if character == "{", depth == 0 { start = index; tooDeep = false }
                    if depth > 0 || character == "{" { depth += 1 }
                    if depth > TemplateSpec.maxDepth { tooDeep = true }
                case "}", "]":
                    if depth > 0 {
                        depth -= 1
                        if depth == 0, let begin = start {
                            if !tooDeep { found.append(String(text[begin...index])) }
                            start = nil
                        }
                    }
                default: break
                }
            }
            index = text.index(after: index)
        }
        return found
    }

    /// The JSON value of a piece; also with typographic quotes or trailing commas, as chats write them.
    static func decode(_ piece: String) -> JSONValue? {
        if let value = strict(piece) { return value }
        var repaired = piece.replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"")
            .replacingOccurrences(of: "\u{201E}", with: "\"")
        repaired = withoutTrailingCommas(withoutComments(repaired))
        return strict(repaired)
    }

    private static func strict(_ piece: String) -> JSONValue? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(piece.utf8)), case .object = value else { return nil }
        return value
    }

    /// Commas right before } or ] (outside strings) dropped.
    static func withoutTrailingCommas(_ text: String) -> String {
        var result = "", inString = false, escaped = false
        var pendingComma = false, pendingSpace = ""
        for character in text {
            if inString {
                result.append(character)
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
                continue
            }
            if pendingComma {
                if character.isWhitespace { pendingSpace.append(character); continue }
                if character != "}" && character != "]" { result.append(",") }
                result += pendingSpace
                pendingComma = false
                pendingSpace = ""
            }
            if character == "," { pendingComma = true; continue }
            if character == "\"" { inString = true }
            result.append(character)
        }
        if pendingComma { result.append(","); result += pendingSpace }
        return result
    }

    /// `// …` to the end of a line (outside strings) dropped.
    static func withoutComments(_ text: String) -> String {
        var result = "", inString = false, escaped = false, inComment = false
        var previous: Character?
        for character in text {
            if inComment {
                if character == "\n" { inComment = false; result.append(character) }
                continue
            }
            if inString {
                result.append(character)
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
                previous = character
                continue
            }
            if character == "/", previous == "/" {
                result.removeLast()
                inComment = true
                previous = nil
                continue
            }
            if character == "\"" { inString = true }
            result.append(character)
            previous = character
        }
        return result
    }
}

// MARK: - The built-in templates and their options

/// What the small editor sets: one pattern, its spacing, line width and colour, a margin line, paper and format.
struct TemplateOptions: Equatable, Sendable {
    enum Pattern: String, CaseIterable, Sendable {
        case blank, grid, lines, dots

        var name: String {
            switch self {
            case .blank:
                // "Leer" said of a page, not of a folder.
                let word = tr("leer")
                return word.prefix(1).uppercased() + word.dropFirst()
            case .grid: return tr("Kariert")
            case .lines: return tr("Liniert")
            case .dots: return tr("Punktraster")
            }
        }
    }

    var pattern: Pattern
    var spacing: Double
    /// Line width (grid, lines) or dot radius (dots), mm.
    var weight: Double
    var color: ReaderColor
    var margin: Bool
    /// mm from the left edge.
    var marginAt: Double
    var marginColor = TemplateSpec.marginRed
    var paper = ReaderColor.white
    var format = "A4"
    var landscape = false

    static let builtIn: [TemplateOptions] = [
        TemplateOptions(pattern: .grid, spacing: 5, weight: 0.2, color: TemplateSpec.lineBlue, margin: false, marginAt: 25),
        TemplateOptions(pattern: .lines, spacing: 8, weight: 0.25, color: TemplateSpec.lineBlue, margin: true, marginAt: 25),
        TemplateOptions(pattern: .dots, spacing: 5, weight: 0.35, color: TemplateSpec.dotGrey, margin: false, marginAt: 25),
        TemplateOptions(pattern: .blank, spacing: 5, weight: 0.25, color: TemplateSpec.lineBlue, margin: false, marginAt: 25),
    ]

    static func builtIn(_ pattern: Pattern) -> TemplateOptions { builtIn.first { $0.pattern == pattern }! }

    var spec: TemplateSpec {
        let preset = TemplateSpec.formats.first { $0.id == format } ?? TemplateSpec.formats[0]
        var spec = TemplateSpec(name: pattern.name, width: landscape ? preset.height : preset.width,
                                height: landscape ? preset.width : preset.height, paper: paper, layers: [])
        switch pattern {
        case .blank:
            break
        case .grid:
            var layer = TemplateLayer(kind: .grid)
            layer.spacing = spacing
            layer.width = weight
            layer.color = color
            spec.layers.append(layer)
        case .lines:
            var layer = TemplateLayer(kind: .lines)
            layer.spacing = spacing
            layer.width = weight
            layer.color = color
            // Room for a heading above the first line and a little below the last one.
            layer.area = TemplateArea(x: 0, y: 20, w: spec.width, h: spec.height - 30)
            spec.layers.append(layer)
        case .dots:
            var layer = TemplateLayer(kind: .dots)
            layer.spacing = spacing
            layer.radius = weight
            layer.color = color
            spec.layers.append(layer)
        }
        if margin {
            var line = TemplateLayer(kind: .margin)
            line.side = .left
            line.at = min(marginAt, spec.width)
            line.width = 0.4
            line.color = marginColor
            spec.layers.append(line)
        }
        return spec.normalized
    }
}

extension TemplateOptions {
    /// The options a spec was made from, when it is that simple (one pattern over the page, at most a left margin);
    /// nil for anything else (it is then edited as text only).
    init?(spec: TemplateSpec) {
        guard let preset = TemplateSpec.format(width: spec.width, height: spec.height) else { return nil }
        var patternLayer: TemplateLayer?
        var marginLayer: TemplateLayer?
        for layer in spec.layers {
            switch layer.kind {
            case .grid, .lines, .dots:
                guard patternLayer == nil else { return nil }
                patternLayer = layer
            case .margin where layer.side == .left:
                guard marginLayer == nil else { return nil }
                marginLayer = layer
            default:
                return nil
            }
        }
        let pattern: Pattern
        switch patternLayer?.kind {
        case .grid?: pattern = .grid
        case .lines?: pattern = .lines
        case .dots?: pattern = .dots
        default: pattern = .blank
        }
        let base = Self.builtIn(pattern)
        self.init(pattern: pattern, spacing: patternLayer?.spacing ?? base.spacing,
                  weight: patternLayer.map { $0.kind == .dots ? $0.radius : $0.width } ?? base.weight,
                  color: patternLayer?.color ?? base.color, margin: marginLayer != nil, marginAt: marginLayer?.at ?? base.marginAt)
        marginColor = marginLayer?.color ?? TemplateSpec.marginRed
        paper = spec.paper
        format = preset.id
        landscape = spec.isLandscape
        // What these options make must be the spec itself, or it is no simple one after all.
        var made = self.spec
        made.name = spec.name
        guard made == spec else { return nil }
    }
}

// MARK: - The format, as told to an AI

extension TemplateSpec {
    /// The example in the description: Cornell notes on A4.
    static var cornellExample: TemplateSpec { TemplateSpec(
        name: AppLanguage.prompt("Cornell-Notizen", "Cornell notes"), width: 210, height: 297, paper: .white,
        layers: [
            {
                var l = TemplateLayer(kind: .rect)
                l.area = TemplateArea(x: 0, y: 0, w: 210, h: 22)
                l.fill = ReaderColor(hex: "#F1F4F8")
                l.stroke = nil
                l.width = 0.3
                return l
            }(),
            {
                var l = TemplateLayer(kind: .text)
                l.x1 = 8; l.y1 = 8; l.size = 4; l.color = ReaderColor(hex: "#8E99A8")!; l.text = AppLanguage.prompt("Thema · Datum", "Topic · Date")
                return l
            }(),
            {
                var l = TemplateLayer(kind: .lines)
                l.spacing = 8; l.width = 0.25; l.color = lineBlue
                l.area = TemplateArea(x: 0, y: 22, w: 210, h: 213)
                return l
            }(),
            {
                var l = TemplateLayer(kind: .line)
                l.x1 = 60; l.y1 = 22; l.x2 = 60; l.y2 = 240; l.width = 0.4; l.color = marginRed
                return l
            }(),
            {
                var l = TemplateLayer(kind: .line)
                l.x1 = 0; l.y1 = 240; l.x2 = 210; l.y2 = 240; l.width = 0.4; l.color = marginRed
                return l
            }(),
            {
                var l = TemplateLayer(kind: .text)
                l.x1 = 8; l.y1 = 244; l.size = 3.5; l.color = ReaderColor(hex: "#8E99A8")!; l.text = AppLanguage.prompt("Zusammenfassung", "Summary")
                return l
            }(),
        ]).normalized }

    /// The format in words, with one example: the system prompt of the API request and the head of the copied prompt.
    static var formatDescription: String {
        guard AppLanguage.isGerman else {
            return EnglishPrompts.templateFormat(maxName: maxNameLength, maxText: maxTextLength, maxLayers: maxLayers,
                                                 size: Int(sizeRange.lowerBound)...Int(sizeRange.upperBound), example: cornellExample.json.text(pretty: true))
        }
        return """
        PenPDF-Seitenvorlage, Format "penpdf_template": 1. Eine Vorlage ist ein JSON-Objekt, das eine leere Seite \
        beschreibt, auf die man mit dem Stift schreibt. Alle Längen in Millimetern, gemessen von der linken oberen \
        Ecke der Seite (x nach rechts, y nach unten). Farben als "#RRGGBB".

        Oberste Ebene:
        - "penpdf_template": 1
        - "name": kurzer Name (höchstens \(maxNameLength) Zeichen)
        - "format": "A4", "A5", "A3", "Letter", "16:9" oder {"width": mm, "height": mm} (\(Int(sizeRange.lowerBound))–\(Int(sizeRange.upperBound)) mm)
        - "orientation": "portrait" (hoch) oder "landscape" (quer)
        - "paper": Papierfarbe
        - "layers": Liste der Ebenen in Zeichenreihenfolge, höchstens \(maxLayers)

        Ebenen, nach "type":
        - "lines": waagrechte Linien. "spacing" (Abstand, 2–100), "width" (Strichstärke, 0.05–3), "color", \
        "area" (optional). Die erste Linie liegt einen Abstand unter der Oberkante des Bereichs.
        - "grid": Karo. "spacing", "width", "color", "major_every" (jede n-te Linie kräftiger, 0 = keine), \
        "major_width", "major_color", "area" (optional). Das Karo ist im Bereich mittig ausgerichtet.
        - "dots": Punktraster. "spacing", "radius" (0.05–2), "color", "area" (optional).
        - "margin": durchgehende Randlinie über die ganze Seite. "side" ("left", "right", "top", "bottom"), \
        "at" (Abstand von diesem Rand), "width", "color".
        - "line": eine gerade Linie. "x1", "y1", "x2", "y2", "unit", "width", "color".
        - "rect": Rechteck. "x", "y", "w", "h", "unit", "stroke" (Rahmenfarbe oder null), "fill" (Füllfarbe oder \
        null), "width".
        - "text": kurze Beschriftung (höchstens \(maxTextLength) Zeichen, eine Zeile). "x", "y" (linke obere Ecke), \
        "unit", "size" (Schrifthöhe 2–20), "color", "text", "bold" (true/false).
        "unit" ist "mm" oder "%" (Prozent der Seitenbreite für x und w, der Seitenhöhe für y und h).
        "area" ist {"x", "y", "w", "h", "unit"}: der Teil der Seite, den ein Muster füllt; ohne "area" die ganze Seite.

        Was fehlt, bekommt einen Standardwert; unbekannte Felder werden ignoriert; Werte außerhalb der Bereiche \
        werden auf den nächsten erlaubten gesetzt. Muster und Linien sollen dezent sein (helle Farben, dünne \
        Striche), weil darauf geschrieben wird.

        Beispiel:
        \(cornellExample.json.text(pretty: true))
        """
    }

    /// The whole message for an ordinary chat: the format, the wish, the template to start from, the answer format.
    /// With `code`, the answer is asked to end with the code's line (ClipboardAnswer.swift).
    static func chatPrompt(wish: String, base: TemplateSpec?, code: String? = nil) -> String {
        var text = formatDescription + "\n\n"
        text += AppLanguage.prompt("Erstelle eine Vorlage nach diesem Wunsch:\n", EnglishPrompts.templateWish) + wish.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        if let base {
            text += "\n" + AppLanguage.prompt("Gehe von dieser Vorlage aus und ändere nur, was der Wunsch verlangt:\n", EnglishPrompts.templateBase) + base.json.text(pretty: true) + "\n"
        }
        text += AppLanguage.note("Unless the wish asks for something else, write the name of the template and its labels")
        if let code {
            text += "\n" + AppLanguage.prompt("Antworte ausschließlich mit dem JSON-Objekt der Vorlage, ohne Text davor oder danach außer der Code-Zeile unten, weil die Antwort von einem Programm gelesen wird.", EnglishPrompts.templateAnswerCode)
            text += ClipboardAnswer.promptSuffix(code, inside: ClipboardAnswer.insideJSON(code))
        } else {
            text += "\n" + AppLanguage.prompt("Antworte ausschließlich mit dem JSON-Objekt der Vorlage, ohne Text davor oder danach, weil die Antwort von einem Programm gelesen wird.", EnglishPrompts.templateAnswer)
        }
        return text
    }
}

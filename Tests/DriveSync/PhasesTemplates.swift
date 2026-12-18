import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: Templates: the format, its reading, the geometry, the layout file, the library, sync, new documents

private func read(_ text: String) -> TemplateSpec.Reading? {
    if case let .success(reading) = TemplateSpec.parse(text: text) { return reading }
    return nil
}

private func problem(_ text: String) -> TemplateProblem? {
    if case let .failure(problem) = TemplateSpec.parse(text: text) { return problem }
    return nil
}

private func near(_ a: Double, _ b: Double, _ tolerance: Double = 1e-6) -> Bool { abs(a - b) <= tolerance }

private let mm = TemplateSpec.pointsPerMM

/// The layout file as version 0.7 had it (before templates): what an older app makes of a newer file.
private struct OldLayoutFile: Codable {
    var version: Int
    var sheets: [Sheet]
    var inkDigest: String?
    var strokeCount: Int?
    var modified: Bool?
    struct Sheet: Codable {
        var id: String
        var page: Int?
        var width: Double?
        var height: Double?
        var fill: ReaderColor?
        var segments: [Segment]?
        var breaks: [Double]?
        var format: Double?
        var group: String?
    }
    struct Segment: Codable {
        var top: Double?
        var bottom: Double?
        var space: Double?
        var fill: ReaderColor?
    }
}

private func jsonObject(_ data: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:] }

@MainActor
func phaseTemplates() async throws {
    // --- The built-in templates.
    let grid = TemplateOptions.builtIn(.grid).spec, lined = TemplateOptions.builtIn(.lines).spec
    let dots = TemplateOptions.builtIn(.dots).spec, blank = TemplateOptions.builtIn(.blank).spec
    check(grid.name == "Kariert" && grid.width == 210 && grid.height == 297 && grid.paper == .white && grid.layers.count == 1
          && grid.layers[0].kind == .grid && grid.layers[0].spacing == 5 && grid.layers[0].area == nil, "Kariert: 5-mm grid over A4")
    check(lined.name == "Liniert" && lined.layers.count == 2 && lined.layers[0].kind == .lines && lined.layers[0].spacing == 8
          && lined.layers[0].area == TemplateArea(x: 0, y: 20, w: 210, h: 267) && lined.layers[1].kind == .margin
          && lined.layers[1].side == .left && lined.layers[1].at == 25, "Liniert: 8 mm from 20 mm down, margin line at 25 mm")
    check(dots.name == "Punktraster" && dots.layers.count == 1 && dots.layers[0].kind == .dots && dots.layers[0].spacing == 5
          && dots.layers[0].radius == 0.35, "Punktraster: 5-mm dots")
    check(blank.name == "Leer" && blank.layers.isEmpty, "Leer: nothing on the paper")
    var options = TemplateOptions.builtIn(.grid)
    options.landscape = true
    options.format = "A5"
    options.margin = true
    options.paper = ReaderColor(hex: "#FBF6E9")!
    let adjusted = options.spec
    check(adjusted.width == 210 && adjusted.height == 148 && adjusted.isLandscape && adjusted.layers.count == 2
          && adjusted.paper.hex == "#FBF6E9", "options: A5 landscape, cream paper, margin")
    for (name, spec) in [("Kariert", grid), ("Liniert", lined), ("Punktraster", dots), ("Leer", blank), ("angepasst", adjusted)] {
        check(TemplateOptions(spec: spec) != nil && TemplateOptions(spec: spec)!.spec.layers == spec.layers, "\(name): back to its options")
    }
    check(TemplateOptions(spec: TemplateSpec.cornellExample) == nil, "Cornell: no simple options (text only)")

    // --- Round trips: the canonical JSON and the text read back give the same template.
    for spec in [grid, lined, dots, blank, adjusted, TemplateSpec.cornellExample] {
        guard case let .success(back) = TemplateSpec.parse(spec.json) else { check(false, "\(spec.name): own JSON readable"); continue }
        check(back.spec == spec && back.notes.isEmpty, "\(spec.name): JSON round trip, no notes")
        check(read(spec.text)?.spec == spec, "\(spec.name): text round trip")
        let encoded = try JSONEncoder().encode(spec.json)
        check((try? JSONDecoder().decode(JSONValue.self, from: encoded)).flatMap { value -> TemplateSpec? in
            if case let .success(r) = TemplateSpec.parse(value) { return r.spec }
            return nil
        } == spec, "\(spec.name): Codable round trip")
    }
    check(TemplateSpec.cornellExample.layers.count == 6 && TemplateSpec.formatDescription.contains("\"penpdf_template\": 1")
          && TemplateSpec.formatDescription.contains("Cornell-Notizen"), "the description carries the Cornell example")
    check(read(TemplateSpec.formatDescription)?.spec == TemplateSpec.cornellExample, "the description itself reads as its example")

    // --- Reading: defaults, unknown keys, versions.
    let minimal = read(#"{"layers": [{"type": "grid"}]}"#)
    check(minimal?.spec.width == 210 && minimal?.spec.height == 297 && minimal?.spec.name == "Eigene Vorlage"
          && minimal?.spec.layers.first?.spacing == 5 && minimal?.spec.layers.first?.width == 0.2 && minimal?.notes.isEmpty == true,
          "missing fields: A4, a name, grid defaults, no notes")
    let unknownKeys = read(#"{"penpdf_template": 1, "layers": [{"type": "lines", "spacing": 7, "glow": true, "z": 3}], "author": "x", "nested": {"a": [1, 2]}}"#)
    check(unknownKeys?.spec.layers.count == 1 && unknownKeys?.spec.layers[0].spacing == 7 && unknownKeys?.notes.isEmpty == true,
          "unknown keys ignored without a word")
    check(read(#"{"penpdf_template": 0, "format": "A5"}"#)?.spec.width == 148, "version 0 (old): read")
    check(read(#"{"format": "a4", "orientation": "landscape"}"#).map { $0.spec.width == 297 && $0.spec.height == 210 } == true, "no version, landscape")
    let newer = read(#"{"penpdf_template": 7, "format": "A4", "layers": [{"type": "hologram"}, {"type": "dots"}]}"#)
    check(newer?.spec.layers.count == 1 && newer?.notes.contains(where: { $0.contains("neueren Version") }) == true
          && newer?.notes.contains(where: { $0.contains("unbekannter Art") }) == true, "newer version: what is known is read, told")
    check(read(#"{"format": {"width": 100, "height": 150}}"#).map { $0.spec.width == 100 && $0.spec.height == 150 } == true,
          "own size in mm")
    check(read(#"{"format": {"width": 300, "height": 100}, "orientation": "portrait"}"#).map { $0.spec.width == 100 && $0.spec.height == 300 } == true,
          "own size turned upright")
    check(read(#"{"template": {"format": "A3", "layers": []}}"#)?.spec.height == 420, "wrapped in {\"template\": …}")
    check(read(#"{"layers": [{"type": "lines", "spacing": "6 mm", "width": "0,3"}]}"#).map { $0.spec.layers[0].spacing == 6 && $0.spec.layers[0].width == 0.3 } == true,
          "numbers written as text")
    check(read(##"{"paper": "#abc"}"##)?.spec.paper.hex == "#AABBCC", "short colours")

    // --- Hostile values: clamped, bounded, told.
    let hostile = read("""
    {"name": "\(String(repeating: "x", count: 500))\\nzweite Zeile", "format": {"width": 1e300, "height": -4},
     "paper": "rot", "layers": [
       {"type": "grid", "spacing": 0.000001, "width": -3, "major_every": 1e9, "color": "#GGGGGG"},
       {"type": "dots", "spacing": "NaN", "radius": 1e99},
       {"type": "lines", "spacing": 1e308, "area": {"x": -50, "y": 1e9, "w": 1e9, "h": 1e9}},
       {"type": "text", "text": "\(String(repeating: "Ä", count: 300))", "size": 0, "x": -1, "y": 1e6},
       {"type": "text", "text": "   "},
       {"type": "rect", "x": 10, "y": 10, "w": 0, "h": 5},
       {"type": "margin", "side": "diagonal", "at": 1e9}
     ]}
    """)
    if let hostile {
        let s = hostile.spec
        check(s.name.count == TemplateSpec.maxNameLength && !s.name.contains("\n"), "name: one line, at most 60 characters")
        check(s.width == 600 && s.height == 50, "size clamped to 50…600 mm (\(s.width) × \(s.height))")
        check(s.paper == .white, "unreadable paper colour: white")
        check(s.layers.count == 4, "empty text, zero-size rect and a lines area off the page dropped (\(s.layers.count) left)")
        check(s.layers[0].spacing == 2 && s.layers[0].width == 0.05 && s.layers[0].majorEvery == 50 && s.layers[0].color == TemplateSpec.lineBlue,
              "grid: spacing 2, width 0.05, major every 50 at most, default colour")
        check(s.layers[1].spacing == 5 && s.layers[1].radius == 2, "dots: NaN spacing is the default, radius at most 2")
        check(s.layers[2].kind == .text && s.layers[2].text.count == TemplateSpec.maxTextLength && s.layers[2].size == 2
              && s.layers[2].x1 == 0 && s.layers[2].y1 == 50, "text: 80 characters, size 2, inside the page")
        check(s.layers[3].kind == .margin && s.layers[3].side == .left && s.layers[3].at == 600, "margin: unknown side is left, at clamped to the width")
        check(!hostile.notes.isEmpty && hostile.notes.count <= 12, "the changes are told (\(hostile.notes.count) notes)")
        let drawing = TemplateDrawing(spec: s, width: s.pointSize.width, height: s.pointSize.height)
        check(drawing.elementCount <= TemplateDrawing.maxElements, "hostile: bounded drawing (\(drawing.elementCount) elements)")
    } else {
        check(false, "hostile template still read")
    }
    var many = #"{"layers": ["#
    many += Array(repeating: #"{"type": "dots", "spacing": 2}"#, count: 5000).joined(separator: ",") + "]}"
    let manyRead = read(many)
    check(manyRead?.spec.layers.count == TemplateSpec.maxLayers && manyRead?.notes.contains(where: { $0.contains("Mehr als 24") }) == true,
          "5000 layers: 24 kept, told")
    if let manySpec = manyRead?.spec {
        let started = Date()
        let drawing = TemplateDrawing(spec: manySpec, width: manySpec.pointSize.width, height: manySpec.pointSize.height)
        check(drawing.elementCount <= TemplateDrawing.maxElements, "24 dot layers at 2 mm: at most \(TemplateDrawing.maxElements) elements (\(drawing.elementCount))")
        check(Date().timeIntervalSince(started) < 2, "24 dot layers: worked out quickly")
    }
    var a3 = TemplateSpec(name: "a3", width: 420, height: 600, paper: .white, layers: [TemplateLayer(kind: .dots)])
    a3.layers[0].spacing = 2
    let a3Drawing = TemplateDrawing(spec: a3, width: a3.pointSize.width, height: a3.pointSize.height)
    if case let .dots(_, radius, centers)? = a3Drawing.items.first {
        check(centers.count <= TemplateDrawing.maxPerLayer && centers.count > 20_000, "a 2-mm dot grid on 420 × 600 mm: widened to at most 25 000 dots (\(centers.count))")
        check(radius > 0 && centers.allSatisfy { $0.x >= 0 && $0.x <= a3Drawing.width && $0.y >= 0 && $0.y <= a3Drawing.height }, "all dots on the page")
        check((centers.map(\.y).max() ?? 0) > a3Drawing.height * 0.97 && (centers.map(\.x).max() ?? 0) > a3Drawing.width * 0.97,
              "the widened grid still covers the whole page (no rows cut off)")
    } else {
        check(false, "a3 dots drawn")
    }
    let deep = "{\"layers\": " + String(repeating: "[", count: 5000) + String(repeating: "]", count: 5000) + "}"
    check(problem(deep) == .notJSON, "nesting 5000 deep: no JSON (not read at all)")
    let nested = #"{"layers": [{"type": "grid"}], "extra": "# + String(repeating: "[", count: 40) + String(repeating: "]", count: 40) + "}"
    check(problem(nested) == .notJSON, "nesting 40 deep inside a template: not read (at most 32)")
    let shallow = #"{"layers": [{"type": "grid"}], "extra": "# + String(repeating: "[", count: 20) + String(repeating: "]", count: 20) + "}"
    check(read(shallow)?.spec.layers.count == 1, "nesting 20 deep: read")
    check(problem(String(repeating: " ", count: 300 * 1024) + "{}") == .tooLarge, "300 KB: too large")
    check(problem("Leider nein.") == .notJSON, "prose only: no JSON")
    check(problem(#"{"feedback": "x", "marks": []}"#) == .notATemplate, "other JSON: no template")
    check(problem("[1, 2, 3]") == .notJSON, "an array of numbers: no object")
    check(problem(#"{"layers": "#) == .notJSON, "cut off: no JSON")
    check(TemplateProblem.notATemplate.errorDescription?.contains("layers") == true, "the message names what is missing")

    // --- Finding the JSON in chat answers.
    let fenced = """
    Gerne! Hier ist eine Vorlage für Cornell-Notizen:

    ```json
    {
      "penpdf_template": 1,
      "name": "Cornell",
      "format": "A4",
      "layers": [
        {"type": "line", "x1": 60, "y1": 0, "x2": 60, "y2": 297, "unit": "mm", "width": 0.4, "color": "#E07A7A"},
        {"type": "text", "x": 5, "y": 5, "size": 4, "text": "Notizen {Datum}", "color": "#888888"}
      ]
    }
    ```

    Die linke Spalte ist für Stichworte. Du kannst `{"spacing": 6}` ändern, wenn du engere Linien willst.
    """
    check(read(fenced).map { $0.spec.name == "Cornell" && $0.spec.layers.count == 2 && $0.spec.layers[1].text == "Notizen {Datum}" } == true,
          "a fenced answer with prose around it and braces inside a string")
    let twoBlocks = """
    Zum Beispiel {"a": 1} wäre falsch. Richtig ist:
    {"name": "Punkte", "format": "A5", "layers": [{"type": "dots", "spacing": 4}]}
    """
    check(read(twoBlocks)?.spec.name == "Punkte", "two objects in prose: the template wins")
    let sloppy = """
    ```
    {
      "name": “Linien”,
      "layers": [
        {"type": "lines", "spacing": 9,}, // eng genug
      ],
    }
    ```
    """
    check(read(sloppy).map { $0.spec.name == "Linien" && $0.spec.layers.first?.spacing == 9 } == true,
          "typographic quotes, trailing commas and // comments repaired")
    check(read("Hier: " + TemplateSpec.cornellExample.text + " – fertig.")?.spec == TemplateSpec.cornellExample, "a copied template inside a sentence")
    check(read(#"{"name": "http://example.org/a", "layers": []}"#)?.spec.name == "http://example.org/a", "// inside a string is no comment")

    // --- Geometry: what the painter strokes, as numbers.
    let gridDrawing = TemplateDrawing(spec: grid, width: grid.pointSize.width, height: grid.pointSize.height)
    if case let .stroke(color, width, segments)? = gridDrawing.items.first {
        let vertical = segments.filter { $0.x1 == $0.x2 }, horizontal = segments.filter { $0.y1 == $0.y2 }
        check(vertical.count == 43 && horizontal.count == 60, "A4 grid 5 mm: 43 vertical, 60 horizontal lines (\(vertical.count), \(horizontal.count))")
        check(near(vertical[0].x1, 0) && near(vertical[1].x1, 5 * mm) && near(vertical[42].x1, 210 * mm, 1e-6), "vertical lines from 0 to 210 mm")
        check(near(horizontal[0].y1, 1 * mm) && near(horizontal[59].y1, 296 * mm, 1e-6), "horizontal lines centred: 1 mm to 296 mm")
        check(near(width, 0.2 * mm) && color == TemplateSpec.lineBlue && vertical.allSatisfy { near($0.y1, 0) && near($0.y2, 297 * mm, 1e-6) },
              "width 0.2 mm, full height")
    } else {
        check(false, "grid strokes")
    }
    let linedDrawing = TemplateDrawing(spec: lined, width: lined.pointSize.width, height: lined.pointSize.height)
    if linedDrawing.items.count == 2, case let .stroke(_, _, lines) = linedDrawing.items[0], case let .stroke(marginColor, _, margin) = linedDrawing.items[1] {
        check(lines.count == 33 && near(lines[0].y1, 28 * mm) && near(lines[32].y1, 284 * mm, 1e-6), "Liniert: 33 lines from 28 to 284 mm")
        check(margin.count == 1 && near(margin[0].x1, 25 * mm) && near(margin[0].y2, 297 * mm, 1e-6) && marginColor == TemplateSpec.marginRed,
              "Liniert: margin at 25 mm, red, full height")
    } else {
        check(false, "lined strokes")
    }
    let dotDrawing = TemplateDrawing(spec: dots, width: dots.pointSize.width, height: dots.pointSize.height)
    if case let .dots(_, radius, centers)? = dotDrawing.items.first {
        check(centers.count == 43 * 60 && near(radius, 0.35 * mm) && near(centers[0].x, 0) && near(centers[0].y, 1 * mm), "Punktraster: 2580 dots, r 0.35 mm")
    } else {
        check(false, "dots")
    }
    // On another format (a page like the one before): mm stay mm, percent follows.
    let wide = TemplateDrawing(spec: grid, width: 800, height: 450)
    if case let .stroke(_, _, segments)? = wide.items.first {
        check(segments.filter { $0.x1 == $0.x2 }.count == Int(800 / (5 * mm)) + 1, "grid on 800 × 450 pt: spacing stays 5 mm")
    }
    var parts = TemplateSpec(name: "p", width: 200, height: 100, paper: .white, layers: [])
    var right = TemplateLayer(kind: .margin); right.side = .right; right.at = 20
    var bottom = TemplateLayer(kind: .margin); bottom.side = .bottom; bottom.at = 10
    var box = TemplateLayer(kind: .rect); box.area = TemplateArea(x: 50, y: 0, w: 50, h: 10, percent: true); box.fill = .white
    var label = TemplateLayer(kind: .text); label.text = "Datum"; label.x1 = 10; label.y1 = 5; label.size = 4
    var gridIn = TemplateLayer(kind: .grid); gridIn.spacing = 10; gridIn.area = TemplateArea(x: 100, y: 0, w: 100, h: 100); gridIn.majorEvery = 5
    parts.layers = [right, bottom, box, label, gridIn]
    let partsDrawing = TemplateDrawing(spec: parts, width: parts.pointSize.width, height: parts.pointSize.height)
    let W = 200 * mm, H = 100 * mm
    if partsDrawing.items.count == 6,
       case let .stroke(_, _, r) = partsDrawing.items[0], case let .stroke(_, _, b) = partsDrawing.items[1],
       case let .box(x, y, w, h, fill, stroke, _) = partsDrawing.items[2], case let .label(lx, ly, size, _, text, _) = partsDrawing.items[3],
       case let .stroke(_, _, minor) = partsDrawing.items[4], case let .stroke(_, majorWidth, major) = partsDrawing.items[5] {
        check(near(r[0].x1, W - 20 * mm) && near(b[0].y1, H - 10 * mm), "margins right and bottom measured from their edge")
        check(near(x, W / 2) && near(y, 0) && near(w, W / 2) && near(h, H / 10) && fill == .white && stroke == nil, "rect in percent")
        check(near(lx, 10 * mm) && near(ly, 5 * mm) && near(size, 4 * mm) && text == "Datum", "label in mm")
        check(minor.count + major.count == 22 && major.count == 6 && near(majorWidth, 0.5 * mm)
              && minor.allSatisfy { $0.x1 >= 100 * mm - 1e-9 }, "grid in the right half, every 5th line heavier")
    } else {
        check(false, "margins, rect, label, grid in an area (\(partsDrawing.items.count) items)")
    }
    check(TemplateDrawing.steps(from: 0, to: 10, step: 0, limit: 5).isEmpty && TemplateDrawing.steps(from: 0, to: 1e9, step: 1, limit: 7).count == 7,
          "steps: none for step 0, never past the limit")

    // Template pages down a sheet.
    let pattern = ReaderPattern(spec: grid, top: 0, pageHeight: 842)
    check(pattern.pages(from: 0, to: 841) == 0...0 && pattern.pages(from: 0, to: 1684) == 0...2, "pages of a sheet two formats high")
    check(ReaderPattern(spec: grid, top: 421, pageHeight: 842).pages(from: 0, to: 300) == 0...0
          && ReaderPattern(spec: grid, top: 421, pageHeight: 842).pages(from: 500, to: 600) == 1...1, "a lower part continues the page above")
    check(ReaderPattern(spec: grid, top: 0, pageHeight: 0).pages(from: 0, to: 10) == nil
          && ReaderPattern(spec: grid, top: 0, pageHeight: 1).pages(from: 0, to: 1e9)!.count == 400, "no pages for height 0, at most 400")
    check(ReaderPattern(spec: grid, top: .nan, pageHeight: .infinity).sanitized(sheetHeight: 700) == ReaderPattern(spec: grid, top: 0, pageHeight: 700),
          "stored nonsense repaired")

    // --- The layout file.
    let a4 = ReaderLayoutMetrics.a4
    let patterned = ReaderSheet(id: "t1", kind: .blank(size: a4, fill: ReaderColor(hex: "#FBF6E9")!, pattern: ReaderPattern(spec: lined, top: 0, pageHeight: a4.height)))
    var lowerPart = ReaderSheet(id: "t2", kind: .blank(size: CGSize(width: a4.width, height: 300), fill: .white,
                                                      pattern: ReaderPattern(spec: TemplateSpec.cornellExample, top: 541.89, pageHeight: a4.height)), group: "t1")
    lowerPart.blankFormatHeight = a4.height
    let layout = ReaderLayout(sheets: [ReaderSheet(id: "p0", kind: .page(index: 0, segments: [.slice(top: 0, bottom: 842)])),
                                       patterned, lowerPart,
                                       ReaderSheet(id: "b0", kind: .blank(size: a4, fill: .white))])
    let file = ReaderLayoutFile(layout: layout, inkDigest: "d", strokeCount: 3, modified: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(file)
    let back = try JSONDecoder().decode(ReaderLayoutFile.self, from: data).layout
    check(back == layout, "layout.json round trip with templates (a whole sheet, a lower part, a plain blank sheet)")
    let stored = (jsonObject(data)["sheets"] as? [[String: Any]]) ?? []
    check(stored.count == 4 && stored[1]["pattern"] != nil && stored[1]["patternTop"] as? Double == 0
          && stored[2]["patternTop"] as? Double == 541.89 && stored[3]["pattern"] == nil && stored[0]["pattern"] == nil,
          "the template is stored with its sheet only")
    check((stored[1]["fill"] as? [String: Any])?["red"] != nil, "the paper colour is the sheet's fill, as older versions read it")
    // Older files: unchanged.
    let old = #"{"version":2,"inkDigest":"x","strokeCount":0,"modified":true,"sheets":[{"id":"a","page":0,"segments":[{"top":0,"bottom":842}]},{"id":"b","width":595.28,"height":841.89,"fill":{"red":1,"green":1,"blue":1}}]}"#
    let oldFile = try JSONDecoder().decode(ReaderLayoutFile.self, from: Data(old.utf8))
    check(oldFile.layout.sheets[1].pattern == nil && oldFile.layout.sheets[1].isBlank, "an older file: its blank sheet stays plain")
    let reencoded = jsonObject(try encoder.encode(ReaderLayoutFile(layout: oldFile.layout, inkDigest: "x", strokeCount: 0, modified: true)))
    check(((reencoded["sheets"] as? [[String: Any]]) ?? []).allSatisfy { $0["pattern"] == nil && $0["patternTop"] == nil && $0["patternHeight"] == nil },
          "an older file written again: no new keys")
    // A broken template never makes the file unreadable.
    for junk in [#""hallo""#, #"{"x": 1}"#, "[1,2]", "42", #"{"layers": "nein"}"#] {
        let text = #"{"version":2,"sheets":[{"id":"b","width":595.28,"height":841.89,"fill":{"red":1,"green":1,"blue":1},"pattern":"# + junk + #","patternTop":"x"}]}"#
        let decoded = try? JSONDecoder().decode(ReaderLayoutFile.self, from: Data(text.utf8))
        check(decoded != nil, "pattern \(junk): the file still reads")
        if junk == #"{"layers": "nein"}"# {
            check(decoded?.layout.sheets.first?.pattern != nil && decoded?.layout.sheets.first?.pattern?.spec.layers.isEmpty == true,
                  "pattern without readable layers: an empty template")
        } else {
            check(decoded?.layout.sheets.first?.pattern == nil && decoded?.layout.sheets.first?.isBlank == true, "pattern \(junk): a plain blank sheet")
        }
    }
    let hostileStored = #"{"version":2,"sheets":[{"id":"b","width":595.28,"height":841.89,"pattern":{"layers":[{"type":"dots","spacing":0}]},"patternHeight":-5,"patternTop":-3}]}"#
    let hostilePattern = (try? JSONDecoder().decode(ReaderLayoutFile.self, from: Data(hostileStored.utf8)))?.layout.sheets.first?.pattern
    check(hostilePattern?.spec.layers.first?.spacing == 2 && hostilePattern?.pageHeight == 841.89 && hostilePattern?.top == 0,
          "a stored template is read as strictly as any other")
    // What an older app does with a newer file: reads it, the sheet blank in its paper colour; its save drops the template.
    let older = try JSONDecoder().decode(OldLayoutFile.self, from: data)
    check(older.sheets.count == 4 && older.sheets[1].page == nil && older.sheets[1].width == Double(a4.width)
          && older.sheets[1].fill == ReaderColor(hex: "#FBF6E9"), "an older version reads it: a blank sheet in the template's paper colour")
    let olderSaved = jsonObject(try encoder.encode(older))
    check(((olderSaved["sheets"] as? [[String: Any]]) ?? []).allSatisfy { $0["pattern"] == nil }, "an older version's save drops the template (unknown keys are not kept)")
    let sanitized = ReaderLayout(sheets: [ReaderSheet(id: "x", kind: .blank(size: a4, fill: .white,
                                                                              pattern: ReaderPattern(spec: grid, top: -1, pageHeight: .nan)))])
        .sanitized(pageCount: 1, pageSize: { _ in a4 })
    check(sanitized.sheets[0].pattern == ReaderPattern(spec: grid, top: 0, pageHeight: a4.height), "sanitized keeps the template, repaired")

    // Hostile numbers from a broken layout.json: clamped when read, never a trap when converted to whole numbers.
    check(Int(saturating: 1e300) > 0 && Int(saturating: -1e300) < 0 && Int(saturating: Double.nan) == 0
          && Int(saturating: Double.infinity) > 0 && Int(saturating: 2.9) == 2 && Int(saturating: CGFloat(-7.5)) == -7,
          "whole numbers from anything")
    let hugeTop = ReaderPattern(spec: grid, top: 1e300, pageHeight: 1)
    check(hugeTop.pages(from: 0, to: 1e300).map { $0.count <= 400 } == true
          && ReaderPattern(spec: grid, top: 0, pageHeight: 1e300).pages(from: -1e300, to: 1e300) != nil
          && ReaderPattern(spec: grid, top: -1e300, pageHeight: 1).pages(from: -1e300, to: 0).map { $0.count <= 400 } == true,
          "template pages for huge numbers")
    check(hugeTop.sanitized(sheetHeight: 1e300) == ReaderPattern(spec: grid, top: ReaderPattern.maxPoints, pageHeight: 1)
          && ReaderPattern(spec: grid, top: 0, pageHeight: 1e300).sanitized(sheetHeight: 1e300).pageHeight == ReaderPattern.maxPoints
          && ReaderPattern(spec: grid, top: 0, pageHeight: 0).sanitized(sheetHeight: .infinity).pageHeight == 842,
          "sanitized holds top and page height within bounds")
    check(TemplateDrawing.steps(from: 0, to: 1e300, step: 1e-300, limit: 9).count == 9
          && TemplateDrawing.steps(from: -1e300, to: 1e300, step: 1, limit: 3).count == 3, "steps over a huge range")
    let hugeDrawing = TemplateDrawing(spec: TemplateOptions.builtIn(.dots).spec, width: 1e300, height: .infinity)
    check(hugeDrawing.width == 20_000 && hugeDrawing.height == 842 && hugeDrawing.elementCount <= TemplateDrawing.maxElements,
          "a template on a huge page: bounded")
    let hostileLayout = #"{"version":2,"sheets":[{"id":"b","width":1e300,"height":1e300,"format":1e300,"pattern":{"layers":[{"type":"lines"}]},"patternTop":1e300,"patternHeight":1e300},{"id":"p","page":0,"segments":[{"top":-1e300,"bottom":1e300},{"space":1e300}],"breaks":[1e300,-1e300]},{"id":"c","width":-1e300,"height":1e300}]}"#
    if let hostile = try? JSONDecoder().decode(ReaderLayoutFile.self, from: Data(hostileLayout.utf8)).layout,
       hostile.sheets.count == 3, case let .blank(size, _, pattern?) = hostile.sheets[0].kind,
       case let .page(_, segments) = hostile.sheets[1].kind {
        let limit = CGFloat(ReaderLayoutFile.maxPoints)
        check(size.width == limit && size.height == limit && hostile.sheets[0].blankFormatHeight == limit
              && pattern.top == limit && pattern.pageHeight == limit, "huge sizes and template positions are held at the limit")
        check(segments.count == 2 && segments[0] == .slice(top: 0, bottom: limit) && segments[1] == .space(height: limit, fill: .white)
              && hostile.sheets[1].legacyBreaks.allSatisfy { $0 >= 0 && $0 <= limit }, "slices, room and breaks too")
        let clean = hostile.sanitized(pageCount: 1, pageSize: { _ in a4 })
        let geometry = ReaderGeometry(layout: clean, pageSize: { _ in a4 })
        check(geometry.frames.count == 3 && geometry.contentHeight.isFinite, "the layout of the repaired file: \(geometry.contentHeight)")
        var pages = 0
        for (index, sheet) in clean.sheets.enumerated() {
            guard case let .blank(_, _, pattern?) = sheet.kind else { continue }
            let frame = geometry.frames[index]
            pages += pattern.pages(from: 0, to: frame.size.height)?.count ?? 0
            var grid = ReaderOccupancyGrid(size: frame.frame.size, cellSize: 1)
            grid.mark(CGRect(x: -1e300, y: -1e300, width: 2e300, height: 2e300))
            check(!grid.isEmpty && grid.coveredArea(in: CGRect(x: 0, y: 0, width: 1e300, height: 1e300)) > 0, "occupancy of a huge sheet")
        }
        check(pages >= 1 && pages <= 400, "template pages of a huge sheet: \(pages)")
        check(ReaderPaging.split(0...1e12, formatHeight: 2, freeRanges: []).count <= 10_001, "a huge sheet is cut into a bounded number of pieces")
    } else {
        check(false, "a layout.json with huge numbers reads")
    }

    // --- The template library on disk.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("templates-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = TemplateStore(directory: folder)
    check(store.entries().isEmpty, "a new library is empty")
    var mine = TemplateOptions.builtIn(.lines).spec
    mine.name = "Mathe"
    let saved = try store.save(mine)
    _ = try store.save(TemplateSpec.cornellExample)
    check(store.entries().map(\.name) == ["Cornell-Notizen", "Mathe"], "saved, listed by name")
    try store.rename(saved.id, to: "Analysis\nÜbung")
    check(store.entry(saved.id)?.name == "Analysis Übung" && store.entry(saved.id)?.spec?.layers == mine.layers, "renamed, one line, layers kept")
    let copy = try store.duplicate(saved.id)
    check(copy?.name == "Analysis Übung (Kopie)" && store.entries().count == 3, "duplicated")
    let pdfSource = folder.appendingPathComponent("source.pdf")
    try Data("%PDF-1.4 fake".utf8).write(to: pdfSource)
    let pdf = try store.addPDF(from: pdfSource, name: "Formelblatt", pages: 3)
    check(store.entry(pdf.id)?.kind == .pdf(pages: 3) && FileManager.default.fileExists(atPath: store.pdfURL(pdf.id).path), "a PDF template kept")
    try "kaputt".write(to: folder.appendingPathComponent("broken.json"), atomically: true, encoding: .utf8)
    try "{}".write(to: folder.appendingPathComponent("..evil.json"), atomically: true, encoding: .utf8)
    check(store.entries().count == 4, "unreadable files and bad names are skipped")
    let synced = store.synced()
    check(synced.count == 3 && !synced.contains { $0.id == pdf.id }, "own templates sync, PDF templates do not")
    store.delete(copy!.id)
    check(store.entry(copy!.id) == nil && store.entries().count == 3, "deleted")
    // The configuration's list replaces the iPad's own templates (PDFs stay).
    var changed = TemplateOptions.builtIn(.dots).spec
    changed.name = "Neu von drüben"
    store.adopt([ConfigTemplate(id: saved.id, updated: Date(), spec: changed), ConfigTemplate(id: "remote-1", updated: nil, spec: grid)])
    let adopted = store.entries()
    check(adopted.map(\.name).sorted() == ["Formelblatt", "Kariert", "Neu von drüben"], "adopted: changed, added, removed, PDF kept (\(adopted.map(\.name)))")
    check(!TemplateStore.isValidID("../x") && !TemplateStore.isValidID("") && !TemplateStore.isValidID(String(repeating: "a", count: 65))
          && TemplateStore.isValidID(UUID().uuidString), "ids: file-name safe only")

    // --- penpdf-config.json.
    let goodEntry: [String: Any] = ["id": "abc-1", "updated": "2026-11-25T10:00:00.000Z", "spec": grid.json.any]
    let huge = TemplateSpec(name: "groß", width: 210, height: 297, paper: .white,
                            layers: Array(repeating: { var l = TemplateLayer(kind: .text); l.text = String(repeating: "W", count: 80); return l }(), count: 24))
    var raw: [String: Any] = ["schema_version": 2, "templates": [
        goodEntry,
        ["id": "../etc", "spec": grid.json.any],
        ["id": "no-spec"],
        ["id": "not-a-template", "spec": ["feedback": "x"]],
        ["id": "abc-1", "spec": dots.json.any],
        ["id": "big", "spec": (grid.json.any as! [String: Any]).merging(["padding": String(repeating: "p", count: 20_000)]) { a, _ in a }],
        ["id": "fine", "spec": huge.json.any],
        "Unsinn",
    ] + (0..<70).map { ["id": "n\($0)", "spec": dots.json.any] as [String: Any] }]
    let values = ConfigLogic.values(from: raw)
    check(values.templates?.first == ConfigTemplate(id: "abc-1", updated: ConfigLogic.date("2026-11-25T10:00:00.000Z"), spec: grid),
          "config: a valid template read")
    check(values.templates?.contains { ["../etc", "no-spec", "not-a-template"].contains($0.id) } == false
          && values.templates?.filter { $0.id == "abc-1" }.count == 1, "config: bad ids, missing or wrong specs and duplicates dropped")
    check(values.templates?.contains { $0.id == "big" } == false && values.templates?.contains { $0.id == "fine" } == true,
          "config: a template larger than 16 KB as text dropped, the largest a valid one can be kept")
    check(values.templates?.count == TemplateStore.maxSynced, "config: at most 50 templates (\(values.templates?.count ?? -1))")
    let composed = ConfigLogic.compose(raw: [:], values: values, updatedAt: Date(), appVersion: "t")
    check(ConfigLogic.values(from: composed).templates == values.templates, "config: round trip")
    raw["templates"] = nil
    check(ConfigLogic.values(from: raw).templates == nil, "config: a file without templates names none")
    check(ConfigLogic.compose(raw: raw, values: ConfigLogic.values(from: raw), updatedAt: Date(), appVersion: "t")["templates"] == nil,
          "config: none written while there are none")
    let older07: [String: Any] = ["schema_version": 2, "updated_at": "2026-11-01T10:00:00.000Z",
                                  "settings": ["review_model": "claude-opus-5-5", "review_effort": "high"]]
    var currentValues = ConfigLogic.values(from: older07)
    currentValues.templates = nil
    check(ConfigLogic.baseline(older07) == ConfigLogic.fingerprint(ConfigLogic.compose(raw: older07, values: currentValues, updatedAt: Date(), appVersion: "x")),
          "config: an older file is no change for this version")
    let templateSettings = ConfigLogic.values(from: ["settings": ["template_model": "claude-gpt-9", "template_effort": "ultra"]])
    check(templateSettings.templateModel == "claude-sonnet-5-5" && templateSettings.templateEffort == "low", "config: unknown template model and strength fall back")
    let haiku = ConfigLogic.values(from: ["settings": ["template_model": "claude-haiku-5-5", "template_effort": "medium"]])
    check(haiku.templateModel == "claude-haiku-5-5" && haiku.templateEffort == "medium"
          && (ConfigLogic.compose(raw: [:], values: haiku, updatedAt: Date(), appVersion: "t")["settings"] as? [String: Any])?["template_model"] as? String == "claude-haiku-5-5",
          "config: template model and strength synced")

    // --- New documents.
    check(TemplateNewDocument.fileName(for: "Mathe: Übung 3/4") == "Mathe- Übung 3-4.pdf", "file name: no colons or slashes")
    check(TemplateNewDocument.fileName(for: "  ") == "Neues Dokument.pdf" && TemplateNewDocument.fileName(for: "...") == "Neues Dokument.pdf",
          "file name: something when nothing is left")
    check(TemplateNewDocument.fileName(for: "Skript.pdf") == "Skript.pdf" && TemplateNewDocument.fileName(for: "a\nb") == "a b.pdf", "file name: one .pdf, one line")
    check(TemplateNewDocument.fileName(for: String(repeating: "z", count: 300)).count == 104, "file name: at most 100 characters")
    check(ImportLogic.baseName(TemplateNewDocument.fileName(for: "Kariert 25.11.2026")) == "Kariert 25.11.2026", "the import takes the name back")
    check(TemplateNewDocument.clampPages(0) == 1 && TemplateNewDocument.clampPages(51) == 50 && TemplateNewDocument.clampPages(7) == 7, "pages 1…50")
    check(TemplateNewDocument.pdfPages(templatePages: 3, chosen: 1, count: 4, whole: false) == [1, 1, 1, 1]
          && TemplateNewDocument.pdfPages(templatePages: 3, chosen: 9, count: 2, whole: false) == [2, 2]
          && TemplateNewDocument.pdfPages(templatePages: 3, chosen: 0, count: 99, whole: true) == [0, 1, 2], "PDF pages: repeated, or the whole template")
    let day = Date(timeIntervalSince1970: 1_795_000_000)
    check(TemplateNewDocument.suggestedName(template: "Kariert", date: day).hasPrefix("Kariert ") && TemplateNewDocument.suggestedName(template: "Kariert", date: day).contains("2026"),
          "suggested name: template and date (\(TemplateNewDocument.suggestedName(template: "Kariert", date: day)))")
}

// MARK: Making a template with Claude (stand-in API)

private struct LoggedCall: Decodable {
    var key: String
    var model: String?
    var effort: String?
    var system: String?
    var text: [String]
    var format: String?
    var fallbacks: String?
    var beta: String?
    var stream: Bool
    var body_keys: [String]
    var content_types: [String]
}

private func loggedCalls() async -> [LoggedCall] {
    let (data, _) = try! await URLSession.shared.data(from: URL(string: base + "/_claude")!)
    return (try? JSONDecoder().decode([LoggedCall].self, from: data)) ?? []
}

/// Every object of a JSON schema closed (`additionalProperties: false`) and all its properties required.
private func closed(_ schema: Any) -> Bool {
    if let list = schema as? [Any] { return list.allSatisfy(closed) }
    guard let object = schema as? [String: Any] else { return true }
    if object["type"] as? String == "object" {
        let properties = object["properties"] as? [String: Any] ?? [:]
        guard object["additionalProperties"] as? Bool == false,
              Set(object["required"] as? [String] ?? []) == Set(properties.keys) else { return false }
    }
    for key in ["minimum", "maximum", "minLength", "maxLength", "minItems", "maxItems"] where object[key] != nil { return false }
    return object.values.allSatisfy(closed)
}

@MainActor
func phaseTemplateAI() async throws {
    let wish = "Cornell-Notizen mit 5-mm-Karo rechts, Titelzeile oben"
    let choice = ClaudeChoice(model: "claude-sonnet-5-5", effort: "low")
    check(ClaudeUse.template.defaults == choice && ClaudeUse.template.modelKey == "templateModel"
          && ClaudeUse.template.effortKey == "templateEffort", "own model and strength, Sonnet 5.5 at low by default")
    check(ClaudeUse.template.maxTokens("low") == 16_000 && ClaudeUse.template.maxTokens("high") == 64_000
          && ClaudeUse.template.maxTokens("max") == 128_000, "max_tokens by strength")

    // The request body: exactly these fields.
    let body = TemplateAI.body(wish: wish, base: nil, model: choice.model, effort: choice.effort, fallbacks: true)
    check(Set(body.keys) == ["model", "max_tokens", "stream", "thinking", "system", "output_config", "messages", "fallbacks"], "body: only the known fields")
    let messages = body["messages"] as? [[String: Any]] ?? []
    let content = messages.first?["content"] as? [[String: Any]] ?? []
    check(messages.count == 1 && messages[0]["role"] as? String == "user" && content.count == 1 && content[0]["type"] as? String == "text"
          && content[0]["text"] as? String == "Wunsch:\n" + wish, "body: one user text, the wish alone")
    check((body["system"] as? String)?.hasPrefix(TemplateSpec.formatDescription) == true, "body: the format description as system prompt")
    let output = body["output_config"] as? [String: Any] ?? [:]
    let format = output["format"] as? [String: Any] ?? [:]
    check(output["effort"] as? String == "low" && format.isEmpty && Set(output.keys) == ["effort"] && closed(TemplateAI.schema),
          "body: the strength, no answer format (the API refuses the schema as too large)")
    check((body["system"] as? String)?.contains("ausschließlich das JSON-Objekt") == true, "body: asked for JSON alone")
    check(TemplateAI.body(wish: wish, base: nil, fallbacks: false)["fallbacks"] == nil
          && TemplateAI.body(wish: wish, base: nil, effort: nil, fallbacks: false)["output_config"] == nil,
          "body: no fallback or strength when not asked for")
    let withBase = TemplateAI.userText(wish: wish, base: TemplateOptions.builtIn(.grid).spec)
    check(withBase.contains(TemplateOptions.builtIn(.grid).spec.json.text(pretty: true)) && withBase.hasPrefix("Wunsch:\n"), "the base template goes along as JSON")
    check(TemplateAI.userText(wish: String(repeating: "a", count: 5000), base: nil).count == "Wunsch:\n".count + TemplateAI.maxWish, "the wish is cut at 2000 characters")
    let prompt = TemplateSpec.chatPrompt(wish: wish, base: nil)
    check(prompt.hasPrefix(TemplateSpec.formatDescription) && prompt.contains(wish) && prompt.hasSuffix("weil die Antwort von einem Programm gelesen wird."),
          "the copied prompt: format, wish, JSON only")

    // Through the stand-in.
    var start = await loggedCalls().count
    let reading = try await TemplateAI.generate(wish: wish, base: nil, apiKey: "good", choice: choice, endpoint: claudeURL, waits: [0.05])
    check(reading.spec.name == "Cornell mit Karo" && reading.spec.layers.map(\.kind) == [.rect, .grid, .line] && reading.notes.isEmpty,
          "the answer streamed as structured output, read as a template")
    check(reading.spec.layers[1].area == TemplateArea(x: 60, y: 25, w: 150, h: 215), "the grid in its area")
    var sent = Array(await loggedCalls().dropFirst(start))
    check(sent.count == 1, "one request")
    if let call = sent.first {
        check(call.model == "claude-sonnet-5-5" && call.effort == "low" && call.format == nil && call.stream
              && call.fallbacks == "default" && call.beta == ClaudeClient.fallbackBeta, "model, strength, format, stream, fallback")
        check(call.body_keys == ["fallbacks", "max_tokens", "messages", "model", "output_config", "stream", "system", "thinking"]
              && call.content_types == ["text"] && call.text == ["Wunsch:\n" + wish] && call.key == "good",
              "nothing else went out: no documents, no pictures, no names")
    }
    // Haiku: no fallback option.
    start = await loggedCalls().count
    _ = try await TemplateAI.generate(wish: wish, base: nil, apiKey: "good", choice: ClaudeChoice(model: "claude-haiku-5-5", effort: "low"),
                                      endpoint: claudeURL, waits: [0.05])
    sent = Array(await loggedCalls().dropFirst(start))
    check(sent.count == 1 && sent[0].fallbacks == nil && sent[0].beta == nil, "Haiku: without the fallback option")

    // Answers that are no template, and failures.
    func failure(_ key: String?, wish: String = wish) async -> TemplateAI.Failure? {
        do {
            _ = try await TemplateAI.generate(wish: wish, base: nil, apiKey: key, choice: choice, endpoint: claudeURL, waits: [0.05], idle: 5)
            return nil
        } catch let failure as TemplateAI.Failure {
            return failure
        } catch {
            return nil
        }
    }
    check(await failure("notemplate") == .unreadable(.notATemplate), "JSON that is no template: rejected")
    check(await failure("nojson") == .unreadable(.notJSON), "prose instead of JSON: rejected")
    check(TemplateAI.Failure.unreadable(.notATemplate).errorDescription?.hasPrefix("Claudes Antwort ist keine brauchbare Vorlage") == true,
          "rejection in words")
    check(await failure("refuse") == .refused, "a refusal")
    check(await failure("verbose") == .truncated, "cut off at max_tokens")
    let bad = await failure("bad")
    check(bad == .api(status: 401, message: "invalid x-api-key") && bad?.errorDescription == "Der Claude-API-Key ist ungültig.", "a bad key")
    start = await loggedCalls().count
    check(await failure(nil) == .noKey, "no key")
    check(await failure("good", wish: "  \n") == .emptyWish, "no wish")
    check(await loggedCalls().count == start, "without key or wish nothing is sent")
    check(TemplateAI.Failure.noKey.errorDescription?.contains("Prompt kopieren") == true, "no key: the way without the API is named")
    start = await loggedCalls().count
    let retried = try await TemplateAI.generate(wish: wish, base: nil, apiKey: "noeffort", choice: choice, endpoint: claudeURL, waits: [0.05])
    sent = Array(await loggedCalls().dropFirst(start))
    check(retried.spec.name == "Cornell mit Karo" && sent.count == 2 && sent[0].effort == "low" && sent[1].effort == nil,
          "a 400 about the strength: asked once more without it")
    let hostile = try await TemplateAI.generate(wish: wish, base: nil, apiKey: "hostile", choice: choice, endpoint: claudeURL, waits: [0.05])
    check(hostile.spec.layers.count == TemplateSpec.maxLayers && hostile.spec.width == 50 && hostile.spec.height == 600
          && hostile.spec.name.count == TemplateSpec.maxNameLength && !hostile.notes.isEmpty, "a hostile answer: clamped and told")
    let drawing = TemplateDrawing(spec: hostile.spec, width: hostile.spec.pointSize.width, height: hostile.spec.pointSize.height)
    check(drawing.elementCount <= TemplateDrawing.maxElements, "a hostile answer draws bounded (\(drawing.elementCount))")
}

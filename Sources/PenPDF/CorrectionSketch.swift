//
//  CorrectionSketch.swift
//  PenPDF
//
//  A sketch the AI draws for an example, a finding or a step of the correction mode ("skizze" in the block): an SVG
//  in the subset StickerSVG reads, with an optional caption. Foundation only, so it is checked off the device.
//
//  The answer is untrusted, and chat answers wrap SVG oddly (HTML entities, ```svg fences inside the JSON string,
//  escaped quotes and newlines, double quotes left unescaped inside the JSON string). A sketch is read tolerantly and
//  kept only if it is small, holds nothing active or external (scripts, images, links, event handlers, foreign
//  content) and StickerSVG can draw it; otherwise it is dropped silently and the rest of the answer stays.
//

import Foundation

struct CorrectionSketch: Codable, Equatable, Sendable {
    /// The cleaned <svg …>…</svg>.
    var svg: String
    /// A short caption (may hold $…$ formulas); nil without one.
    var caption: String?

    /// Who it is on the sheet: the sticker laid from it carries this (ReaderSticker.sketch), so the card's button
    /// knows it lies there — across leaving the mode and the app, undo and redo — and takes exactly it off again.
    /// From the drawing alone (32 hex digits): a re-check that draws another sketch is another one.
    var key: String { GoogleAuth.sha256(Data(svg.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() }

    /// The keys of every sketch of an example (its own, its findings' and their steps').
    static func keys(of example: CorrectionExample) -> [String] {
        var sketches: [CorrectionSketch] = example.sketch.map { [$0] } ?? []
        for finding in example.allFindings {
            if let sketch = finding.sketch { sketches.append(sketch) }
            sketches += (finding.stepSketches ?? []).compactMap { $0 }
        }
        var seen = Set<String>()
        return sketches.map(\.key).filter { seen.insert($0).inserted }
    }
}

enum CorrectionSketchReader {
    /// Most bytes of one sketch's SVG, and most tags in it.
    static let maxBytes = 24_000
    static let maxElements = 300
    /// Most sketches kept from one answer.
    static let maxPerAnswer = 40
    static let maxCaption = 200

    /// A sketch from what the answer put under "skizze": the SVG text itself, or {"svg": …, "text"/"caption": …}.
    /// `caption` is a caption given beside it (e.g. "skizze_text"). Nil when there is none or it is not usable.
    static func read(_ value: Any?, caption: Any? = nil) -> CorrectionSketch? {
        var svgValue: Any? = value
        var captionValue = caption
        if let object = value as? [String: Any] {
            svgValue = object["svg"] ?? object["code"] ?? object["data"]
            captionValue = object["text"] ?? object["caption"] ?? object["titel"] ?? object["beschriftung"] ?? captionValue
        }
        guard let raw = svgValue as? String, let svg = clean(raw) else { return nil }
        let text = CorrectionAnswer.string(captionValue, maxCaption)
        return CorrectionSketch(svg: svg, caption: text.isEmpty ? nil : text)
    }

    /// The drawable SVG in `raw`, unwrapped from entities, fences and escapes; nil if there is none, it is too large
    /// or too busy, holds anything active or external, or StickerSVG cannot draw it.
    static func clean(_ raw: String) -> String? {
        guard raw.utf8.count <= maxBytes * 4 else { return nil }
        var text = raw
        if text.range(of: "<svg", options: .caseInsensitive) == nil, text.range(of: "&lt;svg", options: .caseInsensitive) != nil {
            text = StickerSVG.unescaped(text)
        }
        // Escapes a chat left in the string (read once already by the JSON reader): \" \n \t \/.
        if text.contains("\\") {
            text = text.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\t", with: " ").replacingOccurrences(of: "\\r", with: "").replacingOccurrences(of: "\\/", with: "/")
        }
        guard let svg = StickerSVG.extract(from: text), svg.utf8.count <= maxBytes, isSafe(svg) else { return nil }
        var tags = 0
        var previous: Character = " "
        for char in svg {
            if previous == "<", char != "/" { tags += 1 }
            previous = char
        }
        guard tags <= maxElements, StickerSVG.parse(svg) != nil else { return nil }
        return svg
    }

    /// Nothing that runs, loads or links: no scripts, event handlers, images, foreign content, frames, external URLs
    /// or data URLs; links only within the picture ("#…"). The renderer would skip all of it anyway — such a sketch
    /// is not kept at all, so feedback.json never carries it.
    static func isSafe(_ svg: String) -> Bool {
        var lower = svg.lowercased()
        // The namespaces are URLs that are never loaded.
        for namespace in ["\"http://www.w3.org/2000/svg\"", "'http://www.w3.org/2000/svg'",
                          "\"http://www.w3.org/1999/xlink\"", "'http://www.w3.org/1999/xlink'"] {
            lower = lower.replacingOccurrences(of: namespace, with: "\"\"")
        }
        for banned in ["<script", "<foreignobject", "<image", "<iframe", "<object", "<embed", "<audio", "<video", "<a ",
                       "@import", "<!entity", "<!doctype"]
        where lower.contains(banned) { return false }
        // A URL as a value (attribute or url(…)); a URL in a text label is harmless and stays.
        if lower.range(of: #"["'(=]\s*(javascript|data|https?|file|ftp):"#, options: .regularExpression) != nil { return false }
        // Event handlers: on…= as an attribute.
        if lower.range(of: #"[\s"'/]on[a-z]+\s*="#, options: .regularExpression) != nil { return false }
        // href only to something inside the picture.
        var rest = Substring(lower)
        while let found = rest.range(of: "href") {
            let after = rest[found.upperBound...].drop { $0 == " " || $0 == "=" || $0 == "\"" || $0 == "'" || $0 == "\n" || $0 == "\t" }
            guard after.first == "#" else { return false }
            rest = rest[found.upperBound...]
        }
        return true
    }

    // MARK: Repairing the block

    /// The block's JSON with each <svg …>…</svg> made safe for a JSON string: double quotes (escaped or not) become
    /// single ones, raw line breaks spaces. A chat that wrote the SVG with unescaped quotes gave invalid JSON; this
    /// makes it readable without touching anything outside the SVG.
    static func repairingSVGStrings(_ json: String) -> String {
        guard json.range(of: "<svg", options: .caseInsensitive) != nil else { return json }
        var out = ""
        var rest = Substring(json)
        var count = 0
        while count < 200, let open = rest.range(of: "<svg", options: .caseInsensitive),
              let close = rest[open.upperBound...].range(of: "</svg>", options: .caseInsensitive) {
            count += 1
            out += rest[..<open.lowerBound]
            var svg = String(rest[open.lowerBound..<close.upperBound])
            svg = svg.replacingOccurrences(of: "\\\"", with: "'").replacingOccurrences(of: "\"", with: "'")
                .replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ")
            out += svg
            rest = rest[close.upperBound...]
        }
        return out + rest
    }

    /// Code fences a chat put inside the JSON (```svg around an SVG string): gone.
    static func removingFences(_ json: String) -> String {
        guard json.contains("```") else { return json }
        var text = json
        for fence in ["```svg", "```xml", "```html", "```SVG", "```"] { text = text.replacingOccurrences(of: fence, with: "") }
        return text
    }

    /// Raw line breaks and tabs inside JSON strings as escapes (invalid in JSON, common in chat answers).
    static func escapingControls(_ json: String) -> String {
        var out = ""
        out.reserveCapacity(json.utf8.count)
        var inString = false, escaped = false
        for char in json {
            if inString {
                if escaped {
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == "\"" {
                    inString = false
                } else if char == "\n" || char == "\r\n" {
                    out += "\\n"
                    continue
                } else if char == "\r" {
                    continue
                } else if char == "\t" {
                    out += "\\t"
                    continue
                }
            } else if char == "\"" {
                inString = true
            }
            out.append(char)
        }
        return out
    }

    /// The block's JSON with every SVG taken out (the sketches are lost, the rest can be read).
    static func removingSVG(_ json: String) -> String {
        guard json.range(of: "<svg", options: .caseInsensitive) != nil else { return json }
        var out = ""
        var rest = Substring(json)
        var count = 0
        while count < 200, let open = rest.range(of: "<svg", options: .caseInsensitive) {
            count += 1
            out += rest[..<open.lowerBound]
            guard let close = rest[open.upperBound...].range(of: "</svg>", options: .caseInsensitive) else {
                rest = rest[open.upperBound...]
                continue
            }
            rest = rest[close.upperBound...]
        }
        return out + rest
    }
}

/// Where a sketch laid on the sheet goes and how large it is: inside what the correction mode shows clear of the
/// example (the blur's hole, on screen), next to the spot it explains when that is on screen, so the two are read
/// together, without covering the spot and covering as little handwriting as it can; never under the card or the
/// mode's bars, never off screen. Its size comes from the screen — a share of the clear part — so it looks the same
/// at any zoom; neither the "Sticker-Standardgröße" nor the sheet's size play a part.
enum CorrectionSketchPlacement {
    /// The most of the clear part's width and height a sketch takes at first (aspect kept).
    static let widthShare: CGFloat = 0.45
    static let heightShare: CGFloat = 0.40
    /// The least its longer side takes on screen (points), so that it can be read; never more than fits the room.
    static let minEdge: CGFloat = 150
    /// Gap kept to the spot (screen points).
    static let gap: CGFloat = 12

    /// What the reader shows while the sketch is laid. Screen: the reader's view in points; layout point p is on
    /// screen at p · zoom − visibleOffset (CorrectionLayout.screenRect).
    struct Scene: Equatable {
        var zoom: CGFloat
        var visibleOffset: CGPoint
        /// The part of the screen the page shows unobstructed: below the top bar, above the card or pen bar
        /// (CorrectionLayout.Plan.stage; outside the mode the safe area).
        var stage: CGRect
        /// The explanation card on screen (nil: none); nothing goes under it, even if it reaches into the stage.
        var card: CGRect?
        /// The blur's clear part around the example on screen (nil: no blur — the stage counts).
        var hole: CGRect?
        /// The sheet the sketch goes on (layout coordinates).
        var sheet: CGRect
        /// The region it explains (layout coordinates); nil: none.
        var spot: CGRect?
        /// The strokes' bounds around it (layout coordinates).
        var ink: [CGRect]
    }

    /// Where the sketch goes, in layout coordinates (its frame on `scene.sheet`); `imageSize` gives only the aspect
    /// (a picture's pixels are no unit of the sheet). Nil when nothing of the sheet is visible.
    static func frame(imageSize: CGSize, in scene: Scene) -> CGRect? {
        let zoom = scene.zoom
        guard zoom > 0, zoom.isFinite, imageSize.width > 0, imageSize.height > 0, imageSize.width.isFinite, imageSize.height.isFinite
        else { return nil }
        func screen(_ rect: CGRect) -> CGRect { CorrectionLayout.screenRect(rect, zoom: zoom, visibleOffset: scene.visibleOffset) }
        // The room: the stage without the card, on the sheet.
        var stage = scene.stage
        if let card = scene.card { stage = largestPart(of: stage, outside: card) }
        let room = stage.intersection(screen(scene.sheet))
        guard !room.isNull, room.width >= 1, room.height >= 1 else { return nil }
        // The clear part of it (too thin a hole: the room).
        var clear = room
        if let hole = scene.hole {
            let part = hole.intersection(room)
            if !part.isNull, part.width >= 40, part.height >= 40 { clear = part }
        }
        let size = fittedSize(aspect: imageSize.width / imageSize.height, clear: clear.size, room: room.size)
        let spot = scene.spot.map(screen)
        let ink = scene.ink.map(screen)
        let placed = place(size: size, beside: spot, clear: clear, room: room, ink: ink)
        // Back into layout coordinates.
        return CGRect(x: (placed.minX + scene.visibleOffset.x) / zoom, y: (placed.minY + scene.visibleOffset.y) / zoom,
                      width: placed.width / zoom, height: placed.height / zoom)
    }

    /// At most `widthShare` × `heightShare` of the clear part, aspect kept; the longer side at least `minEdge` — but
    /// never more than 95 % of the room.
    static func fittedSize(aspect: CGFloat, clear: CGSize, room: CGSize) -> CGSize {
        let aspect = min(max(aspect.isFinite && aspect > 0 ? aspect : 1, 0.05), 20)
        func fit(_ width: CGFloat, _ height: CGFloat) -> CGSize {
            width / height > aspect ? CGSize(width: height * aspect, height: height) : CGSize(width: width, height: width / aspect)
        }
        var size = fit(max(clear.width * widthShare, 1), max(clear.height * heightShare, 1))
        let longer = max(size.width, size.height)
        if longer < minEdge {
            size = CGSize(width: size.width * minEdge / longer, height: size.height * minEdge / longer)
        }
        let most = fit(max(room.width * 0.95, 1), max(room.height * 0.95, 1))
        if size.width > most.width || size.height > most.height { size = most }
        return size
    }

    /// The largest of the four parts of `rect` around `obstacle` (all of `rect` when they do not meet).
    static func largestPart(of rect: CGRect, outside obstacle: CGRect) -> CGRect {
        guard rect.intersects(obstacle) else { return rect }
        // Sides checked as numbers: a CGRect's width and height are never negative.
        let above = obstacle.minY - rect.minY, below = rect.maxY - obstacle.maxY
        let left = obstacle.minX - rect.minX, right = rect.maxX - obstacle.maxX
        var parts: [CGRect] = []
        if above > 0 { parts.append(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: above)) }
        if below > 0 { parts.append(CGRect(x: rect.minX, y: obstacle.maxY, width: rect.width, height: below)) }
        if left > 0 { parts.append(CGRect(x: rect.minX, y: rect.minY, width: left, height: rect.height)) }
        if right > 0 { parts.append(CGRect(x: obstacle.maxX, y: rect.minY, width: right, height: rect.height)) }
        return parts.max { $0.width * $0.height < $1.width * $1.height } ?? CGRect(x: rect.minX, y: rect.minY, width: 0, height: 0)
    }

    /// A rect of `size` (screen) placed in this order: free of ink beside the spot inside the clear part, then beside
    /// it anywhere in the room, then in a corner of the clear part, then beside the clear part (the example) in the
    /// room; with ink everywhere the place in the clear part that covers the least. The spot itself always stays free
    /// when it can.
    static func place(size: CGSize, beside spot: CGRect?, clear: CGRect, room: CGRect, ink: [CGRect]) -> CGRect {
        func covered(_ rect: CGRect) -> CGFloat {
            ink.reduce(CGFloat(0)) { sum, stroke in
                let overlap = rect.intersection(stroke)
                return overlap.isNull ? sum : sum + overlap.width * overlap.height
            }
        }
        // The spot itself stays free (a hair of overlap from rounding is allowed).
        let keepFree = spot.map { $0.insetBy(dx: min(2, $0.width / 4), dy: min(2, $0.height / 4)) }
        func allowed(_ rect: CGRect) -> Bool { keepFree.map { !rect.intersects($0) } ?? true }
        var tries: [CGRect] = []
        for area in [clear, room] where size.width <= area.width + 0.5 && size.height <= area.height + 0.5 {
            if let spot, area.intersects(spot) {
                tries += places(size: size, beside: spot, gap: gap).map { pushed(CGRect(origin: $0, size: size), into: area) }.filter(allowed)
            }
        }
        if size.width <= clear.width + 0.5, size.height <= clear.height + 0.5 {
            let corners = [CGPoint(x: clear.minX, y: clear.minY), CGPoint(x: clear.maxX - size.width, y: clear.minY),
                           CGPoint(x: clear.minX, y: clear.maxY - size.height), CGPoint(x: clear.maxX - size.width, y: clear.maxY - size.height)]
            tries += corners.map { CGRect(origin: $0, size: size) }.filter(allowed)
        }
        if clear != room, size.width <= room.width + 0.5, size.height <= room.height + 0.5 {
            tries += places(size: size, beside: clear, gap: gap).map { pushed(CGRect(origin: $0, size: size), into: room) }.filter(allowed)
        }
        if let free = tries.first(where: { covered($0) == 0 }) { return free }
        let inClear = tries.filter { clear.insetBy(dx: -0.5, dy: -0.5).contains($0) }
        if let least = (inClear.isEmpty ? tries : inClear).min(by: { covered($0) < covered($1) }) { return least }
        // Nothing fits beside the spot nor in the clear part: the middle of the clear part, inside the room.
        return pushed(CGRect(x: clear.midX - size.width / 2, y: clear.midY - size.height / 2, width: size.width, height: size.height), into: room)
    }

    /// The origins tried beside `spot`: right of it, left, below, above — each aligned to its start, middle and end.
    static func places(size: CGSize, beside spot: CGRect, gap: CGFloat) -> [CGPoint] {
        let ys = [spot.minY, spot.midY - size.height / 2, spot.maxY - size.height]
        let xs = [spot.minX, spot.midX - size.width / 2, spot.maxX - size.width]
        return ys.map { CGPoint(x: spot.maxX + gap, y: $0) } + ys.map { CGPoint(x: spot.minX - gap - size.width, y: $0) }
            + xs.map { CGPoint(x: $0, y: spot.maxY + gap) } + xs.map { CGPoint(x: $0, y: spot.minY - gap - size.height) }
    }

    /// The rect moved (not resized) so it lies inside `room`; it must fit.
    static func pushed(_ rect: CGRect, into room: CGRect) -> CGRect {
        var r = rect
        if r.minX < room.minX { r.origin.x = room.minX }
        if r.maxX > room.maxX { r.origin.x = room.maxX - r.width }
        if r.minY < room.minY { r.origin.y = room.minY }
        if r.maxY > room.maxY { r.origin.y = room.maxY - r.height }
        return r
    }
}

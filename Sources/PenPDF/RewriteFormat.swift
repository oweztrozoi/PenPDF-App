import Foundation

//  "Sauber neu setzen": the AI reads the photo of a board or of notes and answers with the page's content as blocks
//  (headings, paragraphs with $…$ formulas, formula lines in LaTeX, lists, sketches as SVG); the app sets a clean A4
//  page from them (RewriteRender.swift). This file is the part without UIKit: the blocks, the prompt (no subject
//  assumed, the original's language kept, nothing made up, "[unleserlich]" for what cannot be read), the tolerant
//  reader of the answer (chat-style JSON, LaTeX with single backslashes, SVG with quotes, German or English keys) and
//  the page breaking.

enum RewriteBlock: Codable, Equatable, Sendable {
    /// Level 1…3.
    case heading(String, level: Int)
    /// Running text, may hold $…$ formulas and line breaks.
    case paragraph(String)
    /// A formula line, LaTeX without the "$".
    case formula(String)
    case list([String], numbered: Bool)
    /// A cleaned SVG (CorrectionSketchReader) with an optional caption.
    case sketch(svg: String, caption: String?)

    /// The words in it, for a check that something came out.
    var plainText: String {
        switch self {
        case let .heading(text, _), let .paragraph(text): return text
        case let .formula(latex): return latex
        case let .list(items, _): return items.joined(separator: " ")
        case let .sketch(_, caption): return caption ?? ""
        }
    }
}

enum RewriteProblem: LocalizedError, Equatable {
    /// No JSON object in the answer.
    case noBlocks
    /// An object, but nothing usable in it.
    case empty
    /// More pages in the answer than pictures were sent, or fewer: said, the pages that fit are taken.
    case pageCount(expected: Int, got: Int)

    var errorDescription: String? {
        switch self {
        case .noBlocks:
            return tr("Die Antwort der KI ließ sich nicht lesen (kein JSON mit „bloecke“). Das Foto bleibt, wie es ist – versuch es noch einmal.")
        case .empty:
            return tr("Die KI hat keinen Inhalt erkannt. Das Foto bleibt, wie es ist.")
        case let .pageCount(expected, got):
            return tr("Die Antwort hat \(got) Seiten, geschickt wurden \(expected) Bilder. Das Foto bleibt, wie es ist – versuch es einzeln.")
        }
    }
}

enum RewriteFormat {
    static let maxBlocks = 300
    static let maxText = 6000
    static let maxItems = 80
    static let maxPages = 20
    /// What the clipboard waits for (ClipboardAnswer).
    static let clipboardKind = "rewrite"
    /// Most pictures in one chat request.
    static let chatPictureLimit = 10

    // MARK: Prompt

    static var systemPrompt: String { AppLanguage.prompt(germanPrompt, EnglishPrompts.rewrite) }
    private static let germanPrompt = #"""
    Du bekommst das Foto einer Seite: ein Tafelbild, eine handschriftliche Mitschrift, ein Blatt Papier oder
    Ähnliches. Setze den Inhalt sauber neu, als wäre er abgetippt: dieselben Inhalte in derselben Reihenfolge,
    nur ordentlich gesetzt.
    Regeln:
    1. Behalte die Sprache des Originals bei. Übersetze nichts.
    2. Erfinde nichts und ergänze nichts: keine fehlenden Schritte, keine Erklärungen, keine Lösungen, keine
       Korrekturen. Was durchgestrichen ist, lässt du weg.
    3. Was du nicht sicher lesen kannst, schreibst du als „[unleserlich]“. Rate nicht.
    4. Formeln in LaTeX: im Fließtext zwischen $…$, eine eigene Formelzeile als Block "formel" (ohne $).
       Verwende nur gängiges LaTeX (\frac, \sqrt, ^, _, \cdot, \sum, \int, \lim, griechische Buchstaben, \vec, \le …).
    5. Überschriften als "ueberschrift" (ebene 1 bis 3), Aufzählungen als "liste".
    6. Eine Skizze zeichnest du als einfaches SVG nach (viewBox, line, polyline, polygon, path, rect, circle,
       ellipse, text; Attribute in einfachen Anführungszeichen; keine Bilder, keine Skripte, keine Links), höchstens
       so detailliert wie das Original. Geht das nicht sinnvoll, beschreibe sie als Absatz „[Skizze: …]“.
    7. Antworte NUR mit einem JSON-Objekt in genau diesem Format, ohne Text davor oder danach:
    {"bloecke": [
      {"typ": "ueberschrift", "ebene": 1, "text": "…"},
      {"typ": "absatz", "text": "Text mit einer Formel $a^2 + b^2 = c^2$ im Satz."},
      {"typ": "formel", "latex": "F = m \\cdot a"},
      {"typ": "liste", "nummeriert": false, "punkte": ["…", "…"]},
      {"typ": "skizze", "svg": "<svg viewBox='0 0 300 200'>…</svg>", "text": "Beschriftung oder leer"}
    ]}
    Im JSON jeden Backslash verdoppeln (\\frac, \\cdot). Ist auf dem Bild kein Inhalt, antworte {"bloecke": []}.
    """#

    /// The task under the picture(s) for the API: one picture, one page.
    static var task: String { AppLanguage.prompt("Setze diese Seite sauber neu. Antworte nur mit dem JSON-Objekt.", EnglishPrompts.rewriteTask) }

    /// The request for a chat: the rules, the pictures' order, and the code the answer repeats.
    static func chatPrompt(pictures: Int, code: String) -> String {
        let pages = pictures <= 1 ? "" : AppLanguage.prompt("""


        Es sind \(pictures) Bilder, jedes eine eigene Seite, in der Reihenfolge, in der sie eingefügt sind. Antworte dann mit
        {"seiten": [{"bloecke": [...]}, {"bloecke": [...]}, ...]} – genau \(pictures) Einträge, einer pro Bild, in derselben Reihenfolge.
        """, EnglishPrompts.rewritePages(pictures))
        return systemPrompt + pages + AppLanguage.prompt("\n\nAntworte in einem Codeblock (```json … ```), damit nichts verändert wird.", EnglishPrompts.rewriteChat) + ClipboardAnswer.promptSuffix(code, inside: ClipboardAnswer.insideJSON(code))
    }

    // MARK: Reading the answer

    /// The pages in the answer (one list of blocks per picture sent, in order). `expected`: the number of pictures; a
    /// single list of blocks counts as one page.
    static func parse(_ answer: String, expected: Int = 1) -> Result<[[RewriteBlock]], RewriteProblem> {
        guard let root = object(in: answer) else { return .failure(.noBlocks) }
        var pages: [[RewriteBlock]]
        if let list = root as? [Any] {
            // An array: of pages (each with blocks) or of blocks.
            if list.contains(where: { ($0 as? [String: Any]).map(hasBlocks) ?? false }) {
                pages = list.prefix(maxPages).compactMap { $0 as? [String: Any] }.map { blocks(in: $0) ?? [] }
            } else {
                pages = [blocks(from: list)]
            }
        } else if let object = root as? [String: Any] {
            if let list = value(object, ["seiten", "pages", "seite"]) as? [Any] {
                pages = list.prefix(maxPages).map { entry in
                    if let page = entry as? [String: Any] { return blocks(in: page) ?? [] }
                    if let raw = entry as? [Any] { return blocks(from: raw) }
                    return []
                }
            } else if let found = blocks(in: object) {
                pages = [found]
            } else {
                return .failure(.noBlocks)
            }
        } else {
            return .failure(.noBlocks)
        }
        if expected > 1, pages.count != expected { return .failure(.pageCount(expected: expected, got: pages.count)) }
        if expected == 1, pages.count > 1 { pages = [pages.flatMap { $0 }] }
        guard pages.contains(where: { !$0.isEmpty }) else { return .failure(.empty) }
        return .success(pages)
    }

    private static func hasBlocks(_ object: [String: Any]) -> Bool { value(object, blockKeys) is [Any] }

    private static let blockKeys = ["bloecke", "blöcke", "blocks", "bloeke", "inhalt", "content", "elemente"]

    private static func value(_ object: [String: Any], _ keys: [String]) -> Any? {
        for key in keys { if let found = object[key] { return found } }
        // Keys in other cases.
        let lowered = Dictionary(object.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        for key in keys { if let found = lowered[key] { return found } }
        return nil
    }

    private static func blocks(in object: [String: Any]) -> [RewriteBlock]? {
        guard let list = value(object, blockKeys) as? [Any] else { return nil }
        return blocks(from: list)
    }

    static func blocks(from list: [Any]) -> [RewriteBlock] {
        var out: [RewriteBlock] = []
        for raw in list where out.count < maxBlocks {
            if let text = raw as? String {
                let clean = string(text)
                if !clean.isEmpty { out.append(.paragraph(clean)) }
                continue
            }
            guard let entry = raw as? [String: Any], let block = block(entry) else { continue }
            out.append(block)
        }
        return out
    }

    private static func text(_ entry: [String: Any]) -> String {
        string(value(entry, ["text", "inhalt", "content", "titel", "title", "wert", "value"]))
    }

    /// A text of the answer: formulas whose backslash a JSON escape ate repaired (before the trimming, which would
    /// take a form feed at the start for space), trimmed, bounded.
    static func string(_ raw: Any?) -> String {
        if let text = raw as? String { return CorrectionAnswer.string(CorrectionMath.repairEscapes(text), maxText) }
        return CorrectionAnswer.string(raw, maxText)
    }

    static func block(_ entry: [String: Any]) -> RewriteBlock? {
        let kind = CorrectionAnswer.string(value(entry, ["typ", "type", "art", "kind"]), 40).lowercased()
            .replacingOccurrences(of: "ü", with: "ue").replacingOccurrences(of: "ä", with: "ae").replacingOccurrences(of: "ö", with: "oe")
        switch kind {
        case "ueberschrift", "heading", "titel", "title", "h1", "h2", "h3", "header", "headline":
            let body = text(entry)
            guard !body.isEmpty else { return nil }
            var level = CorrectionAnswer.int(value(entry, ["ebene", "level", "stufe"])) ?? (kind == "h2" ? 2 : kind == "h3" ? 3 : 1)
            level = min(max(level, 1), 3)
            return .heading(CorrectionMath.cleanMarkdown(body), level: level)
        case "formel", "formula", "gleichung", "equation", "math", "latex", "display":
            let raw = value(entry, ["latex", "formel", "formula", "tex", "text", "inhalt"])
            let latex = cleanFormula((raw as? String) ?? CorrectionAnswer.string(raw, maxText))
            return latex.isEmpty ? nil : .formula(latex)
        case "liste", "list", "aufzaehlung", "bullets", "punkte", "items", "nummeriert", "numbered", "enumeration":
            let rawItems = value(entry, ["punkte", "items", "eintraege", "einträge", "elemente", "list", "liste"]) as? [Any] ?? []
            let items = rawItems.prefix(maxItems).compactMap { item -> String? in
                let text = (item as? [String: Any]).map(self.text) ?? string(item)
                return text.isEmpty ? nil : text
            }
            guard !items.isEmpty else { return nil }
            let numbered = CorrectionAnswer.bool(value(entry, ["nummeriert", "numbered", "ordered", "geordnet"])) ?? (kind == "nummeriert" || kind == "numbered")
            return .list(items, numbered: numbered)
        case "skizze", "sketch", "svg", "zeichnung", "drawing", "figure", "abbildung", "bild":
            let caption = text(entry)
            if let sketch = CorrectionSketchReader.read(value(entry, ["svg", "skizze", "sketch", "code"]), caption: caption.isEmpty ? nil : caption) {
                return .sketch(svg: sketch.svg, caption: sketch.caption)
            }
            // A sketch that cannot be drawn: its caption at least, said as such.
            return caption.isEmpty ? .paragraph("[\(tr("Skizze"))]") : .paragraph("[\(tr("Skizze: \(caption)"))]")
        default:
            let body = text(entry)
            return body.isEmpty ? nil : .paragraph(body)
        }
    }

    /// LaTeX of a formula line without "$", "$$", "\[ \]" around it and with backslashes a JSON escape ate repaired.
    static func cleanFormula(_ latex: String) -> String {
        var text = CorrectionMath.repairEscapes("$" + latex + "$")
        text = String(text.dropFirst().dropLast())
        text = String(text.prefix(maxText)).trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in [("$$", "$$"), ("\\[", "\\]"), ("\\(", "\\)"), ("$", "$")] where text.hasPrefix(open) && text.hasSuffix(close) && text.count >= open.count + close.count {
            text = String(text.dropFirst(open.count).dropLast(close.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    /// The JSON value in an answer: inside a ```json fence if there is one, else from the first "{" (or "[") on;
    /// read as it is, then repaired step by step as the correction's answers are (CorrectionAnswer).
    static func object(in answer: String) -> Any? {
        var sources: [String] = []
        if let fence = answer.range(of: "```") {
            var inner = answer[fence.upperBound...]
            if let newline = inner.firstIndex(of: "\n") { inner = inner[inner.index(after: newline)...] }
            let text = inner.range(of: "```").map { String(inner[..<$0.lowerBound]) } ?? String(inner)
            if text.contains("{") || text.contains("[") { sources.append(text) }
        }
        // The whole answer too: a fence inside the JSON (```svg in a string) cuts the one above short.
        sources.append(answer)
        for text in sources {
            if let found = value(in: text) { return found }
        }
        return nil
    }

    private static func value(in text: String) -> Any? {
        let starts = [text.firstIndex(of: "{"), text.firstIndex(of: "[")].compactMap { $0 }
        guard let start = starts.min() else { return nil }
        let opener = text[start], closer: Character = opener == "{" ? "}" : "]"
        guard let last = text.lastIndex(of: closer), start < last else { return nil }
        var candidates = [String(text[start...last])]
        if opener == "{", let end = CorrectionAnswer.objectEnd(text, from: start) {
            let balanced = String(text[start...end])
            if balanced != candidates[0] { candidates.insert(balanced, at: 0) }
        }
        let read = { (text: String) in try? JSONSerialization.jsonObject(with: Data(text.utf8)) }
        for candidate in candidates {
            let attempts: [() -> String] = [
                { candidate }, { CorrectionMath.repairJSONEscapes(candidate) },
                { CorrectionMath.repairJSONEscapes(CorrectionSketchReader.escapingControls(CorrectionAnswer.relaxed(candidate))) },
                { CorrectionMath.repairJSONEscapes(CorrectionSketchReader.escapingControls(CorrectionAnswer.relaxed(
                    CorrectionSketchReader.repairingSVGStrings(CorrectionSketchReader.removingFences(candidate))))) },
                { CorrectionMath.repairJSONEscapes(CorrectionSketchReader.escapingControls(CorrectionAnswer.relaxed(
                    CorrectionSketchReader.removingSVG(CorrectionSketchReader.removingFences(candidate))))) },
            ]
            for attempt in attempts {
                if let value = read(attempt()) { return value }
            }
        }
        return nil
    }

    // MARK: Page breaking

    /// A block as the page breaking sees it: its lines' heights (one for a block that is not broken), the room
    /// before it, and whether it stays with the first line of the next (a heading).
    struct FlowItem: Equatable {
        var lines: [Double]
        var spaceBefore: Double
        var keepWithNext: Bool = false
    }

    struct Placed: Equatable {
        var item: Int
        var lines: Range<Int>
        /// Top of the first line, from the top of the page's text area.
        var y: Double
    }

    /// The items over pages of `height`: lines fill a page; a heading never stands last on one; the room before an
    /// item falls away at the top of a page; a line taller than a page stands alone on its own.
    static func paginate(_ items: [FlowItem], height: Double) -> [[Placed]] {
        var pages: [[Placed]] = [[]]
        var y = 0.0
        func newPage() {
            if !(pages.last?.isEmpty ?? true) { pages.append([]) }
            y = 0
        }
        for (index, item) in items.enumerated() where !item.lines.isEmpty {
            var space = y == 0 ? 0 : item.spaceBefore
            if item.keepWithNext, y > 0 {
                // The heading and the first line of what follows.
                let next = items[(index + 1)...].first { !$0.lines.isEmpty }
                let need = item.lines.reduce(0, +) + (next.map { $0.spaceBefore + $0.lines[0] } ?? 0)
                if y + space + need > height { newPage(); space = 0 }
            }
            var line = 0
            while line < item.lines.count {
                if y > 0, y + space + item.lines[line] > height {
                    newPage()
                    space = 0
                }
                let start = line, top = y + space
                var bottom = top
                repeat {
                    bottom += item.lines[line]
                    line += 1
                } while line < item.lines.count && bottom + item.lines[line] <= height
                pages[pages.count - 1].append(Placed(item: index, lines: start..<line, y: top))
                y = bottom
                space = 0
                if line < item.lines.count { newPage() }
            }
        }
        return pages.filter { !$0.isEmpty }
    }

    // MARK: Example

    /// An answer as a chat gives it (fence, single backslashes, SVG in single quotes): the self test and the tests.
    static let sampleAnswer = #"""
    Hier ist die Seite:
    ```json
    {"bloecke": [
      {"typ": "ueberschrift", "ebene": 1, "text": "Schiefe Ebene"},
      {"typ": "absatz", "text": "Die Gewichtskraft $G = m g$ zerlegt man in zwei Anteile; [unleserlich] gilt für kleine Winkel."},
      {"typ": "formel", "latex": "F_H = G \sin\alpha"},
      {"typ": "formel", "latex": "\frac{F_N}{G} = \cos\alpha"},
      {"typ": "liste", "nummeriert": true, "punkte": ["Freischneiden", "Kräfte zerlegen", "Gleichgewicht $\sum F = 0$"]},
      {"typ": "skizze", "svg": "<svg viewBox='0 0 300 200'><polygon points='20,180 280,180 280,40' fill='none' stroke='#222' stroke-width='2'/><text x='200' y='170' font-size='16'>α</text></svg>", "text": "Keil mit Winkel α"},
    ]}
    ```
    PenPDF-Code: 123456
    """#
}

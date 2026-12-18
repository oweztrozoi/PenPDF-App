import Foundation

//  The general-purpose prompts (no subject assumed, the format's essentials, the code), the AI's sketches ("skizze":
//  reading, limits, hostile and chat-mangled SVG, old feedback.json without them) and the SVG renderer's additions
//  (text, dashes, arrowheads); chat-style JSON (trailing commas, comments, raw line breaks, a "}" after the object).

private func sketchLocate(_ box: CorrectionBox) -> (sheetID: String, rect: CGRect)? {
    ("A", CGRect(x: box.x, y: box.y, width: box.width, height: box.height))
}

private let goodSVG = "<svg viewBox='0 0 300 200'><line x1='10' y1='10' x2='200' y2='150' stroke='#222' stroke-width='2' marker-end='url(#p)'/><text x='20' y='190' font-size='14'>F = 3 kN</text></svg>"

@MainActor
func phaseCorrectionSketch() async throws {
    // MARK: The prompts
    let code = "482913"
    let prompts: [(String, String)] = [
        ("system both", CorrectionPrompt.system(.both)), ("system mode", CorrectionPrompt.system(.mode)),
        ("system text", CorrectionPrompt.system(.text)),
        ("chat both", CorrectionPrompt.chat(mode: .both, images: 2, extra: "", task: nil, code: code)),
        ("chat text", CorrectionPrompt.chat(mode: .text, images: 1, extra: "", task: nil, code: code)),
        ("chat prompt", ClaudeClient.chatPrompt(history: [])),
        ("re-check", CorrectionPrompt.recheckTask([CorrectionExample(id: "b1", title: "Aufgabe 1", region: "r", summary: "",
                                                                     findings: [], sections: [], ok: [])])),
        ("transcription", Transcription.systemPrompt),
    ]
    let subjects = ["mathematik", "mathematisch", "mechanik", "rechnung", "rechenweg", "rechenfehler", "technischer fächer",
                    "studierende", "studenten", "ableitung", "kettenregel", "limes", "grenzwert", "übungsblatt", "prüfung", "physik",
                    "statik", "nahtstelle"]
    for (name, prompt) in prompts {
        let lower = prompt.lowercased()
        let found = subjects.filter { lower.contains($0) }
        check(found.isEmpty, "\(name): no subject or kind of task assumed (found \(found))")
    }
    let both = CorrectionPrompt.system(.both)
    check(both.contains("```penpdf-korrektur") && both.contains("\"examples\"") && both.contains("\"skizze\"")
          && both.contains("\"image\": 1") && both.contains("bei jedem Beispiel an") && both.contains("Teilaufgaben (a), (b), (c)")
          && both.contains("$…$") && both.contains(#""$\\frac{1}{3}$""#) && both.contains("marker-end") && both.contains("stroke-dasharray")
          && both.contains("<tspan>") && both.contains("gelblich") && both.contains("Höchstens 30 Beispiele")
          && both.contains("Skizzen") && both.contains("entscheidest du") && !both.contains("\"code\""),
          "the format's essentials: block, fields, image per example, sub-tasks, formulas, sketches, limits, the freedom")
    print("   prompt lengths: both \(both.count), mode \(CorrectionPrompt.system(.mode).count), text \(ClaudeClient.systemPrompt.count) characters")
    check(both.count < 9_000, "the prompt stays short (\(both.count) characters)")
    let chat = CorrectionPrompt.chat(mode: .both, images: 2, extra: "", task: nil, code: code)
    check(chat.contains(#"{"code": "482913", "examples""#) && chat.contains("daran erkennt die App") && ClipboardAnswer.isOwnRequest(chat),
          "the chat prompt carries the code in the block and its own mark")
    let chatText = CorrectionPrompt.chat(mode: .text, images: 1, extra: "", task: nil, code: code)
    check(chatText.hasSuffix(ClipboardAnswer.promptSuffix(code)), "\"Nur Text\" by copy and paste ends with the code suffix")

    // MARK: Answers with sketches
    let answer = """
    Kurz: Teil b stimmt nicht.

    ```penpdf-korrektur
    {"code": "482913", "examples": [
     {"id": "b1", "title": "Aufgabe 1", "image": 0, "box": [0, 0, 1000, 400], "summary": "Überblick.",
      "skizze": {"svg": "\(goodSVG)", "text": "Der Aufbau"},
      "findings": [{"box": [10, 10, 300, 40], "kind": "error", "headline": "Richtung", "text": "Andersherum.",
        "skizze": "\(goodSVG)", "skizze_text": "So rum",
        "steps": ["Erst das.", {"text": "Dann das.", "skizze": {"svg": "\(goodSVG)"}}, {"text": "Zuletzt."}]}]},
     {"id": "b2", "title": "Aufgabe 2", "image": 1, "box": [0, 0, 1000, 400], "correct": true,
      "findings": [{"box": [10, 10, 300, 40], "kind": "hint", "headline": "Kaputt", "text": "Skizze unlesbar.",
                    "skizze": {"svg": "<svg viewBox='0 0 10 10'><path d='M0 0'/>"}}]}]}
    ```
    """
    let parsed = CorrectionAnswer.parse(answer)
    let draft = parsed.draft
    let first = draft?.examples.first?.findings.first
    check(draft?.examples.count == 2 && draft?.code == code && !parsed.unreadableBlock, "the answer with sketches reads")
    check(draft?.examples[0].sketch?.caption == "Der Aufbau" && draft?.examples[0].sketch?.svg == goodSVG, "the overview's sketch with its caption")
    check(first?.sketch?.caption == "So rum" && first?.steps == ["Erst das.", "Dann das.", "Zuletzt."]
          && first?.stepSketches.count == 3 && first?.stepSketches[0] == nil && first?.stepSketches[1]?.svg == goodSVG
          && first?.stepSketches[2] == nil, "a finding's sketch, steps as texts and objects, the steps' sketches by position")
    let broken = draft?.examples[1].findings.first
    check(broken?.headline == "Kaputt" && broken?.sketch == nil && draft?.examples[1].correct == true,
          "a malformed sketch is dropped, its finding stays")

    // Into the stored set and back (feedback.json).
    let built = CorrectionBuilder.build(draft!, locate: sketchLocate)
    let finding = built.set.examples[0].findings[0]
    check(built.set.examples[0].sketch?.svg == goodSVG && finding.sketch != nil && finding.sketch(ofStep: 1)?.svg == goodSVG
          && finding.sketch(ofStep: 0) == nil && finding.sketch(ofStep: 7) == nil && built.set.examples[1].findings[0].stepSketches == nil,
          "the set keeps the sketches")
    let round = ReviewRound(scope: "visible", feedback: "f", errors: 1, model: "m", correction: built.set)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let stored = ReviewHistory.decode(try encoder.encode([round]))
    check(stored.first?.correction == built.set, "feedback.json with sketches round-trips")

    // feedback.json from 0.9.2, without any sketch field.
    let old = """
    [{"id": "7D3B5F7A-1C1E-4C55-9B7A-2D8F0E0B1A11", "date": "2026-11-20T10:00:00Z", "scope": "visible", "feedback": "Alt.",
      "errors": 1, "model": "claude-opus-5-5",
      "correction": {"examples": [{"id": "b1", "title": "Beispiel 1", "region": "r1", "summary": "S.",
        "findings": [{"id": "b1.1", "region": "r2", "kind": "error", "headline": "H", "text": "T", "steps": ["a", "b"], "status": "open"}],
        "sections": [], "ok": ["r3"]}],
       "progress": {"card": "f:b1/b1.1", "viewed": ["x:b1"], "celebrated": false, "finished": false}}}]
    """
    let oldRounds = ReviewHistory.decode(Data(old.utf8))
    let oldFinding = oldRounds.first?.correction?.examples.first?.findings.first
    check(oldRounds.count == 1 && oldFinding?.steps == ["a", "b"] && oldFinding?.sketch == nil && oldFinding?.stepSketches == nil
          && oldRounds.first?.correction?.examples.first?.sketch == nil && oldFinding?.sketch(ofStep: 0) == nil,
          "feedback.json from before sketches still reads")

    // A re-check brings a new sketch for a finding that is still there.
    let recheck = CorrectionAnswer.draft(fromJSON: """
    {"examples": [{"id": "b1", "box": [0,0,1000,400], "findings": [{"of": "b1.1", "box": [10,10,300,40], "kind": "error",
      "headline": "Noch da", "text": "Immer noch.", "skizze": "\(goodSVG.replacingOccurrences(of: "F = 3 kN", with: "neu"))"}]}]}
    """)
    let merged = CorrectionFlow.merge(built.set, recheck: recheck!, sent: ["b1"], locate: sketchLocate)
    check(merged.set.examples[0].findings[0].sketch?.svg.contains("neu") == true && merged.set.examples[0].findings[0].headline == "Noch da",
          "a re-check replaces a finding's sketch")

    // MARK: Hostile and oversized sketches
    func reads(_ svg: String) -> Bool { CorrectionSketchReader.read(svg) != nil }
    check(reads(goodSVG), "a good sketch reads")
    let bigPath = "<svg viewBox='0 0 100 100'><path d='" + String(repeating: "L1 2 ", count: 6_000) + "' stroke='black'/></svg>"
    check(!reads(bigPath), "an oversized sketch is dropped (\(bigPath.utf8.count) bytes)")
    let busy = "<svg viewBox='0 0 100 100'>" + String(repeating: "<circle cx='5' cy='5' r='2'/>", count: 400) + "</svg>"
    check(!reads(busy), "a sketch with too many elements is dropped")
    let hostile = [
        "<svg viewBox='0 0 10 10'><script>alert(1)</script><rect width='5' height='5'/></svg>",
        "<svg viewBox='0 0 10 10' onload='alert(1)'><rect width='5' height='5'/></svg>",
        "<svg viewBox='0 0 10 10'><image href='http://evil.example/x.png' width='5' height='5'/><rect width='5' height='5'/></svg>",
        "<svg viewBox='0 0 10 10'><foreignObject><div/></foreignObject><rect width='5' height='5'/></svg>",
        "<svg viewBox='0 0 10 10'><use xlink:href='https://evil.example/a.svg#x'/><rect width='5' height='5'/></svg>",
        "<svg viewBox='0 0 10 10'><rect width='5' height='5' fill='url(data:image/png;base64,AAAA)'/></svg>",
        "<svg viewBox='0 0 10 10'><a href='javascript:alert(1)'><rect width='5' height='5'/></a></svg>",
        "<svg viewBox='0 0 10 10'><!ENTITY x 'y'><rect width='5' height='5'/></svg>",
    ]
    let kept = hostile.filter(reads)
    check(kept.isEmpty, "scripts, handlers, images, foreign content, external and data URLs, entities: dropped (kept: \(kept))")
    check(CorrectionSketchReader.read("<!DOCTYPE svg [<!ENTITY x 'y'>]><svg viewBox='0 0 10 10'><rect width='5' height='5'/></svg>")?.svg
          .hasPrefix("<svg") == true, "a doctype before the SVG is not kept")
    check(reads("<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" viewBox='0 0 10 10'><rect width='5' height='5'/><text x='1' y='9'>siehe http://x.at</text></svg>"),
          "namespaces and a URL in a label are harmless")
    check(!reads("Hier ist keine Skizze.") && !reads("<svg viewBox='0 0 10 10'></svg>") && CorrectionSketchReader.read(42) == nil,
          "no SVG, nothing to draw, no string: no sketch")
    let many = (0..<30).map { _ in "{\"box\": [1,1,10,10], \"kind\": \"hint\", \"headline\": \"h\", \"skizze\": \"\(goodSVG)\"}" }.joined(separator: ",")
    let example = "{\"box\": [0,0,10,10], \"findings\": [\(many)]}"
    let budget = CorrectionAnswer.draft(fromJSON: "{\"examples\": [\(example), \(example)]}")
    let budgetFindings = budget?.examples.flatMap(\.findings) ?? []
    check(budgetFindings.count == 60 && budgetFindings.filter { $0.sketch != nil }.count == CorrectionSketchReader.maxPerAnswer,
          "at most \(CorrectionSketchReader.maxPerAnswer) sketches an answer")

    // MARK: Chat-style escaping
    let svgDouble = goodSVG.replacingOccurrences(of: "'", with: "\"")
    let escapedQuotes = svgDouble.replacingOccurrences(of: "\"", with: "\\\"")
    func sketchOf(_ block: String) -> CorrectionSketch? {
        CorrectionAnswer.parse("Text.\n```penpdf-korrektur\n\(block)\n```").draft?.examples.first?.findings.first?.sketch
    }
    func findingJSON(_ skizze: String) -> String {
        "{\"examples\": [{\"box\": [0,0,1000,500], \"findings\": [{\"box\": [1,1,10,10], \"kind\": \"error\", \"headline\": \"H\", \"skizze\": \(skizze)}]}]}"
    }
    check(sketchOf(findingJSON("\"\(escapedQuotes)\"")) != nil, "properly escaped double quotes")
    let entities = goodSVG.replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "'", with: "&quot;")
    check(sketchOf(findingJSON("\"\(entities)\"")) != nil, "HTML entities")
    check(sketchOf(findingJSON("\"```svg\\n\(escapedQuotes)\\n```\"")) != nil, "a ```svg fence inside the JSON string")
    let unescaped = CorrectionAnswer.parse("Text.\n```penpdf-korrektur\n\(findingJSON("\"\(svgDouble)\""))\n```")
    check(unescaped.draft?.examples.first?.findings.first?.sketch != nil && unescaped.draft?.examples.first?.findings.first?.headline == "H",
          "double quotes left unescaped inside the JSON string: repaired")
    check(sketchOf(findingJSON("\"\(goodSVG.replacingOccurrences(of: "><", with: ">\\\\n<"))\"")) != nil, "doubly escaped line breaks")
    check(sketchOf(findingJSON("\"\(goodSVG.replacingOccurrences(of: "><", with: ">\n<"))\"")) != nil, "raw line breaks inside the JSON string")
    let lost = CorrectionAnswer.parse("```penpdf-korrektur\n" + findingJSON("\"<svg viewBox=\"0 0 10 10\"><rect width=\"5 height=\"5\"/></svg>\"") + "\n```")
    check(lost.draft?.examples.first?.findings.first?.headline == "H", "a hopeless sketch costs nothing else")
    let rawFence = "```penpdf-korrektur\n{\"examples\": [{\"box\": [0,0,1000,500], \"findings\": [{\"box\": [1,1,10,10], \"kind\": \"error\", \"headline\": \"H\", \"skizze\": \"\n```svg\n\(goodSVG)\n```\n\"}]}]}\n```\nDanach."
    let rawParsed = CorrectionAnswer.parse(rawFence)
    check(rawParsed.draft?.examples.first?.findings.first?.headline == "H", "a fence on a line of its own inside the JSON string: the block still reads")

    // MARK: Chat-style JSON
    let commas = "Text.\n```penpdf-korrektur\n{\"examples\": [ // die Aufgaben\n {\"title\": \"A\", \"box\": [0,0,10,10], \"findings\": [],}, /* zweite */\n {\"title\": \"B\", \"box\": [0,0,10,10],},\n],}\n```"
    check(CorrectionAnswer.parse(commas).draft?.examples.map(\.title) == ["A", "B"], "trailing commas and comments")
    let rawBreak = "```penpdf-korrektur\n{\"examples\": [{\"title\": \"A\", \"box\": [0,0,10,10], \"summary\": \"Zeile eins\nZeile zwei\"}]}\n```"
    check(CorrectionAnswer.parse(rawBreak).draft?.examples.first?.summary == "Zeile eins\nZeile zwei", "a raw line break inside a string")
    let remark = "Hier:\n{\"examples\": [{\"title\": \"A\", \"box\": [0,0,10,10], \"summary\": \"{in} einer Zeichenkette\"}]}\nNoch ein Gedanke: $\\frac{1}{2}$ reicht."
    let remarkParsed = CorrectionAnswer.parse(remark)
    check(remarkParsed.draft?.examples.first?.summary == "{in} einer Zeichenkette" && remarkParsed.prose.contains("Noch ein Gedanke")
          && remarkParsed.prose.hasPrefix("Hier:"), "without a fence: the object to its own brace, the remark after it stays prose")
    let unreadable = CorrectionAnswer.parse("Text.\n```penpdf-korrektur\n{\"examples\": [{\"title\": \n```")
    check(unreadable.draft == nil && unreadable.unreadableBlock && !CorrectionAnswer.parse("Nur Text.").unreadableBlock
          && !parsed.unreadableBlock, "a block that does not read is reported")
    check((try? ClaudeClient.result(ofText: "Text.\n```penpdf-korrektur\n{\"examples\": [\n```", model: "m"))?.unreadableBlock == true,
          "… also on the review result")
    check(CorrectionAnswer.box([1e20, 1, 2, 3, 4], image: 0) == nil && CorrectionAnswer.box([-1e20, 1, 2, 3, 4], image: 0) == nil
          && CorrectionAnswer.box([1, 10, 20, 30, 40], image: 0)?.image == 1, "a huge picture number does not trap")

    // MARK: The renderer's additions
    let text = StickerSVG.parse("<svg viewBox='0 0 200 100'><rect width='10' height='10'/><text x='100' y='20' font-size='14' font-weight='bold' text-anchor='middle' dominant-baseline='middle' fill='#c00'>F&#8321; =  3&#x20;kN</text><circle cx='5' cy='5' r='2'/></svg>")
    let run = text?.texts.first
    check(text?.texts.count == 1 && run?.text == "F₁ = 3 kN" && run?.x == 100 && run?.y == 20 && run?.fontSize == 14 && run?.bold == true
          && run?.anchor == "middle" && run?.baseline == "middle" && run?.order == 1 && abs((run?.fill.red ?? 0) - 0.8) < 0.01,
          "text: content with entities, position, size, weight, anchor, colour, order between the shapes")
    let spans = StickerSVG.parse("<svg viewBox='0 0 200 100'><g transform='translate(5,0)'><text x='10' y='20' font-size='10'>Eins <tspan x='10' dy='1.5em'>Zwei</tspan><tspan font-style='italic'> drei</tspan></text></g></svg>")
    check(spans?.texts.map(\.text) == ["Eins", "Zwei drei"] && spans?.texts.last?.y == 35 && spans?.texts.last?.transform.e == 5,
          "tspans: a positioned one starts a run (dy in em), an unpositioned one goes on; the group's transform")
    check(StickerSVG.parse("<svg viewBox='0 0 50 50'><text x='1' y='20'>nur Text</text></svg>")?.texts.count == 1
          && StickerSVG.parse("<svg viewBox='0 0 50 50'><defs><text x='1' y='20'>versteckt</text></defs></svg>") == nil
          && StickerSVG.parse("<svg width='50' height='50'><text x='1' y='20' display='none'>weg</text><rect width='5' height='5'/></svg>")?.texts.isEmpty == true,
          "text alone draws; text in defs or hidden does not")
    let dashed = StickerSVG.parse("<svg viewBox='0 0 100 100'><g transform='scale(2)'><line x1='0' y1='0' x2='40' y2='0' stroke='black' stroke-dasharray='4 2'/></g><line x1='0' y1='9' x2='9' y2='9' stroke='black' style='stroke-dasharray: 3'/><line x1='0' y1='5' x2='9' y2='5' stroke='black' stroke-dasharray='none'/></svg>")
    check(dashed?.shapes.map(\.dash) == [[8, 4], [3, 3], []], "dashes: scaled, odd lists doubled, none")
    let arrow = StickerSVG.parse("<svg viewBox='0 0 100 100'><defs><marker id='p'><path d='M0 0 L10 5 L0 10z'/></marker></defs><line x1='0' y1='50' x2='100' y2='50' stroke='#00f' stroke-width='2' marker-end='url(#p)'/></svg>")
    let head = arrow?.shapes.last
    var lineEnd: SVGPoint?
    if case let .line(p)? = arrow?.shapes.first?.segments.last { lineEnd = p }
    check(arrow?.shapes.count == 2 && head?.fill == SVGColor(red: 0, green: 0, blue: 1) && head?.stroke == nil
          && head?.segments.first == .move(SVGPoint(x: 100, y: 50)) && (lineEnd?.x ?? 100) < 100,
          "marker-end: an arrowhead in the stroke's colour at the tip, the line pulled back under it")
    let both2 = StickerSVG.parse("<svg viewBox='0 0 100 100'><path d='M10 10 C 40 10 60 90 90 90' fill='none' stroke='black' marker-start='url(#a)' marker-end='url(#a)'/><rect x='1' y='1' width='5' height='5' stroke='black' marker-end='url(#a)'/></svg>")
    check(both2?.shapes.count == 4, "a curve gets both heads, a closed shape none")
    check(StickerSVG.parse(goodSVG) != nil && StickerSVG.dashes("-1 2").isEmpty && StickerSVG.unescaped("&amp;lt; &#960; &bogus; &") == "&lt; π &bogus; &",
          "helpers: bad dashes, entities")
    // MARK: The sketch on the sheet: its link, its size and place
    let sketch = CorrectionSketch(svg: goodSVG, caption: nil)
    let other = CorrectionSketch(svg: goodSVG.replacingOccurrences(of: "3 kN", with: "4 kN"), caption: nil)
    check(sketch.key.count == 32 && sketch.key.allSatisfy(\.isHexDigit) && sketch.key == CorrectionSketch(svg: goodSVG, caption: "x").key
          && sketch.key != other.key, "a sketch's key: from its drawing alone, 32 hex digits")
    var keyed = built.set.examples[0]
    keyed.findings[0].stepSketches = [nil, other, sketch]
    check(CorrectionSketch.keys(of: keyed) == [sketch.key, other.key], "an example's sketch keys: its own, its findings', their steps', once each")
    check(CorrectionWalk(set: built.set).focus?.sketches == [sketch.key], "the focus names the example's sketches")

    // layout.json carries the link; a strange key is no link, the sticker stays.
    let picture = String(repeating: "a", count: 32) + ".png"
    let linked = ReaderSticker(id: "s", image: picture, x: 0.5, y: 0.5, width: 0.2, height: 0.1, sketch: sketch.key)
    let plain = ReaderSticker(id: "p", image: picture, x: 0.5, y: 0.5, width: 0.2, height: 0.1)
    let listData = try JSONEncoder().encode(ReaderLayoutFile.StickerList([linked, plain]))
    let back = try JSONDecoder().decode(ReaderLayoutFile.StickerList.self, from: listData).stickers
    check(back == [linked, plain] && !String(decoding: listData, as: UTF8.self).contains("null"), "layout.json round-trips the sketch link")
    let strange = try JSONDecoder().decode(ReaderLayoutFile.StickerList.self, from: Data(#"[{"id": "s", "image": "\#(picture)", "x": 0.5, "y": 0.5, "w": 0.2, "h": 0.1, "sketch": "../x"}, {"id": "t", "image": "\#(picture)", "x": 0.5, "y": 0.5, "w": 0.2, "h": 0.1, "sketch": 7}]"#.utf8)).stickers
    check(strange.count == 2 && strange.allSatisfy { $0.sketch == nil }, "a strange or wrong-typed key: no link, the sticker stays")

    // iPad landscape in the mode: the card on the right, the example locked into the stage.
    let view = CGSize(width: 1180, height: 820)
    let plan = CorrectionLayout.plan(view: view, safe: .init(top: 24, left: 0, bottom: 20, right: 0), cardHeight: 300)
    let sheet = CGRect(x: 0, y: 40, width: 1000, height: 1414)
    let exampleRect = CGRect(x: 60, y: 340, width: 600, height: 260)
    let findingRect = CGRect(x: 90, y: 470, width: 320, height: 44)
    let ink = [CGRect(x: 80, y: 420, width: 520, height: 40), CGRect(x: 80, y: 470, width: 340, height: 44), CGRect(x: 80, y: 530, width: 430, height: 50)]
    let image = CGSize(width: 1600, height: 1067)
    func scene(zoom: CGFloat, card: CGRect? = plan.card, stage: CGRect = plan.stage, example: CGRect = exampleRect) -> CorrectionSketchPlacement.Scene {
        // The example in the middle of the stage at this zoom (as the lock puts it).
        let offset = CGPoint(x: example.midX * zoom - stage.midX, y: example.midY * zoom - stage.midY)
        let hole = CorrectionLayout.blurHole(CorrectionLayout.screenRect(example, zoom: zoom, visibleOffset: offset))
        return .init(zoom: zoom, visibleOffset: offset, stage: stage, card: card, hole: hole, sheet: sheet, spot: findingRect, ink: ink)
    }
    func onScreen(_ rect: CGRect?, _ scene: CorrectionSketchPlacement.Scene) -> CGRect {
        rect.map { CorrectionLayout.screenRect($0, zoom: scene.zoom, visibleOffset: scene.visibleOffset) } ?? .null
    }
    func clearPart(_ scene: CorrectionSketchPlacement.Scene) -> CGRect {
        scene.hole!.intersection(scene.stage).intersection(CorrectionLayout.screenRect(sheet, zoom: scene.zoom, visibleOffset: scene.visibleOffset))
    }
    let lock = CorrectionLayout.lock(example: exampleRect, spot: findingRect, stage: plan.stage, minZoom: 0.5, maxZoom: 1.16 * 2.5)
    for (name, zoom) in [("the lock's zoom", lock.zoom), ("zoomed in 3×", 3.0), ("zoomed in 5×", 5.0)] as [(String, CGFloat)] {
        let s = scene(zoom: zoom)
        let laid = CorrectionSketchPlacement.frame(imageSize: image, in: s)
        let screen = onScreen(laid, s)
        let clear = clearPart(s)
        let fitsShare = screen.width <= clear.width * CorrectionSketchPlacement.widthShare + 0.5
            && screen.height <= clear.height * CorrectionSketchPlacement.heightShare + 0.5
        print("   \(name) (\(String(format: "%.2f", zoom))): sketch \(Int(screen.width))×\(Int(screen.height)) pt on screen, "
              + "\(Int(laid?.width ?? 0))×\(Int(laid?.height ?? 0)) on the sheet; clear part \(Int(clear.width))×\(Int(clear.height)) pt")
        check(laid != nil && (fitsShare || abs(max(screen.width, screen.height) - CorrectionSketchPlacement.minEdge) < 0.5),
              "\(name): at most 45 % × 40 % of the clear part on screen (or the readable least)")
        check(abs(screen.width / screen.height - image.width / image.height) < 0.01, "\(name): aspect kept")
        check(s.stage.insetBy(dx: -0.5, dy: -0.5).contains(screen) && !screen.intersects(plan.card!), "\(name): on screen, never under the card")
        check(!screen.intersects(onScreen(findingRect, s).insetBy(dx: 2, dy: 2)), "\(name): the finding stays free")
        check((laid?.width ?? 1000) * zoom <= view.width && (laid?.width ?? 1000) < 0.45 * 1000, "\(name): not sized from the sheet (the old bug)")
    }
    // Zoomed in so far that the example fills the stage at both zooms: the same size on screen, the size on the sheet
    // in inverse proportion (a sketch is sized by the screen, never by the sheet).
    let a = scene(zoom: 4), b = scene(zoom: 8)
    let la = CorrectionSketchPlacement.frame(imageSize: image, in: a), lb = CorrectionSketchPlacement.frame(imageSize: image, in: b)
    let sa = onScreen(la, a), sb = onScreen(lb, b)
    check(la != nil && lb != nil && abs(sa.width - sb.width) < 0.5 && abs(sa.height - sb.height) < 0.5
          && abs((la?.width ?? 0) - 2 * (lb?.width ?? 0)) < 0.5,
          "zoom does not change the size on screen (4×: \(Int(sa.width)) pt, 8×: \(Int(sb.width)) pt)")
    // At the lock's zoom there is room beside the handwriting: no ink covered.
    let atLock = scene(zoom: lock.zoom)
    let laidAtLock = CorrectionSketchPlacement.frame(imageSize: image, in: atLock)!
    check(!ink.contains { $0.intersects(laidAtLock) }, "beside the handwriting, covering none of it")
    // Portrait: the card below; a card reaching into the stage is kept clear all the same.
    let portrait = CorrectionLayout.plan(view: CGSize(width: 820, height: 1180), safe: .init(top: 24, left: 0, bottom: 20, right: 0), cardHeight: 300)
    let reaching = CGRect(x: portrait.card!.minX, y: portrait.card!.minY - 200, width: portrait.card!.width, height: portrait.card!.height + 200)
    let p = scene(zoom: 1.4, card: reaching, stage: portrait.stage)
    let laidPortrait = onScreen(CorrectionSketchPlacement.frame(imageSize: image, in: p), p)
    check(!laidPortrait.isNull && !laidPortrait.intersects(reaching) && portrait.stage.insetBy(dx: -0.5, dy: -0.5).contains(laidPortrait),
          "portrait: never under the card, even one reaching into the stage")
    // One line of handwriting: a thin clear part, the sketch still readable and on screen.
    let line = CGRect(x: 100, y: 500, width: 500, height: 30)
    let thin = CorrectionSketchPlacement.Scene(zoom: 1, visibleOffset: CGPoint(x: line.midX - plan.stage.midX, y: line.midY - plan.stage.midY),
                                               stage: plan.stage, card: plan.card, hole: CorrectionLayout.blurHole(CorrectionLayout.screenRect(line, zoom: 1, visibleOffset: CGPoint(x: line.midX - plan.stage.midX, y: line.midY - plan.stage.midY))),
                                               sheet: sheet, spot: line, ink: [line])
    let thinScreen = onScreen(CorrectionSketchPlacement.frame(imageSize: image, in: thin), thin)
    check(max(thinScreen.width, thinScreen.height) >= CorrectionSketchPlacement.minEdge - 0.5 && plan.stage.insetBy(dx: -0.5, dy: -0.5).contains(thinScreen)
          && !thinScreen.intersects(CorrectionLayout.screenRect(line, zoom: 1, visibleOffset: thin.visibleOffset).insetBy(dx: 2, dy: 2)),
          "one line: readable, on screen, the line free")
    // Nothing of the sheet on screen, or a broken picture: not laid.
    var gone = scene(zoom: 2)
    gone.sheet = CGRect(x: 0, y: 5000, width: 1000, height: 1414)
    check(CorrectionSketchPlacement.frame(imageSize: image, in: gone) == nil && CorrectionSketchPlacement.frame(imageSize: .zero, in: a) == nil,
          "no sheet on screen or no picture: nothing laid")
    check(CorrectionSketchPlacement.largestPart(of: CGRect(x: 0, y: 0, width: 100, height: 100), outside: CGRect(x: 70, y: -10, width: 50, height: 200))
          == CGRect(x: 0, y: 0, width: 70, height: 100), "the stage without a card at its side")
}

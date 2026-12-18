import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  The correction mode: reading Claude's block, the mapping onto sheets, regions under structural edits, review.json and
//  feedback.json, the geometry of lock and card ("correction"); the cards, progress and resume, re-check merging,
//  confetti, the requests and the clipboard path ("correction-flow").

private let a4 = CGSize(width: 595, height: 842)
private func blank(_ id: String) -> ReaderSheet { ReaderSheet(id: id, kind: .blank(size: a4, fill: .white)) }
private let sheetHeight = a4.height * 1000 / a4.width

private let realistic = """
Ergebnis: Beispiel 1 stimmt, in Beispiel 2 ist ein Vorzeichenfehler.

Beispiel 2, Zeile 3: Die Kraft F₂ zeigt nach unten, also −3 kN statt 3 kN.

```penpdf-korrektur
{"examples": [
 {"id": "b1", "title": "Beispiel 1", "image": 0, "box": [50, 20, 900, 300], "correct": true, "summary": "Stimmt.",
  "findings": [], "ok": [[100, 100, 500, 40], [0, 100, 200, 500, 40]]},
 {"id": "b2", "title": "Beispiel 2", "box": [50, 400, 900, 500], "correct": false, "summary": "Bis Zeile 3 richtig.",
  "findings": [{"box": [120, 540, 400, 60], "kind": "error", "headline": "Vorzeichen bei F₂", "text": "−3 statt 3.", "steps": ["ΣF = 0", "F₁ − 3 = 0"]}],
  "sections": [{"title": "a)", "box": [50, 600, 900, 200],
                "findings": [{"box": {"x": 100, "y": 700, "width": 300, "height": 40}, "kind": "HINT", "headline": "Einheit", "text": "N fehlt."}]}]}
]}
```

PenPDF-Code: 123456
"""

/// The draft's boxes onto sheet "A" 1:1 (0…1000 of the picture = the sheet's layout units).
private func identity(_ box: CorrectionBox) -> (sheetID: String, rect: CGRect)? {
    (box.image == 0 ? "A" : "B", CGRect(x: box.x, y: box.y, width: box.width, height: box.height))
}

private func counter() -> () -> String {
    var n = 0
    return { n += 1; return "r\(n)" }
}

@MainActor
func phaseCorrection() async throws {
    // "Korrekturen und Feedback löschen": the saved rounds go with the marks.
    let cleared = FileManager.default.temporaryDirectory.appendingPathComponent("feedback-clear-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: cleared, withIntermediateDirectories: true)
    try Data("[]".utf8).write(to: ReviewHistory.file(in: cleared))
    check(ReviewHistory.exists(in: cleared), "feedback saved: the file is there")
    ReviewHistory.clear(in: cleared)
    check(!ReviewHistory.exists(in: cleared) && ReviewHistory.load(from: cleared).isEmpty, "feedback deleted: no file, no rounds")
    ReviewHistory.clear(in: cleared)
    check(!ReviewHistory.exists(in: cleared), "deleting twice does nothing")
    try? FileManager.default.removeItem(at: cleared)
    // MARK: Parsing
    let parsed = CorrectionAnswer.parse(realistic)
    check(parsed.prose.hasPrefix("Ergebnis: Beispiel 1 stimmt") && parsed.prose.hasSuffix("statt 3 kN.") && !parsed.prose.contains("```")
          && !parsed.prose.contains("PenPDF-Code"), "prose without the block and the code line")
    let draft = parsed.draft
    check(draft?.examples.count == 2 && draft?.examples[0].correct == true && draft?.examples[0].ok.count == 2
          && draft?.examples[1].correct == false && draft?.examples[1].findings.first?.steps == ["ΣF = 0", "F₁ − 3 = 0"]
          && draft?.examples[1].sections.first?.findings.first?.kind == "hint"
          && draft?.examples[1].sections.first?.findings.first?.box == CorrectionBox(image: 0, x: 100, y: 700, width: 300, height: 40),
          "two examples, sections, steps, boxes in both forms, kind case-insensitive")
    check(draft?.marks.map(\.kind) == ["ok", "ok", "error", "hint"] && draft?.marks.first { $0.kind == "error" }?.text == "Vorzeichen bei F₂",
          "marks derived from the findings and correct lines (nothing twice)")
    let result = try? ClaudeClient.result(ofText: realistic, model: "m")
    check(result?.feedback == parsed.prose && result?.marks.count == 4 && result?.correction != nil, "a result with the block")

    let blockOnly = "```penpdf-korrektur\n{\"examples\": [{\"title\": \"Aufgabe 2\", \"box\": [0,0,1000,500], \"summary\": \"Gut.\"}]}\n```"
    let onlyResult = try? ClaudeClient.result(ofText: blockOnly, model: "m")
    check(onlyResult?.correction?.examples.first?.correct == true && onlyResult?.feedback == "Aufgabe 2: Gut.",
          "block only: the overall explanations stand in for the text; no errors counts as correct")
    let noBlock = CorrectionAnswer.parse("Alles richtig, gut gemacht.")
    check(noBlock.draft == nil && noBlock.legacyMarks == nil && noBlock.prose == "Alles richtig, gut gemacht.", "no block: text only")
    let old = CorrectionAnswer.parse("```json\n{\"feedback\": \"F\", \"marks\": [{\"image\": 0, \"x\": 1, \"y\": 2, \"width\": 3, \"height\": 4, \"kind\": \"ERROR\", \"text\": \"t\"}]}\n```")
    check(old.draft == nil && old.prose == "F" && old.legacyMarks?.first?.kind == "error", "the old JSON answer still works")
    let broken = CorrectionAnswer.parse("Text davor.\n```penpdf-korrektur\n{\"examples\": [{\"title\": \"x\", \n```")
    check(broken.draft == nil && broken.prose == "Text davor.", "broken JSON: the text stays, no mode")
    check((try? ClaudeClient.result(ofText: "  ", model: "m")) == nil, "an empty answer is unreadable")
    let unfenced = CorrectionAnswer.parse("Kurz.\n{\"examples\": [{\"title\": \"A\", \"correct\": true, \"box\": [0,0,10,10]}]}")
    check(unfenced.draft?.examples.count == 1 && unfenced.prose == "Kurz.", "a forgotten fence is tolerated")
    let unclosed = CorrectionAnswer.parse("Kurz.\n```penpdf-korrektur\n{\"examples\": [{\"title\": \"A\", \"box\": [0,0,10,10]}]}")
    check(unclosed.draft?.examples.count == 1, "a block that is not closed is read to the end")

    // Hostile sizes and counts.
    let long = String(repeating: "x", count: 5000)
    let finding = "{\"box\": [1,1,10,10], \"kind\": \"error\", \"headline\": \"\(long)\", \"text\": \"\(long)\", \"steps\": [\(Array(repeating: "\"s\"", count: 50).joined(separator: ","))]}"
    let example = "{\"title\": \"\(long)\", \"box\": [0,0,1000,1000], \"findings\": [\(Array(repeating: finding, count: 200).joined(separator: ","))], \"ok\": [\(Array(repeating: "[1,1,5,5]", count: 300).joined(separator: ","))]}"
    let hostile = CorrectionAnswer.draft(fromJSON: "{\"examples\": [\(Array(repeating: example, count: 100).joined(separator: ","))]}")
    let found = hostile?.examples.flatMap { $0.findings + $0.sections.flatMap(\.findings) } ?? []
    check(hostile?.examples.count == CorrectionAnswer.maxExamples && found.count == CorrectionAnswer.maxFindings
          && found.allSatisfy { $0.steps.count <= CorrectionAnswer.maxSteps && $0.headline.count <= 140 && $0.text.count <= 700 }
          && hostile!.examples.allSatisfy { $0.title.count <= 80 && $0.ok.count <= CorrectionAnswer.maxOK },
          "hostile sizes are bounded (\(hostile?.examples.count ?? -1) examples, \(found.count) findings)")
    let huge = CorrectionAnswer.parse(String(repeating: "a", count: 2_000_000))
    check(huge.prose.count == CorrectionAnswer.maxText, "a huge text is cut")

    // Coordinates outside.
    check(CorrectionAnswer.box([-500, 2000, 100, 100], image: 0) == nil, "a box off the picture is dropped")
    check(CorrectionAnswer.box([900, 900, 500, 500], image: 0) == CorrectionBox(image: 0, x: 900, y: 900, width: 100, height: 100),
          "a box over the edge is clamped")
    check(CorrectionAnswer.box([1, "a", 3, 4], image: 0) == nil && CorrectionAnswer.box([1, 2, 3], image: 0) == nil
          && CorrectionAnswer.box([500, 1, 2, 3, 4], image: 0) == nil && CorrectionAnswer.box(["10", "20", "30", "40"], image: 2)?.image == 2,
          "unreadable boxes and pictures out of range are dropped; numbers as strings are read")
    check(CorrectionAnswer.box([600, 600, -100, -100], image: 0) == CorrectionBox(image: 0, x: 500, y: 500, width: 100, height: 100),
          "negative sizes are turned around")

    // MARK: Pictures → sheets (the real converter)
    let layout = ReaderLayout(sheets: [blank("A"), blank("B")])
    let geometry = ReaderGeometry(layout: layout, pageSize: { _ in a4 })
    let path = "/doc"
    func capture(_ shown: CGRect, sheets: [Int]) -> ReaderReviewCapture {
        ReaderReviewCapture(documentPath: path, shown: shown, regions: sheets.map { index in
            let frame = geometry.frames[index].frame
            let covered = frame.intersection(shown).offsetBy(dx: -frame.minX, dy: -frame.minY)
            return ReaderReviewCapture.Region(layout: layout, geometry: geometry, index: index, covered: covered)
        })
    }
    let images = [ReviewImage(index: 0, sheetIndex: 0, jpeg: Data(), pixelSize: CGSize(width: 1000, height: 1415), capture: capture(geometry.frames[0].frame, sheets: [0])),
                  ReviewImage(index: 1, sheetIndex: 1, jpeg: Data(), pixelSize: CGSize(width: 1000, height: 1415), capture: capture(geometry.frames[1].frame, sheets: [1]))]
    func locate(_ images: [ReviewImage]) -> CorrectionBuilder.Locate {
        { box in
            let mark = ReviewMark(image: box.image, x: box.x, y: box.y, width: box.width, height: box.height, kind: "ok", text: "")
            return ReaderReviewConverter.convert([mark], images: images, documentPath: path, layout: layout, geometry: geometry).marks.first
                .map { ($0.sheetID, $0.rect) }
        }
    }
    let onA = locate(images)(CorrectionBox(image: 0, x: 100, y: 100, width: 500, height: 40))
    check(onA?.sheetID == "A" && abs((onA?.rect.minY ?? 0) - sheetHeight * 0.1) < 0.01 && abs((onA?.rect.width ?? 0) - 500) < 0.01,
          "picture 0 → sheet A, 0…1000 scaled to the sheet")
    let onB = locate(images)(CorrectionBox(image: 1, x: 0, y: 500, width: 1000, height: 100))
    check(onB?.sheetID == "B" && abs((onB?.rect.minY ?? 0) - sheetHeight * 0.5) < 0.01, "picture 1 → sheet B")
    check(locate(images)(CorrectionBox(image: 7, x: 0, y: 0, width: 10, height: 10)) == nil, "a picture that was not sent: dropped")
    // One picture over the bottom of A and the top of B.
    let across = CGRect(x: 0, y: sheetHeight - 300, width: 1000, height: 700)
    let visible = [ReviewImage(index: 0, sheetIndex: 0, jpeg: Data(), pixelSize: .zero, capture: capture(across, sheets: [0, 1]))]
    let lower = locate(visible)(CorrectionBox(image: 0, x: 100, y: 800, width: 200, height: 50))
    let upper = locate(visible)(CorrectionBox(image: 0, x: 100, y: 100, width: 200, height: 50))
    check(lower?.sheetID == "B" && upper?.sheetID == "A" && abs((upper?.rect.minY ?? 0) - (sheetHeight - 300 + 70)) < 0.01,
          "a picture across two sheets: each box on the sheet under its centre")
    let otherDoc = [ReviewImage(index: 0, sheetIndex: 0, jpeg: Data(), pixelSize: .zero,
                                capture: ReaderReviewCapture(documentPath: "/other", shown: across, regions: []))]
    check(locate(otherDoc)(CorrectionBox(image: 0, x: 0, y: 0, width: 10, height: 10)) == nil, "pictures of another document are ignored")

    // The set from the realistic draft, all on sheet A; a finding whose box is lost keeps its card without a spot.
    var lossy = draft!
    lossy.examples[1].findings[0].box = CorrectionBox(image: 9, x: 0, y: 0, width: 1, height: 1)
    let built = CorrectionBuilder.build(lossy, locate: { $0.image == 9 ? nil : identity($0) }, newID: counter())
    check(built.set.examples.map(\.id) == ["b1", "b2"] && built.set.examples[1].findings[0].region == nil
          && built.set.examples[1].findings[0].id == "b2.1" && built.set.examples[1].sections[0].findings[0].id == "b2.2"
          && built.regions.count == Set(built.regions.map(\.id)).count && built.set.regionIDs == Set(built.regions.map(\.id)),
          "ids in order, a region per placed box, a lost box only loses its spot")
    var boxless = draft!
    boxless.examples[0].box = nil
    let fromParts = CorrectionBuilder.build(boxless, locate: identity, newID: counter())
    let partsRegion = fromParts.regions.first { $0.id == fromParts.set.examples[0].region }
    check(partsRegion.map { $0.rect.contains(CGRect(x: 100, y: 100, width: 500, height: 40)) } == true,
          "an example without a box: around its parts")
    var nowhere = draft!
    nowhere.examples[0].box = nil
    nowhere.examples[0].ok = []
    check(CorrectionBuilder.build(nowhere, locate: identity).set.examples.map(\.title) == ["Beispiel 2"], "an example with no place at all is dropped")

    // MARK: Regions under structural edits
    let line = CorrectionRegion(id: "l", sheetID: "A", rect: CGRect(x: 0, y: 500, width: 600, height: 40))
    let above = CorrectionRegion(id: "a", sheetID: "A", rect: CGRect(x: 0, y: 100, width: 600, height: 40))
    let exampleRegion = CorrectionRegion(id: "e", sheetID: "A", rect: CGRect(x: 0, y: 300, width: 1000, height: 400))
    let room = CorrectionEdit(shift: .init(sheetID: "A", threshold: 450, delta: 120))
    check(line.following(room).rect.minY == 620 && above.following(room) == above, "inserted room: below moves, above stays")
    check(exampleRegion.following(room).rect == CGRect(x: 0, y: 300, width: 1000, height: 520), "room inside an example: it grows, its top stays")
    let lessRoom = CorrectionEdit(shift: .init(sheetID: "A", threshold: 450, delta: -100))
    check(exampleRegion.following(lessRoom).rect.height == 300 && line.following(lessRoom).rect.minY == 400, "room taken away: shrinks and moves up")
    check(CorrectionRegion(id: "x", sheetID: "B", rect: line.rect).following(room).rect == line.rect, "other sheets are not touched")
    let mark = ReaderReviewMark(id: "m", sheetID: "A", rect: CGRect(x: 0, y: 420, width: 100, height: 40), kind: .error, text: "")
    check(mark.following(room).rect == mark.rect, "marks keep their old rule (by their centre, no stretching)")
    let split = CorrectionEdit(split: .init(sheetID: "A", newSheetID: "A2", at: 480))
    let splitLine = line.following(split)
    check(splitLine.sheetID == "A2" && splitLine.rect.minY == 20 && above.following(split) == above, "split: below the cut to the new part")
    let merge = CorrectionEdit(merge: .init(upperID: "A", lowerID: "A2", upperHeight: 480))
    check(splitLine.following(merge) == line, "joined again: back where it was")
    // Reordering moves sheets, not their content: a region is found by its sheet's id.
    let reordered = ReaderLayout(sheets: [blank("B"), blank("A")])
    let newGeometry = ReaderGeometry(layout: reordered, pageSize: { _ in a4 })
    let frameA = newGeometry.frames[reordered.sheets.firstIndex { $0.id == "A" }!].frame
    check(frameA.minY > sheetHeight && CorrectionEdit().apply(sheetID: "A", rect: line.rect) == ("A", line.rect),
          "reorder: anchored to the sheet id, the region stays on its sheet")

    // MARK: review.json and feedback.json
    let state = ReaderReviewState(visible: false, marks: [mark], regions: [line, exampleRegion])
    let back = ReaderReviewStore.encode(state).flatMap(ReaderReviewStore.decode)
    check(back == state, "review.json keeps the regions")
    let oldFile = Data(#"{"version":1,"visible":true,"marks":[]}"#.utf8)
    check(ReaderReviewStore.decode(oldFile) == ReaderReviewState(visible: true, marks: [], regions: []), "an older review.json still reads")
    let badRegion = Data(#"{"version":1,"visible":false,"marks":[],"regions":[{"id":"z","sheet":"A","x":0,"y":0,"width":-5,"height":1}]}"#.utf8)
    check(ReaderReviewStore.decode(badRegion)?.regions.isEmpty == true, "invalid regions are dropped")
    var round = ReviewRound(scope: "visible", feedback: "f", errors: 1, model: "m", correction: built.set)
    round.correction?.progress.card = "f:b2/b2.2"
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("correction-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    ReviewHistory.save([ReviewRound(scope: "visible", feedback: "alt", errors: 0, model: "m"), round], to: dir)
    let loaded = ReviewHistory.load(from: dir)
    check(loaded.count == 2 && loaded[1].correction == round.correction && ReviewHistory.activeIndex(loaded) == 1,
          "the set and its progress survive a restart (feedback.json)")
    let oldRounds = ReviewHistory.decode(Data(#"[{"id":"9A6C1B5E-1C7D-4F0B-9F0E-2C1D3E4F5A6B","date":"2026-01-01T10:00:00Z","scope":"visible","feedback":"x","errors":0,"model":"m"}]"#.utf8))
    check(oldRounds.count == 1 && oldRounds[0].correction == nil && ReviewHistory.activeIndex(oldRounds) == nil, "an older feedback.json still reads")
    check(ReviewRound(scope: "recheck", feedback: "", errors: 0, model: "").scopeText == "Nachkontrolle", "re-check rounds are named")

    // MARK: Lock and card geometry
    typealias L = CorrectionLayout
    let safe = L.Insets(top: 24, left: 0, bottom: 20, right: 0)
    let portrait = L.plan(view: CGSize(width: 834, height: 1194), safe: safe, cardHeight: 300)
    check(portrait.card != nil && portrait.card!.minY >= portrait.stage.maxY && portrait.card!.maxY <= 1194 - 20
          && portrait.stage.minY >= 24 + L.topBar, "portrait: card below the stage, under the top bar, above the home bar")
    let landscape = L.plan(view: CGSize(width: 1194, height: 834), safe: safe, cardHeight: 300)
    check(landscape.card != nil && landscape.card!.minX >= landscape.stage.maxX && landscape.card!.width <= L.sideCardWidth,
          "landscape: card beside the stage")
    let correcting = L.plan(view: CGSize(width: 834, height: 1194), safe: safe, cardHeight: nil)
    check(correcting.card == nil && correcting.stage.maxY <= 1194 - L.penBar && correcting.stage.height > portrait.stage.height,
          "correcting: no card, room for the pen bar")
    let fit: CGFloat = 0.818
    // By the edges (Foundation's CGRect.contains(CGRect) on Linux misses rects of fractional sizes).
    func inside(_ inner: CGRect, _ outer: CGRect) -> Bool {
        inner.minX >= outer.minX - 0.5 && inner.maxX <= outer.maxX + 0.5 && inner.minY >= outer.minY - 0.5 && inner.maxY <= outer.maxY + 0.5
    }
    for (name, example) in [("near the top", CGRect(x: 0, y: 0, width: 1000, height: 300)),
                            ("near the bottom", CGRect(x: 0, y: 2 * sheetHeight - 200, width: 1000, height: 200)),
                            ("small", CGRect(x: 300, y: 700, width: 200, height: 50))] {
        for plan in [portrait, landscape, correcting] {
            let spot = CGRect(x: example.minX + 10, y: example.minY + 5, width: example.width / 2, height: min(40, example.height / 2))
            let lock = L.lock(example: example, spot: spot, stage: plan.stage, minZoom: fit * 0.5, maxZoom: fit * 2.5)
            let onScreen = L.screenRect(example, zoom: lock.zoom, visibleOffset: lock.visibleOffset)
            let spotOnScreen = L.screenRect(spot, zoom: lock.zoom, visibleOffset: lock.visibleOffset)
            check(!lock.follows && inside(onScreen, plan.stage) && abs(onScreen.midX - plan.stage.midX) < 1 && abs(onScreen.midY - plan.stage.midY) < 1
                  && lock.zoom <= fit * 2.5 + 1e-9, "example \(name) fits the stage, centred (\(plan.stage))")
            check(plan.card.map { !$0.intersects(spotOnScreen) } ?? true, "example \(name): the card never covers the spot")
        }
    }
    let tall = CGRect(x: 0, y: 100, width: 1000, height: 3000)
    for spotY: CGFloat in [150, 1800, 3050] {
        let spot = CGRect(x: 100, y: spotY, width: 500, height: 40)
        let lock = L.lock(example: tall, spot: spot, stage: portrait.stage, minZoom: fit * 0.5, maxZoom: fit * 2.5)
        let spotOnScreen = L.screenRect(spot, zoom: lock.zoom, visibleOffset: lock.visibleOffset)
        check(lock.follows && inside(spotOnScreen, portrait.stage) && lock.shown.minY >= tall.minY - 31 && lock.shown.maxY <= tall.maxY + 31
              && !portrait.card!.intersects(spotOnScreen), "a very tall example: the lock follows the spot at \(spotY), inside the example")
    }
    let narrowStage = CGRect(x: 0, y: 0, width: 300, height: 300)
    let tiny = L.lock(example: CGRect(x: 0, y: 0, width: 10, height: 10), spot: nil, stage: narrowStage, minZoom: 0.4, maxZoom: 2)
    check(tiny.zoom == 2, "a tiny example is not blown up beyond the limit")

    // One conversion for outline, spotlight, highlights and the blur's hole: screen rects as they are (the overlay
    // shares the reader's origin), with safe-area insets and a side card. The old spotlight subtracted the
    // example's origin a second time (its mask lay in full-screen space): shifted by exactly that.
    let notched = L.Insets(top: 24, left: 44, bottom: 20, right: 44)
    for plan in [L.plan(view: CGSize(width: 1194, height: 834), safe: notched, cardHeight: 300),
                 L.plan(view: CGSize(width: 834, height: 1194), safe: notched, cardHeight: 300)] {
        let example = CGRect(x: 40, y: 900, width: 900, height: 500)
        let spot = CGRect(x: 520, y: 1050, width: 380, height: 40)
        let lock = L.lock(example: example, spot: spot, stage: plan.stage, minZoom: 0.4, maxZoom: 2)
        let exampleOnScreen = L.screenRect(example, zoom: lock.zoom, visibleOffset: lock.visibleOffset)
        let spotOnScreen = L.screenRect(spot, zoom: lock.zoom, visibleOffset: lock.visibleOffset)
        let light = L.spotlight(spotOnScreen)
        check(inside(spotOnScreen, light) && abs(light.midX - spotOnScreen.midX) < 0.01 && abs(light.midY - spotOnScreen.midY) < 0.01,
              "the spotlight sits on the spot (\(plan.card!.minX > plan.stage.maxX ? "side card" : "card below"))")
        check(inside(spotOnScreen, exampleOnScreen) && inside(exampleOnScreen, L.blurHole(exampleOnScreen))
              && inside(exampleOnScreen, plan.stage) && !plan.card!.intersects(L.blurHole(exampleOnScreen).insetBy(dx: 14, dy: 14)),
              "example, spot and the blur's hole in one space, inside the stage beside the card")
        // While correcting the scroll range keeps the example in reach and the lock's own offset inside it.
        let range = L.scrollRange(example: example, stage: plan.stage, zoom: lock.zoom)
        check(range.insetBy(dx: -0.5, dy: -0.5).contains(lock.visibleOffset), "the lock's position lies in the correcting scroll range")
        let zoomed = L.scrollRange(example: example, stage: plan.stage, zoom: lock.zoom * 3)
        let corner = L.screenRect(example, zoom: lock.zoom * 3, visibleOffset: CGPoint(x: zoomed.maxX, y: zoomed.maxY))
        let reach = 24 + max(12, example.width * 0.03) * lock.zoom * 3 + 0.5
        check(zoomed.width > 0 && zoomed.height > 0 && corner.maxX <= plan.stage.maxX && corner.maxX >= plan.stage.maxX - reach
              && corner.maxY <= plan.stage.maxY && corner.maxY >= plan.stage.maxY - reach,
              "zoomed in, scrolling ends at the example's far edge plus a margin")
    }
    try? FileManager.default.removeItem(at: dir)
}

@MainActor
func phaseCorrectionFlow() async throws {
    let draft = CorrectionAnswer.parse(realistic).draft!
    var set = CorrectionBuilder.build(draft, locate: identity, newID: counter()).set

    // MARK: Order of the cards
    let cards = CorrectionFlow.cards(set)
    check(cards == [.allCorrect(example: "b1"), .intro(example: "b2"), .finding(example: "b2", finding: "b2.1"),
                    .finding(example: "b2", finding: "b2.2"), .end],
          "correct example once; then overview and findings in reading order, sections included; then the end")
    check(cards.map(\.key) == ["ok:b1", "x:b2", "f:b2/b2.1", "f:b2/b2.2", "end"] && CorrectionCard.exampleID(ofKey: "f:b2/b2.2") == "b2",
          "card keys")
    check(set.examples[1].section(of: "b2.2")?.title == "a)", "a finding knows its section (the chapter)")
    let summary = CorrectionFlow.summary(set)
    check(summary == .init(examples: 2, correct: 1, toFix: 1, errors: 1), "summary: hints are no errors")

    // MARK: Progress and resume
    check(CorrectionFlow.resumeIndex(set) == 0, "a new round starts at the beginning")
    set.progress.card = "f:b2/b2.2"
    set.progress.viewed = ["ok:b1", "x:b2", "f:b2/b2.1", "f:b2/b2.2"]
    check(CorrectionFlow.resumeIndex(set) == 3, "resumes at the stored card")
    var changed = set
    changed.examples[1].sections = []
    check(CorrectionFlow.resumeIndex(changed) == 1, "its finding gone: the first card of its example")
    var gone = set
    gone.progress.card = "f:b9/b9.1"
    gone.progress.viewed = ["ok:b1"]
    check(CorrectionFlow.resumeIndex(gone) == 1, "its example gone: the first card not seen")
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("flow-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    ReviewHistory.save([ReviewRound(scope: "visible", feedback: "f", errors: 1, model: "m", correction: set)], to: dir)
    let reread = ReviewHistory.load(from: dir)[0].correction!
    check(CorrectionFlow.resumeIndex(reread) == 3, "after a restart: the same card")
    try? FileManager.default.removeItem(at: dir)

    // MARK: "All correct" and confetti
    check(!CorrectionFlow.allCorrect(set) && !CorrectionFlow.shouldCelebrate(set), "errors open: no confetti")
    var improved = set
    improved.updateFinding("b2.1") { $0.status = .improved }
    check(!CorrectionFlow.allCorrect(improved) && CorrectionFlow.cards(improved).count == 5, "corrected but not checked: no confetti yet, cards stay")
    let allRight = CorrectionAnswer.draft(fromJSON: #"{"examples": [{"title": "A", "box": [0,0,10,10], "correct": true}]}"#)!
    var first = CorrectionBuilder.build(allRight, locate: identity).set
    check(CorrectionFlow.shouldCelebrate(first) && CorrectionFlow.cards(first) == [.allCorrect(example: "b1"), .end],
          "all correct at the first review: confetti")
    first.progress.celebrated = true
    check(!CorrectionFlow.shouldCelebrate(first), "once per round")
    check(!CorrectionFlow.allCorrect(CorrectionSet(examples: [])), "an empty set is not a success")

    // MARK: Re-check merging
    let recheck = CorrectionAnswer.parse("""
    Der Vorzeichenfehler ist behoben, aber neu: kN.
    ```penpdf-korrektur
    {"examples": [{"id": "b2", "correct": false, "fixed": ["b2.1"], "box": [0, 0, 1000, 1000],
      "findings": [{"box": [100, 500, 300, 50], "kind": "error", "headline": "Neu", "text": "Einheit kN."},
                   {"of": "b2.2", "box": [100, 600, 300, 50], "kind": "hint", "headline": "Einheit noch", "text": "Immer noch N."}]}]}
    ```
    """).draft!
    var viewed = set
    viewed.progress.celebrated = true
    let merged = CorrectionFlow.merge(viewed, recheck: recheck, sent: ["b2"], locate: identity, newID: counter())
    let b2 = merged.set.example("b2")!
    let statuses = Dictionary(uniqueKeysWithValues: b2.allFindings.map { ($0.id, $0.status) })
    check(statuses["b2.1"] == .fixed && statuses["b2.2"] == .open && b2.allFindings.count == 3
          && b2.allFindings.contains { $0.headline == "Neu" && $0.status == .open && $0.region != nil }
          && b2.allFindings.first { $0.id == "b2.2" }?.headline == "Einheit noch",
          "re-check: fixed turns fixed, remaining stays open with the new wording, new ones are added")
    check(merged.regions.count == 2 && merged.set.example("b1") == set.example("b1"), "new spots placed; examples not sent untouched")
    check(merged.set.progress.card == "x:b2" && !merged.set.progress.celebrated && !merged.set.progress.viewed.contains("f:b2/b2.1")
          && merged.set.progress.viewed.contains("ok:b1"), "the walk starts again at the re-checked example")
    check(CorrectionFlow.cards(merged.set).filter { $0.exampleID == "b2" }.count == 3, "fixed findings are not walked through again")
    let fine = CorrectionAnswer.draft(fromJSON: #"{"examples": [{"id": "b2", "correct": true, "box": [0,0,10,10]}]}"#)!
    let done = CorrectionFlow.merge(merged.set, recheck: fine, sent: ["b2"], locate: identity)
    check(CorrectionFlow.allCorrect(done.set) && CorrectionFlow.shouldCelebrate(done.set)
          && CorrectionFlow.cards(done.set) == [.allCorrect(example: "b1"), .allCorrect(example: "b2"), .end]
          && done.set.progress.card == "end", "all fixed after the re-check: green, confetti, on to the end")
    let byPosition = CorrectionAnswer.draft(fromJSON: #"{"examples": [{"id": "x7", "fixed": ["b2.1"], "box": [0,0,10,10]}]}"#)!
    check(CorrectionFlow.merge(set, recheck: byPosition, sent: ["b2"], locate: identity).set.example("b2")?.allFindings.first?.status == .fixed,
          "an unknown id is taken by its position")
    let unrelated = CorrectionAnswer.draft(fromJSON: #"{"examples": [{"id": "b1", "correct": false, "box": [0,0,10,10], "findings": [{"kind": "error", "headline": "x", "text": "y"}]}]}"#)!
    check(CorrectionFlow.merge(set, recheck: unrelated, sent: ["b2"], locate: identity).set.example("b1") == set.example("b1"),
          "an answer about an example that was not sent changes nothing there")
    // Three re-checks in a row: correct lines and regions are those of the latest answer, never stacked.
    var stacked = merged.set
    var held = stacked.regionIDs
    for lines in [3, 1, 2] {
        let oks = (0..<lines).map { "[100, \(100 * $0 + 100), 400, 40]" }.joined(separator: ", ")
        let again = CorrectionAnswer.draft(fromJSON: #"{"examples": [{"id": "b2", "correct": false, "box": [0,0,1000,1000], "ok": [\#(oks)]}]}"#)!
        let round = CorrectionFlow.merge(stacked, recheck: again, sent: ["b2"], locate: identity)
        // As the reader keeps them (applyReview with `keep`): the old ones the set still refers to, plus the new.
        held = held.filter(round.set.regionIDs.contains).union(round.regions.map(\.id))
        stacked = round.set
        check(stacked.example("b2")?.ok.count == lines && held == stacked.regionIDs,
              "re-check with \(lines) correct lines: exactly \(lines) ok lines, no regions of earlier rounds left")
    }

    // MARK: Requests
    let jpeg = Data([0xFF, 0xD8, 0xFF] + Array(repeating: 9, count: 60))
    let body = ClaudeClient.body(images: [jpeg, jpeg], wholeDocument: true, fallbacks: false, answer: .both)
    let output = body["output_config"] as? [String: Any] ?? [:]
    let system = body["system"] as? String ?? ""
    check(output["format"] == nil && output["effort"] as? String == "high" && system.contains("```penpdf-korrektur")
          && system.contains("\"examples\"") && system.contains("Antworte zuerst ganz normal") && !system.contains("\"marks\""),
          "correction mode: no answer schema, the format and the usual text asked for")
    check(Set(body.keys) == ["model", "max_tokens", "stream", "thinking", "system", "output_config", "messages"], "nothing else in the body")
    let content = ((body["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]]) ?? []
    check(content.filter { $0["type"] as? String == "image" }.count == 2, "the pictures, nothing more")
    let modeOnly = ClaudeClient.body(images: [jpeg], wholeDocument: false, fallbacks: false, answer: .mode)["system"] as? String ?? ""
    check(modeOnly.contains("nur einen kurzen Satz") && !modeOnly.contains("Antworte zuerst ganz normal"), "\"Nur Korrekturmodus\": one sentence")
    let textOnly = ClaudeClient.body(images: [jpeg], wholeDocument: false, fallbacks: false)
    check((textOnly["output_config"] as? [String: Any])?["format"] != nil && textOnly["system"] as? String == ClaudeClient.systemPrompt,
          "\"Nur Text\": the old schema answer")
    check(CorrectionAnswerMode.current == .both, "\"Text und Korrekturmodus\" by default")
    var answerValues = ConfigValues()
    answerValues.correctionAnswer = .text
    let answerRaw = ConfigLogic.compose(raw: [:], values: answerValues, updatedAt: Date(), appVersion: "test")
    check((answerRaw["settings"] as? [String: Any])?["correction_answer"] as? String == "text" && ConfigLogic.values(from: answerRaw).correctionAnswer == .text,
          "\"Antwort der KI\" in the configuration as settings.correction_answer")
    check(ConfigLogic.values(from: ["settings": ["correction_answer": "egal"]]).correctionAnswer == .both
          && ConfigLogic.values(from: ["settings": ["correction_answer": 3]]).correctionAnswer == .both, "invalid: both")
    check(ConfigLogic.values(from: [:], over: answerValues).correctionAnswer == .text, "a file without the key leaves this iPad's choice")
    let task = CorrectionPrompt.recheckTask([set.example("b2")!])
    let recheckBody = ClaudeClient.body(images: [jpeg], wholeDocument: false, fallbacks: false, answer: .both, task: task)
    let texts = (((recheckBody["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }
    check(texts.last?.contains("Nachkontrolle") == true && texts.last?.contains("b2.1") == true && texts.last?.contains("b2.2") == true
          && texts.last?.contains("Bild 0: Beispiel 2 (id b2)") == true && texts.last?.contains("Beispiel 1") == false
          && !(texts.last?.contains("Ausschnitt") ?? true), "the re-check sends the earlier findings of just the examples sent")
    let tooMany = Array(repeating: jpeg, count: ClaudeClient.maxImages + 1)
    do {
        _ = try await ClaudeClient.review(images: tooMany, wholeDocument: true, answer: .both, apiKey: "good", endpoint: claudeURL)
        check(false, "too many pictures must be refused")
    } catch {
        check(error.localizedDescription.contains("zu groß"), "pictures are bounded")
    }

    // Against the stand-in API.
    var start = (await claudeCalls()).count
    let answer = try await ClaudeClient.review(images: [jpeg], wholeDocument: false, answer: .both, apiKey: "good",
                                              endpoint: claudeURL, waits: [0.05])
    var asked = await calls(since: start)
    check(asked.count == 1 && asked[0].format == nil && asked[0].system?.contains("penpdf-korrektur") == true && asked[0].images == 1,
          "the request of the correction mode")
    check(answer.feedback == "Aufgabe 2: Vorzeichenfehler in Zeile 3." && answer.correction?.examples.count == 2 && answer.marks.count == 4,
          "the answer: the text, the block and the marks from it")
    start = (await claudeCalls()).count
    let checked = try await ClaudeClient.review(images: [jpeg], wholeDocument: false, answer: .both, task: task,
                                               apiKey: "good", endpoint: claudeURL, waits: [0.05])
    asked = await calls(since: start)
    check(asked.first?.text.last?.contains("Nachkontrolle") == true && checked.correction?.examples.first?.fixed == ["b2.1"],
          "the re-check through the API")

    // MARK: The clipboard path
    let code = "482913"
    let prompt = CorrectionPrompt.chat(mode: .both, images: 3, extra: "Bitte streng.", task: nil, code: code)
    check(prompt.contains("```penpdf-korrektur") && prompt.contains("Bild 0 bis Bild 2") && prompt.contains("Bitte streng.")
          && prompt.contains(#"{"code": "482913", "examples""#) && ClipboardAnswer.isOwnRequest(prompt)
          && !prompt.contains(ClipboardAnswer.marker(code)), "the chat prompt: format with the code inside the block, pictures, wishes")
    let order = ["laufendes Gespräch", "Antworte zuerst ganz normal", "Ganz am Ende deiner Antwort"].map { prompt.range(of: $0)?.lowerBound }
    check(order.allSatisfy { $0 != nil } && order[0]! < order[1]! && order[1]! < order[2]! && prompt.contains("danach schreibst du nichts mehr"),
          "a running chat: the usual answer first, the block as the very last thing")
    check(system.contains("Ganz am Ende deiner Antwort") && !system.contains("\"code\""), "the API: the same order, no code")
    check(prompt.contains("Teilaufgaben (a), (b), (c)") && prompt.contains("\"Aufgabe 5a\"") && prompt.contains("Einzeiler")
          && prompt.contains("\"title\": \"Aufgabe 3b\"") && prompt.contains("\"sections\""),
          "sub-tasks are examples of their own, one-liners the sections of one")
    // A Gemini-shaped answer: prose, a ```json block with the code inside, the code line outside.
    let gemini = """
    Gut gemacht bei (a)! Bei (b) fehlt noch die Begründung mit dem Quotientenkriterium.

    ```json
    {
      "code": "652792",
      "examples": [{"id": "b1", "title": "Aufgabe 5a", "box": [0, 0, 1000, 400], "correct": true, "ok": [[100, 100, 400, 40]]},
                   {"id": "b2", "title": "Aufgabe 5b", "box": [0, 420, 1000, 400], "correct": false,
                    "findings": [{"box": [100, 500, 400, 40], "kind": "error", "headline": "Kein QK", "text": "Es fehlt."}]}]
    }
    ```

    PenPDF-Code: 652792
    """
    let waitingGemini = ["review": ClipboardAnswer.Waiting(code: "652792", since: Date())]
    let geminiTaken = try? ClaudeClient.result(ofText: gemini, model: "Chat")
    check(ClipboardAnswer.verdict(gemini, waiting: waitingGemini) == .answer("review") && geminiTaken?.correction?.examples.count == 2
          && geminiTaken?.correction?.code == "652792" && geminiTaken?.feedback.hasPrefix("Gut gemacht") == true
          && geminiTaken?.feedback.contains("652792") == false, "a Gemini answer: recognised, the ```json block read, the code in it")
    let blockOnly = #"{"code": 652792, "examples": [{"id": "b1", "title": "Aufgabe 5a", "box": [0, 0, 1000, 400], "correct": true}]}"#
    check(ClipboardAnswer.verdict(blockOnly, waiting: waitingGemini) == .answer("review")
          && CorrectionAnswer.parse(blockOnly).draft?.code == "652792", "only the block copied: the code inside is enough")
    check(ClipboardAnswer.verdict(blockOnly.replacingOccurrences(of: "652792", with: "111111"), waiting: waitingGemini) == .noCode
          && CorrectionChatRequest.offersPaste(.noCode, waiting: waitingGemini), "another code: not taken, but offered (\"Trotzdem einsetzen\")")
    check(!CorrectionChatRequest.offersPaste(.ownRequest, waiting: waitingGemini) && !CorrectionChatRequest.offersPaste(.noCode, waiting: [:]),
          "the request itself, or nothing awaited: no offer")
    // The request survives the app being closed: kept beside the expectation.
    let stored = CorrectionChatRequest(doc: "D1", code: "652792", recheck: ["b2"], areas: [CGRect(x: 1, y: 2, width: 3, height: 4)], document: false)
    let defaults = UserDefaults(suiteName: "correction-request-\(UUID().uuidString)")!
    stored.save(in: defaults)
    check(CorrectionChatRequest.load(in: defaults) == stored, "the waiting request is stored, not kept in the view")
    CorrectionChatRequest.clear(in: defaults)
    check(CorrectionChatRequest.load(in: defaults) == nil, "and gone once the answer is taken")

    // Only what concerns the pictures goes along (no history of other examples or pages).
    let context = CorrectionPrompt.context(set, pictured: [set.example("b2")!.region])
    check(context.contains(set.example("b2")!.allFindings.first!.headline) && !context.contains(set.example("b1")!.title + ":"),
          "earlier findings of the pictured example only")
    check(CorrectionPrompt.context(set, pictured: ["elsewhere"]).isEmpty && CorrectionPrompt.context(nil, pictured: ["x"]).isEmpty,
          "an unrelated earlier round: nothing")
    let contextBody = ClaudeClient.body(images: [jpeg], context: CorrectionPrompt.context(set, pictured: ["elsewhere"]), wholeDocument: false,
                                        fallbacks: false, answer: .both)
    let contextTexts = (((contextBody["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }
    check(!contextTexts.joined().contains("Frühere") && !contextTexts.joined().contains(set.example("b2")!.allFindings.first!.text),
          "the request body carries no unrelated earlier round")
    let recheckPrompt = CorrectionPrompt.chat(mode: .both, images: 1, extra: "", task: task, code: code)
    check(recheckPrompt.contains("Nachkontrolle") && recheckPrompt.contains("Das angehängte Bild ist Bild 0."), "the re-check by copy and paste")
    let pasted = realistic.replacingOccurrences(of: "123456", with: code)
    ClipboardAnswer.expect(CorrectionPrompt.clipboardKind, code: code)
    check(ClipboardAnswer.kind(answeredBy: pasted) == "review" && ClipboardAnswer.matches(pasted, code: code)
          && !ClipboardAnswer.matches(realistic, code: code), "an answer with the code is recognised, one without not")
    let taken = try? ClaudeClient.result(ofText: pasted, model: "Claude-Chat")
    check(taken?.correction?.examples.count == 2 && taken?.feedback.contains(code) == false, "the pasted answer: block read, code line gone")
    ClipboardAnswer.clear(CorrectionPrompt.clipboardKind)
    check(ClipboardAnswer.pending(CorrectionPrompt.clipboardKind) == nil, "nothing waited for after taking it")
}

// MARK: "Frühere KI-Antworten in Chat-Anfragen mitschicken"

/// The re-check task and the context exactly as they were before the switch (1.1.0): the switch on must not change a byte.
private func oldRecheckTask(_ examples: [CorrectionExample]) -> String {
    var text = """
    Das ist eine Nachkontrolle: Die Person hat die Beispiele nach deiner letzten Korrektur verbessert. Jedes \
    Bild zeigt ein Beispiel:
    """
    for (index, example) in examples.enumerated() {
        text += "\n\nBild \(index): \(example.title) (id \(example.id)). Damals gefunden:"
        for finding in example.allFindings where finding.status != .fixed {
            text += "\n- \(finding.id) [\(finding.isError ? "Fehler" : "Hinweis")] \(finding.headline): \(finding.text)"
        }
    }
    text += """


    Prüfe, ob die damaligen Befunde jetzt richtig sind und ob neue Fehler dazugekommen sind. Gib im Block jedes \
    Beispiel mit seiner id zurück (box und image beziehen sich auf die Bilder dieser Nachkontrolle). Ein \
    Befund, der jetzt richtig ist, kommt mit seiner id in die Liste "fixed" des Beispiels, z. B. "fixed": ["b1.2"]. \
    Ein Befund, der noch falsch ist, steht in findings mit "of": seiner id. Neue Fehler stehen in findings ohne "of". \
    correct ist true, wenn im Beispiel jetzt alles stimmt.
    """
    return text
}

private func oldContext(_ set: CorrectionSet, pictured: Set<String>) -> String {
    var lines: [String] = []
    for example in set.examples where pictured.contains(example.region) {
        for finding in example.allFindings where lines.count < 12 {
            let state: String
            switch finding.status {
            case .open: state = "offen"
            case .improved: state = "verbessert, noch nicht geprüft"
            case .fixed: state = "behoben"
            }
            let text = finding.text.count > 200 ? String(finding.text.prefix(199)) + "…" : finding.text
            lines.append("- \(example.title): \(finding.headline) (\(finding.isError ? "Fehler" : "Hinweis"), \(state)): \(text)")
        }
    }
    return lines.isEmpty ? "" : "Frühere Befunde zu dem, was die Bilder zeigen:\n" + lines.joined(separator: "\n")
}

@MainActor
func phaseChatHistory() async throws {
    let draft = CorrectionAnswer.parse(realistic).draft!
    var set = CorrectionBuilder.build(draft, locate: identity, newID: counter()).set
    // Longer explanations, as a real answer has them.
    set.updateFinding("b2.1") { $0.text = String(repeating: "Die Kraft F₂ zeigt nach unten, daher ist das Vorzeichen negativ. ", count: 6) }
    set.updateFinding("b2.2") { $0.text = String(repeating: "Bei der Kraft fehlt die Einheit Newton am Ende der Zeile. ", count: 4) }
    let example = set.example("b2")!
    let texts = example.allFindings.map(\.text)

    // "Chat-Anfragen": complete unless chosen otherwise; the old switch of the 1.1.1 test builds migrates.
    check(ChatRequestStyle.current() == .full, "complete by default")
    let defaults = UserDefaults(suiteName: "chat-history-\(UUID().uuidString)")!
    defaults.set(false, forKey: ChatRequestStyle.legacyKey)
    check(ChatRequestStyle.current(defaults) == .noHistory, "the old switch off: without earlier answers")
    defaults.set(true, forKey: ChatRequestStyle.legacyKey)
    check(ChatRequestStyle.current(defaults) == .full, "the old switch on: complete")
    defaults.set("short", forKey: ChatRequestStyle.key)
    check(ChatRequestStyle.current(defaults) == .short, "the choice wins over the old switch")
    defaults.set("egal", forKey: ChatRequestStyle.key)
    defaults.removeObject(forKey: ChatRequestStyle.legacyKey)
    check(ChatRequestStyle.current(defaults) == .full, "an unknown value: complete")
    var values = ConfigValues()
    check(values.chatRequests == .full && ConfigLogic.values(from: [:]).chatRequests == .full, "the defaults: complete")
    for style in ChatRequestStyle.allCases {
        values.chatRequests = style
        let raw = ConfigLogic.compose(raw: [:], values: values, updatedAt: Date(), appVersion: "test")
        let settings = raw["settings"] as? [String: Any]
        check(settings?["chat_requests"] as? String == style.rawValue && settings?["chat_sends_history"] as? Bool == (style == .full)
              && ConfigLogic.values(from: raw).chatRequests == style, "\(style): written as settings.chat_requests and the old switch beside it, read back")
    }
    check(ConfigLogic.values(from: ["settings": ["chat_sends_history": false]]).chatRequests == .noHistory,
          "a file of a 1.1.1 test build, switch off: without earlier answers")
    check(ConfigLogic.values(from: ["settings": ["chat_requests": "short", "chat_sends_history": true]]).chatRequests == .full,
          "the old build switched it on again (the choice left as it was): complete")
    check(ConfigLogic.values(from: ["settings": ["chat_requests": "full", "chat_sends_history": false]]).chatRequests == .noHistory,
          "the old build switched it off: without earlier answers")
    check(ConfigLogic.values(from: ["settings": ["chat_requests": "short", "chat_sends_history": false]]).chatRequests == .short,
          "short and the old switch off agree")
    values.chatRequests = .short
    check(ConfigLogic.values(from: [:], over: values).chatRequests == .short, "a file without the keys leaves this iPad's choice")

    // On: byte for byte as before.
    let code = "731905"
    let fullTask = CorrectionPrompt.recheckTask([example])
    check(fullTask == oldRecheckTask([example]), "on: the re-check task unchanged")
    let pictured: Set<String> = [example.region, set.example("b1")!.region]
    check(CorrectionPrompt.context(set, pictured: pictured) == oldContext(set, pictured: pictured), "on: the earlier findings unchanged")
    check(texts.allSatisfy(fullTask.contains), "on: the earlier texts go along")

    // Off: no earlier text, the ids it needs and one sentence instead.
    let briefTask = CorrectionPrompt.recheckTask([example], brief: true)
    check(!texts.contains(where: briefTask.contains) && !example.allFindings.contains { briefTask.contains($0.headline) },
          "off: no earlier feedback text, no headline")
    check(briefTask.contains("Bild 0: Beispiel 2 (id b2). Zu prüfen: b2.1, b2.2.") && briefTask.contains("weiter oben in diesem Chat")
          && briefTask.contains(#""fixed": ["b1.2"]"#) && briefTask.contains(#""of": seiner id"#),
          "off: example id, finding ids, the pointer to the chat and the answer's rules stay")
    let briefContext = CorrectionPrompt.context(set, pictured: pictured, brief: true)
    check(briefContext == "Frühere Befunde gibt es zu: Beispiel 2. \(CorrectionPrompt.historyAbove)", "off: the context names the examples only (\(briefContext))")
    check(CorrectionPrompt.context(set, pictured: ["elsewhere"], brief: true).isEmpty && CorrectionPrompt.context(nil, pictured: ["x"], brief: true).isEmpty,
          "off: nothing earlier, nothing said")
    let fullPrompt = CorrectionPrompt.chat(mode: .both, images: 1, extra: "", task: fullTask, code: code)
    let briefPrompt = CorrectionPrompt.chat(mode: .both, images: 1, extra: "", task: briefTask, code: code)
    check(!texts.contains(where: briefPrompt.contains) && briefPrompt.contains(#"{"code": "\#(code)", "examples""#)
          && ClipboardAnswer.isOwnRequest(briefPrompt), "off: the whole copied request has no earlier text, but the format and the code")
    let shortPrompt = CorrectionPrompt.chat(mode: .both, images: 1, extra: "", task: briefTask, code: code, short: true)
    print("  re-check request: complete \(fullPrompt.count) characters, without earlier answers \(briefPrompt.count), short \(shortPrompt.count) (task \(fullTask.count) → \(briefTask.count))")
    check(fullPrompt == oldChat(task: fullTask, code: code), "\"Vollständig\": the whole copied request as in 1.1.0")

    // The answer to the brief request reads and merges as before.
    let answer = """
    Zeile 3 stimmt jetzt, die Einheit fehlt noch.

    ```penpdf-korrektur
    {"code": "\(code)", "examples": [{"id": "b2", "title": "Beispiel 2", "image": 0, "box": {"left": 50, "top": 400, "right": 950, "bottom": 900},
      "correct": false, "fixed": ["b2.1"],
      "findings": [{"of": "b2.2", "box": {"left": 100, "top": 700, "right": 400, "bottom": 740}, "kind": "hint", "headline": "Einheit", "text": "Noch ohne N."}]}]}
    ```
    """
    ClipboardAnswer.expect(CorrectionPrompt.clipboardKind, code: code, in: defaults)
    check(ClipboardAnswer.kind(answeredBy: answer, in: defaults) == "review", "the answer to the brief request is recognised by its code")
    let result = try ClaudeClient.result(ofText: answer, model: "Claude-Chat")
    check(result.correction?.code == code, "its block is read")
    let merged = CorrectionFlow.merge(set, recheck: result.correction!, sent: ["b2"], locate: identity, newID: counter()).set
    let after = merged.example("b2")!
    check(after.allFindings.first { $0.id == "b2.1" }?.status == .fixed && after.allFindings.first { $0.id == "b2.2" }?.text == "Noch ohne N."
          && after.allFindings.count == 2, "merged into the round: b2.1 fixed, b2.2 still open with the new text")
    ClipboardAnswer.clear(CorrectionPrompt.clipboardKind, in: defaults)

    // MARK: "Kurz": follow-ups without the format, the first request complete
    let memory = UserDefaults(suiteName: "chat-format-\(UUID().uuidString)")!
    let doc = "DOC-1"
    func request(_ plan: ChatFormatMemory.Plan, code: String) -> CorrectionChatRequest {
        CorrectionChatRequest(doc: doc, code: code, recheck: ["b2"], areas: [.zero], document: false,
                              formatHash: plan.formatHash, short: plan.short ? true : nil)
    }
    let first = ChatFormatMemory.plan(doc: doc, mode: .both, style: .short, defaults: memory)
    check(!first.short && first.brief && first.formatHash == CorrectionPrompt.formatHash(.both),
          "the first request of a document is complete, even with \"Kurz\" (without the earlier answers)")
    check(!ChatFormatMemory.plan(doc: doc, mode: .both, style: .full, defaults: memory).brief, "\"Vollständig\": with the earlier answers")
    ChatFormatMemory.answered(request(first, code: "100001"), block: true, defaults: memory)
    let second = ChatFormatMemory.plan(doc: doc, mode: .both, style: .short, defaults: memory)
    check(second.short && second.formatHash == nil, "after a readable answer to it: the follow-up is short")
    check(!ChatFormatMemory.plan(doc: "DOC-2", mode: .both, style: .short, defaults: memory).short, "another document: complete")
    check(!ChatFormatMemory.plan(doc: doc, mode: .mode, style: .short, defaults: memory).short, "another answer mode: complete")
    check(!ChatFormatMemory.plan(doc: doc, mode: .text, style: .short, defaults: memory).short
          && ChatFormatMemory.plan(doc: doc, mode: .text, style: .short, defaults: memory).formatHash == nil, "\"Nur Text\": never short")
    check(!ChatFormatMemory.plan(doc: doc, mode: .both, style: .noHistory, defaults: memory).short
          && !ChatFormatMemory.plan(doc: doc, mode: .both, style: .short, complete: true, defaults: memory).short,
          "only \"Kurz\" shortens; \"Vollständige Anfrage kopieren\" never")
    check(!ChatFormatMemory.plan(doc: doc, mode: .both, style: .short, complete: true, defaults: memory).brief,
          "\"Vollständige Anfrage kopieren\": with the earlier answers, too")

    // The short request: task, numbering, ids, code and the format's reminder; no rules, no example of the block.
    let short = CorrectionPrompt.chat(mode: .both, images: 1, extra: "Bitte streng.", task: briefTask, code: code, short: second.short)
    let reminder = CorrectionPrompt.formatReminder(code: code)
    check(short.contains("Das angehängte Bild ist Bild 0.") && short.contains("Zu prüfen: b2.1, b2.2.") && short.contains("Bitte streng.")
          && short.contains("```penpdf-korrektur") && short.contains(#"{"code": "\#(code)", "examples""#) && short.contains("\"fixed\"")
          && short.contains("ersten Anfrage weiter oben") && ClipboardAnswer.isOwnRequest(short),
          "short: task, picture, ids, wishes, fence, skeleton with the code, the pointer to the first request, the request's mark")
    check(!short.contains("Was die Felder in der App bewirken") && !short.contains("Skizzen:") && !short.contains("\\frac")
          && !short.contains("\"Aufgabe 3a\"") && !texts.contains(where: short.contains), "short: no rules, no example, no earlier text")
    check(reminder.count < 450, "the reminder is short (\(reminder.count) characters)")
    let shortMode = CorrectionPrompt.chat(mode: .mode, images: 2, extra: "", task: nil, code: code, short: true)
    check(shortMode.contains(CorrectionPrompt.proseShort) && shortMode.contains("Bild 0 bis Bild 1"), "short, \"Nur Korrekturmodus\": one sentence, two pictures")
    check(CorrectionPrompt.chat(mode: .text, images: 1, extra: "", task: nil, code: code, short: true)
          == CorrectionPrompt.chat(mode: .text, images: 1, extra: "", task: nil, code: code), "\"Nur Text\" is never short")
    // Its answer reads and merges like any other.
    ClipboardAnswer.expect(CorrectionPrompt.clipboardKind, code: code, in: memory)
    check(ClipboardAnswer.kind(answeredBy: answer, in: memory) == "review" && ClipboardAnswer.verdict(short, waiting: ClipboardAnswer.all(in: memory)) == .ownRequest,
          "the answer to the short request is recognised, the request itself never")
    ClipboardAnswer.clear(CorrectionPrompt.clipboardKind, in: memory)
    let shortRequest = request(second, code: code)
    check(!ChatFormatMemory.answered(shortRequest, block: true, defaults: memory)
          && ChatFormatMemory.plan(doc: doc, mode: .both, style: .short, defaults: memory).short, "a readable answer to a short one: still short")

    // An answer that could not be read: the complete request offered, complete again until the next readable answer.
    let broken = try? ClaudeClient.result(ofText: "Zeile 3 stimmt jetzt.\n\n```penpdf-korrektur\n{\"code\": \"\(code)\", \"examples\": [{\"id\": ", model: "Chat")
    check(broken?.correction == nil, "a cut-off block is not read")
    check(ChatFormatMemory.answered(shortRequest, block: false, defaults: memory), "after a short request: the complete one is offered")
    let fallback = ChatFormatMemory.plan(doc: doc, mode: .both, style: .short, defaults: memory)
    check(!fallback.short && fallback.formatHash != nil, "the document asks completely again")
    check(!ChatFormatMemory.answered(request(fallback, code: "100002"), block: false, defaults: memory)
          && !ChatFormatMemory.plan(doc: doc, mode: .both, style: .short, defaults: memory).short,
          "a complete request's unreadable answer: nothing offered, still complete")
    ChatFormatMemory.answered(request(fallback, code: "100003"), block: true, defaults: memory)
    check(ChatFormatMemory.plan(doc: doc, mode: .both, style: .short, defaults: memory).short, "the next readable answer: short again")
    let textRequest = CorrectionChatRequest(doc: doc, code: "100004", recheck: nil, areas: [.zero], document: false)
    check(!ChatFormatMemory.answered(textRequest, block: false, defaults: memory)
          && ChatFormatMemory.plan(doc: doc, mode: .both, style: .short, defaults: memory).short, "a \"Nur Text\" answer changes nothing")

    // A changed format (an update of the app): complete once.
    var known = memory.dictionary(forKey: ChatFormatMemory.key) as? [String: String] ?? [:]
    known[doc] = "both-" + String(repeating: "0", count: 32)
    memory.set(known, forKey: ChatFormatMemory.key)
    check(!ChatFormatMemory.plan(doc: doc, mode: .both, style: .short, defaults: memory).short, "another format than the chat got: complete")
    check(CorrectionPrompt.formatHash(.both) != CorrectionPrompt.formatHash(.mode) && CorrectionPrompt.formatHash(.both) == CorrectionPrompt.formatHash(.both),
          "the format's hash: per answer mode, stable")
    ChatFormatMemory.forget(doc: doc, defaults: memory)
    check(ChatFormatMemory.known(doc: doc, defaults: memory) == nil, "starting over forgets it")
    // The request keeps the flags across a restart of the app.
    let stored = request(second, code: "100005")
    stored.save(in: memory)
    check(CorrectionChatRequest.load(in: memory) == stored && CorrectionChatRequest.load(in: memory)?.short == true, "the waiting request keeps \"short\"")
    let older = #"{"doc": "D", "code": "1", "areas": [], "document": false}"#
    check((try? JSONDecoder().decode(CorrectionChatRequest.self, from: Data(older.utf8)))?.formatHash == nil, "a request from before reads")
}

/// The copied re-check request of 1.1.0 ("Text und Korrekturmodus", one picture, no wishes).
private func oldChat(task: String, code: String) -> String {
    CorrectionPrompt.conversation + "\n\n" + CorrectionPrompt.system(.both, code: code) + "\n\n"
        + "Das angehängte Bild ist Bild 0." + " " + task + "\n\n\(ClipboardAnswer.requestMarker) \(code)"
}

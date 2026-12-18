import Foundation

//  Putting a chat's answer in ("correction-paste"): the chat's block names a frame's edges (left, top, right, bottom)
//  and lands where the API's [x, y, w, h] does, the API's prompt keeps its arrays, the scale and number drawn on a
//  chat's picture, and a new answer put in while the mode is open starts at its first card (not on the end card).

private let a4 = CGSize(width: 595, height: 842)

@MainActor
func phaseCorrectionPaste() async throws {
    // MARK: Boxes by their edges
    let edges = CorrectionAnswer.box(["left": 100, "top": 300, "right": 700, "bottom": 340], image: 0)
    check(edges == CorrectionBox(image: 0, x: 100, y: 300, width: 600, height: 40), "edges by name: the same box as [100, 300, 600, 40]: \(String(describing: edges))")
    check(CorrectionAnswer.box(["x1": 100, "y1": 300, "x2": 700, "y2": 340, "image": 2], image: 0)
          == CorrectionBox(image: 2, x: 100, y: 300, width: 600, height: 40), "x1/y1/x2/y2 too, with its own image")
    check(CorrectionAnswer.box(["left": 700, "top": 340, "right": 100, "bottom": 300], image: 0)
          == CorrectionBox(image: 0, x: 100, y: 300, width: 600, height: 40), "edges given the wrong way round: still that box")
    check(CorrectionAnswer.box(["x": 100, "y": 300, "width": 600, "height": 40], image: 0)
          == CorrectionBox(image: 0, x: 100, y: 300, width: 600, height: 40), "x/y/width/height as before")
    check(CorrectionAnswer.box([100, 300, 600, 40], image: 0) == CorrectionBox(image: 0, x: 100, y: 300, width: 600, height: 40),
          "the API's arrays as before")

    // MARK: The chat's template reads back as the API's
    let chatBlock = CorrectionPrompt.block(code: "123456")
    let apiBlock = CorrectionPrompt.block()
    check(chatBlock.contains(#""left": 80, "top": 120, "right": 920, "bottom": 420"#) && !chatBlock.contains("[80, 120, 840, 300]"),
          "the chat's template names the edges")
    check(apiBlock.contains("[80, 120, 840, 300]") && !apiBlock.contains(#""left""#) && apiBlock == CorrectionPrompt.format,
          "the API's template keeps its arrays")
    check(chatBlock.contains("oben links") && chatBlock.contains("Skala"), "the chat is told of the number and the scale on the pictures")
    func template(_ text: String) -> CorrectionDraft? {
        guard let start = text.range(of: "{\"") ?? text.range(of: "{"), let end = text.range(of: "Was die Felder") else { return nil }
        return CorrectionAnswer.draft(fromJSON: String(text[start.lowerBound..<end.lowerBound]))
    }
    let fromChat = template(chatBlock), fromAPI = template(apiBlock)
    func boxes(_ draft: CorrectionDraft?) -> [CorrectionBox] {
        (draft?.examples ?? []).flatMap { example in
            [example.box].compactMap { $0 } + example.findings.compactMap(\.box) + example.sections.compactMap(\.box) + example.ok
        }
    }
    check(fromChat?.code == "123456" && fromChat?.examples.count == 3, "the chat's template is a readable block")
    check(!boxes(fromChat).isEmpty && boxes(fromChat) == boxes(fromAPI), "… whose frames are exactly the API template's: \(boxes(fromChat).count)")

    // A chat answer in that form lands on the sheet where the API's does.
    let layout = ReaderLayout(sheets: [ReaderSheet(id: "A", kind: .blank(size: a4, fill: .white))])
    let geometry = ReaderGeometry(layout: layout, pageSize: { _ in a4 })
    let frame = geometry.frames[0].frame
    let capture = ReaderReviewCapture(documentPath: "/doc", shown: frame, regions: [
        ReaderReviewCapture.Region(layout: layout, geometry: geometry, index: 0, covered: CGRect(origin: .zero, size: frame.size)),
    ])
    let images = [ReviewImage(index: 0, sheetIndex: 0, jpeg: Data(), pixelSize: CGSize(width: 1000, height: 1414), capture: capture)]
    let locate: CorrectionBuilder.Locate = { box in
        let mark = ReviewMark(image: box.image, x: box.x, y: box.y, width: box.width, height: box.height, kind: "ok", text: "")
        return ReaderReviewConverter.convert([mark], images: images, documentPath: "/doc", layout: layout, geometry: geometry).marks.first
            .map { ($0.sheetID, $0.rect) }
    }
    let chat = try ClaudeClient.result(ofText: """
    Gut gemacht, ein Vorzeichen fehlt.
    ```penpdf-korrektur
    {"code": "123456", "examples": [{"id": "b1", "title": "Aufgabe 1", "image": 0, "box": {"left": 50, "top": 100, "right": 950, "bottom": 500},
      "correct": false, "findings": [{"box": {"left": 100, "top": 300, "right": 500, "bottom": 340}, "kind": "error", "headline": "Vorzeichen", "text": "…"}],
      "ok": [{"left": 100, "top": 150, "right": 500, "bottom": 180}]}]}
    ```
    PenPDF-Code: 123456
    """, model: "Chat")
    let api = try ClaudeClient.result(ofText: """
    Gut gemacht, ein Vorzeichen fehlt.
    ```penpdf-korrektur
    {"examples": [{"id": "b1", "title": "Aufgabe 1", "image": 0, "box": [50, 100, 900, 400], "correct": false,
      "findings": [{"box": [100, 300, 400, 40], "kind": "error", "headline": "Vorzeichen", "text": "…"}], "ok": [[100, 150, 400, 30]]}]}
    ```
    """, model: "API")
    var counter = 0
    let fromChatSet = CorrectionBuilder.build(chat.correction!, locate: locate, newID: { counter += 1; return "r\(counter)" })
    counter = 0
    let fromAPISet = CorrectionBuilder.build(api.correction!, locate: locate, newID: { counter += 1; return "r\(counter)" })
    check(fromChatSet.regions.count == 3 && fromChatSet.regions == fromAPISet.regions,
          "the chat's frames lie on the sheet exactly where the API's do")
    check(chat.marks.count == 2 && chat.marks.map(\.x) == api.marks.map(\.x) && chat.marks.map(\.width) == api.marks.map(\.width),
          "… and so do the marks drawn from them")

    // MARK: The chat's picture: scale and number
    let ticks = CorrectionChatPicture.ticks(length: 2000)
    check(ticks.count == 11 && ticks.first?.position == 0 && ticks.last?.position == 2000 && ticks[3].value == 300 && ticks[3].position == 600,
          "a tick every 100 of the 0…1000 coordinates")
    check(ticks.filter(\.labelled).map(\.value) == [100, 200, 300, 400, 500, 600, 700, 800, 900], "numbers between the corners")
    check(CorrectionChatPicture.ticks(length: 0).isEmpty && CorrectionChatPicture.ticks(length: .nan).isEmpty, "no picture, no scale")
    check(CorrectionChatPicture.label(0) == "Bild 0" && CorrectionPrompt.chat(mode: .both, images: 2, extra: "", task: nil, code: "123456")
            .contains("jedes trägt seine Nummer oben links"), "the pictures' numbers as the prompt names them")

    // MARK: An answer put in while the mode is open
    func set(_ regions: [String]) -> CorrectionSet {
        CorrectionSet(examples: regions.enumerated().map { index, region in
            CorrectionExample(id: "b\(index + 1)", title: "Aufgabe \(index + 1)", region: region, summary: "",
                              findings: [CorrectionFinding(id: "b\(index + 1).1", region: nil, kind: "error", headline: "F", text: "t", steps: [])],
                              sections: [], ok: [])
        })
    }
    let old = set(["old1", "old2"])
    var walk = CorrectionWalk(set: old, available: ["old1", "old2"])
    walk.next()
    check(walk.card != .end, "the old round: on a task")
    let fresh = set(["new1", "new2"])
    var stale = walk
    stale.reload(fresh, available: ["old1", "old2"])
    check(stale.card == .end, "kept, the old regions hide every new task (what happened): the end card")
    walk.reload(fresh, available: ["new1", "new2"])
    check(walk.card == .intro(example: "b1") && walk.focus?.example == "new1", "with the regions now: the new round's first task, focused on it")
    walk.setAvailable(["new1", "new2"])
    check(walk.card == .intro(example: "b1"), "… and it stays there when the reader reports the same regions")
    var unknown = CorrectionWalk(set: old, available: ["old1", "old2"])
    unknown.reload(fresh, available: nil)
    unknown.setAvailable(["new1", "new2"])
    check(unknown.card == .intro(example: "b1"), "regions not known yet: every task counts until the reader tells")
}

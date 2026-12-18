import Foundation

//  The copy-and-paste path of the correction mode and its round trip ("correction-chat"): an answer kept only for its
//  own request (document and code), a re-check's answer only for the round it was asked for, pictures anchored to their
//  sheets (made again only while those are there), an answer whose block could not be read kept with its round and
//  read again once per version, re-check boxes pinned with the tolerant block parser and sketches, and where a sketch
//  laid on the sheet goes (CorrectionSketchPlacement).

private let a4 = CGSize(width: 595, height: 842)

@MainActor
func phaseCorrectionChat() async throws {
    let defaults = UserDefaults(suiteName: "correction-chat-test")!
    defaults.removePersistentDomain(forName: "correction-chat-test")

    // MARK: A kept answer belongs to one request
    let roundA = UUID(), roundB = UUID()
    let first = CorrectionChatRequest(doc: "D1", code: "111111", recheck: nil, areas: [CGRect(x: 0, y: 0, width: 10, height: 10)],
                                      document: false, name: "Übung 3", round: roundA)
    first.save(in: defaults)
    first.keep(answer: "Antwort 1", in: defaults)
    check(first.keptAnswer(in: defaults) == "Antwort 1", "the answer kept for the request is found for it")
    var otherDoc = first
    otherDoc.doc = "D2"
    var otherCode = first
    otherCode.code = "222222"
    check(otherDoc.keptAnswer(in: defaults) == nil && otherCode.keptAnswer(in: defaults) == nil,
          "… never for another document or another code")
    let second = CorrectionChatRequest(doc: "D2", code: "333333", recheck: nil, areas: [], document: true)
    second.save(in: defaults)
    check(first.keptAnswer(in: defaults) == nil && second.keptAnswer(in: defaults) == nil,
          "a new request drops the answer kept for the old one")
    second.keep(answer: "Antwort 2", in: defaults)
    CorrectionChatRequest.dropKeptAnswer(in: defaults)
    check(second.keptAnswer(in: defaults) == nil && CorrectionChatRequest.load(in: defaults) == second,
          "tried once: the kept answer goes, the request stays (\"Antwort einsetzen\")")
    defaults.set("eine alte Antwort", forKey: "correctionChatAnswer")
    check(second.keptAnswer(in: defaults) == nil, "an answer kept by the old version (a bare text) is not taken for any request")
    let old = #"{"doc": "D1", "code": "444444", "recheck": ["b1"], "areas": [[[0, 0], [10, 10]]], "document": false}"#
    let decodedOld = try? JSONDecoder().decode(CorrectionChatRequest.self, from: Data(old.utf8))
    check(decodedOld?.code == "444444" && decodedOld?.round == nil && decodedOld?.anchors == nil && decodedOld?.pictureCount == 1,
          "a request stored by the old version still reads (no round, no anchors)")

    // MARK: A re-check's answer belongs to its round
    var recheck = first
    recheck.recheck = ["b1", "b2"]
    check(recheck.fits(activeRound: roundA) && !recheck.fits(activeRound: roundB) && !recheck.fits(activeRound: nil),
          "a re-check fits only the round it was asked for")
    check(first.fits(activeRound: roundB) && decodedOld?.fits(activeRound: roundB) == true,
          "a new review fits any round; an old request without its round is taken as before")

    // MARK: Pictures anchored to their sheets
    var layout = ReaderLayout(sheets: [ReaderSheet(id: "A", kind: .blank(size: a4, fill: .white)),
                                       ReaderSheet(id: "B", kind: .blank(size: a4, fill: .white))])
    var geometry = ReaderGeometry(layout: layout, pageSize: { _ in a4 })
    func capture(_ shown: CGRect) -> ReaderReviewCapture {
        let indices = geometry.frames.indices.filter { geometry.frames[$0].frame.intersects(shown) }
        return ReaderReviewCapture(documentPath: "/doc", shown: shown, regions: indices.map { index in
            let frame = geometry.frames[index].frame
            let covered = frame.intersection(shown).offsetBy(dx: -frame.minX, dy: -frame.minY)
            return ReaderReviewCapture.Region(layout: layout, geometry: geometry, index: index, covered: covered)
        })
    }
    let frameB = geometry.frames[1].frame
    let onB = CGRect(x: frameB.minX + 50, y: frameB.minY + 300, width: 600, height: 200)
    let across = CGRect(x: 0, y: geometry.frames[0].frame.maxY - 100, width: frameB.width, height: 300)
    let anchors = [capture(onB), capture(across)].compactMap { CorrectionPictureAnchor(capture: $0) }
    check(anchors.count == 2 && anchors[0].sheet == "B" && anchors[0].sheets == ["B"] && anchors[1].sheets == ["A", "B"],
          "anchors: the first sheet in the picture, and all it shows")
    func near(_ a: [CGRect]?, _ b: [CGRect]) -> Bool {
        guard let a, a.count == b.count else { return false }
        return zip(a, b).allSatisfy { abs($0.minX - $1.minX) < 0.01 && abs($0.minY - $1.minY) < 0.01
            && abs($0.width - $1.width) < 0.01 && abs($0.height - $1.height) < 0.01 }
    }
    func frames(_ id: String) -> CGRect? {
        layout.sheets.firstIndex { $0.id == id }.map { geometry.frames[$0].frame }
    }
    check(near(CorrectionPictureAnchor.areas(anchors, frame: frames), [onB, across]), "the same layout: the same areas")
    // A sheet inserted before them: the areas move with their sheets.
    layout.sheets.insert(ReaderSheet(id: "N", kind: .blank(size: a4, fill: .white)), at: 0)
    geometry = ReaderGeometry(layout: layout, pageSize: { _ in a4 })
    let moved = CorrectionPictureAnchor.areas(anchors, frame: frames)
    let shift = geometry.frames[2].frame.minY - frameB.minY
    check(shift > 0 && near(moved, [onB.offsetBy(dx: 0, dy: shift), across.offsetBy(dx: 0, dy: shift)]),
          "a sheet inserted before: the pictures are made where their sheets are now, not at the old coordinates")
    layout.sheets.removeAll { $0.id == "A" }
    geometry = ReaderGeometry(layout: layout, pageSize: { _ in a4 })
    check(CorrectionPictureAnchor.areas(anchors, frame: frames) == nil,
          "a sheet of a picture gone: no pictures at all (the count would not match, nothing lands elsewhere)")
    check(CorrectionPictureAnchor(capture: ReaderReviewCapture(documentPath: "/doc", shown: onB, regions: [])) == nil,
          "a picture of no sheet has no anchor")

    // MARK: An answer whose block could not be read
    let broken = "Gut gemacht.\n\n```penpdf-korrektur\n{\"examples\": [{\"id\": \"b1\", \"title\": \"A\" \"box\": [1,2,3,4]}\n```"
    let unreadable = try ClaudeClient.result(ofText: broken, model: "Chat")
    check(unreadable.unreadableBlock && unreadable.correction == nil && unreadable.raw == broken && unreadable.feedback == "Gut gemacht.",
          "an unreadable block: only the prose is used, the whole answer is kept")
    let good = "Gut.\n\n```penpdf-korrektur\n{\"examples\": [{\"id\": \"b1\", \"title\": \"A\", \"image\": 0, \"box\": [1,2,300,400], \"correct\": true}]}\n```"
    let read = try ClaudeClient.result(ofText: good, model: "Chat")
    check(!read.unreadableBlock && read.correction != nil && read.raw == nil, "a readable block keeps no raw text")
    let plain = try ClaudeClient.result(ofText: "Nur Text, ohne Block.", model: "Chat")
    check(!plain.unreadableBlock && plain.raw == nil, "text without any block is not an unreadable block")

    func round(_ correction: Bool, unread: UnreadAnswer? = nil) -> ReviewRound {
        var r = ReviewRound(scope: "visible", feedback: "f", errors: 0, model: "m",
                            correction: correction ? CorrectionSet(examples: [], progress: CorrectionProgress()) : nil)
        r.unread = unread
        return r
    }
    var stored = recheck
    stored.code = "555555"
    let kept = UnreadAnswer(text: broken, request: first, version: "0.9.2 (1)")
    var rounds = [round(true), round(false, unread: kept)]
    check(ReviewHistory.retryIndex(rounds, version: "0.9.3 (2)") == 1, "after an update the kept answer is read once more")
    check(ReviewHistory.retryIndex(rounds, version: "0.9.2 (1)") == nil, "… not again by the version that tried")
    rounds.append(round(true))
    check(ReviewHistory.retryIndex(rounds, version: "0.9.3 (2)") == nil, "a newer correction came after it: left alone")
    var forRound = recheck
    forRound.round = rounds[0].id
    let olderRound = [round(true), round(true), round(false, unread: UnreadAnswer(text: broken, request: forRound, version: "0"))]
    check(ReviewHistory.retryIndex(olderRound, version: "1") == nil, "a re-check's answer for a round no longer active: left alone")
    var forActive = recheck
    forActive.round = olderRound[1].id
    let activeRound = [olderRound[0], olderRound[1], round(false, unread: UnreadAnswer(text: broken, request: forActive, version: "0"))]
    check(ReviewHistory.retryIndex(activeRound, version: "1") == 2, "… and read again while its round is the active one")
    var withCode = [round(true), round(false, unread: UnreadAnswer(text: broken, request: stored, version: "0")), round(false)]
    ReviewHistory.dropUnread(&withCode, code: "555555")
    check(withCode.count == 2 && withCode.allSatisfy { $0.unread == nil }, "answered readably later: the unread try of that request goes")
    ReviewHistory.dropUnread(&withCode, code: "")
    check(withCode.count == 2, "an empty code (the API path) drops nothing")
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let saved = ReviewHistory.decode(try encoder.encode(activeRound))
    check(saved.count == 3 && saved[2].unread?.text == broken && saved[2].unread?.request == forActive,
          "the unread answer and its request go into feedback.json and come back")
    let before = #"[{"id": "\#(UUID().uuidString)", "date": "2026-11-01T10:00:00Z", "scope": "visible", "feedback": "alt", "errors": 1, "model": "m"}]"#
    check(ReviewHistory.decode(Data(before.utf8)).first?.unread == nil && ReviewHistory.decode(Data(before.utf8)).count == 1,
          "feedback.json from before still reads")

    // MARK: Re-check: the tolerant parser, sketches and pinned boxes together
    let svg = "<svg viewBox='0 0 100 50'><rect x='1' y='1' width='40' height='20' stroke='black' fill='none'/></svg>"
    let answer = """
    Zwei Beispiele angeschaut.

    ```penpdf-korrektur
    {"code": "666666", "examples": [
      {"id": "b1", "image": 0, "correct": false, "summary": "s", "skizze": {"svg": "\(svg)", "text": "So"},
       "findings": [{"of": "b1.1", "box": [100, 100, 300, 50], "kind": "error", "headline": "Noch falsch", "text": "t",
                     "steps": ["eins", {"text": "zwei", "skizze": {"svg": "\(svg)"}}]}]},
      {"id": "b2", "correct": true, "fixed": ["b2.1"], "ok": [[100, 400, 600, 60]],
       "findings": [{"box": [100, 600, 300, 60], "kind": "hint", "headline": "Neu", "text": "x", "skizze": {"svg": "\(svg)"}}]}]}
    ```
    PenPDF-Code: 666666
    """
    let parsed = try ClaudeClient.result(ofText: answer, model: "Chat")
    let draft = parsed.correction
    check(draft?.examples.count == 2 && draft?.examples[0].sketch != nil && draft?.examples[0].findings.first?.stepSketches.count == 2,
          "the block with sketches reads (example and step sketches)")
    if let draft {
        let pinned = CorrectionFlow.pinned(draft, sent: ["b1", "b2"])
        check(pinned.examples[0].findings[0].box?.image == 0 && pinned.examples[1].ok[0].image == 1
              && pinned.examples[1].findings[0].box?.image == 1,
              "pinned: the second example's boxes on picture 1, although the answer gave no picture")
        check(pinned.examples[0].sketch == draft.examples[0].sketch && pinned.examples[1].findings[0].sketch == draft.examples[1].findings[0].sketch
              && pinned.examples[0].findings[0].stepSketches == draft.examples[0].findings[0].stepSketches,
              "pinning leaves the sketches as they are")
    }

    // MARK: Where a sketch laid on the sheet goes (beside its spot; the size and the screen: phaseCorrectionSketch)
    let room = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let spot = CGRect(x: 100, y: 200, width: 300, height: 60)
    let size = CGSize(width: 240, height: 160)
    func place(_ spot: CGRect?, _ ink: [CGRect]) -> CGRect {
        CorrectionSketchPlacement.place(size: size, beside: spot, clear: room, room: room, ink: ink)
    }
    let free = place(spot, [])
    check(free.minX >= spot.maxX && abs(free.minY - spot.minY) < 0.5 && free.size == size, "nothing in the way: right of the spot, level with it")
    let inkRight = [CGRect(x: 420, y: 150, width: 560, height: 400)]
    let left = place(spot, inkRight)
    check(!left.intersects(spot) && !left.intersects(inkRight[0]), "handwriting on the right: a free place elsewhere")
    let crowded = [CGRect(x: 0, y: 0, width: 1000, height: 190), CGRect(x: 0, y: 270, width: 1000, height: 530),
                   CGRect(x: 410, y: 190, width: 590, height: 80)]
    let least = place(spot, crowded)
    check(!least.intersects(spot.insetBy(dx: 2, dy: 2)) && room.contains(least),
          "ink all around: still beside the spot, inside the room, the spot itself free")
    let edge = CGRect(x: 820, y: 10, width: 170, height: 40)
    let pushed = place(edge, [])
    check(room.contains(pushed) && !pushed.intersects(edge.insetBy(dx: 2, dy: 2)), "a spot at the edge: pushed into the room, the spot still free")
    let away = place(CGRect(x: 100, y: 900, width: 50, height: 50), [])
    check(room.contains(away), "the spot off screen: a corner of the clear part")
}

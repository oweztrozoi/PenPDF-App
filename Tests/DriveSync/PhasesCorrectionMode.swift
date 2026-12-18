import Foundation

//  The correction mode across sheets ("correction-mode"): a whole-document review with a task on each of two sheets,
//  the first improved and re-checked, then on to the task on the second sheet and out of the mode — the walk, the
//  reader's lock state, what is drawn over the example and where the blur is clear (CorrectionWalk.swift); re-check
//  boxes pinned to their example's picture; regions under undo; the progress dots grouped by task.

private let a4 = CGSize(width: 595, height: 842)

@MainActor
func phaseCorrectionMode() async throws {
    let layout = ReaderLayout(sheets: [ReaderSheet(id: "A", kind: .blank(size: a4, fill: .white)),
                                       ReaderSheet(id: "B", kind: .blank(size: a4, fill: .white))])
    let geometry = ReaderGeometry(layout: layout, pageSize: { _ in a4 })
    let path = "/doc"
    func capture(_ shown: CGRect, sheets: [Int]) -> ReaderReviewCapture {
        ReaderReviewCapture(documentPath: path, shown: shown, regions: sheets.map { index in
            let frame = geometry.frames[index].frame
            let covered = frame.intersection(shown).offsetBy(dx: -frame.minX, dy: -frame.minY)
            return ReaderReviewCapture.Region(layout: layout, geometry: geometry, index: index, covered: covered)
        })
    }
    func picture(_ index: Int, _ shown: CGRect, sheet: Int) -> ReviewImage {
        ReviewImage(index: index, sheetIndex: sheet, jpeg: Data(), pixelSize: CGSize(width: 1000, height: 1000), capture: capture(shown, sheets: [sheet]))
    }
    func locate(_ images: [ReviewImage]) -> CorrectionBuilder.Locate {
        { box in
            let mark = ReviewMark(image: box.image, x: box.x, y: box.y, width: box.width, height: box.height, kind: "ok", text: "")
            return ReaderReviewConverter.convert([mark], images: images, documentPath: path, layout: layout, geometry: geometry).marks.first
                .map { ($0.sheetID, $0.rect) }
        }
    }
    var regions: [CorrectionRegion] = []
    /// Document layout rects of the regions, as the reader works them out (documentRect).
    func rects() -> [String: CGRect] {
        var result: [String: CGRect] = [:]
        for region in regions {
            guard let index = layout.sheets.firstIndex(where: { $0.id == region.sheetID }) else { continue }
            result[region.id] = region.rect.offsetBy(dx: geometry.frames[index].frame.minX, dy: geometry.frames[index].frame.minY)
        }
        return result
    }
    func sheet(of region: String?) -> String? { regions.first { $0.id == region }?.sheetID }
    func onSheet(_ rect: CGRect?, _ index: Int) -> Bool {
        guard let rect else { return false }
        return geometry.frames[index].frame.insetBy(dx: -30, dy: -30).contains(CGPoint(x: rect.midX, y: rect.midY))
    }

    // MARK: A whole-document review: a task on each sheet
    let review = CorrectionAnswer.draft(fromJSON: """
    {"examples": [
     {"id": "b1", "title": "Aufgabe 1", "image": 0, "box": [50, 50, 900, 400], "correct": false,
      "findings": [{"box": [100, 150, 400, 40], "kind": "error", "headline": "F1", "text": "a"},
                   {"box": [100, 250, 400, 40], "kind": "error", "headline": "F2", "text": "b"}],
      "ok": [[100, 100, 400, 30]]},
     {"id": "b2", "title": "Aufgabe 2", "image": 1, "box": [50, 100, 900, 500], "correct": false,
      "findings": [{"box": [100, 300, 400, 40], "kind": "error", "headline": "G1", "text": "c"}],
      "ok": [[100, 200, 400, 30]]}
    ]}
    """)!
    let pages = [picture(0, geometry.frames[0].frame, sheet: 0), picture(1, geometry.frames[1].frame, sheet: 1)]
    let built = CorrectionBuilder.build(review, locate: locate(pages))
    regions = built.regions
    var set = built.set
    check(sheet(of: set.example("b1")?.region) == "A" && sheet(of: set.example("b2")?.region) == "B"
          && set.example("b2")!.ok.allSatisfy { sheet(of: $0) == "B" }, "review: task 1 on sheet A, task 2 and its lines on sheet B")

    var walk = CorrectionWalk(set: set, available: Set(regions.map(\.id)))
    var lock = CorrectionLockState()
    check(lock.open(owner: "S1") && lock.isOpen, "the mode opens: blur on")
    check(lock.setFocus(walk.focus, animate: true) == .lock(animated: false), "first focus: locked at once")
    var report = CorrectionStageGeometry.report(focus: lock.focus, rects: rects(), zoom: 1, visibleOffset: .zero)
    check(sheet(of: lock.focus?.example) == "A" && onSheet(report.hole, 0), "task 1: the clear part on sheet A")

    // MARK: Improve task 1
    walk.correct(example: "b1", finding: nil)
    check(lock.setFocus(walk.focus, animate: true) == .lock(animated: true) && lock.freeZoom == nil, "verbessern: locked again, animated")
    check(!lock.allowsGestures(animating: true), "no pinch while the lock moves")
    lock.settle(zoom: 2.5)
    check(lock.freeZoom == 2.5 && lock.allowsGestures(animating: false), "lock reached: pinch and scroll within the task")
    check(walk.finishCorrecting() && walk.set.example("b1")!.allFindings.allSatisfy { $0.status == .improved }, "Fertig: task 1 improved")
    _ = lock.setFocus(walk.focus, animate: true)
    check(lock.freeZoom == nil && lock.focus?.cardHeight == 300, "back to the card: the zoom range of verbessern is gone")

    // To the end (the re-check is started there): no example, the page unlocked and all blurred.
    walk.go(to: walk.cards.count - 1)
    check(walk.card == .end && walk.focus == nil && lock.setFocus(walk.focus, animate: true) == .unlock && lock.focus == nil,
          "the end: unlocked")
    report = CorrectionStageGeometry.report(focus: lock.focus, rects: rects(), zoom: 1, visibleOffset: .zero)
    check(report.hole == nil && report.frames.isEmpty, "the end: nothing clear, nothing drawn")

    // MARK: Re-check task 1 (its picture only)
    set = walk.set
    let area1 = rects()[set.example("b1")!.region]!.insetBy(dx: -16, dy: -16)
    let recheck = CorrectionAnswer.draft(fromJSON: """
    {"examples": [{"id": "b1", "correct": false, "fixed": ["b1.1"], "box": [0, 0, 1000, 1000],
      "findings": [{"of": "b1.2", "box": [100, 500, 300, 80], "kind": "error", "headline": "F2 noch", "text": "b"}],
      "ok": [[100, 100, 600, 60], [100, 700, 600, 60]]}]}
    """)!
    let merged = CorrectionFlow.merge(set, recheck: recheck, sent: ["b1"], locate: locate([picture(0, area1, sheet: 0)]))
    check(merged.regions.allSatisfy { $0.sheetID == "A" }, "re-check of task 1: its new spots on sheet A")
    let kept = merged.set.regionIDs
    regions = regions.filter { kept.contains($0.id) } + merged.regions
    walk.reload(merged.set, available: walk.available)
    walk.setAvailable(Set(regions.map(\.id)))
    check(walk.card == .intro(example: "b1") && walk.phase == .card, "after the re-check: back at task 1")
    check(lock.setFocus(walk.focus, animate: true) == .lock(animated: false), "from the end: locked at once")
    report = CorrectionStageGeometry.report(focus: lock.focus, rects: rects(), zoom: 1, visibleOffset: .zero)
    let b1 = walk.set.example("b1")!
    check(Set(report.frames.keys) == Set([b1.region] + b1.ok + b1.allFindings.compactMap(\.region)) && b1.ok.count == 2,
          "task 1: its new lines are drawn over it")
    check(report.frames.values.allSatisfy { report.hole!.insetBy(dx: -1, dy: -1).contains($0) }, "everything drawn lies in the clear part")

    // MARK: On to task 2 on sheet B
    while walk.example?.id == "b1" { walk.next() }
    check(walk.card == .intro(example: "b2"), "Weiter: task 2")
    check(lock.setFocus(walk.focus, animate: true) == .lock(animated: true) && lock.freeZoom == nil, "task 2: a new lock from scratch")
    check(sheet(of: lock.focus?.example) == "B", "focus on sheet B")
    report = CorrectionStageGeometry.report(focus: lock.focus, rects: rects(), zoom: 1, visibleOffset: .zero)
    let b2 = walk.set.example("b2")!
    check(onSheet(report.hole, 1) && !onSheet(report.hole, 0), "the clear part on sheet B, sheet A blurred")
    check(Set(report.frames.keys) == Set([b2.region] + b2.ok + b2.allFindings.compactMap(\.region)),
          "only task 2's regions are drawn (nothing of task 1)")
    check(report.frames.values.allSatisfy { onSheet($0, 1) }, "the highlights play on sheet B, where the task is")
    walk.next()
    let spot = CorrectionStageGeometry.spot(focus: walk.focus!, rects: rects())
    check(spot == rects()[b2.allFindings[0].region!] && onSheet(spot, 1), "the finding's spotlight on sheet B")
    // Zoomed and scrolled: one conversion for all.
    report = CorrectionStageGeometry.report(focus: walk.focus, rects: rects(), zoom: 0.5, visibleOffset: CGPoint(x: -20, y: 600))
    let screenSpot = CorrectionLayout.screenRect(spot!, zoom: 0.5, visibleOffset: CGPoint(x: -20, y: 600))
    check(report.frames[b2.allFindings[0].region!] == screenSpot && report.hole!.contains(CorrectionLayout.spotlight(screenSpot)),
          "spotlight and clear part in the same screen coordinates")

    // MARK: Close
    check(lock.close(owner: "S1") && !lock.isOpen && lock.focus == nil && lock.freeZoom == nil, "closed: no blur, no lock")
    check(!lock.close(owner: "S1"), "closing twice does nothing")
    check(CorrectionStageGeometry.report(focus: lock.focus, rects: rects(), zoom: 1, visibleOffset: .zero).frames.isEmpty,
          "closed: nothing drawn")
    _ = lock.open(owner: "S1")
    _ = lock.open(owner: "S2")
    check(!lock.close(owner: "S1") && lock.isOpen, "a session that left late does not close the one opened meanwhile")
    check(lock.close(owner: "S2") && !lock.isOpen, "the new one closes it")

    // MARK: Re-check boxes go onto their example's picture
    let area2 = rects()[b2.region]!.insetBy(dx: -16, dy: -16)
    let both = [picture(0, area1, sheet: 0), picture(1, area2, sheet: 1)]
    let lazy = CorrectionAnswer.draft(fromJSON: """
    {"examples": [{"id": "b1", "image": 0, "correct": false, "ok": [[100, 100, 500, 60]]},
                  {"id": "b2", "correct": true, "fixed": ["b2.1"], "ok": [[100, 400, 600, 60]], "findings": [{"box": [100, 600, 300, 60], "headline": "Neu", "text": "x"}]},
                  {"id": "b3", "image": 0, "ok": [[1, 1, 10, 10]]}]}
    """)!
    check(lazy.examples[1].ok[0].image == 0, "an answer without image reads as picture 0")
    check(locate(both)(lazy.examples[1].ok[0])?.sheetID == "A", "unpinned, task 2's line would land on sheet A")
    let pinned = CorrectionFlow.pinned(lazy, sent: ["b1", "b2"])
    check(pinned.examples[1].ok[0].image == 1 && pinned.examples[1].findings[0].box?.image == 1 && pinned.examples[0].ok[0].image == 0
          && pinned.examples[2] == lazy.examples[2], "pinned: task 2's boxes on picture 1, task 1's on 0, an unknown answer untouched")
    let twice = CorrectionFlow.merge(walk.set, recheck: lazy, sent: ["b1", "b2"], locate: locate(both))
    let newB2 = twice.set.example("b2")!
    let placed = Dictionary(uniqueKeysWithValues: twice.regions.map { ($0.id, $0.sheetID) })
    check(newB2.ok.allSatisfy { placed[$0] == "B" } && newB2.allFindings.compactMap(\.region).allSatisfy { placed[$0] ?? "B" == "B" },
          "merged: task 2's new lines and spots on sheet B")

    // MARK: Lines placed elsewhere are not drawn under the blur
    var stray = regions
    stray.append(CorrectionRegion(id: "stray", sheetID: "A", rect: CGRect(x: 100, y: 120, width: 400, height: 30)))
    var withStray = walk.set.example("b2")!
    withStray.ok.append("stray")
    let strayFocus = CorrectionFocus(example: withStray.region, spot: "stray", cardHeight: 300, watch: CorrectionWalk.watch(withStray))
    var strayRects = rects()
    strayRects["stray"] = stray.last!.rect.offsetBy(dx: geometry.frames[0].frame.minX, dy: geometry.frames[0].frame.minY)
    let strayReport = CorrectionStageGeometry.report(focus: strayFocus, rects: strayRects, zoom: 1, visibleOffset: .zero)
    check(strayReport.frames["stray"] == nil && CorrectionStageGeometry.spot(focus: strayFocus, rects: strayRects) == nil
          && onSheet(strayReport.hole, 1) && !onSheet(strayReport.hole, 0), "a line on another sheet: not drawn, no spot there, the clear part stays on the task")
    check(CorrectionStageGeometry.report(focus: CorrectionFocus(example: "gone", spot: nil, cardHeight: 300, watch: []), rects: rects(),
                                         zoom: 1, visibleOffset: .zero) == .init(hole: nil, area: nil, frames: [:]), "an unknown example: nothing")

    // MARK: Examples whose region went
    var skipping = CorrectionWalk(set: walk.set, available: nil)
    skipping.go(to: 1)
    check(skipping.example?.id == "b1", "standing on task 1")
    skipping.correct(example: "b1", finding: nil)
    check(skipping.setAvailable(Set(regions.map(\.id)).subtracting([b1.region])) && skipping.phase == .card
          && skipping.card == .intro(example: "b2") && !skipping.cards.contains { $0.exampleID == "b1" },
          "task 1's region gone: out of correcting, on to task 2")
    check(!skipping.setAvailable(Set(regions.map(\.id))) && skipping.card == .intro(example: "b2"), "back again: the walk stays where it is")
    var none = CorrectionWalk(set: walk.set, available: [])
    check(none.cards == [.end] && none.focus == nil, "no region at all: only the end")
    none.correct(example: "b1", finding: nil)
    check(none.phase == .card, "an example that cannot be shown is not corrected")
    var resumed = walk.set
    resumed.progress.card = "x:b2"
    check(CorrectionWalk(set: resumed, available: Set(regions.map(\.id))).card == .intro(example: "b2"), "resumes at the stored card")

    // MARK: Regions under undo
    let r = { (id: String, y: CGFloat) in CorrectionRegion(id: id, sheetID: "A", rect: CGRect(x: 0, y: y, width: 10, height: 10)) }
    // A review step (regions added and replaced): undo keeps what the review put there.
    check(CorrectionRegionUndo.restore(current: [r("new", 5)], after: [r("new", 5)], before: [r("old", 1)]).map(\.id) == ["new", "old"],
          "undoing a review: its regions stay (the old ones come back beside them)")
    // A structural step (room made): undo moves the regions back; a region added since stays.
    let undone = CorrectionRegionUndo.restore(current: [r("x", 50), r("later", 9)], after: [r("x", 50)], before: [r("x", 20)])
    check(undone == [r("x", 20), r("later", 9)], "undoing room made: the region moves back, a later one stays")
    check(CorrectionRegionUndo.restore(current: [r("x", 70)], after: [r("x", 50)], before: [r("x", 20)]) == [r("x", 70)],
          "moved again since: stays")
    check(CorrectionRegionUndo.restore(current: [], after: [], before: [r("x", 20)]) == [r("x", 20)], "a deleted sheet's regions come back")

    // MARK: Progress dots by task
    let flowCards = CorrectionWalk(set: walk.set).cards
    let one = CorrectionDots.layout(cards: [.intro(example: "b1"), .finding(example: "b1", finding: "b1.1"), .end],
                                    set: CorrectionSet(examples: [walk.set.example("b1")!]), index: 1)
    check(one.groups.count == 1 && one.groups[0].dots.count == 2 && one.groups[0].current, "one task: one group, as before")
    let two = CorrectionDots.layout(cards: flowCards, set: walk.set, index: flowCards.firstIndex(of: .intro(example: "b2"))!)
    check(two.groups.map(\.number) == [1, 2] && two.groups.map(\.current) == [false, true] && two.groups.allSatisfy { !$0.collapsed }
          && two.groups.reduce(0) { $0 + $1.dots.count } == flowCards.count - 1, "two tasks: two groups, the second current")
    // Many tasks, many steps.
    var big = CorrectionSet(examples: [])
    for n in 1...12 {
        big.examples.append(CorrectionExample(id: "e\(n)", title: "\(n)", region: "r\(n)", summary: "",
                                              findings: (1...(n == 6 ? 40 : 4)).map { CorrectionFinding(id: "e\(n).\($0)", region: nil, kind: "error", headline: "h", text: "t", steps: []) },
                                              sections: [], ok: []))
    }
    big.examples[0].findings = big.examples[0].findings.map { var f = $0; f.status = .fixed; return f }
    let bigCards = CorrectionFlow.cards(big)
    let at = bigCards.firstIndex(of: .finding(example: "e6", finding: "e6.30"))!
    let dense = CorrectionDots.layout(cards: bigCards, set: big, index: at)
    func cost(_ l: CorrectionDots.Layout) -> Int {
        l.groups.reduce(0) { $0 + ($1.collapsed ? 1 : $1.dots.count) } + max(l.groups.count - 1, 0)
            + (l.hiddenBefore > 0 ? 2 : 0) + (l.hiddenAfter > 0 ? 2 : 0)
    }
    let currentGroup = dense.groups.first { $0.current }
    check(cost(dense) <= 24, "many tasks and steps fit (\(cost(dense)) ≤ 24)")
    check(currentGroup?.example == "e6" && currentGroup?.collapsed == false && currentGroup!.dots.contains { $0.card == at }
          && currentGroup!.clippedBefore && currentGroup!.clippedAfter, "the current task shows a window around its card")
    check(dense.groups.filter { !$0.current }.allSatisfy(\.collapsed) || dense.hiddenBefore + dense.hiddenAfter > 0,
          "the other tasks shrink to marks")
    check(dense.groups.count + dense.hiddenBefore + dense.hiddenAfter == 12, "every task counted")
    let first = CorrectionDots.layout(cards: bigCards, set: big, index: 0)
    check(first.groups.first?.current == true && first.groups.first?.done == true && first.groups.first?.dots.first?.kind == .correct,
          "a correct task: green")
    let end = CorrectionDots.layout(cards: bigCards, set: big, index: bigCards.count - 1)
    check(end.groups.allSatisfy { !$0.current } && cost(end) <= 24, "the end: no current task, still fits")
}

//
//  CorrectionWalk.swift
//  PenPDF
//
//  The correction mode's state as plain values (Foundation only, tested on Linux): the walk through a round's cards
//  (CorrectionWalk, which CorrectionSession publishes), what the reader is locked onto (CorrectionFocus) and the
//  reader's own lock state across examples and sessions (CorrectionLockState), which regions are drawn over an example
//  and where the blur's clear part goes (CorrectionStageGeometry), and the progress dots grouped by task
//  (CorrectionDots).
//

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// What the reader is locked onto.
struct CorrectionFocus: Equatable {
    /// Region of the example.
    var example: String
    /// Region of the current spot (finding or section); nil: the whole example.
    var spot: String?
    /// Height wanted for the card; nil while correcting (no card).
    var cardHeight: CGFloat?
    /// Regions whose frames the overlay needs.
    var watch: [String]
    /// The example's sketches (CorrectionSketch.key): laid on the sheet, they are drawn sharp (in the blur's clear
    /// part) and can be moved while the mode is open.
    var sketches: [String] = []
}

// MARK: - The walk

/// Where the user is in a round: the card, the article and the correcting phase. Examples whose region is not on any
/// sheet (`available`, from the reader; an undo took it, its sheet was deleted) are left out of the walk, so the mode
/// never stands on an example it cannot show.
struct CorrectionWalk: Equatable {
    enum Phase: Equatable {
        case card
        /// The explanation article of the current finding, `step` steps shown (0-based index of the last).
        case article(step: Int)
        /// "Jetzt verbessern": the pen on the example; `finding` nil for the whole example.
        case correcting(example: String, finding: String?)

        var isCorrecting: Bool {
            if case .correcting = self { return true }
            return false
        }
    }

    private(set) var set: CorrectionSet
    private(set) var index = 0
    var phase: Phase = .card
    /// The regions on the sheets now; nil while not known (every example counts).
    private(set) var available: Set<String>?

    init(set: CorrectionSet, available: Set<String>? = nil) {
        self.set = set
        self.available = available
        index = resumeIndex()
    }

    /// The example's region is on a sheet (or nothing is known yet).
    func reachable(_ example: CorrectionExample) -> Bool { available?.contains(example.region) ?? true }

    var cards: [CorrectionCard] {
        CorrectionFlow.cards(set).filter { card in
            guard let id = card.exampleID, let example = set.example(id) else { return true }
            return reachable(example)
        }
    }

    var card: CorrectionCard {
        let cards = self.cards
        return cards[min(max(index, 0), cards.count - 1)]
    }

    var example: CorrectionExample? { card.exampleID.flatMap(set.example) }

    var finding: CorrectionFinding? {
        guard case let .finding(exampleID, findingID) = card else { return nil }
        return set.example(exampleID)?.allFindings.first { $0.id == findingID }
    }

    /// CorrectionFlow.resumeIndex over the cards that can be shown.
    func resumeIndex() -> Int {
        let cards = self.cards
        guard let key = set.progress.card else { return 0 }
        if let index = cards.firstIndex(where: { $0.key == key }) { return index }
        if let example = CorrectionCard.exampleID(ofKey: key), let index = cards.firstIndex(where: { $0.exampleID == example }) {
            return index
        }
        return cards.firstIndex { !set.progress.viewed.contains($0.key) } ?? cards.count - 1
    }

    // MARK: Moving

    mutating func go(to newIndex: Int) {
        let cards = self.cards
        index = min(max(newIndex, 0), cards.count - 1)
        phase = .card
        let card = cards[index]
        set.progress.card = card.key
        if !set.progress.viewed.contains(card.key) { set.progress.viewed.append(card.key) }
        if card == .end { set.progress.finished = true }
    }

    mutating func next() { go(to: index + 1) }
    mutating func back() { go(to: index - 1) }

    /// The first card of an example (nothing if it cannot be shown).
    mutating func show(example id: String) {
        if let target = cards.firstIndex(where: { $0.exampleID == id }) { go(to: target) }
    }

    mutating func openArticle() {
        guard let finding, !finding.steps.isEmpty else { return }
        phase = .article(step: 0)
    }

    mutating func nextStep() {
        guard case let .article(step) = phase, let finding else { return }
        phase = step + 1 < finding.steps.count ? .article(step: step + 1) : .card
    }

    mutating func correct(example id: String, finding: String?) {
        guard let example = set.example(id), reachable(example) else { return }
        phase = .correcting(example: id, finding: finding)
    }

    /// "Fertig" after correcting: the finding (or every open one of the example) counts as corrected. False when not
    /// correcting.
    @discardableResult
    mutating func finishCorrecting() -> Bool {
        guard case let .correcting(exampleID, findingID) = phase else { return false }
        if let findingID {
            set.updateFinding(findingID) { if $0.status == .open { $0.status = .improved } }
        } else if let example = set.example(exampleID) {
            for finding in example.allFindings where finding.status == .open {
                set.updateFinding(finding.id) { $0.status = .improved }
            }
        }
        phase = .card
        return true
    }

    /// A new set for the round (a re-check, a new review): where it says to go on, on a card. `available`: the regions
    /// on the sheets now (the reader has them already when an answer was put in). Those from before are not kept: a
    /// new review's regions are all new, every example would count as gone, the walk would stand on the end card and
    /// stay there once the regions came.
    mutating func reload(_ set: CorrectionSet, available: Set<String>?) {
        self.set = set
        self.available = available
        index = resumeIndex()
        phase = .card
    }

    /// The regions on the sheets changed. The walk stays on its card while that can be shown; otherwise it goes on at
    /// the first card of a later example (else the end), out of any article or correcting. True when it moved.
    @discardableResult
    mutating func setAvailable(_ ids: Set<String>?) -> Bool {
        guard ids != available else { return false }
        let before = card
        available = ids
        let cards = self.cards
        if case let .correcting(id, _) = phase, let example = set.example(id), !reachable(example) { phase = .card }
        if let same = cards.firstIndex(of: before) {
            index = same
            return false
        }
        phase = .card
        let order = set.examples.map(\.id)
        let position = before.exampleID.flatMap { order.firstIndex(of: $0) } ?? order.count
        index = cards.firstIndex { card in
            guard let id = card.exampleID, let at = order.firstIndex(of: id) else { return card == .end }
            return at > position
        } ?? cards.count - 1
        return true
    }

    /// Everything correct and the confetti not shown yet in this round: marks it shown. True: fire it now.
    mutating func celebrateIfDue() -> Bool {
        guard CorrectionFlow.shouldCelebrate(set) else { return false }
        set.progress.celebrated = true
        return true
    }

    // MARK: The reader

    /// What the reader is locked onto now (nil on the end card).
    var focus: CorrectionFocus? {
        switch phase {
        case let .correcting(exampleID, findingID):
            guard let example = set.example(exampleID), reachable(example) else { return nil }
            let spot = findingID.flatMap { id in example.allFindings.first { $0.id == id }?.region }
            return CorrectionFocus(example: example.region, spot: spot, cardHeight: nil, watch: Self.watch(example),
                                   sketches: CorrectionSketch.keys(of: example))
        case .card, .article:
            guard let example else { return nil }
            var spot: String?
            if let finding { spot = finding.region ?? example.section(of: finding.id)?.region }
            return CorrectionFocus(example: example.region, spot: spot, cardHeight: phase == .card ? 300 : 380, watch: Self.watch(example),
                                   sketches: CorrectionSketch.keys(of: example))
        }
    }

    static func watch(_ example: CorrectionExample) -> [String] {
        example.ok + example.allFindings.compactMap(\.region) + example.sections.compactMap(\.region)
    }
}

// MARK: - The reader's lock

/// The reader's side of the mode, as values: which session holds the mode open (the blur and the paper are on while
/// one does), the focus, and the least zoom while correcting. Every new focus starts from scratch — the zoom range of
/// "verbessern" goes, the lock is worked out again — so nothing of one example carries over to the next, on whichever
/// sheet it is; leaving the mode ends the lock as well.
struct CorrectionLockState: Equatable {
    /// The session (token) holding the mode open.
    private(set) var owner: String?
    private(set) var focus: CorrectionFocus?
    /// "Jetzt verbessern" once the lock is reached: pinch down to this zoom, scroll within the example.
    private(set) var freeZoom: CGFloat?

    var isOpen: Bool { owner != nil }

    enum Step: Equatable {
        case none
        /// Back to the usual zoom range and insets, frames cleared.
        case unlock
        /// Lock onto the (new) focus.
        case lock(animated: Bool)
    }

    /// True when the mode was closed before (the blur comes on).
    mutating func open(owner: String) -> Bool {
        let was = isOpen
        self.owner = owner
        return !was
    }

    /// Only the session holding the mode closes it (a session that went before and leaves late is ignored); nil closes
    /// whatever holds it. The lock ends with it. True when the mode was open.
    mutating func close(owner: String?) -> Bool {
        guard isOpen, owner == nil || owner == self.owner else { return false }
        self.owner = nil
        focus = nil
        freeZoom = nil
        return true
    }

    /// A new focus, `animate`d only from another focus.
    mutating func setFocus(_ new: CorrectionFocus?, animate: Bool) -> Step {
        guard new != focus else { return .none }
        let was = focus
        focus = new
        freeZoom = nil
        guard new != nil else { return .unlock }
        return .lock(animated: animate && was != nil)
    }

    /// The lock is worked out again (regions moved, the view changed size): from the whole example.
    mutating func relock() { freeZoom = nil }

    /// The lock reached at `zoom`: while correcting, pinch and scroll open up from there.
    mutating func settle(zoom: CGFloat) {
        guard let focus, focus.cardHeight == nil else { return }
        freeZoom = zoom
    }

    /// Scrolling and pinching by the user: free outside the mode's lock; while locked only when correcting and settled.
    func allowsGestures(animating: Bool) -> Bool { focus == nil || (freeZoom != nil && !animating) }

    mutating func reset() { self = CorrectionLockState() }
}

// MARK: - Over the example

/// Which regions are drawn over the example in focus and where the clear part of the blur goes. A region counts as the
/// example's (it is drawn, the spot can be it) only when its middle lies on the example or just around it: lines and
/// spots placed elsewhere (a wrong picture number, a region of another sheet) are never highlighted under the blur.
/// The clear part covers the example and everything drawn over it.
enum CorrectionStageGeometry {
    /// How far around the example (layout units; a sheet is 1000 wide) a region's middle may lie.
    static let hostMargin: CGFloat = 40

    /// The example and the regions drawn over it (document layout coordinates, `rects` by region id); nil when the
    /// example's region is unknown.
    static func area(focus: CorrectionFocus, rects: [String: CGRect]) -> (area: CGRect, hosted: Set<String>)? {
        guard let example = rects[focus.example], !example.isNull else { return nil }
        let reach = example.insetBy(dx: -hostMargin, dy: -hostMargin)
        var area = example
        var hosted: Set<String> = [focus.example]
        for id in focus.watch + (focus.spot.map { [$0] } ?? []) where id != focus.example && !hosted.contains(id) {
            guard let rect = rects[id], !rect.isNull, reach.contains(CGPoint(x: rect.midX, y: rect.midY)) else { continue }
            hosted.insert(id)
            area = area.union(rect)
        }
        return (area, hosted)
    }

    /// The spot of the focus if it is drawn over the example (else the lock takes the whole example).
    static func spot(focus: CorrectionFocus, rects: [String: CGRect]) -> CGRect? {
        guard let id = focus.spot, let found = area(focus: focus, rects: rects), found.hosted.contains(id) else { return nil }
        return rects[id]
    }

    struct Report: Equatable {
        /// The clear part of the blur (screen); nil: blur everything.
        var hole: CGRect?
        /// The example and everything drawn over it, on screen.
        var area: CGRect?
        /// The regions drawn over the example, on screen.
        var frames: [String: CGRect]
    }

    /// What the overlay and the blur get under `zoom` and `visibleOffset` (CorrectionLayout.screenRect).
    static func report(focus: CorrectionFocus?, rects: [String: CGRect], zoom: CGFloat, visibleOffset: CGPoint) -> Report {
        guard let focus, let found = area(focus: focus, rects: rects) else { return Report(hole: nil, area: nil, frames: [:]) }
        func screen(_ rect: CGRect) -> CGRect { CorrectionLayout.screenRect(rect, zoom: zoom, visibleOffset: visibleOffset) }
        var frames: [String: CGRect] = [:]
        for id in found.hosted { if let rect = rects[id] { frames[id] = screen(rect) } }
        let area = screen(found.area)
        return Report(hole: CorrectionLayout.blurHole(area), area: area, frames: frames)
    }
}

// MARK: - Progress

/// The progress dots at the top left: one per card, grouped by task when the round has several, the current task's
/// group emphasised. Too many to fit `budget` (about one dot's width each, a gap between groups counting one), the
/// tasks farthest from the current one shrink to one mark each, then the current task shows a window around its card,
/// then the farthest marks are counted at the ends instead.
enum CorrectionDots {
    enum Kind: Equatable { case plain, error, hint, improved, correct }

    struct Dot: Equatable {
        /// Index of its card in the walk.
        var card: Int
        var kind: Kind
    }

    struct Group: Equatable {
        var example: String
        /// 1-based number of the task in the round.
        var number: Int
        /// The dots shown (empty when collapsed).
        var dots: [Dot]
        /// All its cards.
        var count: Int
        var current: Bool
        /// The task has no error left.
        var done: Bool
        var collapsed: Bool
        /// Dots of the current task left out before/after the window.
        var clippedBefore = false
        var clippedAfter = false
    }

    struct Layout: Equatable {
        var groups: [Group]
        /// Tasks not shown before/after the groups.
        var hiddenBefore = 0
        var hiddenAfter = 0
    }

    static func kind(_ card: CorrectionCard, in set: CorrectionSet) -> Kind {
        switch card {
        case .allCorrect: return .correct
        case .intro, .end: return .plain
        case let .finding(exampleID, findingID):
            guard let finding = set.example(exampleID)?.allFindings.first(where: { $0.id == findingID }) else { return .plain }
            if finding.status == .improved { return .improved }
            if finding.status == .fixed { return .correct }
            return finding.isError ? .error : .hint
        }
    }

    static func layout(cards: [CorrectionCard], set: CorrectionSet, index: Int, budget: Int = 24) -> Layout {
        var groups: [Group] = []
        for (position, card) in cards.enumerated() {
            guard let id = card.exampleID else { continue }
            let dot = Dot(card: position, kind: kind(card, in: set))
            if let last = groups.last, last.example == id {
                groups[groups.count - 1].dots.append(dot)
                groups[groups.count - 1].count += 1
            } else {
                let number = (set.examples.firstIndex { $0.id == id } ?? groups.count) + 1
                groups.append(Group(example: id, number: number, dots: [dot], count: 1, current: false,
                                    done: set.example(id)?.isCorrect ?? false, collapsed: false))
            }
        }
        let current = groups.firstIndex { group in group.dots.contains { $0.card == index } }
        if let current { groups[current].current = true }
        // The end card: the last task counts as nearest.
        let anchor = current ?? groups.count
        func cost(_ list: [Group]) -> Int { list.reduce(0) { $0 + ($1.collapsed ? 1 : $1.dots.count) } + max(list.count - 1, 0) }
        // 1. The farthest tasks shrink to a mark.
        while cost(groups) > budget {
            let candidates = groups.indices.filter { !groups[$0].collapsed && $0 != current }
            guard let farthest = candidates.max(by: { abs($0 - anchor) == abs($1 - anchor) ? $0 < $1 : abs($0 - anchor) < abs($1 - anchor) })
            else { break }
            groups[farthest].collapsed = true
            groups[farthest].dots = []
        }
        // 2. The current task: a window around its card.
        if let current, cost(groups) > budget {
            let others = cost(groups) - groups[current].dots.count
            let room = max(budget - others, 3)
            let all = groups[current].dots
            if all.count > room, let at = all.firstIndex(where: { $0.card == index }) {
                let start = min(max(at - room / 2, 0), all.count - room)
                groups[current].dots = Array(all[start..<(start + room)])
                groups[current].clippedBefore = start > 0
                groups[current].clippedAfter = start + room < all.count
            }
        }
        // 3. Still too many tasks: the farthest are counted at the ends.
        var layout = Layout(groups: groups)
        while cost(layout.groups) + (layout.hiddenBefore > 0 ? 2 : 0) + (layout.hiddenAfter > 0 ? 2 : 0) > budget, layout.groups.count > 1 {
            let at = layout.groups.firstIndex { $0.current } ?? layout.groups.count
            if at > layout.groups.count - 1 - at || at == layout.groups.count {
                layout.groups.removeFirst()
                layout.hiddenBefore += 1
            } else {
                layout.groups.removeLast()
                layout.hiddenAfter += 1
            }
        }
        return layout
    }
}

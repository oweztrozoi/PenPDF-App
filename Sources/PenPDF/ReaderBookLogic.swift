import Foundation

//  "Ansicht: Buch": the reader shows one sheet at a time — held across, two side by side like an open book — fitted
//  into the screen, and turns the pages like a book: dragged with a finger or tapped at the screen's edge; the Pencil
//  writes and never turns. Pure rules, Foundation only, so they can be checked off the device: which view a document
//  opens in, the zoom that fits a sheet or a spread, the insets that keep the scroll view on it, which sheets a spread
//  pairs, where its pages lie, and where a turn leads. The reader carries them out (ReaderBook.swift, Reader.swift);
//  the ink, the sheets and everything written stay exactly as in the scroll view — one canvas for the whole document,
//  only shown sheet by sheet (the second page of a spread is shown beside it, ReaderBookMirrorView).

enum ReaderViewMode: String, CaseIterable, Sendable {
    case scroll, book

    /// UserDefaults key of the standard for documents without a choice of their own, synced as settings.reader_view.
    static let key = "readerView"
    /// UserDefaults key of the documents' own choices ([document id: raw value]); this iPad only.
    static let documentsKey = "readerViewByDocument"
    /// Most documents whose choice is remembered; beyond, the choices equal to the standard go first.
    static let rememberedLimit = 500

    var title: String {
        switch self {
        case .scroll: return tr("Scrollen")
        case .book: return tr("Buch")
        }
    }

    /// A stored or synced value; anything unknown is the scroll view.
    static func mode(from value: Any?) -> ReaderViewMode {
        (value as? String).flatMap(ReaderViewMode.init(rawValue:)) ?? .scroll
    }

    /// The view a document opens in: its own choice, else the standard.
    static func resolve(document id: String, choices: Any?, standard: Any?) -> ReaderViewMode {
        if let own = (choices as? [String: Any])?[id] as? String, let mode = ReaderViewMode(rawValue: own) { return mode }
        return mode(from: standard)
    }

    /// The choices with `mode` remembered for `id`; bounded (choices equal to the standard go first, then arbitrary
    /// ones), the entry for `id` always kept.
    static func remembering(_ mode: ReaderViewMode, for id: String, in choices: Any?, standard: Any?) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in (choices as? [String: Any]) ?? [:] {
            if let raw = value as? String, ReaderViewMode(rawValue: raw) != nil { result[key] = raw }
        }
        result[id] = mode.rawValue
        if result.count > rememberedLimit {
            let plain = self.mode(from: standard).rawValue
            for key in result.keys.sorted() where key != id && result[key] == plain && result.count > rememberedLimit {
                result[key] = nil
            }
            for key in result.keys.sorted() where key != id && result.count > rememberedLimit { result[key] = nil }
        }
        return result
    }
}

enum ReaderBook {
    /// The screen around the sheet: its size and the margins a sheet keeps from its edges (points).
    struct Viewport: Equatable, Sendable {
        var size: CGSize
        var top: CGFloat
        var bottom: CGFloat
        var side: CGFloat
    }

    /// The scroll view's insets that keep it on one sheet (points).
    struct Insets: Equatable, Sendable {
        var top: CGFloat
        var left: CGFloat
        var bottom: CGFloat
        var right: CGFloat
    }

    /// The zoom (points per layout unit) at which the whole sheet (`sheet`, layout units) fits the viewport; at least a
    /// tiny positive value.
    static func fitZoom(sheet: CGSize, viewport: Viewport) -> CGFloat {
        guard sheet.width > 0, sheet.height > 0 else { return 0.05 }
        let width = viewport.size.width - 2 * viewport.side
        let height = viewport.size.height - viewport.top - viewport.bottom
        return max(min(width / sheet.width, height / sheet.height), 0.05)
    }

    /// Zoomed in beyond the fitted sheet (then the page scrolls within the sheet and does not turn).
    static func isZoomedIn(zoom: CGFloat, fit: CGFloat) -> Bool { zoom > fit * 1.02 }

    /// Insets for one axis of a scroll view whose content is `content` long (points, zoomed): the part from `start`
    /// that is `extent` long may be shown, kept `lead`/`trail` from the view's edges, centred while it is shorter.
    /// Returns the leading and trailing insets (the scroll range then is −lead … content + trail − view).
    static func axis(start: CGFloat, extent: CGFloat, content: CGFloat, view: CGFloat, lead: CGFloat,
                     trail: CGFloat) -> (lead: CGFloat, trail: CGFloat) {
        let room = view - lead - trail
        let low: CGFloat, high: CGFloat
        if extent <= room {
            low = start - lead - (room - extent) / 2
            high = low
        } else {
            low = start - lead
            high = start + extent - (view - trail)
        }
        return (-low, high + view - content)
    }

    /// The insets that show only `sheet` (layout units) of a document `contentHeight` high and `contentWidth` wide at
    /// `zoom`: fitted, it rests in the middle; zoomed in, it scrolls from edge to edge and no further.
    static func insets(sheet: CGRect, contentWidth: CGFloat, contentHeight: CGFloat, zoom: CGFloat,
                       viewport: Viewport) -> Insets {
        let vertical = axis(start: sheet.minY * zoom, extent: sheet.height * zoom, content: contentHeight * zoom,
                            view: viewport.size.height, lead: viewport.top, trail: viewport.bottom)
        let horizontal = axis(start: sheet.minX * zoom, extent: sheet.width * zoom, content: contentWidth * zoom,
                              view: viewport.size.width, lead: viewport.side, trail: viewport.side)
        return Insets(top: vertical.lead, left: horizontal.lead, bottom: vertical.trail, right: horizontal.trail)
    }

    /// Where the sheet stands on screen (points), the offset given (layout point p is at p · zoom − offset).
    static func screenRect(sheet: CGRect, zoom: CGFloat, offset: CGPoint) -> CGRect {
        CGRect(x: sheet.minX * zoom - offset.x, y: sheet.minY * zoom - offset.y, width: sheet.width * zoom,
               height: sheet.height * zoom)
    }

    // MARK: Turning

    /// The sheet a turn leads to: +1 forward, −1 back; nil at either end.
    static func target(from current: Int, direction: Int, count: Int) -> Int? {
        let next = current + (direction >= 0 ? 1 : -1)
        return next >= 0 && next < count ? next : nil
    }

    /// A finger drag turns the page when it goes sideways rather than up or down.
    static func beginsTurn(velocity: CGPoint, translation: CGPoint) -> Bool {
        let x = abs(translation.x) > 1 ? abs(translation.x) : abs(velocity.x)
        let y = abs(translation.x) > 1 ? abs(translation.y) : abs(velocity.y)
        return x > 0 && x >= y * 1.2
    }

    /// The direction of a turn: dragged to the left goes forward (+1), to the right back (−1).
    static func direction(translationX: CGFloat, velocityX: CGFloat) -> Int {
        let value = abs(translationX) > 1 ? translationX : velocityX
        return value <= 0 ? 1 : -1
    }

    /// A tap at the screen's edge turns: the outer 18 % on either side (outside a zoomed-in page only).
    static func edgeDirection(x: CGFloat, width: CGFloat) -> Int? {
        guard width > 0 else { return nil }
        if x < width * 0.18 { return -1 }
        if x > width * 0.82 { return 1 }
        return nil
    }

    // MARK: Double page ("Doppelseite")

    /// The room between the two pages of a spread: none — they meet at the spine like the pages of a book.
    static let spreadGap: CGFloat = 0

    /// The edge of a sheet that lies at the spine of a spread: its two corners there are square, the outer ones round.
    enum SpineEdge: Equatable, Sendable {
        case none, left, right
    }

    /// The spine edge of sheet `index` in what the book shows: the left page's right edge, the right page's left edge;
    /// none for one page, for a sheet not shown, and for a page whose other page is empty (it lies alone).
    static func spineEdge(of index: Int, in arrangement: Arrangement) -> SpineEdge {
        guard case let .spread(spread) = arrangement, spread.left != nil, spread.right != nil else { return .none }
        if spread.left == index { return .right }
        if spread.right == index { return .left }
        return .none
    }

    /// The pages of the book in one-page view as the page turner counts them: every sheet has a front (face 2 · s) and
    /// a back (2 · s + 1), so the back of a turning page is a page of its own (paper of the sheet's colour, the print
    /// faintly showing through) and not UIKit's white wash of the front.
    static func singleFaceCount(sheets count: Int) -> Int { max(count, 0) * 2 }

    static func singleFace(sheet: Int, back: Bool) -> Int { sheet * 2 + (back ? 1 : 0) }

    /// The sheet of a face in one-page view and whether it is that sheet's back.
    static func sheet(ofSingleFace face: Int, count: Int) -> (sheet: Int, back: Bool)? {
        guard face >= 0, face < singleFaceCount(sheets: count) else { return nil }
        return (face / 2, face % 2 == 1)
    }

    /// Where a page's back shows its sheet: mirrored across the page (`width` wide), as it lies when the leaf has turned.
    static func backRect(_ rect: CGRect, pageWidth width: CGFloat) -> CGRect {
        CGRect(x: width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
    }

    /// Two pages side by side: on a screen wider than high (the iPad held across), with two sheets at least. Upright,
    /// or in a narrow window, one page.
    static func showsSpread(viewSize: CGSize, count: Int) -> Bool {
        count >= 2 && viewSize.width > viewSize.height
    }

    /// The two pages of an open book: the sheets on the left and on the right (nil: that page is empty — left of the
    /// first sheet, which lies alone on the right like a cover, and right of the last one when it ends a pair).
    struct Spread: Equatable, Sendable {
        var left: Int?
        var right: Int?

        var sheets: [Int] { [left, right].compactMap { $0 } }
        /// The first sheet shown (reading order) and the last.
        var first: Int? { left ?? right }
        var last: Int? { right ?? left }

        func contains(_ index: Int) -> Bool { left == index || right == index }
    }

    /// The spread that shows sheet `index` of `count`: the first sheet alone on the right, then (1, 2), (3, 4) …
    static func spread(of index: Int, count: Int) -> Spread {
        guard count > 0 else { return Spread(left: nil, right: nil) }
        let sheet = min(max(index, 0), count - 1)
        if sheet == 0 { return Spread(left: nil, right: 0) }
        let left = sheet % 2 == 1 ? sheet : sheet - 1
        return Spread(left: left, right: left + 1 < count ? left + 1 : nil)
    }

    /// What the book shows at rest: one sheet, or the two pages of a spread.
    enum Arrangement: Equatable, Sendable {
        case single(Int)
        case spread(Spread)

        var sheets: [Int] {
            switch self {
            case let .single(index): return [index]
            case let .spread(spread): return spread.sheets
            }
        }

        var isSpread: Bool {
            if case .spread = self { return true }
            return false
        }
    }

    /// What the book shows with sheet `index` taking the pen.
    static func arrangement(sheet index: Int, count: Int, spread: Bool) -> Arrangement {
        let sheet = min(max(index, 0), max(count - 1, 0))
        return spread && count >= 2 ? .spread(self.spread(of: sheet, count: count)) : .single(sheet)
    }

    /// What a turn forward (+1) or back (−1) leads to; nil at either end.
    static func target(of arrangement: Arrangement, direction: Int, count: Int) -> Arrangement? {
        switch arrangement {
        case let .single(index):
            return target(from: index, direction: direction, count: count).map(Arrangement.single)
        case let .spread(spread):
            if direction >= 0 {
                guard let last = spread.last, last + 1 < count else { return nil }
                return .spread(self.spread(of: last + 1, count: count))
            }
            guard let first = spread.first, first >= 1 else { return nil }
            return .spread(self.spread(of: first - 1, count: count))
        }
    }

    /// The sheet that takes the pen once a turn has led to `arrangement`: forward the first of its pages, back the last
    /// (the page next to the one that was turned).
    static func activeSheet(of arrangement: Arrangement, direction: Int) -> Int? {
        switch arrangement {
        case let .single(index): return index
        case let .spread(spread): return direction >= 0 ? spread.first : spread.last
        }
    }

    /// The pages of the book in double-page view, as the page turner counts them (front and back of every leaf): face
    /// 0 is the empty page left of the first sheet, face f (1…count) sheet f − 1, and one more empty face closes the
    /// last spread when the sheets end on a left page. Even faces lie on the left, odd faces on the right.
    static func faceCount(sheets count: Int) -> Int {
        let faces = max(count, 0) + 1
        return faces % 2 == 0 ? faces : faces + 1
    }

    static func sheet(ofFace face: Int, count: Int) -> Int? {
        face >= 1 && face <= count ? face - 1 : nil
    }

    /// The left and the right face of a spread.
    static func faces(of spread: Spread) -> (left: Int, right: Int) {
        if let right = spread.right { return (right, right + 1) }
        let left = (spread.left ?? 0) + 1
        return (left, left + 1)
    }

    /// The spread that shows face `face`.
    static func spread(ofFace face: Int, count: Int) -> Spread {
        let left = face - face % 2
        return Spread(left: sheet(ofFace: left, count: count), right: sheet(ofFace: left + 1, count: count))
    }

    /// Where a spread lies in layout coordinates while the sheet `active` (its own frame) takes the pen: the other
    /// page's slot beside it, `gap` apart, both centred on one horizontal middle line. An empty page's slot is as big
    /// as the active sheet, so the first sheet lies on the right half and a last sheet on the left.
    struct SpreadFrames: Equatable, Sendable {
        /// The active sheet: its frame in the document.
        var active: CGRect
        /// The other page, beside it (not where that sheet lies in the document).
        var slot: CGRect
        /// Both pages and the gap between them.
        var union: CGRect
    }

    static func spreadFrames(active: CGRect, other: CGSize?, activeOnLeft: Bool, gap: CGFloat = spreadGap) -> SpreadFrames {
        let size = other ?? active.size
        let x = activeOnLeft ? active.maxX + gap : active.minX - gap - size.width
        let slot = CGRect(x: x, y: active.midY - size.height / 2, width: size.width, height: size.height)
        return SpreadFrames(active: active, slot: slot, union: active.union(slot))
    }

    /// The scroll offset once the other page of a spread takes the pen: its sheet (`frame` in the document) is put
    /// where its slot was (`slot`), so nothing moves on screen.
    static func swappedOffset(_ offset: CGPoint, slot: CGRect, frame: CGRect, zoom: CGFloat) -> CGPoint {
        CGPoint(x: offset.x + (frame.minX - slot.minX) * zoom, y: offset.y + (frame.minY - slot.minY) * zoom)
    }

    /// The course of turns as the turner (ReaderBookTurner) follows it, as plain state: the pictures of a turn come up
    /// with the first drag or turn and stay up through a whole chain of turns, however fast — a drag that begins while
    /// the page before still settles or the canvas is still being put on its sheets keeps them up. Only when no drag
    /// and no turn is under way any more does the book settle: the canvas then shows what the page turner shows (it
    /// is moved after every turn that led somewhere, under the pictures) and the pictures go once it is drawn — or at
    /// once when the Pencil (or a drawing finger, a hand) comes down, so that writing is seen.
    struct TurnFlow: Equatable, Sendable {
        enum Phase: Equatable, Sendable {
            /// The book rests; no pictures.
            case idle
            /// A turn or a drag is under way (or one just ended and another is under way): pictures up.
            case turning
            /// Nothing under way any more: the pictures go once the canvas is drawn.
            case settling
        }

        enum Effect: Equatable, Sendable {
            /// Show the pictures (over the canvas).
            case showPictures
            /// Put the canvas on what the page turner shows now (under the pictures).
            case moveCanvas
            /// Wait until the canvas has drawn its sheets, then `canvasDrawn`.
            case waitForCanvas
            /// Take the pictures away.
            case hidePictures(animated: Bool)
        }

        private(set) var phase = Phase.idle
        /// The finger drags the curl.
        private(set) var dragging = false
        /// The page turner animates a turn (from its start to its end, also after the finger let go).
        private(set) var transitioning = false
        /// Counts the settlings: a wait for the canvas belongs to the latest one only.
        private(set) var settlement = 0

        /// The page turner may be given new pages now (not while it animates or a drag holds a page).
        var mayReseed: Bool { !transitioning && !dragging }
        /// Pictures are shown.
        var showsPictures: Bool { phase != .idle }

        mutating func dragBegan() -> [Effect] {
            dragging = true
            return turn()
        }

        mutating func dragEnded() -> [Effect] {
            dragging = false
            return settleIfDone()
        }

        mutating func transitionBegan() -> [Effect] {
            transitioning = true
            return turn()
        }

        /// A turn has ended; `moved`: it led to other pages (the canvas follows them at once, under the pictures).
        mutating func transitionFinished(moved: Bool) -> [Effect] {
            transitioning = false
            return (moved && phase != .idle ? [.moveCanvas] : []) + settleIfDone()
        }

        /// The canvas has drawn its sheets after the settlement `settlement`: the pictures go (if nothing began since).
        mutating func canvasDrawn(settlement: Int) -> [Effect] {
            guard phase == .settling, settlement == self.settlement else { return [] }
            phase = .idle
            return [.hidePictures(animated: true)]
        }

        /// A touch comes down. `writes`: the Pencil, a drawing finger or a hand — the canvas must be seen at once;
        /// a finger that may turn leaves the pictures up (it may begin the next turn).
        mutating func touchBegan(writes: Bool) -> [Effect] {
            guard writes, phase == .settling else { return [] }
            phase = .idle
            return [.hidePictures(animated: false)]
        }

        /// Everything dropped (another size, another document): no pictures.
        mutating func reset() -> [Effect] {
            let shown = phase != .idle
            phase = .idle
            dragging = false
            transitioning = false
            settlement += 1
            return shown ? [.hidePictures(animated: false)] : []
        }

        private mutating func turn() -> [Effect] {
            let was = phase
            phase = .turning
            settlement += 1
            return was == .turning ? [] : [.showPictures]
        }

        private mutating func settleIfDone() -> [Effect] {
            guard phase != .idle, !dragging, !transitioning else { return [] }
            phase = .settling
            settlement += 1
            return [.waitForCanvas]
        }
    }

    /// Where `rects` (layout coordinates) stand on screen when the book rests on what `shown` encloses: fitted into
    /// the viewport and in the middle of it, as the insets hold it. Returns the zoom and the rects on screen.
    static func restingRects(_ rects: [CGRect], shown: CGRect, viewport: Viewport) -> (zoom: CGFloat, rects: [CGRect]) {
        let zoom = fitZoom(sheet: shown.size, viewport: viewport)
        let roomWidth = viewport.size.width - 2 * viewport.side
        let roomHeight = viewport.size.height - viewport.top - viewport.bottom
        let origin = CGPoint(x: viewport.side + (roomWidth - shown.width * zoom) / 2,
                             y: viewport.top + (roomHeight - shown.height * zoom) / 2)
        let placed = rects.map { rect in
            CGRect(x: origin.x + (rect.minX - shown.minX) * zoom, y: origin.y + (rect.minY - shown.minY) * zoom,
                   width: rect.width * zoom, height: rect.height * zoom)
        }
        return (zoom, placed)
    }
}

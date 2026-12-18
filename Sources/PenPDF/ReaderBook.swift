//
//  ReaderBook.swift
//  PenPDF
//
//  "Ansicht: Buch" on the screen: the turning of the pages, the curtain that leaves only the shown sheets visible, and
//  the second page of a spread. The reader stays what it is — one canvas for the whole document, its sheets and ink
//  unchanged — and is held on one sheet at a time (zoom and insets, ReaderBookLogic.swift; Reader.swift). So writing,
//  erasing, the lasso, stickers, the ruler, scribbling to erase and zooming are the scroll view's own.
//
//  • Turning: UIKit's own page curl (UIPageViewController, .pageCurl) follows the finger — the page lifts at its right
//    edge going forward and comes back over from the left going back, can be held half turned and let go (it falls
//    back unless it was turned far enough or flicked). It turns pictures of the sheets (paper, print, stickers, ink;
//    the reader makes them, bookPicture) laid exactly over the sheets: while the book rests the turner is invisible
//    (alpha 0, no touches) and only its drag gesture lies on the reader's view (as in Apple's page-based app template);
//    when a turn begins the pictures show, when it has ended the canvas is put on the new sheets underneath and the
//    pictures go once those are drawn. The Pencil never turns (only finger touches reach the drag), nor a hand resting
//    on the glass (ReaderPalmGuard.allowsPageTurn), nor anything while the page is zoomed in or a mode needs the
//    fingers. With "Finger zeichnet" (or the ruler) two fingers turn; a tap at the screen's edge turns too (not while
//    one finger draws). With Reduce Motion the pages cross-fade instead.
//  • The curtain lies over the canvas: the background, moved up from under the sheets while the book is shown, with a
//    hole where the sheet is. The sheets above and below — and their ink, which the canvas draws — stay hidden.
//  • Held across, two pages lie side by side (ReaderBook.Spread): the sheet that takes the pen is the canvas's, the
//    other one is shown beside it by ReaderBookMirrorView — its own sheet view (moved there from under the canvas) and
//    a picture of its ink. A Pencil (or a drawing finger) that touches the other page hands it the pen before any
//    gesture sees the touch: the canvas is moved so that this sheet stands exactly where it was shown, and the one
//    before is shown beside it (ReaderBook.swappedOffset). Nothing moves on screen and the stroke lands where it
//    touched.
//

import PencilKit
import UIKit

/// Where the pages of an arrangement stand on screen while the book rests on it (the reader's view's coordinates).
struct ReaderBookResting {
    /// The sheet, or both pages of a spread and the gap between them.
    var pages: CGRect
    /// Each sheet shown.
    var sheets: [Int: CGRect]
    /// The sheets' corner radius on screen.
    var cornerRadius: CGFloat
}

/// A picture of a sheet for turning it: its paper colour, its paper with print and stickers, and its ink.
struct ReaderBookPicture {
    var fill: UIColor
    var paper: UIImage?
    var ink: UIImage?
}

/// What the turner needs of the reader.
@MainActor
protocol ReaderBookHost: AnyObject {
    /// The view the gestures lie on (the reader's root view).
    var bookContainer: UIView { get }
    /// The view controller the page turner is a child of.
    var bookParent: UIViewController { get }
    /// What the book shows now; nil while it is not shown.
    var bookArrangement: ReaderBook.Arrangement? { get }
    var bookSheetCount: Int { get }
    /// Where the pages of `arrangement` stand at rest; nil without a size.
    func bookResting(_ arrangement: ReaderBook.Arrangement) -> ReaderBookResting?
    /// A page may turn now (not zoomed in, no mode that needs the fingers, nothing being written); `touch` is a touch
    /// about to reach the turn's gestures, nil when a gesture is about to begin.
    func bookMayTurn(_ touch: UITouch?) -> Bool
    /// Turning takes two fingers (one draws or holds the ruler).
    var bookNeedsTwoFingers: Bool { get }
    /// The picture of sheet `index`, `width` points wide. `urgent`: made now where it is missing; otherwise what is
    /// missing is made later and the turner is told (pictureDidChange).
    func bookPicture(_ index: Int, width: CGFloat, urgent: Bool) -> ReaderBookPicture
    /// Shows `arrangement` on the canvas at once, sheet `active` taking the pen.
    func bookShow(_ arrangement: ReaderBook.Arrangement, active: Int)
    /// The canvas has drawn `sheets` (their tiles are there): the pictures over them may go.
    func bookCanvasDrawn(_ sheets: [Int]) -> Bool
    /// A touch begins, before any gesture sees it (UIKit asks every gesture whether it may see a touch before any of
    /// them sees it): a Pencil on the other page of a spread hands that page the pen.
    func bookTouchBegins(_ touch: UITouch)
    /// The pictures of a turn are shown (true) or gone again (false).
    func bookTurningChanged(_ turning: Bool)
}

@MainActor
final class ReaderBookTurner: NSObject, UIGestureRecognizerDelegate, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    weak var host: ReaderBookHost?

    /// The pictures of a turn, above the sheets and the page beside them; the reader lays it into its view. Takes no
    /// touches; invisible while the book rests.
    let overlay = UIView()

    private let observer = ReaderBookTouchObserver()
    private let tap = UITapGestureRecognizer()
    /// Turns with two fingers, and with Reduce Motion (then the pages cross-fade): not following the finger.
    private let swipe = UIPanGestureRecognizer()

    private var pages: UIPageViewController?
    private var pagesSpread = false
    /// The page curl's own drag, moved onto the reader's view.
    private weak var curlPan: UIPanGestureRecognizer?
    /// The pages the page turner was last given, to give them again only when something changed.
    private var shownStamp: Stamp?
    /// Every page made, to hand it its picture when that comes later.
    private let made = NSHashTable<ReaderBookPageController>.weakObjects()

    /// Where the turns stand (ReaderBook.TurnFlow): pictures up through a whole chain of turns, down once the last
    /// one has settled and the canvas is drawn.
    private var flow = ReaderBook.TurnFlow()
    /// A touch that may not turn is down (the Pencil, a hand, a finger while zoomed in): no curl until all are up.
    private var blocked = false
    /// Bumped whenever the page turner is dropped; callbacks of an older one change nothing.
    private var generation = 0
    /// Counts the curl's drags (the watch over a turn that never ends belongs to the last one).
    private var curlDrags = 0

    private struct Stamp: Equatable {
        var arrangement: ReaderBook.Arrangement
        var pages: CGRect
        var pictures: [ObjectIdentifier?]
    }

    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            if !isEnabled {
                teardown()
                apply(flow.reset())
                blocked = false
            }
            updateGestures()
        }
    }

    /// The pictures of a turn are shown (a page turning, or the canvas not yet drawn underneath).
    var isTurning: Bool { flow.showsPictures }

    /// Touches on the reader's view now, as the turner counts them.
    var touchesDown: Int { observer.touchCount }

    func attach(to view: UIView) {
        overlay.isUserInteractionEnabled = false
        overlay.backgroundColor = .clear
        overlay.isOpaque = false
        overlay.alpha = 0
        observer.delegate = self
        observer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        observer.onAllEnded = { [weak self] in
            guard let self else { return }
            self.blocked = false
            self.updateGestures()
        }
        observer.isEnabled = false
        view.addGestureRecognizer(observer)
        for recognizer in [swipe, tap] as [UIGestureRecognizer] {
            recognizer.delegate = self
            recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesBegan = false
            recognizer.delaysTouchesEnded = false
            recognizer.isEnabled = false
            view.addGestureRecognizer(recognizer)
        }
        swipe.addTarget(self, action: #selector(handleSwipe(_:)))
        swipe.maximumNumberOfTouches = 2
        tap.addTarget(self, action: #selector(handleTap(_:)))
        tap.numberOfTapsRequired = 1
        tap.numberOfTouchesRequired = 1
    }

    /// Which gestures may turn now: the curl's drag with one finger (no Reduce Motion), our own swipe with two fingers
    /// or with Reduce Motion, edge taps unless a finger draws. Cheap; call when any of that may have changed.
    func updateGestures() {
        // The observer only while the book is shown: the scroll view stays exactly as it was.
        if observer.isEnabled != isEnabled { observer.isEnabled = isEnabled }
        let twoFingers = host?.bookNeedsTwoFingers ?? false
        let reduce = UIAccessibility.isReduceMotionEnabled
        let curl = isEnabled && !blocked && !reduce && !twoFingers
        if let curlPan, curlPan.isEnabled != curl { curlPan.isEnabled = curl }
        let ownSwipe = isEnabled && (reduce || twoFingers)
        if swipe.isEnabled != ownSwipe { swipe.isEnabled = ownSwipe }
        let taps = isEnabled && !twoFingers
        if tap.isEnabled != taps { tap.isEnabled = taps }
    }

    /// Ends a turn under way at once (the reader is about to change what it shows: a new size, another page, another
    /// document). A turn still animating or held is dropped — the canvas still shows where the last turn led.
    func finishNow() {
        if !flow.mayReseed || flow.phase == .turning { teardown() }
        apply(flow.reset())
    }

    /// The page turner is made anew at the next turn (the arrangement or the size changed).
    func reset() {
        teardown()
        apply(flow.reset())
    }

    /// The picture of `sheet` has come: the pages showing it take it.
    func pictureDidChange(_ sheet: Int) {
        guard let host else { return }
        for page in made.allObjects where page.sheet == sheet {
            page.show(host.bookPicture(sheet, width: page.sheetWidth, urgent: false))
        }
    }

    /// Turns one page (one spread) forward (+1) or back (−1); false at either end or while no page may turn. Also
    /// while the turn before still settles (its pictures stay up and the next turn starts from them).
    @discardableResult
    func turnPage(_ direction: Int) -> Bool {
        guard isEnabled, let host, flow.mayReseed, flow.phase != .turning, host.bookMayTurn(nil),
              let arrangement = host.bookArrangement,
              let target = ReaderBook.target(of: arrangement, direction: direction, count: host.bookSheetCount) else { return false }
        let active = ReaderBook.activeSheet(of: target, direction: direction) ?? target.sheets.first ?? 0
        if UIAccessibility.isReduceMotionEnabled || host.bookContainer.window == nil {
            apply(flow.reset())
            crossFade(to: target, active: active, animated: host.bookContainer.window != nil)
            return true
        }
        guard prepare(), let pages else {
            apply(flow.reset())
            crossFade(to: target, active: active, animated: true)
            return true
        }
        var controllers = makeControllers(for: target, in: pages.view.frame, urgent: true)
        // One page, animated: the front to show and the back of the leaf that turns (forward: the one leaving,
        // back: the one arriving).
        if case .single = target, case let .single(current) = arrangement, direction >= 0, controllers.count == 2 {
            controllers[1] = page(face: ReaderBook.singleFace(sheet: current, back: true), sheet: current, arrangement: arrangement,
                                  origin: pages.view.frame.origin, width: pages.view.frame.width, back: true, urgent: true)
        }
        guard !controllers.isEmpty else { return false }
        apply(flow.transitionBegan())
        let turn = generation
        pages.setViewControllers(controllers, direction: direction >= 0 ? .forward : .reverse, animated: true) { [weak self] _ in
            guard let self, self.generation == turn else { return }
            self.turnEnded(direction: direction)
        }
        return true
    }

    // MARK: The page turner

    /// Makes the page turner for one page or a spread: its drag onto the reader's view (fingers only, one at a time),
    /// its taps off (the reader's own edge taps turn).
    private func build(spread: Bool) {
        teardown()
        guard let host else { return }
        let spine: UIPageViewController.SpineLocation = spread ? .mid : .min
        let pages = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal,
                                         options: [.spineLocation: NSNumber(value: spine.rawValue)])
        // Every leaf has two sides: two pages side by side are front and back of the leaves; one page has a back of its
        // own (its paper's colour — UIKit's own back of a one-sided page is a white wash of the front, untinted).
        pages.isDoubleSided = true
        pages.dataSource = self
        pages.delegate = self
        let parent = host.bookParent
        parent.addChild(pages)
        pages.view.backgroundColor = .clear
        pages.view.isOpaque = false
        pages.view.autoresizingMask = []
        overlay.addSubview(pages.view)
        pages.didMove(toParent: parent)
        for recognizer in pages.gestureRecognizers {
            if let pan = recognizer as? UIPanGestureRecognizer, curlPan == nil {
                pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
                pan.maximumNumberOfTouches = 1
                pan.addTarget(self, action: #selector(handleCurl(_:)))
                host.bookContainer.addGestureRecognizer(pan)
                curlPan = pan
            } else {
                recognizer.isEnabled = false
            }
        }
        self.pages = pages
        pagesSpread = spread
        shownStamp = nil
        updateGestures()
    }

    /// Takes the page turner away (and its drag off the reader's view); what it was doing is forgotten.
    private func teardown() {
        generation += 1
        shownStamp = nil
        if let curlPan {
            curlPan.removeTarget(self, action: nil)
            curlPan.view?.removeGestureRecognizer(curlPan)
        }
        curlPan = nil
        if let pages {
            pages.dataSource = nil
            pages.delegate = nil
            pages.willMove(toParent: nil)
            pages.view.removeFromSuperview()
            pages.removeFromParent()
        }
        pages = nil
    }

    /// Gives the page turner the pages the book shows now, laid exactly over the sheets (again only if anything
    /// changed); made first if needed. Never while it animates a turn or a drag holds a page (TurnFlow.mayReseed):
    /// it would be torn out of its turn. False while that cannot be (no size, the book not shown).
    @discardableResult
    private func prepare() -> Bool {
        guard isEnabled, let host, flow.mayReseed, flow.phase != .turning, let arrangement = host.bookArrangement,
              let resting = host.bookResting(arrangement), resting.pages.width > 1, resting.pages.height > 1 else { return false }
        if pages == nil || pagesSpread != arrangement.isSpread { build(spread: arrangement.isSpread) }
        guard let pages else { return false }
        if overlay.frame != host.bookContainer.bounds { overlay.frame = host.bookContainer.bounds }
        let pictures = arrangement.sheets.map { host.bookPicture($0, width: resting.sheets[$0]?.width ?? 0, urgent: true) }
        let stamp = Stamp(arrangement: arrangement, pages: resting.pages,
                          pictures: pictures.flatMap { [$0.paper.map(ObjectIdentifier.init), $0.ink.map(ObjectIdentifier.init)] })
        guard stamp != shownStamp || pages.viewControllers?.isEmpty ?? true else { return true }
        if pages.view.frame != resting.pages { pages.view.frame = resting.pages }
        var controllers = makeControllers(for: arrangement, in: resting.pages, urgent: true)
        // One page at rest: UIKit takes the front alone (it asks the data source for the back when a turn starts);
        // front and back together are only for an animated turn.
        if !arrangement.isSpread { controllers = Array(controllers.prefix(1)) }
        guard !controllers.isEmpty else { return false }
        pages.setViewControllers(controllers, direction: .forward, animated: false)
        shownStamp = stamp
        return true
    }

    /// The pages of `arrangement` for a page turner whose view lies at `frame`: each sheet where it rests on screen
    /// (one page: its front and its back).
    private func makeControllers(for arrangement: ReaderBook.Arrangement, in frame: CGRect, urgent: Bool) -> [ReaderBookPageController] {
        switch arrangement {
        case let .single(index):
            return [page(face: ReaderBook.singleFace(sheet: index, back: false), sheet: index, arrangement: arrangement,
                         origin: frame.origin, width: frame.width, back: false, urgent: urgent),
                    page(face: ReaderBook.singleFace(sheet: index, back: true), sheet: index, arrangement: arrangement,
                         origin: frame.origin, width: frame.width, back: true, urgent: urgent)]
        case let .spread(spread):
            let faces = ReaderBook.faces(of: spread)
            return [page(face: faces.left, sheet: spread.left, arrangement: arrangement, origin: frame.origin,
                         width: frame.width / 2, back: false, urgent: urgent),
                    page(face: faces.right, sheet: spread.right, arrangement: arrangement,
                         origin: CGPoint(x: frame.midX, y: frame.minY), width: frame.width / 2, back: false, urgent: urgent)]
        }
    }

    /// One page: `face` as the page turner counts it, the sheet on it (nil: an empty page — nothing on it, the reader's
    /// background shows through), placed from `origin` (the page's top left corner on screen, `width` wide); `back`:
    /// the sheet's back (one-page view), mirrored across the page.
    private func page(face: Int, sheet: Int?, arrangement: ReaderBook.Arrangement, origin: CGPoint, width: CGFloat,
                      back: Bool, urgent: Bool) -> ReaderBookPageController {
        var rect: CGRect?
        var radius: CGFloat = 0
        var picture: ReaderBookPicture?
        if let sheet, let host, let resting = host.bookResting(arrangement), let shown = resting.sheets[sheet] {
            let placed = shown.offsetBy(dx: -origin.x, dy: -origin.y)
            rect = back ? ReaderBook.backRect(placed, pageWidth: width) : placed
            radius = resting.cornerRadius
            picture = host.bookPicture(sheet, width: shown.width, urgent: urgent)
        }
        let spine = sheet.map { ReaderBook.spineEdge(of: $0, in: arrangement) } ?? .none
        let page = ReaderBookPageController(face: face, sheet: sheet, rect: rect, cornerRadius: radius, spine: spine, back: back)
        if let picture { page.show(picture) }
        made.add(page)
        return page
    }

    /// The page of `face` for a turn under way: what lies behind the turning page, or on its back. Its picture is made
    /// now if it is not there yet (in a fast chain of turns the next pages may not be ready): a short wait rather than
    /// a blank page that fills in while it turns.
    private func page(face: Int) -> ReaderBookPageController? {
        guard isEnabled, let host, let frame = pages?.view.frame else { return nil }
        let count = host.bookSheetCount
        if pagesSpread {
            guard face >= 0, face < ReaderBook.faceCount(sheets: count) else { return nil }
            let spread = ReaderBook.spread(ofFace: face, count: count)
            let origin = face % 2 == 0 ? frame.origin : CGPoint(x: frame.midX, y: frame.minY)
            return page(face: face, sheet: ReaderBook.sheet(ofFace: face, count: count), arrangement: .spread(spread),
                        origin: origin, width: frame.width / 2, back: false, urgent: true)
        }
        guard let shown = ReaderBook.sheet(ofSingleFace: face, count: count) else { return nil }
        return page(face: face, sheet: shown.sheet, arrangement: .single(shown.sheet), origin: frame.origin, width: frame.width,
                    back: shown.back, urgent: true)
    }

    /// What the page turner shows now (read from its pages: in one-page view the front among them).
    private func shownArrangement() -> ReaderBook.Arrangement? {
        guard let host, let shown = pages?.viewControllers?.compactMap({ $0 as? ReaderBookPageController }), let first = shown.first else { return nil }
        let count = host.bookSheetCount
        if pagesSpread { return .spread(ReaderBook.spread(ofFace: first.face, count: count)) }
        guard let front = shown.first(where: { !$0.isBack }) ?? shown.first,
              let sheet = ReaderBook.sheet(ofSingleFace: front.face, count: count) else { return nil }
        return .single(sheet.sheet)
    }

    func pageViewController(_ pageViewController: UIPageViewController,
                            viewControllerBefore viewController: UIViewController) -> UIViewController? {
        guard pageViewController === pages, let shown = viewController as? ReaderBookPageController else { return nil }
        return page(face: shown.face - 1)
    }

    func pageViewController(_ pageViewController: UIPageViewController,
                            viewControllerAfter viewController: UIViewController) -> UIViewController? {
        guard pageViewController === pages, let shown = viewController as? ReaderBookPageController else { return nil }
        return page(face: shown.face + 1)
    }

    func pageViewController(_ pageViewController: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) {
        guard pageViewController === pages else { return }
        apply(flow.transitionBegan())
    }

    func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
                            previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        guard pageViewController === pages else { return }
        turnEnded(direction: nil)
    }

    /// A turn of the page turner has ended (completed or fallen back). Where it led is read from what the page turner
    /// shows now — never counted along — and the canvas follows it under the pictures; the pictures stay up while
    /// another drag or turn is under way.
    private func turnEnded(direction: Int?) {
        guard let host else { return }
        guard let shown = shownArrangement(), let before = host.bookArrangement else {
            apply(flow.reset())
            return
        }
        let moved = shown != before
        if moved {
            let forward = direction.map { $0 >= 0 } ?? ((shown.sheets.first ?? 0) > (before.sheets.first ?? 0))
            pendingShow = (shown, ReaderBook.activeSheet(of: shown, direction: forward ? 1 : -1) ?? shown.sheets.first ?? 0)
        }
        apply(flow.transitionFinished(moved: moved))
    }

    /// Where the last turn led, for the canvas to follow (TurnFlow.Effect.moveCanvas).
    private var pendingShow: (arrangement: ReaderBook.Arrangement, active: Int)?

    // MARK: Showing and settling

    /// Carries out what the course of turns asks for.
    private func apply(_ effects: [ReaderBook.TurnFlow.Effect]) {
        for effect in effects {
            switch effect {
            case .showPictures:
                overlay.layer.removeAllAnimations()
                overlay.alpha = 1
                host?.bookTurningChanged(true)
            case .moveCanvas:
                if let show = pendingShow {
                    pendingShow = nil
                    shownStamp = nil
                    host?.bookShow(show.arrangement, active: show.active)
                }
            case .waitForCanvas:
                waitForCanvas(since: CACurrentMediaTime(), settlement: flow.settlement, turn: generation)
            case let .hidePictures(animated):
                pendingShow = nil
                if animated, overlay.alpha > 0 {
                    UIView.animate(withDuration: 0.12, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                        self.overlay.alpha = 0
                    }
                } else {
                    overlay.layer.removeAllAnimations()
                    overlay.alpha = 0
                }
                host?.bookTurningChanged(false)
                // The page turner is given the pages now shown (not within the touch that may have ended the turns).
                DispatchQueue.main.async { [weak self] in self?.preparePages() }
            }
        }
    }

    /// Looks every frame or two whether the canvas has drawn the sheets it now shows (at least a moment, at most half
    /// a second); a drag or turn begun meanwhile makes it moot (TurnFlow.settlement).
    private func waitForCanvas(since start: CFTimeInterval, settlement: Int, turn: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            guard let self, self.generation == turn, self.flow.phase == .settling, self.flow.settlement == settlement else { return }
            let elapsed = CACurrentMediaTime() - start
            let sheets = self.host?.bookArrangement?.sheets ?? []
            if elapsed > 0.5 || (elapsed > 0.08 && (self.host?.bookCanvasDrawn(sheets) ?? true)) {
                self.apply(self.flow.canvasDrawn(settlement: settlement))
            } else {
                self.waitForCanvas(since: start, settlement: settlement, turn: turn)
            }
        }
    }

    /// Reduce Motion (or no page turner): the new pages cross-fade with the old ones; writing may go on at once.
    private func crossFade(to arrangement: ReaderBook.Arrangement, active: Int, animated: Bool) {
        guard let host else { return }
        let container = host.bookContainer
        guard animated else {
            host.bookShow(arrangement, active: active)
            return
        }
        UIView.transition(with: container, duration: 0.25, options: [.transitionCrossDissolve, .allowUserInteraction]) {
            // Only the cross-fade animates: the zoom, the offset and the views take their new places at once.
            UIView.performWithoutAnimation { host.bookShow(arrangement, active: active) }
        }
    }

    // MARK: Gestures

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === observer {
            touchBegins(touch)
            return true
        }
        guard isEnabled, let host, flow.phase != .turning, flow.mayReseed, host.bookMayTurn(touch) else { return false }
        if gestureRecognizer === tap {
            guard !host.bookNeedsTwoFingers else { return false }
            let width = host.bookContainer.bounds.width
            return ReaderBook.edgeDirection(x: touch.location(in: host.bookContainer).x, width: width) != nil
        }
        return true
    }

    /// Every touch, before any gesture sees it. The Pencil, a drawing finger or a hand takes the pictures of a settling
    /// turn away at once (writing must be seen); a finger that may turn leaves them up, so that the next turn of a
    /// chain starts from them. The other page of a spread takes the pen if this is a Pencil on it (only while the book
    /// rests). A finger that may turn finds the page turner given the pages shown now (unless a turn holds it);
    /// anything else holds the curl until all touches are up.
    private func touchBegins(_ touch: UITouch) {
        guard isEnabled, let host else { return }
        // A second finger before any page turns is a pinch or a tap of two fingers, never a turn.
        let alone = observer.touchCount == 0 || flow.phase == .turning
        let mayCurl = touch.type == .direct && alone && host.bookMayTurn(touch)
        apply(flow.touchBegan(writes: !mayCurl || host.bookNeedsTwoFingers))
        if flow.phase == .idle { host.bookTouchBegins(touch) }
        if mayCurl {
            // Not made here (that would add its drag to the view while UIKit gathers the gestures for this touch):
            // only given the pages shown now (preparePages made it beforehand).
            if let arrangement = host.bookArrangement, pages != nil, pagesSpread == arrangement.isSpread { prepare() }
        } else if !blocked {
            // The Pencil, a hand, a finger while zoomed in or in a mode: no curl (one under way falls back).
            blocked = true
            updateGestures()
        }
    }

    /// Makes the page turner for what the book shows now and gives it its pages (after the book changed what it
    /// shows; never from within a touch). Not while a turn holds it.
    func preparePages() {
        guard isEnabled, flow.phase == .idle else { return }
        prepare()
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard isEnabled, let host, flow.phase != .turning, flow.mayReseed, host.bookMayTurn(nil) else { return false }
        if gestureRecognizer === swipe {
            let fingers = swipe.numberOfTouches
            guard fingers == (host.bookNeedsTwoFingers ? 2 : 1) else { return false }
            let velocity = swipe.velocity(in: host.bookContainer), translation = swipe.translation(in: host.bookContainer)
            guard ReaderBook.beginsTurn(velocity: velocity, translation: translation), let arrangement = host.bookArrangement else { return false }
            let direction = ReaderBook.direction(translationX: translation.x, velocityX: velocity.x)
            return ReaderBook.target(of: arrangement, direction: direction, count: host.bookSheetCount) != nil
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // The observer stands in nobody's way; the touch observers and the multi-finger taps see everything anyway.
        if gestureRecognizer === observer { return true }
        return otherGestureRecognizer is ReaderTouchStream || otherGestureRecognizer is UITapGestureRecognizer
            || otherGestureRecognizer === observer
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, let host else { return }
        let x = recognizer.location(in: host.bookContainer).x
        guard let direction = ReaderBook.edgeDirection(x: x, width: host.bookContainer.bounds.width) else { return }
        turnPage(direction)
    }

    /// Two fingers, or Reduce Motion: a swipe sideways turns the page as a whole (it does not follow the fingers).
    @objc private func handleSwipe(_ recognizer: UIPanGestureRecognizer) {
        guard recognizer.state == .began, let host else { return }
        let translation = recognizer.translation(in: host.bookContainer), velocity = recognizer.velocity(in: host.bookContainer)
        recognizer.isEnabled = false
        recognizer.isEnabled = true
        turnPage(ReaderBook.direction(translationX: translation.x, velocityX: velocity.x))
    }

    /// The curl's drag (the page turner turns the page itself; this keeps the pictures up while it lasts): a hand laid
    /// down meanwhile, a pinch or anything else that stops turning lets the page fall back.
    @objc private func handleCurl(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            curlDrags += 1
            guard isEnabled, !blocked, let host, host.bookMayTurn(nil) else {
                cancel(recognizer)
                return
            }
            apply(flow.dragBegan())
        case .changed:
            if blocked || !(host?.bookMayTurn(nil) ?? false) { cancel(recognizer) }
        case .ended, .cancelled, .failed:
            guard flow.dragging else { return }
            // Looked at a moment later, when the page turner has acted on the end of the drag (it lets the page
            // settle or fall back, and tells when that is done): a drag that turned nothing (at either end of the
            // book) settles at once.
            let turn = generation, drag = curlDrags
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == turn, self.curlDrags == drag else { return }
                self.apply(self.flow.dragEnded())
            }
            // Should the page turner never tell (a transition it dropped), the pictures do not stay for good: two
            // seconds after the last drag let go (a page falls or settles in a fraction of that).
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.generation == turn, self.curlDrags == drag, self.flow.phase == .turning,
                      !self.flow.dragging else { return }
                self.recoverStuckTurn()
            }
        default:
            break
        }
    }

    private func cancel(_ recognizer: UIGestureRecognizer) {
        guard recognizer.isEnabled else { return }
        recognizer.isEnabled = false
        recognizer.isEnabled = !blocked
        updateGestures()
    }

    /// A turn whose end never came: the canvas is put where the page turner stands, and the turner made anew.
    private func recoverStuckTurn() {
        guard let host else { return }
        let shown = shownArrangement()
        let before = host.bookArrangement
        teardown()
        apply(flow.reset())
        if let shown, shown != before {
            let forward = (shown.sheets.first ?? 0) > (before?.sheets.first ?? 0)
            host.bookShow(shown, active: ReaderBook.activeSheet(of: shown, direction: forward ? 1 : -1) ?? shown.sheets.first ?? 0)
        }
    }
}

/// One page of the page turner: transparent, with the sheet's picture where the sheet rests on screen (none for an
/// empty page of a spread: the reader's background shows through it), or the back of a sheet in one-page view.
@MainActor
final class ReaderBookPageController: UIViewController {
    /// The page as the page turner counts it: ReaderBook.singleFace in one-page view, the face in double-page view.
    let face: Int
    let sheet: Int?
    /// The back of the sheet (one-page view): its paper, the print faintly showing through, mirrored.
    let isBack: Bool
    private let rect: CGRect?
    private let cornerRadius: CGFloat
    private let spine: ReaderBook.SpineEdge
    private var pageView: ReaderBookPageView?
    private var picture: ReaderBookPicture?

    /// The picture's width on screen (points).
    var sheetWidth: CGFloat { rect?.width ?? 0 }

    init(face: Int, sheet: Int?, rect: CGRect?, cornerRadius: CGFloat, spine: ReaderBook.SpineEdge, back: Bool) {
        self.face = face
        self.sheet = sheet
        self.rect = rect
        self.cornerRadius = cornerRadius
        self.spine = spine
        isBack = back
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let root = UIView()
        root.backgroundColor = .clear
        root.isOpaque = false
        root.isUserInteractionEnabled = false
        view = root
        guard let rect else { return }
        let page = ReaderBookPageView(frame: rect, cornerRadius: cornerRadius, spine: spine, back: isBack)
        root.addSubview(page)
        pageView = page
        if let picture { page.show(picture) }
    }

    func show(_ picture: ReaderBookPicture) {
        self.picture = picture
        pageView?.show(picture)
    }
}

/// A sheet's picture: its paper colour under its paper and its ink, with the sheet's corners as on screen (the same
/// outline, ReaderSheetView.outline: square at the spine of a spread). The back of a sheet is its paper colour (tinted
/// or dark like the front) with the front faintly showing through, mirrored.
final class ReaderBookPageView: UIView {
    private let paper = UIImageView()
    private let ink = UIImageView()
    private let outline = CAShapeLayer()
    private let radius: CGFloat
    private let spine: ReaderBook.SpineEdge

    /// How much of the front shows through on the back.
    private static let showThrough: CGFloat = 0.12

    init(frame: CGRect, cornerRadius: CGFloat, spine: ReaderBook.SpineEdge, back: Bool) {
        radius = cornerRadius
        self.spine = spine
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .white
        layer.mask = outline
        for image in [paper, ink] {
            image.contentMode = .scaleToFill
            image.frame = bounds
            image.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            if back {
                image.alpha = Self.showThrough
                image.transform = CGAffineTransform(scaleX: -1, y: 1)
            }
            addSubview(image)
        }
        updateOutline()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateOutline()
    }

    private func updateOutline() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outline.frame = bounds
        outline.path = ReaderSheetView.outline(bounds, radius: radius, spine: spine)
        CATransaction.commit()
    }

    func show(_ picture: ReaderBookPicture) {
        backgroundColor = picture.fill
        paper.image = picture.paper
        ink.image = picture.ink
    }
}

/// Counts the touches on the reader's view and asks about each new one before any gesture sees it (its delegate's
/// shouldReceive); never recognises, never holds anything back.
final class ReaderBookTouchObserver: UIGestureRecognizer {
    var onAllEnded: (() -> Void)?
    private(set) var touchCount = 0

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        // Fingers and the Pencil at the same time (a hand resting while the Pencil writes).
        requiresExclusiveTouchType = false
    }

    convenience init() {
        self.init(target: nil, action: nil)
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        touchCount += touches.count
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        lift(touches.count)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        lift(touches.count)
    }

    override func reset() {
        super.reset()
        if touchCount > 0 {
            touchCount = 0
            onAllEnded?()
        }
    }

    private func lift(_ count: Int) {
        touchCount = max(0, touchCount - count)
        guard touchCount == 0 else { return }
        onAllEnded?()
        // Never recognised: UIKit resets it for the next touches.
        state = .failed
    }
}

/// The other page of a spread, beside the sheet that takes the pen: its own sheet view (the reader moves it here from
/// under the canvas, so its tiles and corners are the same), a picture of its ink above it and its marks above that.
/// In layout coordinates like the underlay, shifted from where the sheet lies in the document to its place beside
/// the active one. Takes no touches (a Pencil on it hands it the pen first, ReaderBookHost.bookTouchBegins).
final class ReaderBookMirrorView: UIView {
    private let content = UIView()
    /// The sheet's view (ReaderSheetView), its ink, and its overlay (ReaderSheetOverlayView), in this order.
    let sheets = UIView()
    private let ink = UIImageView()
    let marks = UIView()
    /// What the ink picture shows (the reader's key for it).
    private(set) var inkKey: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true
        isUserInteractionEnabled = false
        content.layer.anchorPoint = .zero
        content.isUserInteractionEnabled = false
        addSubview(content)
        ink.contentMode = .scaleToFill
        for view in [sheets, ink, marks] as [UIView] {
            view.isUserInteractionEnabled = false
            content.addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Layout point p of the document appears at (p + shift) · zoom − offset.
    func sync(zoom: CGFloat, offset: CGPoint, shift: CGPoint) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let transform = CGAffineTransform(scaleX: zoom, y: zoom)
        if content.transform != transform { content.transform = transform }
        let position = CGPoint(x: shift.x * zoom - offset.x, y: shift.y * zoom - offset.y)
        if content.layer.position != position { content.layer.position = position }
    }

    /// Leaves out `rect` (own coordinates: the sheet that takes the pen), so that nothing of the page beside it — the
    /// soft light around a dark sheet — lies over it at the spine.
    func exclude(_ rect: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let mask = (layer.mask as? CAShapeLayer) ?? {
            let shape = CAShapeLayer()
            shape.fillRule = .evenOdd
            layer.mask = shape
            return shape
        }()
        mask.frame = bounds
        let path = CGMutablePath()
        path.addRect(bounds.insetBy(dx: -2, dy: -2))
        if !rect.isNull, rect.width > 0, rect.height > 0 { path.addRect(rect) }
        mask.path = path
    }

    /// The ink of the sheet shown, at `frame` (its frame in the document); nil key: none.
    func setInk(_ image: UIImage?, frame: CGRect, key: String?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ink.image = image
        if ink.frame != frame { ink.frame = frame }
        inkKey = key
        CATransaction.commit()
    }

    /// Where the ink picture lies (the sheet it was made for).
    var inkFrame: CGRect { ink.frame }
}

/// The background over the canvas while the book is shown, with a hole where the sheet is: what lies around the
/// sheet (the sheets before and after it and their ink) stays hidden. Takes no touches. Holds the reader's background
/// view itself meanwhile (ReaderBackdropView), so a picture or the glow lies around the sheet as before, and a soft
/// light around the hole when the sheets are dark.
final class ReaderBookCurtain: UIView {
    private let hole = CAShapeLayer()
    private let halo = CALayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        hole.fillRule = .evenOdd
        layer.mask = hole
        halo.shadowOffset = .zero
        halo.shadowOpacity = 0
        layer.addSublayer(halo)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The sheet on screen (own coordinates; .null: none — the curtain closes), its corner radius, its edge at the
    /// spine of a spread (square there), and the light around it (nil: none).
    func setPage(_ rect: CGRect, radius: CGFloat, spine: ReaderBook.SpineEdge = .none, halo color: UIColor?, haloRadius: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        hole.frame = bounds
        let path = CGMutablePath()
        path.addRect(bounds.insetBy(dx: -2, dy: -2))
        let shown = rect.isNull ? .zero : rect
        // The same outline as the sheet's own corners (ReaderSheetView.outline).
        let page = ReaderSheetView.outline(shown, radius: radius, spine: rect.isNull ? .none : spine)
        path.addPath(page)
        hole.path = path
        halo.frame = bounds
        if let color, haloRadius > 0, !rect.isNull {
            // Above the background, below nothing: the shadow of the hole's shape, which itself stays clear.
            if halo.superlayer !== layer || layer.sublayers?.last !== halo { layer.addSublayer(halo) }
            halo.shadowPath = page
            halo.shadowColor = color.cgColor
            halo.shadowRadius = haloRadius
            halo.shadowOpacity = 1
        } else {
            halo.shadowOpacity = 0
            halo.shadowPath = nil
        }
    }

    override func didAddSubview(_ subview: UIView) {
        super.didAddSubview(subview)
        // The light lies above the background view.
        layer.addSublayer(halo)
    }
}

// MARK: - Pictures

enum ReaderBookPaper {
    /// A sheet's paper as the screen shows it, `pixelWidth` pixels wide: its print (and the PDF's own annotations, as
    /// the tiles draw them), tinted ("Papierfarbe wärmer") or dark (its photos kept) like the tiles, and the stickers
    /// above (a sticker covering the page dark too, as ReaderSheetView shows it). Any thread.
    nonisolated static func image(painter: ReaderSheetPainter, sheet: ReaderSheet, directory: URL, pixelWidth: Int,
                                  scale: CGFloat, tint: Double, dark: Bool) -> UIImage? {
        let size = painter.size
        guard size.width > 0, size.height > 0, pixelWidth > 0, scale > 0 else { return nil }
        var perPoint = CGFloat(pixelWidth) / size.width
        // A very tall sheet (room inserted) stays within a bitmap the GPU takes.
        perPoint = min(perPoint, 8192 / size.height, 4096 / size.width)
        let width = max(1, Int((size.width * perPoint).rounded())), height = max(1, Int((size.height * perPoint).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        // The sheet in points, y down from its top (its first row in memory is the top).
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(width) / size.width, y: -CGFloat(height) / size.height)
        let sheetRect = CGRect(origin: .zero, size: size)
        painter.draw(in: context, clip: sheetRect, annotations: true)
        if let pixels = context.data {
            if dark {
                let keep = ReaderInvert.pixelRects(painter.keptPhotoRects(), clip: sheetRect, width: width, height: height)
                ReaderInvert.Table(tint: tint).apply(to: pixels, width: width, height: height, bytesPerRow: context.bytesPerRow,
                                                     order: .bgra, keep: keep)
            } else {
                PaperTint.Table(strength: tint).apply(to: pixels, width: width, height: height, bytesPerRow: context.bytesPerRow,
                                                      order: .bgra)
            }
        }
        let unit = Double(size.width)
        let stickers = sheet.stickers.compactMap { sticker -> ReaderStickerArt.Placed? in
            let rect = CGRect(x: (sticker.x - sticker.width / 2) * unit, y: (sticker.y - sticker.height / 2) * unit,
                              width: sticker.width * unit, height: sticker.height * unit)
            let picture = dark && ReaderInvert.stickerIsPage(rect, sheet: size)
                ? ReaderStickerArt.darkImage(sticker.image, in: directory, tint: tint) ?? ReaderStickerArt.image(sticker.image, in: directory)
                : ReaderStickerArt.image(sticker.image, in: directory)
            return picture.map { ReaderStickerArt.Placed(rect: rect, image: $0) }
        }
        if !stickers.isEmpty {
            context.saveGState()
            context.clip(to: sheetRect)
            ReaderStickerArt.draw(stickers, in: context, clip: sheetRect)
            context.restoreGState()
        }
        guard let image = context.makeImage() else { return nil }
        return UIImage(cgImage: image, scale: max(scale, 1), orientation: .up)
    }
}

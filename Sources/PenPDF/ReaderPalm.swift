//
//  ReaderPalm.swift
//  PenPDF
//
//  Keeps the hand that holds the Pencil from moving the document (setting "Handballen ignorieren", on by default):
//  • a touch that is too large for a fingertip, or larger than one and begins while the Pencil writes, or begins right
//    beside the tip in the instant between two strokes, never reaches scrolling and zooming (other fingers still do);
//    a touch that grows too large while it scrolls stops the scrolling. With the Pencil off the glass — hovering in
//    the same hand or just lifted — a finger scrolls;
//  • while the Pencil touches the screen, scrolling and zooming do not begin (a fingertip that came down meanwhile
//    and lay still scrolls once it is lifted); when it touches down, a drag or glide of the page stops, and goes back
//    to where it began when the hand that holds the Pencil made it — the contact that moved the page still lies on
//    it, or a suspect one was lifted just before;
//  • a quick movement whose touch the system cancels (a palm after all, going home) is taken back.
//  The decisions are PalmLogic's (PalmLogic.swift); this file feeds it with what UIKit reports. Hover (iPadOS 16.1+)
//  decides nothing; it is shown in the diagnostics. With the setting `ReaderPalmGuard.diagnosticsKey` on, a corner of
//  the reader shows what the guard saw and decided, with the rule that decided it.
//

import PencilKit
import UIKit
import UIKit.UIGestureRecognizerSubclass

@MainActor
final class ReaderPalmGuard: NSObject {
    /// UserDefaults key of the diagnostics in a corner of the reader (off unless switched on in the settings).
    static let diagnosticsKey = "palmDiagnostics"
    /// After the guard has put the page somewhere, a glide UIKit still starts for that drag is cut short (seconds).
    private static let glideCut: TimeInterval = 0.25

    private weak var canvas: ReaderCanvasView?
    /// Sees every touch on the canvas, finger or Pencil, without taking part in any gesture.
    private let observer = ReaderTouchStream()
    /// The Pencil hovering over the canvas.
    private let hover = ReaderPencilHover(target: nil, action: nil)

    /// The Pencil's touches on the canvas, held weakly: a touch's own phase says whether it is still down, so a lost
    /// end cannot leave the Pencil "writing" for good.
    private var pencils: [ObjectIdentifier: PencilTouch] = [:]
    /// When and where the Pencil last touched the screen (window coordinates).
    private var pencilTouched: (time: TimeInterval, location: CGPoint)?
    /// The hover under way is the Pencil's (a pointer hovers too, without height and tilt).
    private var hoverIsPencil = false
    /// When and where the Pencil was last seen hovering, and when and where its hover last moved.
    private var pencilHovered: (time: TimeInterval, location: CGPoint)?
    private var hoverMoved: (time: TimeInterval, location: CGPoint)?
    /// A Pencil touch first seen by the canvas's own scrolling or zooming: its arrival is dealt with at its next
    /// report, which comes in the same event — not inside their own question.
    private var pendingArrival: ObjectIdentifier?
    /// Finger touches on the canvas and what they were taken for.
    private var fingers: [ObjectIdentifier: Finger] = [:]
    /// The document's last movement by fingers, until the Pencil touches down.
    private var movement: Movement?
    /// Where the guard last put the page, and until when a glide UIKit still starts ends there (glideCut).
    private var held: (offset: CGPoint, until: TimeInterval)?

    /// What the guard saw and decided, while the diagnostics are on.
    private var diagnostics: ReaderPalmDiagnosticsView?
    /// Numbers the touches in the diagnostics.
    private var touchCount = 0
    /// Where the Pencil's cap end pointed when it was last seen (only kept for the diagnostics).
    private var pencilAzimuth: CGVector?

    private struct PencilTouch {
        weak var touch: UITouch?
        /// `UITouch.timestamp` when it began: UIKit reuses touch objects, this tells a new touch from an old entry.
        var stamp: TimeInterval
    }

    private struct Finger {
        weak var touch: UITouch?
        var kind: PalmLogic.Kind
        /// `UITouch.timestamp` when it began (see PencilTouch.stamp).
        var stamp: TimeInterval
        /// System uptime when it began, and where.
        var began: TimeInterval
        var start: CGPoint
        /// Where it is now, and the farthest it got from where it began (window coordinates).
        var location: CGPoint
        var travel: CGFloat = 0
        /// Where it was when the movement under way began (or it began, if later), and the farthest it got from there.
        var moveStart: CGPoint
        var moveTravel: CGFloat = 0
        /// The largest it has been, at the low end of its tolerance, and the radius and tolerance then.
        var lowEnd: CGFloat
        var peak: (radius: CGFloat, tolerance: CGFloat)
        /// Let scroll, but it may be the hand all the same (PalmLogic.isSuspect).
        var suspect: Bool
        /// Handed to the canvas's scrolling, which has not been made to let go of it since.
        var scrolls = false
        /// It moved the page in the movement under way (`moveTravel`).
        var moved = false
        /// Its number in the diagnostics.
        var number: Int
    }

    private struct Movement {
        /// The content offset before the movement, and the zoom it belongs to.
        var origin: CGPoint
        var zoom: CGFloat
        var began: TimeInterval
        var ended: TimeInterval?
        var suspectLifted: PalmLogic.Lift?
    }

    /// The setting, read at every decision: a change in the settings applies at once.
    private var isEnabled: Bool {
        UserDefaults.standard.object(forKey: ConfigStore.Key.palmRejection) as? Bool ?? true
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func attach(to canvas: ReaderCanvasView) {
        self.canvas = canvas
        observer.delegate = self
        observer.onBegan = { [weak self] touch in self?.noteBeginning(touch) }
        observer.onMoved = { [weak self] touch in self?.touchMoved(touch) }
        observer.onEnded = { [weak self] touch in self?.touchEnded(touch) }
        observer.onReset = { [weak self] in self?.fingers.removeAll() }
        canvas.addGestureRecognizer(observer)
        hover.addTarget(self, action: #selector(handleHover(_:)))
        hover.cancelsTouchesInView = false
        hover.delaysTouchesEnded = false
        hover.delegate = self
        canvas.addGestureRecognizer(hover)
        canvas.allowsTouch = { [weak self] recognizer, touch in self?.allows(touch, for: recognizer) ?? true }
    }

    // MARK: Reports from the reader

    /// A finger began to move the document (scrollViewWillBeginDragging).
    func dragBegan() {
        guard let canvas else { return }
        held = nil
        movement = Movement(origin: canvas.contentOffset, zoom: canvas.zoomScale, began: now)
        // What a finger moves from here on moves the page: a resting palm that only stirred before does not count.
        for (id, var finger) in fingers {
            finger.moveStart = finger.location
            finger.moveTravel = 0
            finger.moved = false
            fingers[id] = finger
        }
    }

    /// The fingers that moved the document let go (scrollViewDidEndDragging).
    func dragEnded() {
        if movement != nil, movement?.ended == nil { movement?.ended = now }
    }

    /// The fingers leave the page with this target for its glide (scrollViewWillEndDragging): right after the guard
    /// stopped the page or put it back, the glide ends where the guard put it.
    func willEndDragging(targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard let held, now <= held.until else { return }
        targetContentOffset.pointee = held.offset
    }

    /// Whether the canvas's scrolling or zooming may begin now (asked before either begins): not while the Pencil
    /// touches the screen, so that a finger that was down already does not move the page under the stroke.
    func allowsScrolling() -> Bool {
        if PalmLogic.mayScroll(enabled: isEnabled, pencil: PalmLogic.Pencil(isTouching: isPencilTouching)) { return true }
        note("Scrollen/Zoomen gesperrt (Regel Stift auf)")
        return false
    }

    /// A Pencil touch or a stroke is on the glass now (the reader erases no scribble then).
    var isPencilDown: Bool { isPencilTouching || isStrokeUnderWay }

    /// A tool lying on the page (the ruler, ReaderRuler.swift) that takes the finger touches landing on it: those reach
    /// neither the page's scrolling and zooming nor drawing.
    var claimsFingerTouch: ((UITouch) -> Bool)?

    /// Whether a finger touch may move such a tool: a finger, not the hand (as the guard took it), and not while the
    /// Pencil is on the glass — the hand resting on the ruler while writing along it leaves it where it is.
    func mayMoveTool(with touch: UITouch) -> Bool {
        noteBeginning(touch)
        guard touch.type == .direct, !isPencilTouching else { return false }
        guard isEnabled else { return true }
        return (fingers[ObjectIdentifier(touch)]?.kind ?? .finger) == .finger
    }

    /// A stroke has begun (canvasViewDidBeginUsingTool): the late sign of the Pencil, in case its arrival was missed.
    /// Only a Pencil stroke counts (with finger drawing a finger strokes too). The page only stops now.
    func strokeBegan() {
        guard isPencilTouching, let canvas else { return }
        pendingArrival = nil
        movement = nil
        guard isEnabled, !canvas.isZooming, canvas.isDragging || canvas.isDecelerating else { return }
        halt(canvas, at: canvas.contentOffset)
        note("Strich begonnen: Seite angehalten")
    }

    /// Forgets what touches and the Pencil were doing (the app lost or got back the focus, the reader goes away).
    func reset() {
        movement = nil
        held = nil
        fingers.removeAll()
        pencils.removeAll()
        pendingArrival = nil
        hoverIsPencil = false
    }

    // MARK: Turning pages (the book view)

    /// Whether a touch may turn a page of the book view (ReaderBook.swift): only a finger, never while the Pencil
    /// touches the screen or a stroke is drawn, never a touch taken for the hand or suspected of being it — a palm laid
    /// down while writing must not turn the page. Asked before the touch reaches the book's gestures.
    func allowsPageTurn(_ touch: UITouch) -> Bool {
        guard touch.type == .direct else { return false }
        noteBeginning(touch)
        guard isEnabled else { return true }
        if isPencilTouching || isStrokeUnderWay { return false }
        guard let finger = fingers[ObjectIdentifier(touch)] else { return true }
        return finger.kind == .finger && !finger.suspect
    }

    /// No page may turn now: the Pencil is on the glass, a stroke is drawn, or a touch on the page was taken for the
    /// hand. Asked when a turn begins and while it follows the finger.
    var holdsPageTurn: Bool {
        if isStrokeUnderWay { return true }
        guard isEnabled else { return false }
        return isPencilTouching || fingers.values.contains { $0.kind != .finger && Self.isDown($0.touch) }
    }

    // MARK: Touches

    /// Asked through the canvas before a touch reaches one of its own gestures: a touch taken for the hand never
    /// reaches scrolling and zooming; drawing and everything else are left alone.
    private func allows(_ touch: UITouch, for recognizer: UIGestureRecognizer) -> Bool {
        guard let canvas else { return true }
        let isPan = recognizer === canvas.panGestureRecognizer
        let isScrolling = isPan || recognizer === canvas.pinchGestureRecognizer
        noteBeginning(touch, mayAct: !isScrolling)
        // A finger (or the hand) on the ruler belongs to it: it neither scrolls, zooms nor draws.
        if touch.type == .direct, claimsFingerTouch?(touch) == true { return false }
        guard touch.type == .direct, isScrolling else { return true }
        let id = ObjectIdentifier(touch)
        guard var finger = fingers[id] else { return true }
        guard finger.kind == .finger else { return false }
        if isPan, !finger.scrolls {
            finger.scrolls = true
            fingers[id] = finger
        }
        return true
    }

    /// The first sign of a touch. UIKit asks whether a gesture may see a touch before any gesture sees it, so this runs
    /// (through the canvas or the observer's delegate) before PencilKit lays down a stroke. Repeated calls for the same
    /// touch change nothing, except that the Pencil's arrival, when first seen by the canvas's scrolling or zooming
    /// (`mayAct` false), is dealt with at the next call: switching scrolling off inside its own question is not safe.
    private func noteBeginning(_ touch: UITouch, mayAct: Bool = true) {
        switch touch.type {
        case .pencil:
            let id = ObjectIdentifier(touch)
            if let known = pencils[id], touch.phase != .began || known.stamp == touch.timestamp {
                if mayAct, pendingArrival == id {
                    pendingArrival = nil
                    pencilArrived(at: touch.location(in: nil))
                }
                return
            }
            guard Self.isDown(touch) else { return }
            pencils[id] = PencilTouch(touch: touch, stamp: touch.timestamp)
            pencilTouched = (now, touch.location(in: nil))
            if syncDiagnostics() { pencilAzimuth = touch.azimuthUnitVector(in: nil) }
            // First seen only once it moved: the stroke is under way, too late to put the page back.
            guard touch.phase == .began else { return }
            if mayAct {
                pencilArrived(at: touch.location(in: nil))
            } else {
                pendingArrival = id
            }
        case .direct:
            let id = ObjectIdentifier(touch)
            if let known = fingers[id], touch.phase != .began || known.stamp == touch.timestamp { return }
            fingerBegan(touch, id: id)
        default:
            break
        }
    }

    private func fingerBegan(_ touch: UITouch, id: ObjectIdentifier) {
        let time = now
        let location = touch.location(in: nil)
        let radius = touch.majorRadius, tolerance = touch.majorRadiusTolerance
        let lowEnd = PalmLogic.lowEnd(radius: radius, tolerance: tolerance)
        let showing = syncDiagnostics()
        var kind = PalmLogic.Kind.finger
        var suspect = false
        var pencil: PalmLogic.Pencil?
        if isEnabled {
            let state = pencilState
            pencil = state
            kind = PalmLogic.classify(radius: radius, tolerance: tolerance, location: location, at: time, pencil: state)
            suspect = kind == .finger && PalmLogic.isSuspect(lowEnd: lowEnd, pencil: state)
        }
        touchCount = touchCount % 99 + 1
        fingers[id] = Finger(touch: touch, kind: kind, stamp: touch.timestamp, began: time, start: location,
                             location: location, moveStart: location, lowEnd: lowEnd, peak: (radius, tolerance),
                             suspect: suspect, number: touchCount)
        if showing {
            note(describeBeginning(number: touchCount, radius: radius, tolerance: tolerance, location: location,
                                   kind: kind, suspect: suspect, pencil: pencil, at: time))
        }
    }

    private func touchMoved(_ touch: UITouch) {
        switch touch.type {
        case .pencil:
            noteBeginning(touch)
            pencilTouched = (now, touch.location(in: nil))
            if diagnostics != nil { pencilAzimuth = touch.azimuthUnitVector(in: nil) }
        case .direct:
            noteBeginning(touch)
            let id = ObjectIdentifier(touch)
            guard var finger = fingers[id] else { return }
            finger.location = touch.location(in: nil)
            finger.travel = max(finger.travel, PalmLogic.distance(finger.location, finger.start))
            finger.moveTravel = max(finger.moveTravel, PalmLogic.distance(finger.location, finger.moveStart))
            if !finger.moved, PalmLogic.movesPage(scrolls: finger.scrolls, travel: finger.moveTravel,
                                                  movementUnderWay: movement.map { $0.ended == nil } ?? false) {
                finger.moved = true
            }
            let radius = touch.majorRadius, tolerance = touch.majorRadiusTolerance
            let lowEnd = PalmLogic.lowEnd(radius: radius, tolerance: tolerance)
            var grew = false
            if lowEnd > finger.lowEnd {
                finger.lowEnd = lowEnd
                finger.peak = (radius, tolerance)
                if lowEnd >= PalmLogic.suspectRadius { finger.suspect = true }
                grew = finger.kind == .finger && PalmLogic.isPalm(radius: radius, tolerance: tolerance,
                                                                  location: finger.location, at: now,
                                                                  pencil: pencilState)
            }
            fingers[id] = finger
            // A palm often lands small and spreads: taken for one as it grows.
            guard grew, isEnabled else { return }
            finger.kind = .large
            fingers[id] = finger
            palmTookOver(finger)
        default:
            break
        }
    }

    private func touchEnded(_ touch: UITouch) {
        switch touch.type {
        case .pencil:
            let id = ObjectIdentifier(touch)
            pencils[id] = nil
            if pendingArrival == id { pendingArrival = nil }
            pencilTouched = (now, touch.location(in: nil))
        case .direct:
            guard let finger = fingers.removeValue(forKey: ObjectIdentifier(touch)) else { return }
            let cancelled = touch.phase == .cancelled
            if finger.moved, finger.suspect, movement != nil {
                movement?.suspectLifted = PalmLogic.Lift(time: now, location: touch.location(in: nil))
            }
            note(describeEnd(finger, cancelled: cancelled))
            // Cancelled by the system, not lifted (our own stopping of scrolling leaves the touch itself alone).
            if cancelled, finger.moved { scrollingTouchCancelled(finger) }
        default:
            break
        }
    }

    /// A touch handed to scrolling turned out to be a palm: scrolling lets go of it at once (its touches do not come
    /// back to it). If the page is being moved, it stops, and goes back to where it was when that palm moved it from
    /// the start of a young movement (PalmLogic.shouldTakeBack(grown:)).
    private func palmTookOver(_ finger: Finger) {
        guard let canvas, finger.scrolls else {
            note("F\(finger.number) wächst auf \(Self.size(finger.peak)): gesperrt (Regel Größe)")
            return
        }
        let dragging = canvas.isDragging && !canvas.isZooming
        let movement = self.movement
        if !dragging { stopScrolling(canvas) }
        guard dragging else {
            note("F\(finger.number) wächst auf \(Self.size(finger.peak)): gesperrt (Regel Größe)")
            return
        }
        if let movement, PalmLogic.shouldTakeBack(grown: finger.began, travel: finger.moveTravel,
                                                  movement: facts(movement),
                                                  distance: moved(since: movement, in: canvas), at: now) {
            self.movement = nil
            halt(canvas, at: canRestore(movement, in: canvas) ? movement.origin : canvas.contentOffset)
            note("F\(finger.number) wächst auf \(Self.size(finger.peak)): Regel Größe, zurückgeholt")
        } else {
            halt(canvas, at: canvas.contentOffset)
            note("F\(finger.number) wächst auf \(Self.size(finger.peak)): Regel Größe, angehalten")
        }
    }

    /// The system cancelled a touch that was moving the page: it took it for a palm after all, or for a gesture of
    /// its own. A quick movement that touch made from its start is taken back.
    private func scrollingTouchCancelled(_ finger: Finger) {
        guard let canvas, let movement, isEnabled, !canvas.isZooming,
              PalmLogic.shouldTakeBack(cancelled: finger.began, travel: finger.moveTravel, movement: facts(movement),
                                       distance: moved(since: movement, in: canvas), at: now) else { return }
        self.movement = nil
        halt(canvas, at: canRestore(movement, in: canvas) ? movement.origin : canvas.contentOffset)
        note("F\(finger.number) vom System abgebrochen: zurückgeholt")
    }

    /// A touch is on the screen (UIKit reports its phase live; a reused or lost touch is not).
    private static func isDown(_ touch: UITouch?) -> Bool {
        guard let phase = touch?.phase else { return false }
        return phase == .began || phase == .moved || phase == .stationary
    }

    // MARK: The Pencil

    /// What is known about the Pencil now.
    private var pencilState: PalmLogic.Pencil {
        PalmLogic.Pencil(isTouching: isPencilTouching, touched: pencilTouched?.time, touchedAt: pencilTouched?.location,
                         isHovering: isPencilHovering, hovered: pencilHovered?.time, hoveredAt: pencilHovered?.location,
                         hoverMoved: hoverMoved?.time)
    }

    /// A Pencil touch is on the canvas, as UIKit reports it now; entries of touches that are gone are dropped.
    private var isPencilTouching: Bool {
        guard !pencils.isEmpty else { return false }
        let time = now
        var touching = false
        for (id, entry) in pencils {
            guard let touch = entry.touch, touch.type == .pencil, Self.isDown(touch) else {
                pencils[id] = nil
                continue
            }
            if PalmLogic.isTouching(reportedDown: true, lastReport: touch.timestamp, at: time) { touching = true }
        }
        return touching
    }

    private var isPencilHovering: Bool {
        hoverIsPencil && (hover.state == .began || hover.state == .changed)
    }

    /// PencilKit is drawing a stroke: moving the page now would tear it apart. (Asked when UIKit announces a Pencil
    /// touch, before any gesture has seen it: then it is a finger drawing, with finger drawing on.)
    private var isStrokeUnderWay: Bool {
        guard let state = canvas?.drawingGestureRecognizer.state else { return false }
        return state == .began || state == .changed
    }

    @objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        let time = now
        switch recognizer.state {
        case .began, .changed:
            // A pointer (trackpad, mouse) hovers with neither height nor tilt.
            hoverIsPencil = recognizer.zOffset > 0 || recognizer.altitudeAngle > 0
            guard hoverIsPencil else { return }
            let location = recognizer.location(in: nil)
            if recognizer.state == .began || PalmLogic.hoverHasMoved(from: hoverMoved?.location, to: location) {
                hoverMoved = (time, location)
            }
            pencilHovered = (time, location)
            if diagnostics != nil { pencilAzimuth = recognizer.azimuthUnitVector(in: nil) }
        default:
            // The Pencil went away (or touched down): it was there until now.
            if hoverIsPencil, let seen = pencilHovered { pencilHovered = (time, seen.location) }
            hoverIsPencil = false
        }
    }

    /// The Pencil touches down at `location`, before PencilKit lays down the stroke: a drag or glide of the page
    /// stops, and goes back to where it began when the hand that holds the Pencil made it (PalmLogic.takeBack). With
    /// a stroke already under way (a finger drawing) the page only stops. A pinch under way is left alone.
    private func pencilArrived(at location: CGPoint) {
        guard let canvas else { return }
        let movement = self.movement
        // Decided once per movement, at the first touch-down after it.
        self.movement = nil
        guard isEnabled, !canvas.isZooming else { return }
        let time = now
        let moving = canvas.isDragging || canvas.isDecelerating
        if let movement {
            let distance = moved(since: movement, in: canvas)
            let facts = facts(movement)
            if let verdict = PalmLogic.takeBack(facts, distance: distance, pencilAt: time, location: location) {
                let restore = !isStrokeUnderWay && canRestore(movement, in: canvas)
                halt(canvas, at: restore ? movement.origin : canvas.contentOffset)
                note(describeArrival(verdict, facts, distance: distance, at: time, restored: restore))
                return
            }
            note(describeArrival(nil, facts, distance: distance, at: time, restored: false) + (moving ? ", angehalten" : ""))
        } else if moving {
            note("Stift auf: Seite angehalten")
        }
        if moving { halt(canvas, at: canvas.contentOffset) }
    }

    // MARK: Moving the document

    /// The facts of a movement for PalmLogic, with where the contacts that moved the page and are still down are now.
    private func facts(_ movement: Movement) -> PalmLogic.Movement {
        let resting = fingers.values.filter { $0.moved && Self.isDown($0.touch) }.map(\.location)
        return PalmLogic.Movement(began: movement.began, ended: movement.ended, resting: resting,
                                  suspectLifted: movement.suspectLifted)
    }

    /// How far the document has moved since the movement began (points on screen).
    private func moved(since movement: Movement, in canvas: UIScrollView) -> CGFloat {
        PalmLogic.distance(canvas.contentOffset, movement.origin)
    }

    /// The offset from before a movement still means the same place: the zoom is the same and no pinch is under way.
    private func canRestore(_ movement: Movement, in canvas: UIScrollView) -> Bool {
        !canvas.isZooming && abs(canvas.zoomScale - movement.zoom) < 0.0001
    }

    /// Stops the page — the fingers' drag and any glide — and puts it at `offset` (within what can be scrolled).
    private func halt(_ canvas: UIScrollView, at offset: CGPoint) {
        let target = Self.clamped(offset, in: canvas)
        // First: UIKit may ask where a glide should end while the drag is cancelled (willEndDragging).
        held = (target, now + Self.glideCut)
        stopScrolling(canvas)
        settle(canvas, at: target)
    }

    private static func clamped(_ offset: CGPoint, in canvas: UIScrollView) -> CGPoint {
        let inset = canvas.adjustedContentInset
        let size = canvas.contentSize
        let bounds = canvas.bounds.size
        let minimum = CGPoint(x: -inset.left, y: -inset.top)
        let maximum = CGPoint(x: max(minimum.x, size.width + inset.right - bounds.width),
                              y: max(minimum.y, size.height + inset.bottom - bounds.height))
        return CGPoint(x: min(max(offset.x, minimum.x), maximum.x), y: min(max(offset.y, minimum.y), maximum.y))
    }

    /// Ends the canvas's scrolling gesture now, if it has any touches: they do not come back to it (the fingers are
    /// lifted to scroll again). Switched off and on again in one go, so it cannot stay off.
    private func stopScrolling(_ canvas: UIScrollView) {
        let pan = canvas.panGestureRecognizer
        guard pan.isEnabled, pan.numberOfTouches > 0 || pan.state == .began || pan.state == .changed else { return }
        pan.isEnabled = false
        pan.isEnabled = true
        for (id, var finger) in fingers where finger.scrolls {
            finger.scrolls = false
            fingers[id] = finger
        }
    }

    /// Puts the document at `target` at once and ends any glide. Should UIKit still let the ended drag glide, that is
    /// undone in the next turn (a new drag cannot have begun and ended in between).
    private func settle(_ canvas: UIScrollView, at target: CGPoint) {
        Self.stopGlide(canvas)
        canvas.setContentOffset(target, animated: false)
        DispatchQueue.main.async { [weak canvas] in
            guard let canvas, canvas.isDecelerating, !canvas.isDragging else { return }
            Self.stopGlide(canvas)
            canvas.setContentOffset(target, animated: false)
        }
    }

    /// Ends a glide or bounce where it is (setting the offset alone has not always done that).
    private static func stopGlide(_ canvas: UIScrollView) {
        if #available(iOS 17.4, *) { canvas.stopScrollingAndZooming() }
    }

    // MARK: Diagnostics

    /// Whether the diagnostics are on; shows or removes their label to match. Read when a touch begins: one lookup,
    /// and nothing else is done for them while they are off.
    private func syncDiagnostics() -> Bool {
        let on = UserDefaults.standard.bool(forKey: Self.diagnosticsKey)
        if on, diagnostics == nil, let host = canvas?.superview {
            let view = ReaderPalmDiagnosticsView(frame: .zero)
            host.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: host.safeAreaLayoutGuide.leadingAnchor, constant: 12),
                view.bottomAnchor.constraint(equalTo: host.safeAreaLayoutGuide.bottomAnchor, constant: -12),
                view.widthAnchor.constraint(lessThanOrEqualToConstant: ReaderPalmDiagnosticsView.maximumWidth),
            ])
            diagnostics = view
        } else if !on, let view = diagnostics {
            view.removeFromSuperview()
            diagnostics = nil
            pencilAzimuth = nil
        }
        return on
    }

    /// A line for the diagnostics; built only while they are shown.
    private func note(_ line: @autoclosure () -> String) {
        diagnostics?.add(line())
    }

    private static func number(_ value: CGFloat, digits: Int = 1) -> String {
        String(format: "%.\(digits)f", locale: Locale.current, Double(value))
    }

    private static func size(_ peak: (radius: CGFloat, tolerance: CGFloat)) -> String {
        "r \(number(peak.radius))±\(number(peak.tolerance))"
    }

    private func describeBeginning(number: Int, radius: CGFloat, tolerance: CGFloat, location: CGPoint,
                                   kind: PalmLogic.Kind, suspect: Bool, pencil: PalmLogic.Pencil?,
                                   at time: TimeInterval) -> String {
        let verdict: String
        switch kind {
        case .finger: verdict = suspect ? "scrollt, verdächtig" : "scrollt"
        case .large: verdict = "gesperrt (Regel Größe)"
        case .duringStroke: verdict = "gesperrt (Regel Strich: größer als Fingerkuppe)"
        case .afterStroke: verdict = "gesperrt (Regel Absetzen)"
        }
        var line = "F\(number) \(Self.size((radius, tolerance))) \(verdict)"
        guard let pencil else { return line + " (Handballen ignorieren aus)" }
        if pencil.isTouching, let at = pencil.touchedAt {
            line += " · Stift auf, \(Self.number(PalmLogic.distance(location, at), digits: 0)) pt"
        } else if pencil.isHovering, let at = pencil.hoveredAt {
            let still = pencil.sinceFreshHover(at: time) == nil ? " still" : ""
            line += " · Stift schwebt\(still), \(Self.number(PalmLogic.distance(location, at), digits: 0)) pt"
        } else if let seen = pencil.lastSeen(at: time) {
            line += " · Stift vor \(Self.number(CGFloat(seen.since))) s, "
                + "\(Self.number(PalmLogic.distance(location, seen.location), digits: 0)) pt"
        } else {
            return line
        }
        // Where the touch lies seen from the tip, against where the cap end points (0°: along the Pencil, toward
        // the hand that holds it): for deciding later whether the Pencil's direction is worth using.
        if let azimuth = pencilAzimuth, let tip = pencil.isTouching ? pencil.touchedAt : pencil.lastSeen(at: time)?.location {
            let dx = Double(location.x - tip.x), dy = Double(location.y - tip.y)
            let length = (dx * dx + dy * dy).squareRoot() * Double(hypot(azimuth.dx, azimuth.dy))
            if length > 0 {
                let cosine = (dx * Double(azimuth.dx) + dy * Double(azimuth.dy)) / length
                line += ", \(Self.number(CGFloat(acos(min(max(cosine, -1), 1)) * 180 / .pi), digits: 0))° zur Kappe"
            }
        }
        return line
    }

    private func describeEnd(_ finger: Finger, cancelled: Bool) -> String {
        var line = "F\(finger.number) \(cancelled ? "abgebrochen" : "weg"): größte \(Self.size(finger.peak)), "
            + "\(Self.number(finger.travel, digits: 0)) pt bewegt"
        if finger.moved { line += ", hat geschoben" }
        return line
    }

    private func describeArrival(_ verdict: PalmLogic.TakeBack?, _ facts: PalmLogic.Movement, distance: CGFloat,
                                 at time: TimeInterval, restored: Bool) -> String {
        let age = "\(Self.number(CGFloat(time - facts.began), digits: 2)) s nach Beginn, \(Self.number(distance, digits: 0)) pt"
        switch verdict {
        case .resting?:
            return "Stift auf: \(restored ? "zurückgeholt" : "angehalten") (R1: Hand liegt noch; \(age))"
        case .brushed?:
            let lifted = facts.suspectLifted.map { "\(Self.number(CGFloat(time - $0.time), digits: 2)) s" } ?? "?"
            return "Stift auf: \(restored ? "zurückgeholt" : "angehalten") (R2: eben abgehoben vor \(lifted); \(age))"
        case nil:
            return "Stift auf: Bewegung bleibt (\(age))"
        }
    }
}

extension ReaderPalmGuard: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // The observer sees every touch; being asked is the earliest sign of it.
        noteBeginning(touch)
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

// MARK: - Recognisers

/// Sees every touch on its view, finger or Pencil, from its start to its end, without ever recognising a gesture or
/// standing in the way of one: it never leaves the possible state but to fail, it delays and cancels nothing, and it
/// neither prevents nor can be prevented. Which touches it sees is decided by its delegate
/// (`gestureRecognizer(_:shouldReceive:)`).
final class ReaderTouchStream: UIGestureRecognizer {
    var onBegan: ((UITouch) -> Void)?
    var onMoved: ((UITouch) -> Void)?
    var onEnded: ((UITouch) -> Void)?
    var onReset: (() -> Void)?
    private var activeTouches = 0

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
        super.touchesBegan(touches, with: event)
        activeTouches += touches.count
        for touch in touches { onBegan?(touch) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        for touch in touches { onMoved?(touch) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        finish(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        finish(touches, with: event)
    }

    override func reset() {
        super.reset()
        activeTouches = 0
        onReset?()
    }

    private func finish(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches { onEnded?(touch) }
        activeTouches = max(0, activeTouches - touches.count)
        guard activeTouches == 0 else { return }
        // Never recognised: once its touches are gone it fails, and UIKit resets it for the next ones. Not while a
        // touch elsewhere is still down: a failed recogniser waits for the whole sequence to end, and would miss a
        // touch that begins on the canvas meanwhile (the Pencil, while a finger rests on a button). Left possible, it
        // still takes new touches, and UIKit resets it before the next sequence all the same.
        let othersDown = event.allTouches?.contains { touch in
            !touches.contains(touch) && (touch.phase == .began || touch.phase == .moved || touch.phase == .stationary)
        } ?? false
        if !othersDown { state = .failed }
    }
}

/// The Pencil's hover over the canvas; it never stands in the way of another gesture (PencilKit has its own).
final class ReaderPencilHover: UIHoverGestureRecognizer {
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

/// What the palm guard saw and decided, as the last few lines, small, in a corner of the reader: for tuning its numbers
/// on the device (`ReaderPalmGuard.diagnosticsKey`). Takes no touches.
final class ReaderPalmDiagnosticsView: UILabel {
    static let maximumWidth: CGFloat = 420
    private static let maximumLines = 10
    private static let padding = UIEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
    private var lines: [String] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        numberOfLines = 0
        lineBreakMode = .byWordWrapping
        preferredMaxLayoutWidth = Self.maximumWidth - Self.padding.left - Self.padding.right
        font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textColor = .white
        backgroundColor = UIColor(white: 0, alpha: 0.65)
        layer.cornerRadius = 8
        layer.masksToBounds = true
        text = "Handballen-Diagnose"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func add(_ line: String) {
        lines.append(line)
        if lines.count > Self.maximumLines { lines.removeFirst(lines.count - Self.maximumLines) }
        text = lines.joined(separator: "\n")
    }

    override func textRect(forBounds bounds: CGRect, limitedToNumberOfLines numberOfLines: Int) -> CGRect {
        let padding = Self.padding
        let inner = super.textRect(forBounds: bounds.inset(by: padding), limitedToNumberOfLines: numberOfLines)
        return inner.inset(by: UIEdgeInsets(top: -padding.top, left: -padding.left, bottom: -padding.bottom,
                                            right: -padding.right))
    }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: Self.padding))
    }
}

//
//  ReaderControls.swift
//  PenPDF
//
//  Small UIKit parts of the reader: the canvas subclass, the underlay that shows the sheets behind the
//  canvas, the scrubber on the right edge, the overlay that previews inserting room or dividing a sheet,
//  and a touch observer. The recognisers that keep a resting hand from scrolling: ReaderPalm.swift.
//

import PencilKit
import UIKit
import UIKit.UIGestureRecognizerSubclass

// MARK: - Touch observer

/// Watches touches without ever recognising a gesture, so it takes nothing away from other gestures:
/// reports when the first touch it receives begins and when the last one has ended or was cancelled.
/// Which touches it receives is decided by its delegate (`gestureRecognizer(_:shouldReceive:)`).
final class ReaderTouchObserver: UIGestureRecognizer {
    var onBegan: ((UITouch) -> Void)?
    var onEnded: (() -> Void)?
    private var activeTouches = 0

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    convenience init() {
        self.init(target: nil, action: nil)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let wasIdle = activeTouches == 0
        activeTouches += touches.count
        if wasIdle, let touch = touches.first { onBegan?(touch) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        activeTouches = max(0, activeTouches - touches.count)
        if activeTouches == 0 { finish() }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        activeTouches = max(0, activeTouches - touches.count)
        if activeTouches == 0 { finish() }
    }

    override func reset() {
        super.reset()
        if activeTouches > 0 {
            activeTouches = 0
            onEnded?()
        }
    }

    private func finish() {
        onEnded?()
        // Never recognised: UIKit resets it for the next touches.
        state = .failed
    }
}

// MARK: - Canvas

/// The document's PKCanvasView, with an undo history of its own (PencilKit registers its stroke
/// actions with the canvas's `undoManager`; structural edits are registered there too).
final class ReaderCanvasView: PKCanvasView {
    let documentUndoManager: UndoManager = {
        let manager = UndoManager()
        manager.levelsOfUndo = 200
        return manager
    }()

    /// Called whenever UIKit lays the canvas out — which a scroll view does on every scroll and zoom step.
    var onLayout: (() -> Void)?

    /// Asked before one of the canvas's gestures (scrolling, zooming, drawing) begins; false holds it back
    /// for the current touches — a touch on a button that joins parts must not draw.
    var allowsGestureToBegin: ((UIGestureRecognizer) -> Bool)?

    /// Asked before a touch reaches one of the canvas's own gestures (scrolling, zooming, drawing), after UIKit's
    /// and PencilKit's own say; false keeps the touch from that gesture altogether — a resting hand must not scroll,
    /// while the other fingers still do (ReaderPalm.swift).
    var allowsTouch: ((UIGestureRecognizer, UITouch) -> Bool)?

    override var undoManager: UndoManager? { documentUndoManager }

    /// The scroll view is the delegate of its own pan and pinch (PencilKit perhaps of its drawing gesture too). A
    /// method of this name here replaces any it inherits, so the inherited one, if there is one, is asked first.
    @objc(gestureRecognizer:shouldReceiveTouch:)
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let inherited = Self.inheritedShouldReceive,
           !inherited(self, Self.shouldReceiveSelector, gestureRecognizer, touch).boolValue { return false }
        return allowsTouch?(gestureRecognizer, touch) ?? true
    }

    private typealias ShouldReceive = @convention(c) (AnyObject, Selector, UIGestureRecognizer, UITouch) -> ObjCBool
    private static let shouldReceiveSelector = NSSelectorFromString("gestureRecognizer:shouldReceiveTouch:")
    /// UIScrollView's or PencilKit's own implementation (looked up from the superclass, never this one).
    private static let inheritedShouldReceive: ShouldReceive? = {
        guard let method = class_getInstanceMethod(PKCanvasView.self, shouldReceiveSelector) else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: ShouldReceive.self)
    }()

    /// No three-finger editing gestures of the system while the canvas is first responder (the reader has
    /// its own multi-finger taps).
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if let allowsGestureToBegin, !allowsGestureToBegin(gestureRecognizer) { return false }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}

// MARK: - Underlay

/// Shows the sheets behind the transparent canvas. `content` is in layout coordinates and is kept in
/// step with the canvas's zoom and offset: layout point p appears at p · zoomScale − contentOffset.
final class ReaderUnderlayView: UIView {
    let content = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Clear: the backdrop fills it. A dark colour here showed through as grey while SwiftUI faded the reader on a
        // change of tab (the layers fade one by one, not as a group).
        backgroundColor = .clear
        clipsToBounds = true
        isUserInteractionEnabled = false
        content.layer.anchorPoint = .zero
        content.backgroundColor = .clear
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func sync(zoomScale: CGFloat, contentOffset: CGPoint, contentHeight: CGFloat) {
        let size = CGSize(width: ReaderLayoutMetrics.contentWidth, height: contentHeight)
        if content.bounds.size != size { content.bounds = CGRect(origin: .zero, size: size) }
        let transform = CGAffineTransform(scaleX: zoomScale, y: zoomScale)
        if content.transform != transform { content.transform = transform }
        let position = CGPoint(x: -contentOffset.x, y: -contentOffset.y)
        if content.layer.position != position { content.layer.position = position }
    }
}

// MARK: - Scrubber

/// A grab handle on the right edge for fast scrolling. Hidden unless the user scrolls or zooms (or
/// drags it); it fades out about a second after the movement has stopped. Only the visible handle
/// takes touches (so Pencil strokes near the edge still reach the canvas); it can be dragged at once
/// and shows "page / count" while dragged.
final class ReaderScrubberView: UIView {
    /// Fraction 0…1 of the scroll range while dragging.
    var onScrub: ((CGFloat) -> Void)?
    /// Text for the bubble at a fraction.
    var labelForFraction: ((CGFloat) -> String)?

    /// Vertical track in this view's coordinates.
    var trackInsets = UIEdgeInsets(top: 72, left: 0, bottom: 24, right: 0) {
        didSet { setNeedsLayout() }
    }

    private let handle = UIView()
    private let pill = UIView()
    private let bubble = UILabel()
    private var fraction: CGFloat = 0
    private var isDragging = false
    private var dragStartFraction: CGFloat = 0
    private var hideWorkItem: DispatchWorkItem?

    private static let pillSize = CGSize(width: 6, height: 56)
    private static let touchWidth: CGFloat = 44
    private static let edgeInset: CGFloat = 4

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false

        handle.backgroundColor = .clear
        handle.alpha = 0
        handle.isHidden = true
        addSubview(handle)

        pill.backgroundColor = UIColor(white: 0.62, alpha: 0.95)
        pill.layer.cornerRadius = Self.pillSize.width / 2
        pill.layer.borderColor = UIColor(white: 0, alpha: 0.35).cgColor
        pill.layer.borderWidth = 0.5
        pill.isUserInteractionEnabled = false
        handle.addSubview(pill)

        bubble.font = UIFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        bubble.textColor = .white
        bubble.textAlignment = .center
        bubble.backgroundColor = UIColor(white: 0.12, alpha: 0.88)
        bubble.layer.cornerRadius = 14
        bubble.layer.masksToBounds = true
        bubble.alpha = 0
        bubble.isUserInteractionEnabled = false
        addSubview(bubble)

        // A long press with no minimum duration begins on touch-down: the handle can be grabbed at once.
        let grab = UILongPressGestureRecognizer(target: self, action: #selector(handleGrab(_:)))
        grab.minimumPressDuration = 0
        grab.allowableMovement = .greatestFiniteMagnitude
        handle.addGestureRecognizer(grab)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var trackRect: CGRect {
        bounds.inset(by: trackInsets)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeHandle()
    }

    private func placeHandle() {
        let track = trackRect
        let travel = max(track.height - Self.pillSize.height, 0)
        let y = track.minY + travel * min(max(fraction, 0), 1)
        handle.frame = CGRect(x: bounds.maxX - Self.touchWidth, y: y - 8, width: Self.touchWidth,
                              height: Self.pillSize.height + 16)
        pill.frame = CGRect(x: Self.touchWidth - Self.edgeInset - Self.pillSize.width, y: 8,
                            width: Self.pillSize.width, height: Self.pillSize.height)
        if isDragging { placeBubble() }
    }

    private func placeBubble() {
        bubble.sizeToFit()
        let size = CGSize(width: bubble.bounds.width + 24, height: 28)
        bubble.frame = CGRect(x: handle.frame.minX - size.width - 6,
                              y: handle.frame.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// Only the visible handle is hit-testable.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, !handle.isHidden, handle.alpha > 0.05, handle.frame.contains(point) else { return nil }
        // Not while the screen is touched anywhere else: a hand resting beside the pen must not grab it.
        if !isDragging, let touches = event?.allTouches, touches.contains(where: { touch in
            guard let view = touch.view, view !== handle else { return false }
            return touch.phase == .began || touch.phase == .moved || touch.phase == .stationary
        }) { return nil }
        return handle
    }

    /// Ends a drag under way and goes back to where it began: another touch has come down elsewhere.
    func cancelDrag() {
        guard isDragging else { return }
        for recognizer in handle.gestureRecognizers ?? [] {
            recognizer.isEnabled = false
            recognizer.isEnabled = true
        }
        isDragging = false
        fraction = dragStartFraction
        placeHandle()
        onScrub?(fraction)
        bubble.alpha = 0
        scheduleHide()
    }

    var isScrubbing: Bool { isDragging }

    /// Position from the scroll view (ignored while the user drags the handle).
    func update(fraction: CGFloat) {
        guard !isDragging else { return }
        self.fraction = fraction
        placeHandle()
    }

    /// Shows the handle because the user is scrolling or zooming; it hides again about a second after
    /// the last call.
    func reveal() {
        hideWorkItem?.cancel()
        if handle.isHidden || handle.alpha < 1 {
            handle.isHidden = false
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.handle.alpha = 1
            }
        }
        scheduleHide()
    }

    /// Hides the handle at once (new document).
    func hideImmediately() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        isDragging = false
        handle.layer.removeAllAnimations()
        handle.alpha = 0
        handle.isHidden = true
        bubble.alpha = 0
    }

    private func scheduleHide() {
        hideWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.isDragging else { return }
            UIView.animate(withDuration: 0.3, delay: 0, options: [.beginFromCurrentState]) {
                self.handle.alpha = 0
            } completion: { _ in
                // No touches while invisible (unless it was revealed again meanwhile).
                if self.handle.alpha < 0.01 { self.handle.isHidden = true }
            }
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: item)
    }

    @objc private func handleGrab(_ recognizer: UILongPressGestureRecognizer) {
        let track = trackRect
        let travel = max(track.height - Self.pillSize.height, 1)
        switch recognizer.state {
        case .began:
            isDragging = true
            hideWorkItem?.cancel()
            dragStartFraction = fraction
            handle.isHidden = false
            handle.alpha = 1
            bubble.text = labelForFraction?(fraction)
            placeBubble()
            UIView.animate(withDuration: 0.12) { self.bubble.alpha = 1 }
            dragStartY = recognizer.location(in: self).y
        case .changed:
            let dy = recognizer.location(in: self).y - dragStartY
            fraction = min(max(dragStartFraction + dy / travel, 0), 1)
            placeHandle()
            onScrub?(fraction)
            bubble.text = labelForFraction?(fraction)
            placeBubble()
        default:
            isDragging = false
            UIView.animate(withDuration: 0.2) { self.bubble.alpha = 0 }
            scheduleHide()
        }
    }

    private var dragStartY: CGFloat = 0
}

// MARK: - Split preview

/// Draws the cut line and the band of room being opened (or resized) while splitting, or the line where a
/// sheet is about to be divided into two. Takes no touches.
final class ReaderSplitOverlayView: UIView {
    struct Preview: Equatable {
        enum Style: Equatable {
            case split
            /// The sheet is about to be divided at `cutY` (`isTooSmall`: it is too low to be divided).
            case divide
        }

        /// In this view's coordinates.
        var sheetRect: CGRect
        var cutY: CGFloat
        /// Height of the band below the cut (≥ 0).
        var bandHeight: CGFloat
        var fill: UIColor
        /// The band will not be applied (too small).
        var isTooSmall: Bool
        var style: Style = .split
    }

    var preview: Preview? {
        didSet {
            // Not even composited over the canvas (and PencilKit's ruler) while nothing is previewed.
            isHidden = preview == nil
            if preview != oldValue { setNeedsDisplay() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        isHidden = true
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func draw(_ rect: CGRect) {
        guard let preview, let context = UIGraphicsGetCurrentContext() else { return }
        let left = preview.sheetRect.minX
        let width = preview.sheetRect.width
        let accent = tintColor ?? .systemBlue
        if preview.style == .divide {
            drawDivide(preview, accent: accent, in: context)
            return
        }
        if preview.bandHeight > 0 {
            let band = CGRect(x: left, y: preview.cutY, width: width, height: preview.bandHeight)
            context.setFillColor(preview.fill.withAlphaComponent(0.9).cgColor)
            context.fill(band)
            context.setStrokeColor(accent.withAlphaComponent(preview.isTooSmall ? 0.4 : 0.9).cgColor)
            context.setLineWidth(1)
            context.setLineDash(phase: 0, lengths: [6, 4])
            context.stroke(band.insetBy(dx: 0.5, dy: 0.5))
            context.setLineDash(phase: 0, lengths: [])
        }
        context.setStrokeColor(accent.cgColor)
        context.setLineWidth(2)
        context.move(to: CGPoint(x: left, y: preview.cutY))
        context.addLine(to: CGPoint(x: left + width, y: preview.cutY))
        context.strokePath()
    }

    /// A line right through the sheet (a little past its edges) with scissors at its left end; grey and
    /// dashed where the sheet cannot be divided.
    private func drawDivide(_ preview: Preview, accent: UIColor, in context: CGContext) {
        let rect = preview.sheetRect
        let color = preview.isTooSmall ? UIColor.systemGray : accent
        context.saveGState()
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(2.5)
        if preview.isTooSmall { context.setLineDash(phase: 0, lengths: [8, 5]) }
        context.move(to: CGPoint(x: rect.minX - 6, y: preview.cutY))
        context.addLine(to: CGPoint(x: rect.maxX + 6, y: preview.cutY))
        context.strokePath()
        context.restoreGState()
        let badge = CGRect(x: max(rect.minX, 0) + 10, y: preview.cutY - 16, width: 32, height: 32)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor(white: 0, alpha: 0.3).cgColor)
        context.setFillColor(color.cgColor)
        context.fillEllipse(in: badge)
        context.restoreGState()
        let configuration = UIImage.SymbolConfiguration(pointSize: 15, weight: .bold)
        if let symbol = UIImage(systemName: "scissors", withConfiguration: configuration)?
            .withTintColor(.white, renderingMode: .alwaysOriginal) {
            let size = symbol.size
            symbol.draw(in: CGRect(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2,
                                   width: size.width, height: size.height))
        }
    }
}

// MARK: - First responder probe

/// Finds the current first responder with the public "send an action to nil" mechanism.
@MainActor
enum ReaderFirstResponder {
    fileprivate static weak var found: UIResponder?

    static func current() -> UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.penPDFReaderReportFirstResponder(_:)),
                                        to: nil, from: nil, for: nil)
        defer { found = nil }
        return found
    }

    /// True while the user is typing somewhere (text field, text view, web content …).
    static func isTextInputActive() -> Bool {
        guard let responder = current() else { return false }
        return responder is UITextInput && !(responder is ReaderCanvasView)
    }
}

extension UIResponder {
    @objc fileprivate func penPDFReaderReportFirstResponder(_ sender: Any?) {
        ReaderFirstResponder.found = self
    }
}

import PencilKit
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

//  The reader's own ruler ("Lineal") and set square ("Geodreieck") in place of PencilKit's ruler, which shows no scale:
//  on a sheet of a known format (RulerGeometry.swift) their edges carry real millimetres. They lie on the screen (the
//  page scrolls under them), one finger moves them, two turn them (the angle is shown meanwhile); the hand that rests
//  on them while the Pencil writes moves nothing (ReaderPalm.swift decides what is a finger). A Pencil stroke begun at an
//  edge runs straight along it: the app draws it itself (PencilKit's drawing waits for that recogniser to fail, which it
//  does at once anywhere else) and hands it to the reader as a stroke of the selected pen.

@MainActor
final class ReaderRulerTool: NSObject, UIGestureRecognizerDelegate {
    let view = ReaderRulerView()
    private let pan = UIPanGestureRecognizer()
    private let rotation = UIRotationGestureRecognizer()
    private let pen = ReaderRulerPen()
    private weak var host: UIView?
    private weak var canvas: PKCanvasView?

    /// Screen points per millimetre at a screen point (nil: no known format there).
    var scale: ((CGPoint) -> CGFloat?)?
    /// Screen point (host) to drawing coordinates, and the zoom.
    var toLayout: ((CGPoint) -> CGPoint)?
    var zoom: (() -> CGFloat)?
    /// The view the preview of a stroke is drawn in (drawing coordinates).
    var previewContainer: (() -> UIView?)?
    /// Whether a finger touch may move the tool (a finger, not the hand, the Pencil not on the glass).
    var mayMove: ((UITouch) -> Bool)?
    /// The pen strokes along an edge are drawn with; nil: none (eraser, lasso).
    var inkingTool: (() -> PKInkingTool?)?
    /// A finished stroke along an edge, in drawing coordinates, with its pen.
    var commit: (([CGPoint], PKInkingTool) -> Void)?
    /// Whether a stroke may begin now at a point of the host (not read-only, no mode that takes the Pencil, on the
    /// book's sheet): the same rules as the canvas's own pen.
    var mayDraw: ((CGPoint) -> Bool)?

    private(set) var isVisible = false
    private var kind = RulerGeometry.Kind.from(UserDefaults.standard.string(forKey: RulerGeometry.kindKey))
    private var placement = RulerGeometry.Placement(center: .zero, angle: 0)
    private var isPlaced = false
    private var size: CGSize = .zero
    private var gestureStart: RulerGeometry.Placement?
    private var touchesOnTool: [ObjectIdentifier: UITouch] = [:]
    private var kindObserver: NSObjectProtocol?

    // A stroke along an edge under way.
    private var strokeEdge: Int?
    private var strokeStart: CGPoint = .zero
    private let preview = CAShapeLayer()

    func attach(to canvas: PKCanvasView, host: UIView) {
        self.canvas = canvas
        self.host = host
        view.isUserInteractionEnabled = false
        view.isHidden = true
        for recognizer in [pan, rotation] as [UIGestureRecognizer] {
            recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            recognizer.delegate = self
            recognizer.cancelsTouchesInView = false
            recognizer.isEnabled = false
            canvas.addGestureRecognizer(recognizer)
        }
        pan.maximumNumberOfTouches = 2
        pan.addTarget(self, action: #selector(handleMove(_:)))
        rotation.addTarget(self, action: #selector(handleMove(_:)))
        pen.drawing = canvas.drawingGestureRecognizer
        pen.host = host
        pen.isEnabled = false
        pen.startsAt = { [weak self] location in self?.startEdge(at: location) }
        pen.addTarget(self, action: #selector(handlePen(_:)))
        canvas.addGestureRecognizer(pen)
        preview.fillColor = nil
        preview.lineCap = .round
        preview.lineJoin = .round
        kindObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.kindMayHaveChanged() }
        }
    }

    deinit {
        if let kindObserver { NotificationCenter.default.removeObserver(kindObserver) }
    }

    func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        view.isHidden = !visible
        pan.isEnabled = visible
        rotation.isEnabled = visible
        pen.isEnabled = visible
        if !visible { endStroke(commit: false) }
        if visible { layout() }
    }

    /// The host's size changed, or the tool is shown: sized for the screen, kept on it.
    func layout() {
        guard let host else { return }
        let bounds = host.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        size = RulerGeometry.size(of: kind, viewSize: bounds.size)
        if !isPlaced {
            placement = RulerGeometry.Placement(center: CGPoint(x: bounds.midX, y: bounds.midY + (kind == .triangle ? size.width / 4 : 0)), angle: 0)
            isPlaced = true
        }
        placement.center.x = min(max(placement.center.x, bounds.minX + 40), bounds.maxX - 40)
        placement.center.y = min(max(placement.center.y, bounds.minY + 40), bounds.maxY - 40)
        apply()
    }

    /// The zoom or the sheet under the tool may have changed: its scale is drawn anew when it differs.
    func refresh() {
        guard isVisible else { return }
        let points = scale?(placement.center)
        if view.pointsPerMM != points { view.pointsPerMM = points }
    }

    /// Whether a finger touch lands on the tool (then the page's own gestures leave it alone).
    func claims(_ touch: UITouch) -> Bool {
        guard isVisible, touch.type == .direct, let host else { return false }
        return RulerGeometry.contains(touch.location(in: host), kind: kind, size: size, placement: placement)
    }

    /// The edge a Pencil stroke from `location` (host) would run along, if any.
    func edge(at location: CGPoint) -> Int? {
        guard isVisible else { return nil }
        return RulerGeometry.edge(near: location, kind: kind, size: size, placement: placement)
    }

    private func kindMayHaveChanged() {
        let stored = RulerGeometry.Kind.from(UserDefaults.standard.string(forKey: RulerGeometry.kindKey))
        guard stored != kind else { return }
        kind = stored
        isPlaced = false
        endStroke(commit: false)
        layout()
    }

    private func apply() {
        view.kind = kind
        view.bounds = CGRect(origin: CGPoint(x: -size.width / 2, y: -size.height / 2), size: size)
        view.center = placement.center
        view.transform = CGAffineTransform(rotationAngle: placement.angle)
        refresh()
    }

    // MARK: Moving and turning

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touchesOnTool = touchesOnTool.filter { $0.value.phase != .ended && $0.value.phase != .cancelled }
        guard isVisible, touch.type == .direct, let host,
              RulerGeometry.contains(touch.location(in: host), kind: kind, size: size, placement: placement),
              mayMove?(touch) ?? true else { return false }
        touchesOnTool[ObjectIdentifier(touch)] = touch
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        (gestureRecognizer === pan && other === rotation) || (gestureRecognizer === rotation && other === pan)
    }

    @objc private func handleMove(_ recognizer: UIGestureRecognizer) {
        guard let host else { return }
        switch recognizer.state {
        case .began:
            if gestureStart == nil { gestureStart = placement }
        case .changed:
            // A touch taken for the hand meanwhile, or the Pencil on the glass: the tool stays where it is now.
            if touchesOnTool.values.contains(where: { !(mayMove?($0) ?? true) }) {
                cancelMoving()
                apply()
                return
            }
            guard let start = gestureStart else { return }
            let translation = pan.translation(in: host)
            var turned = start.angle + (rotation.state == .began || rotation.state == .changed ? rotation.rotation : 0)
            turned = RulerGeometry.snappedAngle(turned)
            placement = RulerGeometry.Placement(center: CGPoint(x: start.center.x + translation.x, y: start.center.y + translation.y),
                                                angle: turned)
            view.shownAngle = rotation.state == .began || rotation.state == .changed ? RulerGeometry.shownDegrees(turned) : nil
            apply()
        default:
            let other = recognizer === pan ? rotation : pan
            if other.state != .began && other.state != .changed {
                gestureStart = nil
                touchesOnTool.removeAll()
                view.shownAngle = nil
                layout()
            } else if recognizer === rotation {
                // Turning ended, moving goes on from here.
                gestureStart = placement
                pan.setTranslation(.zero, in: host)
                view.shownAngle = nil
            }
        }
        if recognizer === pan, recognizer.state == .changed, rotation.state == .possible { view.shownAngle = nil }
    }

    private func cancelMoving() {
        for recognizer in [pan, rotation] {
            recognizer.isEnabled = false
            recognizer.isEnabled = isVisible
        }
        gestureStart = nil
        touchesOnTool.removeAll()
        view.shownAngle = nil
    }

    // MARK: Strokes along an edge

    private func startEdge(at location: CGPoint) -> Int? {
        guard isVisible, mayDraw?(location) ?? true, inkingTool?() != nil else { return nil }
        return edge(at: location)
    }

    @objc private func handlePen(_ recognizer: ReaderRulerPen) {
        guard let host else { return }
        let location = recognizer.location(in: host)
        switch recognizer.state {
        case .began:
            strokeEdge = recognizer.edge
            strokeStart = location
            updatePreview(to: location)
        case .changed:
            updatePreview(to: location)
        case .ended:
            updatePreview(to: location)
            endStroke(commit: true)
        default:
            endStroke(commit: false)
        }
    }

    /// The stroke from where it began to `location`, both put on the edge, in drawing coordinates.
    private func strokePoints(to location: CGPoint) -> [CGPoint]? {
        guard let edge = strokeEdge, let toLayout, let tool = inkingTool?() else { return nil }
        let zoom = max(self.zoom?() ?? 1, 0.01)
        let offset = tool.width * zoom / 2 + 0.5
        let a = RulerGeometry.project(strokeStart, onEdge: edge, kind: kind, size: size, placement: placement, offset: offset)
        let b = RulerGeometry.project(location, onEdge: edge, kind: kind, size: size, placement: placement, offset: offset)
        return [toLayout(a), toLayout(b)]
    }

    private func updatePreview(to location: CGPoint) {
        guard let points = strokePoints(to: location), let tool = inkingTool?(), let container = previewContainer?() else { return }
        if preview.superlayer !== container.layer { container.layer.addSublayer(preview) }
        let path = UIBezierPath()
        path.move(to: points[0])
        path.addLine(to: points[1])
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // As PencilKit will draw it: on the dark sheet (the canvas dark, Reader.applyInkAppearance) the ink's dark colour.
        let light = tool.color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        let color = canvas?.overrideUserInterfaceStyle == .dark ? PKInkingTool.convertColor(light, from: .light, to: .dark) : light
        preview.strokeColor = (tool.inkType == .marker ? color.withAlphaComponent(0.35) : color).cgColor
        preview.lineWidth = tool.width
        preview.path = path.cgPath
        CATransaction.commit()
        lastPoints = points
    }

    private var lastPoints: [CGPoint]?

    private func endStroke(commit: Bool) {
        defer {
            strokeEdge = nil
            lastPoints = nil
            preview.removeFromSuperlayer()
            preview.path = nil
        }
        guard commit, let points = lastPoints, let tool = inkingTool?(), points.count == 2,
              hypot(points[1].x - points[0].x, points[1].y - points[0].y) * (zoom?() ?? 1) >= 2 else { return }
        self.commit?(points, tool)
    }

    /// A straight stroke of `tool` from `a` to `b` (drawing coordinates).
    static func stroke(from a: CGPoint, to b: CGPoint, tool: PKInkingTool) -> PKStroke {
        let length = hypot(b.x - a.x, b.y - a.y)
        let pieces = min(max(Int(length / 2), 1), 2000)
        let size = CGSize(width: tool.width, height: tool.width)
        let points = (0...pieces).map { i -> PKStrokePoint in
            let f = CGFloat(i) / CGFloat(pieces)
            return PKStrokePoint(location: CGPoint(x: a.x + f * (b.x - a.x), y: a.y + f * (b.y - a.y)), timeOffset: TimeInterval(f) * 0.3,
                                 size: size, opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(tool.inkType, color: tool.color), path: PKStrokePath(controlPoints: points, creationDate: Date()))
    }
}

/// A Pencil touch that begins at an edge of the ruler or set square: recognised at once (PencilKit's drawing, which waits
/// for it, does not start), anywhere else failed at once (drawing goes on as always).
final class ReaderRulerPen: UIGestureRecognizer {
    weak var drawing: UIGestureRecognizer?
    /// The view whose coordinates `startsAt` takes (the reader's; the canvas scrolls).
    weak var host: UIView?
    var startsAt: ((CGPoint) -> Int?)?
    private(set) var edge: Int?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    convenience init() { self.init(target: nil, action: nil) }

    override func shouldBeRequiredToFail(by otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        isEnabled && otherGestureRecognizer === drawing
    }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard state == .possible, touches.count == 1, let touch = touches.first, let space = host ?? self.view,
              let edge = startsAt?(touch.location(in: space)) else {
            if state == .possible { state = .failed }
            return
        }
        self.edge = edge
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        if state == .began || state == .changed { state = .changed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        if state == .began || state == .changed { state = .ended } else { state = .failed }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        state = .cancelled
    }

    override func reset() {
        super.reset()
        edge = nil
    }
}

/// The ruler or set square as drawn: translucent, its scale (if the format is known), the angle while it is turned.
/// Its bounds are centred on its pivot (RulerGeometry's local coordinates).
final class ReaderRulerView: UIView {
    var kind = RulerGeometry.Kind.ruler { didSet { if kind != oldValue { setNeedsDisplay() } } }
    var pointsPerMM: CGFloat? { didSet { if pointsPerMM != oldValue { setNeedsDisplay() } } }
    var shownAngle: Int? { didSet { if shownAngle != oldValue { setNeedsDisplay() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var bounds: CGRect { didSet { if bounds.size != oldValue.size { setNeedsDisplay() } } }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let size = bounds.size
        let outline = RulerGeometry.outline(of: kind, size: size)
        let body = UIBezierPath()
        body.move(to: outline[0])
        for p in outline.dropFirst() { body.addLine(to: p) }
        body.close()
        UIColor(white: 0.97, alpha: 0.72).setFill()
        body.fill()
        UIColor(white: 0.25, alpha: 0.55).setStroke()
        body.lineWidth = 1
        body.stroke()
        let ink = UIColor(white: 0.1, alpha: 0.85)
        let half = size.width / 2
        switch kind {
        case .ruler:
            let w = size.height / 2
            if let ppm = pointsPerMM {
                // Ticks only: no numbers on the bar.
                drawScale(context, along: CGPoint(x: 0, y: -w), inward: 1, length: size.width, ppm: ppm, color: ink, labels: false)
                drawScale(context, along: CGPoint(x: 0, y: w), inward: -1, length: size.width, ppm: ppm, color: ink, labels: false)
            }
        case .triangle:
            // Middle line up to the right angle, the half circle of degrees around the zero.
            context.saveGState()
            ink.withAlphaComponent(0.5).setStroke()
            let middle = UIBezierPath()
            middle.move(to: CGPoint(x: 0, y: 0))
            middle.addLine(to: CGPoint(x: 0, y: -half + 6))
            middle.lineWidth = 0.75
            middle.stroke()
            context.restoreGState()
            drawDegrees(radius: half * 0.62, half: half, color: ink)
            if let ppm = pointsPerMM {
                drawScale(context, along: .zero, inward: -1, length: size.width * 0.96, ppm: ppm, color: ink, labels: true)
            }
        }
        if let angle = shownAngle {
            let text = "\(angle)°"
            let font = UIFont.monospacedDigitSystemFont(ofSize: 22, weight: .semibold)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
            let textSize = (text as NSString).size(withAttributes: attributes)
            let center = kind == .ruler ? CGPoint.zero : CGPoint(x: 0, y: -half * 0.3)
            let box = CGRect(x: center.x - textSize.width / 2 - 10, y: center.y - textSize.height / 2 - 4,
                             width: textSize.width + 20, height: textSize.height + 8)
            UIColor(white: 0.1, alpha: 0.8).setFill()
            UIBezierPath(roundedRect: box, cornerRadius: box.height / 2).fill()
            (text as NSString).draw(at: CGPoint(x: box.minX + 10, y: box.minY + 4), withAttributes: attributes)
        }
    }

    /// A millimetre scale along the line through `along` (local x direction), ticks going `inward` (+1 down, -1 up).
    private func drawScale(_ context: CGContext, along origin: CGPoint, inward: CGFloat, length: CGFloat, ppm: CGFloat, color: UIColor,
                           labels: Bool) {
        let ticks = RulerGeometry.ticks(length: length - 8, pointsPerMM: ppm)
        let path = UIBezierPath()
        for tick in ticks {
            let height: CGFloat = tick.level == 2 ? 14 : tick.level == 1 ? 10 : 6
            path.move(to: CGPoint(x: origin.x + tick.position, y: origin.y))
            path.addLine(to: CGPoint(x: origin.x + tick.position, y: origin.y + inward * height))
        }
        color.setStroke()
        path.lineWidth = 0.75
        path.stroke()
        guard labels else { return }
        for tick in ticks {
            guard let text = tick.label else { continue }
            let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                                                             .foregroundColor: color]
            let size = (text as NSString).size(withAttributes: attributes)
            let y = inward > 0 ? origin.y + 16 : origin.y - 16 - size.height
            (text as NSString).draw(at: CGPoint(x: origin.x + tick.position - size.width / 2, y: y), withAttributes: attributes)
        }
    }

    /// The half circle 0–180° around the middle of the long edge: two rows of numbers, as on a set square from school.
    /// A number only where it lies wholly inside the set square (`half`: half its long edge), clear of the long edge:
    /// those at 0° and 180° would reach over it.
    private func drawDegrees(radius: CGFloat, half: CGFloat, color: UIColor) {
        let arc = UIBezierPath(arcCenter: .zero, radius: radius, startAngle: .pi, endAngle: 0, clockwise: true)
        color.withAlphaComponent(0.6).setStroke()
        arc.lineWidth = 0.75
        arc.stroke()
        let marks = UIBezierPath()
        let font = UIFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)
        for mark in RulerGeometry.degreeMarks(radius: radius) {
            let a = CGFloat(mark.degrees) * .pi / 180
            let direction = CGPoint(x: cos(a), y: -sin(a))
            let length: CGFloat = mark.level == 2 ? 12 : mark.level == 1 ? 8 : 4
            marks.move(to: CGPoint(x: direction.x * radius, y: direction.y * radius))
            marks.addLine(to: CGPoint(x: direction.x * (radius - length), y: direction.y * (radius - length)))
            guard mark.level == 2 else { continue }
            for (value, distance) in [(mark.degrees, radius - 22), (180 - mark.degrees, radius - 36)] {
                let text = "\(value)" as NSString
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color.withAlphaComponent(distance < radius - 30 ? 0.55 : 0.9)]
                let size = text.size(withAttributes: attributes)
                let box = CGRect(x: direction.x * distance - size.width / 2, y: direction.y * distance - size.height / 2,
                                 width: size.width, height: size.height)
                // Inside: above the long edge, and inside both legs (|x| - y ≤ half, y up being negative).
                let margin: CGFloat = 3
                guard box.maxY <= -margin, max(abs(box.minX), abs(box.maxX)) - box.minY <= half - margin else { continue }
                text.draw(at: box.origin, withAttributes: attributes)
            }
        }
        color.setStroke()
        marks.lineWidth = 0.75
        marks.stroke()
    }
}

/// The choice behind the ruler button's long press: Lineal or Geodreieck (remembered).
struct RulerKindMenu: View {
    @Environment(\.appLanguage) private var appLanguage
    @AppStorage(RulerGeometry.kindKey) private var kind = RulerGeometry.Kind.ruler.rawValue

    var body: some View {
        Picker(tr("Lineal"), selection: $kind) {
            Label(tr("Lineal"), systemImage: "ruler").tag(RulerGeometry.Kind.ruler.rawValue)
            Label(tr("Geodreieck"), systemImage: "triangle").tag(RulerGeometry.Kind.triangle.rawValue)
        }
    }
}

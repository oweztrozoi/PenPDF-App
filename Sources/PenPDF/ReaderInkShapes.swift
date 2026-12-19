import PencilKit
import SwiftUI
import UIKit

/// The pen's rows in Einstellungen beside "Kritzeln zum Löschen": its sensitivity and "Halten für Formen".
struct ScribblePenSettingsRows: View {
    @Environment(\.appLanguage) private var appLanguage
    let scribbleErase: Bool
    @AppStorage(ConfigStore.Key.scribbleSensitivity) private var sensitivity = ScribbleErase.Sensitivity.normal.rawValue
    @AppStorage(ConfigStore.Key.shapeHold) private var shapeHold = true

    var body: some View {
        if scribbleErase {
            Picker(tr("Empfindlichkeit"), selection: $sensitivity) {
                ForEach(ScribbleErase.Sensitivity.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
            }
        }
        Toggle(isOn: $shapeHold) {
            VStack(alignment: .leading, spacing: 2) {
                Text(tr("Halten für Formen"))
                Text(tr("Am Ende eines Strichs den Stift kurz ruhig halten: aus der Linie wird eine gerade Linie, ein Kreis, eine Ellipse, ein Rechteck, ein Dreieck oder ein Pfeil."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

//  "Halten für Formen": watches the Pencil on the canvas (a touch observer of its own, beside the palm guard's; it takes
//  part in no gesture). When the Pencil rests still at the end of a stroke (InkShape.Hold), the shape the stroke makes
//  is shown over it; lifted then, the reader puts that shape in the stroke's place (Reader.swift, replaceStrokeWithShape)
//  as one undo step, in the stroke's pen, colour and width. Moving on lets the shape go; the stroke stays as drawn.

@MainActor
final class ReaderShapeHold {
    /// The setting, read live (on unless switched off).
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: ConfigStore.Key.shapeHold) as? Bool ?? true
    }

    private let observer = ReaderTouchStream()
    private weak var canvas: PKCanvasView?
    /// Whether a stroke the Pencil begins at a point (canvas coordinates) is one to watch: a pen, no ruler edge, …
    var watches: ((CGPoint) -> Bool)?
    /// Canvas point to drawing coordinates, and the zoom.
    var toLayout: ((CGPoint) -> CGPoint)?
    var zoom: (() -> CGFloat)?
    /// Where the preview is drawn (drawing coordinates).
    var previewContainer: (() -> UIView?)?

    private weak var touch: UITouch?
    private var hold: InkShape.Hold?
    private var points: [CGPoint] = []
    private var strokeBegan = Date.distantPast
    private var isCheckPlanned = false
    /// The shape shown while the Pencil rests, and when the stroke began.
    private(set) var armed: (shape: InkShape.Shape, began: Date)?
    private var lifted: Date?
    private let preview = CAShapeLayer()

    func attach(to canvas: PKCanvasView) {
        self.canvas = canvas
        observer.onBegan = { [weak self] touch in self?.began(touch) }
        observer.onMoved = { [weak self] touch in self?.moved(touch) }
        observer.onEnded = { [weak self] touch in self?.ended(touch) }
        canvas.addGestureRecognizer(observer)
        preview.fillColor = nil
        preview.lineCap = .round
        preview.lineJoin = .round
    }

    /// The shape to put in place of the stroke that has just ended (began after `strokeBegan` - 1 s), once: nil if the
    /// Pencil did not rest still at its end or the stroke ended a while ago.
    func takeShape(forStrokeMadeAt created: Date) -> InkShape.Shape? {
        defer { disarm() }
        // Lifted (its end may be reported to this observer a moment after PencilKit's), not long ago.
        let isUp = touch.map { $0.phase == .ended || $0.phase == .cancelled } ?? true
        guard let armed, isUp, Date().timeIntervalSince(lifted ?? Date()) < 1.5, touch?.phase != .cancelled,
              created.timeIntervalSince(armed.began) > -1 else { return nil }
        return armed.shape
    }

    /// Forgets a shape held (undo, redo, another tool).
    func disarm() {
        armed = nil
        lifted = nil
        preview.removeFromSuperlayer()
        preview.path = nil
    }

    private func began(_ touch: UITouch) {
        guard touch.type == .pencil, let canvas else { return }
        disarm()
        self.touch = nil
        hold = nil
        points = []
        let location = touch.location(in: canvas)
        guard Self.isEnabled, watches?(location) ?? false else { return }
        self.touch = touch
        strokeBegan = Date()
        hold = InkShape.Hold(at: touch.location(in: nil), time: touch.timestamp)
        if let toLayout { points.append(toLayout(location)) }
    }

    private func moved(_ touch: UITouch) {
        guard touch === self.touch, var hold, let canvas else { return }
        if let toLayout { points.append(toLayout(touch.location(in: canvas))) }
        if points.count > 20_000 { points.removeFirst(points.count - 20_000) }
        if hold.moved(to: touch.location(in: nil), time: touch.timestamp), armed != nil {
            // Moving on: the shape lets go, the stroke goes on as drawn.
            disarm()
        }
        self.hold = hold
        planCheck()
    }

    private func ended(_ touch: UITouch) {
        guard touch === self.touch else { return }
        self.touch = nil
        hold = nil
        if touch.phase == .cancelled { disarm() }
        if armed != nil {
            let now = Date()
            lifted = now
            // PencilKit drew no stroke (nothing takes the shape): the preview goes after a while all the same.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.lifted == now else { return }
                self.disarm()
            }
        }
    }

    /// Looks again when the hold would be complete (one check pending at a time).
    private func planCheck() {
        guard !isCheckPlanned, armed == nil, let hold else { return }
        isCheckPlanned = true
        let delay = max(hold.dueTime - ProcessInfo.processInfo.systemUptime, 0.02)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.isCheckPlanned = false
            self.check()
        }
    }

    private func check() {
        guard armed == nil, let hold, let touch, touch.phase != .ended, touch.phase != .cancelled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard hold.isHeld(at: now) else {
            if now < hold.dueTime { planCheck() }
            return
        }
        guard let shape = InkShape.recognize(points, pointsPerUnit: max(zoom?() ?? 1, 0.01)) else { return }
        armed = (shape, strokeBegan)
        showPreview(shape)
        if #available(iOS 17.5, *), let canvas {
            UICanvasFeedbackGenerator(view: canvas).alignmentOccurred(at: touch.location(in: canvas))
        }
    }

    private func showPreview(_ shape: InkShape.Shape) {
        guard let container = previewContainer?() else { return }
        let outline = shape.outline(step: 2 / max(zoom?() ?? 1, 0.01))
        guard let first = outline.first else { return }
        let path = UIBezierPath()
        path.move(to: first)
        for p in outline.dropFirst() { path.addLine(to: p) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preview.strokeColor = UIColor.systemBlue.withAlphaComponent(0.75).cgColor
        preview.lineWidth = 2.5 / max(zoom?() ?? 1, 0.01)
        preview.lineDashPattern = [NSNumber(value: Double(6 / max(zoom?() ?? 1, 0.01))), NSNumber(value: Double(4 / max(zoom?() ?? 1, 0.01)))]
        preview.path = path.cgPath
        if preview.superlayer !== container.layer { container.layer.addSublayer(preview) }
        CATransaction.commit()
    }

    /// The stroke `original` redrawn as `shape`: its ink, its median width, opacity and pressure, corners kept sharp.
    static func stroke(_ shape: InkShape.Shape, like original: PKStroke, zoom: CGFloat) -> PKStroke? {
        let samples = Array(original.path)
        guard !samples.isEmpty else { return nil }
        func median(_ values: [CGFloat]) -> CGFloat { values.sorted()[values.count / 2] }
        let t = original.transform
        let scale = sqrt(abs(t.a * t.d - t.b * t.c))
        let factor = scale.isFinite && scale > 0 ? scale : 1
        let size = CGSize(width: median(samples.map(\.size.width)) * factor, height: median(samples.map(\.size.height)) * factor)
        let opacity = median(samples.map(\.opacity)), force = median(samples.map(\.force))
        let azimuth = median(samples.map(\.azimuth)), altitude = median(samples.map(\.altitude))
        let outline = shape.outline(step: max(size.width, 1.5 / max(zoom, 0.01)), cornerRepeat: 3)
        guard outline.count >= 2 else { return nil }
        let duration = max(samples.last?.timeOffset ?? 0.5, 0.2)
        let points = outline.enumerated().map { index, location in
            PKStrokePoint(location: location, timeOffset: duration * TimeInterval(index) / TimeInterval(outline.count - 1), size: size,
                          opacity: opacity, force: force, azimuth: azimuth, altitude: altitude)
        }
        return PKStroke(ink: original.ink, path: PKStrokePath(controlPoints: points, creationDate: original.path.creationDate))
    }

    /// The stroke's points in drawing coordinates.
    static func layoutPoints(of stroke: PKStroke) -> [CGPoint] {
        stroke.path.map { $0.location.applying(stroke.transform) }
    }
}

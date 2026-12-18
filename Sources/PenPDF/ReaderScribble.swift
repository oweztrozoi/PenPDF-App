import PencilKit
import UIKit

//  "Kritzeln zum Löschen": between PencilKit and the decision in ScribbleErase.swift. Hands the stroke that just
//  ended and the strokes around it over, and lets what was erased fade out. The reader does the erasing itself as
//  one undo step (Reader.swift, eraseScribble).

enum ReaderScribble {
    /// The setting, read live (on unless switched off).
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: ConfigStore.Key.scribbleErase) as? Bool ?? true
    }

    /// The writing tools a scribble may be drawn with. Not the marker, watercolour or crayon: going back and forth
    /// with them over writing highlights or colours it in.
    static func isWritingInk(_ type: PKInkingTool.InkType) -> Bool {
        switch type {
        case .pen, .pencil, .monoline, .fountainPen: return true
        default: return false
        }
    }

    /// "Empfindlichkeit" as set, read live (ScribbleErase.Tuning).
    static var tuning: ScribbleErase.Tuning { .current() }

    /// The stroke alone, before anything else: a writing tool, enough points, its own duration in range.
    static func mayBeScribble(_ stroke: PKStroke, tuning: ScribbleErase.Tuning = ReaderScribble.tuning) -> Bool {
        isWritingInk(stroke.ink.inkType)
            && ScribbleErase.mayBeScribble(points: stroke.path.count, duration: stroke.path.last?.timeOffset ?? 0, tuning: tuning)
    }

    /// When the stroke's last point was drawn.
    static func endDate(of stroke: PKStroke) -> Date {
        stroke.path.creationDate.addingTimeInterval(stroke.path.last?.timeOffset ?? 0)
    }

    /// The indices (into `strokes`) of the strokes that go with the scribble, its own (the last) not included;
    /// empty if it is no scribble over ink. `zoom`: screen points per drawing unit. Main thread; looks at the other
    /// strokes only once the scribble's shape and speed qualify, and then only at those whose bounds meet it.
    static func strokesToErase(in strokes: [PKStroke], zoom: CGFloat) -> [Int] {
        let tuning = ReaderScribble.tuning
        guard let scribble = strokes.last, mayBeScribble(scribble, tuning: tuning) else { return [] }
        let transform = scribble.transform
        let samples = scribble.path.map { point in
            let location = point.location.applying(transform)
            return ScribbleErase.Sample(x: location.x, y: location.y, t: point.timeOffset)
        }
        guard case let .success(shape) = ScribbleErase.shape(of: samples, width: lineWidth(of: scribble), pointsPerUnit: zoom,
                                                                    tuning: tuning)
        else { return [] }
        let area = shape.box.insetBy(dx: -shape.reach - 2, dy: -shape.reach - 2)
        var indices: [Int] = []
        var ink: [ScribbleErase.Ink] = []
        for (index, stroke) in strokes.dropLast().enumerated() {
            let bounds = stroke.renderBounds
            guard !bounds.isNull, bounds.intersects(area) else { continue }
            indices.append(index)
            ink.append(ScribbleErase.Ink(points: stroke.path.map { $0.location.applying(stroke.transform) }, bounds: bounds))
        }
        guard !ink.isEmpty else { return [] }
        return ScribbleErase.verdict(for: shape, ink: ink).erased.map { indices[$0] }
    }

    /// The stroke's line width in drawing units (median of its points, scaled by its transform).
    private static func lineWidth(of stroke: PKStroke) -> CGFloat {
        let widths = stroke.path.map { max($0.size.width, $0.size.height) }.sorted()
        guard !widths.isEmpty else { return 1 }
        let t = stroke.transform
        let scale = sqrt(abs(t.a * t.d - t.b * t.c))
        return widths[widths.count / 2] * (scale.isFinite && scale > 0 ? scale : 1)
    }

    /// Shows `strokes` (drawing coordinates) in `container` (whose coordinates are the drawing's, as the overlay's
    /// content) and fades them out, so that erased ink goes softly instead of vanishing. Does nothing if no picture
    /// can be made. The picture is at most 2048 pixels on its long side (it is gone in a moment anyway).
    static func fadeOut(_ strokes: [PKStroke], in container: UIView, zoom: CGFloat, displayScale: CGFloat) {
        let rect = strokes.reduce(CGRect.null) { $0.union($1.renderBounds) }.insetBy(dx: -2, dy: -2)
        guard !rect.isNull, rect.width > 0, rect.height > 0, rect.width.isFinite, rect.height.isFinite else { return }
        let scale = min(max(zoom * displayScale, 0.1), 2048 / max(rect.width, rect.height))
        guard let image = ReaderInkImageRenderer.image(of: PKDrawing(strokes: strokes), from: rect, scale: scale) else { return }
        let view = UIImageView(image: image)
        view.frame = rect
        view.isUserInteractionEnabled = false
        container.addSubview(view)
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]) {
            view.alpha = 0
        } completion: { _ in
            view.removeFromSuperview()
        }
    }

    /// A light tick from an Apple Pencil Pro (iPads themselves have no haptics).
    static func feedback(in view: UIView, at location: CGPoint) {
        if #available(iOS 17.5, *) {
            UICanvasFeedbackGenerator(view: view).pathCompleted(at: location)
        }
    }
}

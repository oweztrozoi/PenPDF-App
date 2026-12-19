//
//  CorrectionSketchView.swift
//  PenPDF
//
//  A sketch of the AI on the correction card (CorrectionSketch): drawn by the sticker renderer onto a paper-coloured
//  tile (the card is dark glass, the sketch is drawn for paper), as wide as the card; a tap shows it large. "Auf das
//  Blatt legen" renders it into a transparent PNG and lays it like a sticker (ReaderController.placeSketch): in the
//  document's stickers folder and layout.json only — not into a pack, the favourites or the sticker backup — sized and
//  placed from what the mode shows (CorrectionSketchPlacement: inside the clear part beside its spot, never under the
//  card), selected, so it can be dragged and resized at once; it syncs with the notes and goes into the exported PDF
//  like any placed sticker. The sticker carries the sketch's key, so while it lies there the same button reads "Vom
//  Blatt entfernen" and takes it off again (across leaving the mode or the app, undo and redo; deleted by other means,
//  the button lays it anew). Leaving the mode keeps it as a normal sticker; "Korrekturen und Feedback löschen" leaves
//  it: it is the user's content once laid.
//  Also the CoreText part of the SVG renderer (texts of StickerSVG, drawn by StickerImport.rasterize).
//

import CoreText
import SwiftUI
import UIKit

enum CorrectionSketchArt {
    /// Longest edge of the picture laid on the sheet (sharp when enlarged) and of the one on the card.
    static let placedEdge = 1600
    static let cardEdge = 1200

    private static let cache = NSCache<NSString, UIImage>()

    /// The sketch drawn, transparent around it; nil if it cannot be drawn.
    static func image(_ svg: String, longEdge: Int = cardEdge) -> UIImage? {
        let key = "\(longEdge):\(svg.hashValue):\(svg.utf8.count)" as NSString
        if let image = cache.object(forKey: key) { return image }
        guard let picture = StickerSVG.parse(svg), let cgImage = StickerImport.rasterize(picture, longEdge: longEdge) else { return nil }
        let image = UIImage(cgImage: cgImage)
        cache.setObject(image, forKey: key)
        return image
    }

    static func png(_ svg: String) -> Data? {
        guard let picture = StickerSVG.parse(svg), let image = StickerImport.rasterize(picture, longEdge: placedEdge) else { return nil }
        return StickerImport.png(of: image)
    }

    /// Lays the sketch on the sheet beside `region` (the spot it explains), selected (ReaderController.placeSketch).
    /// False if it could not.
    @MainActor
    static func place(_ sketch: CorrectionSketch, beside region: String?, controller: ReaderController) -> Bool {
        guard let data = png(sketch.svg) else { return false }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("skizze-\(UUID().uuidString).png")
        guard (try? data.write(to: url, options: .atomic)) != nil else { return false }
        defer { try? FileManager.default.removeItem(at: url) }
        return controller.placeSketch(at: url, key: sketch.key, beside: region)
    }
}

/// Which sketches lie on the sheets (CorrectionSketch.key), from the reader's layout; the cards' buttons follow it.
@MainActor
final class CorrectionSketchShelf: ObservableObject {
    @Published private(set) var keys: Set<String> = []

    func update(_ keys: Set<String>) {
        if self.keys != keys { self.keys = keys }
    }
}

/// The paper the sketch is shown on: light, a little warm, whatever the system's appearance.
private let sketchPaper = Color(red: 0.985, green: 0.978, blue: 0.955)

/// The sketch on the card, its caption and "Auf das Blatt legen" / "Vom Blatt entfernen"; nothing when there is none
/// or it cannot be drawn.
struct CorrectionSketchCard: View {
    @Environment(\.appLanguage) private var appLanguage
    let sketch: CorrectionSketch?
    /// The region the sketch explains (its finding's, else its example's): laid next to it.
    var region: String? = nil
    let controller: ReaderController
    var size: CGFloat = 17
    /// The sketches on the sheets (the reader's layout): whether this one lies there.
    @ObservedObject private var shelf: CorrectionSketchShelf
    @State private var failed = false
    @State private var enlarged = false

    init(sketch: CorrectionSketch?, region: String? = nil, controller: ReaderController, size: CGFloat = 17) {
        self.sketch = sketch
        self.region = region
        self.controller = controller
        self.size = size
        _shelf = ObservedObject(wrappedValue: controller.placedSketches)
    }

    var body: some View {
        if let sketch, let image = CorrectionSketchArt.image(sketch.svg) {
            let key = sketch.key
            let placed = shelf.keys.contains(key)
            VStack(alignment: .leading, spacing: CorrectionMetrics.small) {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 300)
                    .padding(CorrectionMetrics.gap)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(sketchPaper))
                    .contentShape(Rectangle())
                    .onTapGesture { enlarged = true }
                    .accessibilityLabel(sketch.caption.map { tr("Skizze: \(CorrectionMath.plainText($0))") } ?? tr("Skizze"))
                    .accessibilityHint(tr("Zeigt die Skizze groß"))
                    .accessibilityAddTraits(.isButton)
                if let caption = sketch.caption {
                    MathRichText(text: caption, size: size, color: UIColor.label.withAlphaComponent(0.8)).font(.subheadline)
                }
                Button(role: placed ? .destructive : nil) {
                    // One sketch, one picture on the sheet: the button lays it or takes it off again.
                    if placed {
                        controller.removeSketch(key)
                        failed = false
                    } else {
                        let ok = CorrectionSketchArt.place(sketch, beside: region, controller: controller)
                        failed = !ok
                        if ok { UINotificationFeedbackGenerator().notificationOccurred(.success) }
                    }
                } label: {
                    Label(placed ? tr("Vom Blatt entfernen") : failed ? tr("Ging nicht – noch einmal") : tr("Auf das Blatt legen"),
                          systemImage: placed ? "trash" : "plus.rectangle.on.rectangle")
                }
                .buttonStyle(CorrectionButtonStyle(kind: placed ? .destructive : .glass, height: 40, fill: false))
                .accessibilityHint(placed ? tr("Nimmt die Skizze wieder vom Blatt")
                                          : tr("Legt die Skizze neben die Stelle aufs Blatt; mit dem Rahmen verschieben, an der Ecke vergrößern"))
            }
            .sheet(isPresented: $enlarged) {
                CorrectionSketchLarge(sketch: sketch)
            }
        }
    }
}

/// The sketch large, with its caption.
private struct CorrectionSketchLarge: View {
    @Environment(\.appLanguage) private var appLanguage
    let sketch: CorrectionSketch
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: CorrectionMetrics.medium) {
                if let image = CorrectionSketchArt.image(sketch.svg, longEdge: CorrectionSketchArt.placedEdge) {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .padding(CorrectionMetrics.medium)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(sketchPaper))
                }
                if let caption = sketch.caption {
                    MathRichText(text: caption, size: 19, color: .label).font(.body)
                }
            }
            .padding(CorrectionMetrics.inset)
            .navigationTitle(tr("Skizze"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("Fertig")) { dismiss() } } }
        }
    }
}

// MARK: - Texts of the SVG renderer

extension StickerImport {
    /// One text run of an SVG, into a context whose user space is the SVG's (y down).
    static func drawText(_ text: SVGText, in context: CGContext) {
        guard !text.text.isEmpty, text.fontSize.isFinite, text.fontSize > 0 else { return }
        let size = CGFloat(min(text.fontSize, 1000))
        var font = UIFont.systemFont(ofSize: size, weight: text.bold ? .semibold : .regular)
        if text.italic, let descriptor = font.fontDescriptor.withSymbolicTraits(.traitItalic) {
            font = UIFont(descriptor: descriptor, size: size)
        }
        let color = CGColor(srgbRed: text.fill.red, green: text.fill.green, blue: text.fill.blue, alpha: text.fill.alpha)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font as CTFont,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text.text, attributes: attributes))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        var x = CGFloat(text.x)
        if text.anchor == "middle" { x -= width / 2 } else if text.anchor == "end" { x -= width }
        var y = CGFloat(text.y)
        if text.baseline == "middle" { y += font.capHeight / 2 } else if text.baseline == "hanging" { y += ascent }
        let t = text.transform
        context.saveGState()
        context.concatenate(CGAffineTransform(a: t.a, b: t.b, c: t.c, d: t.d, tx: t.e, ty: t.f))
        context.translateBy(x: x, y: y)
        // The SVG's y runs down, CoreText's up.
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

import SwiftUI
import UIKit

//  The stickers' own symbol: a rounded square whose lower right corner is peeling off. No SF Symbol (a name the system
//  does not know draws nothing on the device); drawn here as a template picture, so it takes the foreground colour
//  like the symbols beside it (light, dark, the white of the main button), at their size and line weight.
//  ReaderIcon hands out every action's icon as an Image and knows this one by ReaderAction.stickerIcon.

/// The outline: a rounded square, its lower right corner cut off diagonally (where it peels), in a unit square.
struct StickerGlyphShape: Shape {
    /// How much of the side the peeled corner takes.
    var peel: CGFloat = 0.36

    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let box = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side).insetBy(dx: side * 0.1, dy: side * 0.1)
        let r = box.width * 0.2, cut = box.width * peel
        var path = Path()
        path.move(to: CGPoint(x: box.minX + r, y: box.minY))
        path.addLine(to: CGPoint(x: box.maxX - r, y: box.minY))
        path.addQuadCurve(to: CGPoint(x: box.maxX, y: box.minY + r), control: CGPoint(x: box.maxX, y: box.minY))
        path.addLine(to: CGPoint(x: box.maxX, y: box.maxY - cut))
        path.addLine(to: CGPoint(x: box.maxX - cut, y: box.maxY))
        path.addLine(to: CGPoint(x: box.minX + r, y: box.maxY))
        path.addQuadCurve(to: CGPoint(x: box.minX, y: box.maxY - r), control: CGPoint(x: box.minX, y: box.maxY))
        path.addLine(to: CGPoint(x: box.minX, y: box.minY + r))
        path.addQuadCurve(to: CGPoint(x: box.minX + r, y: box.minY), control: CGPoint(x: box.minX, y: box.minY))
        path.closeSubpath()
        return path
    }

    /// The flap folded back over the sticker: from one end of the cut to the other, bulging inwards.
    func flap(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let box = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side).insetBy(dx: side * 0.1, dy: side * 0.1)
        let cut = box.width * peel
        var path = Path()
        path.move(to: CGPoint(x: box.maxX, y: box.maxY - cut))
        path.addQuadCurve(to: CGPoint(x: box.maxX - cut, y: box.maxY), control: CGPoint(x: box.maxX - cut * 1.05, y: box.maxY - cut * 1.05))
        path.closeSubpath()
        return path
    }
}

@MainActor
enum StickerGlyph {
    private static var cache: [String: UIImage] = [:]

    /// The symbol as a template picture `pointSize` tall (as an SF Symbol at that font size), lines of
    /// `weight`; `filled` shades the sticker (the "active" look).
    @MainActor
    static func image(pointSize: CGFloat, weight: UIImage.SymbolWeight = .regular, filled: Bool = false) -> UIImage {
        let key = "\(pointSize)-\(weight.rawValue)-\(filled)"
        if let image = cache[key] { return image }
        // About the box of a square SF Symbol at this size, the lines about as thick as its strokes.
        let side = (pointSize * 1.2).rounded()
        let line: CGFloat
        switch weight {
        case .ultraLight, .thin, .light: line = pointSize * 0.065
        case .regular: line = pointSize * 0.085
        case .medium: line = pointSize * 0.095
        case .semibold: line = pointSize * 0.105
        default: line = pointSize * 0.12
        }
        let shape = StickerGlyphShape()
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        let outline = UIBezierPath(cgPath: shape.path(in: rect).cgPath)
        let flap = UIBezierPath(cgPath: shape.flap(in: rect).cgPath)
        for path in [outline, flap] {
            path.lineWidth = line
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
        }
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in
            UIColor.black.setStroke()
            UIColor.black.setFill()
            if filled {
                UIColor.black.withAlphaComponent(0.3).setFill()
                outline.fill()
                UIColor.black.setFill()
            }
            outline.stroke()
            flap.fill()
            flap.stroke()
        }.withRenderingMode(.alwaysTemplate)
        cache[key] = image
        return image
    }
}

/// Every action's icon as an Image: the SF Symbol of that name, or the stickers' own symbol.
enum ReaderIcon {
    @MainActor
    static func image(_ name: String, pointSize: CGFloat = 17, weight: UIImage.SymbolWeight = .regular) -> Image {
        if name == ReaderAction.stickerIcon {
            return Image(uiImage: StickerGlyph.image(pointSize: pointSize, weight: weight)).renderingMode(.template)
        }
        return Image(systemName: name)
    }

    /// A menu entry or a list row with an action's icon.
    @MainActor
    static func label(_ title: String, _ icon: String) -> Label<Text, Image> {
        Label { Text(title) } icon: { image(icon) }
    }
}

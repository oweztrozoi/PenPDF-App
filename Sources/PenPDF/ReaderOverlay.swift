//
//  ReaderOverlay.swift
//  PenPDF
//
//  What lies above the ink but belongs to the sheets: Claude's corrections and the buttons that join the
//  parts of a split sheet again. Like the underlay, the overlay's `content` is in layout coordinates and
//  follows the canvas's zoom and offset; it takes no touches, so drawing and scrolling go to the canvas as
//  before. Corrections are document content and scale with the zoom (shape layers, sharp at every zoom).
//  A join button is a control and keeps its size on screen: a blue capsule with an icon and
//  „Zusammenfügen“ in the middle of the gap between two parts (its touches are handled by the reader's
//  gesture recognisers on the canvas, this view only draws).
//

import QuartzCore
import UIKit

final class ReaderOverlayView: UIView {
    let content = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true
        isUserInteractionEnabled = false
        content.layer.anchorPoint = .zero
        content.backgroundColor = .clear
        content.isUserInteractionEnabled = false
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Same mapping as ReaderUnderlayView: layout point p appears at p · zoomScale − contentOffset.
    func sync(zoomScale: CGFloat, contentOffset: CGPoint, contentHeight: CGFloat) {
        let size = CGSize(width: ReaderLayoutMetrics.contentWidth, height: contentHeight)
        if content.bounds.size != size { content.bounds = CGRect(origin: .zero, size: size) }
        let transform = CGAffineTransform(scaleX: zoomScale, y: zoomScale)
        if content.transform != transform { content.transform = transform }
        let position = CGPoint(x: -contentOffset.x, y: -contentOffset.y)
        if content.layer.position != position { content.layer.position = position }
    }
}

/// The overlay of one sheet, in that sheet's layout coordinates.
final class ReaderSheetOverlayView: UIView {
    /// Where a join button takes touches, centred on it (points on screen): finger-sized, a little more than
    /// the capsule (38 pt high), and no more, since it reaches into the sheets above and below the gap.
    static let mergeButtonTouchSize = CGSize(width: 200, height: 46)

    private let reviewLayer = CALayer()
    private var mergeButton: ReaderMergeButton?
    private var zoom: CGFloat = 1

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        reviewLayer.zPosition = 1
        layer.addSublayer(reviewLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setReview(_ figures: [ReaderReviewFigure], visible: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        reviewLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        for sublayer in ReaderReviewPainter.layers(for: figures) { reviewLayer.addSublayer(sublayer) }
        reviewLayer.isHidden = !visible
        CATransaction.commit()
    }

    func setReviewVisible(_ visible: Bool) {
        guard reviewLayer.isHidden == visible else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        reviewLayer.isHidden = !visible
        CATransaction.commit()
    }

    /// Shows (or removes) the button that joins this sheet with the part right above it: in the middle of
    /// the gap between them, above everything of both sheets.
    func setMergeButton(_ shown: Bool, zoom: CGFloat) {
        self.zoom = max(zoom, 0.01)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if shown {
            let button: ReaderMergeButton
            if let mergeButton {
                button = mergeButton
            } else {
                button = ReaderMergeButton()
                layer.addSublayer(button.container)
                mergeButton = button
            }
            // Over the sheet above it too (a sibling overlay).
            layer.zPosition = 1
            button.update(center: buttonCenter, zoom: self.zoom)
        } else if let mergeButton {
            mergeButton.container.removeFromSuperlayer()
            self.mergeButton = nil
            layer.zPosition = 0
        }
        CATransaction.commit()
    }

    func updateZoom(_ zoom: CGFloat) {
        let zoom = max(zoom, 0.01)
        guard abs(zoom - self.zoom) > 0.000_01 else { return }
        self.zoom = zoom
        guard let mergeButton else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mergeButton.update(center: buttonCenter, zoom: zoom)
        CATransaction.commit()
    }

    /// The middle of the gap above the sheet, in its layout coordinates.
    private var buttonCenter: CGPoint {
        CGPoint(x: bounds.width / 2, y: -ReaderLayoutMetrics.sheetGap / 2)
    }
}

/// The button that joins two parts of a split sheet. Its container is scaled by 1 / zoom, so inside it
/// lengths are screen points: a blue capsule with a white rim (clear on the black gap and on white paper),
/// an icon of two halves coming together and „Zusammenfügen“.
@MainActor
private final class ReaderMergeButton {
    let container = CALayer()
    private let capsule = CAShapeLayer()
    private let label = CALayer()

    static let height: CGFloat = 38
    private static let padding: CGFloat = 15
    private static let color = UIColor(red: 0.0, green: 0.45, blue: 0.95, alpha: 1).cgColor

    init() {
        container.anchorPoint = .zero
        container.bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        container.zPosition = 2
        let image = Self.labelImage
        let size = CGSize(width: image.size.width + 2 * Self.padding, height: Self.height)
        let rect = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
        capsule.path = CGPath(roundedRect: rect, cornerWidth: size.height / 2, cornerHeight: size.height / 2, transform: nil)
        capsule.fillColor = Self.color
        capsule.strokeColor = UIColor.white.cgColor
        capsule.lineWidth = 2
        capsule.shadowColor = UIColor.black.cgColor
        capsule.shadowOpacity = 0.35
        capsule.shadowRadius = 4
        capsule.shadowOffset = CGSize(width: 0, height: 1.5)
        capsule.shadowPath = capsule.path
        container.addSublayer(capsule)
        label.contents = image.cgImage
        label.contentsScale = image.scale
        label.frame = CGRect(x: -image.size.width / 2, y: -image.size.height / 2, width: image.size.width, height: image.size.height)
        container.addSublayer(label)
    }

    func update(center: CGPoint, zoom: CGFloat) {
        container.position = center
        container.transform = CATransform3DMakeScale(1 / zoom, 1 / zoom, 1)
    }

    /// Icon and text in white as one bitmap at screen scale (the container shows it 1:1).
    private static var labelImage: UIImage {
        let text = tr("Zusammenfügen")
        if let drawn = drawnLabel, drawn.text == text { return drawn.image }
        let image = drawLabel(text)
        drawnLabel = (text, image)
        return image
    }

    private static var drawnLabel: (text: String, image: UIImage)?

    private static func drawLabel(_ label: String) -> UIImage {
        let font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
        let text = label as NSString
        let textSize = text.size(withAttributes: attributes)
        let configuration = UIImage.SymbolConfiguration(pointSize: 14, weight: .bold)
        let symbol = ["arrow.down.and.line.horizontal.and.arrow.up", "rectangle.compress.vertical", "link"].lazy
            .compactMap { UIImage(systemName: $0, withConfiguration: configuration) }.first?
            .withTintColor(.white, renderingMode: .alwaysOriginal)
        let symbolSize = symbol?.size ?? .zero
        let spacing: CGFloat = symbol == nil ? 0 : 7
        let size = CGSize(width: ceil(symbolSize.width + spacing + textSize.width),
                          height: ceil(max(symbolSize.height, textSize.height)))
        let format = UIGraphicsImageRendererFormat()
        // Enough for every iPad screen; shown 1:1 in points.
        format.scale = 3
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            symbol?.draw(at: CGPoint(x: 0, y: (size.height - symbolSize.height) / 2))
            text.draw(at: CGPoint(x: symbolSize.width + spacing, y: (size.height - textSize.height) / 2), withAttributes: attributes)
        }
    }
}

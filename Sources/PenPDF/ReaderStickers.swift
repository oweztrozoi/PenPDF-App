import UIKit

//  The frame around a selected sticker in the reader: drag it to move, drag the corner to resize (aspect kept), and
//  buttons to delete, duplicate and put in front or behind. Screen coordinates (the reader places it on every scroll
//  and zoom); only touches on the frame, the corner and the buttons stop here — everything else goes through to the
//  page, so writing and scrolling go on. Fingers only: the Pencil writes over a sticker, it never moves it — except in
//  "Sticker bearbeiten" (ReaderController.stickerEditing), where the Pencil moves it too and every sticker is outlined,
//  and while the correction mode's card is up (nothing is written then), where it moves the selected one by its frame.

final class ReaderStickerEditorView: UIView {
    enum Action { case delete, duplicate, forward, backward }

    var onMove: ((CGPoint, UIGestureRecognizer.State) -> Void)?
    var onResize: ((CGPoint, UIGestureRecognizer.State) -> Void)?
    var onAction: ((Action) -> Void)?
    /// "Sticker bearbeiten": whether a point (this view's) lies on a sticker — such touches stop here, never reaching the
    /// page; a tap there selects (`onTap`), a drag picks the sticker up (`onPickUp`, false if there is none) and moves it.
    var isOnSticker: ((CGPoint) -> Bool)?
    var onTap: ((CGPoint) -> Void)?
    var onPickUp: ((CGPoint) -> Bool)?
    private var editing = false
    private var pencilMoves = false
    private var picking = false

    private let box = UIView()
    private let preview = UIImageView()
    private let handle = UIView()
    private let bar = UIStackView()
    /// Every sticker on screen, outlined in "Sticker bearbeiten".
    private let outlines = CAShapeLayer()
    private var move: UIPanGestureRecognizer!
    private var resize: UIPanGestureRecognizer!
    private var pick: UIPanGestureRecognizer!
    private var tap: UITapGestureRecognizer!
    private static let handleSize: CGFloat = 30

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        outlines.fillColor = nil
        outlines.lineWidth = 1
        outlines.lineDashPattern = [5, 3]
        layer.addSublayer(outlines)
        box.isHidden = true
        handle.isHidden = true
        bar.isHidden = true
        box.layer.borderWidth = 2
        preview.contentMode = .scaleToFill
        preview.isHidden = true
        box.addSubview(preview)
        addSubview(box)
        handle.backgroundColor = .white
        handle.layer.borderWidth = 2
        handle.layer.cornerRadius = Self.handleSize / 2
        handle.frame.size = CGSize(width: Self.handleSize, height: Self.handleSize)
        addSubview(handle)

        bar.axis = .horizontal
        bar.spacing = 2
        bar.backgroundColor = UIColor(white: 0.12, alpha: 0.92)
        bar.layer.cornerRadius = 10
        bar.layoutMargins = UIEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)
        bar.isLayoutMarginsRelativeArrangement = true
        for (title, action) in [(tr("Löschen"), Action.delete), (tr("Duplizieren"), .duplicate), (tr("Nach vorn"), .forward), (tr("Nach hinten"), .backward)] {
            var configuration = UIButton.Configuration.plain()
            configuration.title = title
            configuration.baseForegroundColor = action == .delete ? .systemRed : .white
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 6, bottom: 8, trailing: 6)
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = UIFont.systemFont(ofSize: 14, weight: .medium)
                return attributes
            }
            let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.onAction?(action) })
            bar.addArrangedSubview(button)
        }
        addSubview(bar)

        applyTint()

        move = UIPanGestureRecognizer(target: self, action: #selector(moved(_:)))
        move.maximumNumberOfTouches = 1
        box.addGestureRecognizer(move)
        resize = UIPanGestureRecognizer(target: self, action: #selector(resized(_:)))
        resize.maximumNumberOfTouches = 1
        handle.addGestureRecognizer(resize)
        pick = UIPanGestureRecognizer(target: self, action: #selector(picked(_:)))
        pick.maximumNumberOfTouches = 1
        addGestureRecognizer(pick)
        tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        addGestureRecognizer(tap)
        setEditing(false)
    }

    /// "Sticker bearbeiten": the Pencil moves and resizes too.
    func setEditing(_ on: Bool) {
        editing = on
        applyTouchTypes()
    }

    /// The Pencil moves and resizes the selected sticker by its frame (while nothing is written on the page: the
    /// correction mode's card is up).
    func setPencilMoves(_ on: Bool) {
        guard on != pencilMoves else { return }
        pencilMoves = on
        applyTouchTypes()
    }

    private func applyTouchTypes() {
        var types = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        if editing || pencilMoves { types.append(NSNumber(value: UITouch.TouchType.pencil.rawValue)) }
        move.allowedTouchTypes = types
        resize.allowedTouchTypes = types
        let pickTypes = editing ? types : [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pick.allowedTouchTypes = pickTypes
        tap.allowedTouchTypes = pickTypes
    }

    /// Outlines `rects` (screen points); empty: none.
    func showOutlines(_ rects: [CGRect]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outlines.frame = bounds
        if rects.isEmpty {
            outlines.path = nil
        } else {
            let path = CGMutablePath()
            for rect in rects { path.addRect(rect.insetBy(dx: -2, dy: -2)) }
            outlines.path = path
        }
        CATransaction.commit()
    }

    /// The frame in the accent colour ("Akzentfarbe": the window's tint).
    override func tintColorDidChange() {
        super.tintColorDidChange()
        applyTint()
    }

    private func applyTint() {
        box.layer.borderColor = tintColor.cgColor
        box.backgroundColor = tintColor.withAlphaComponent(0.06)
        outlines.strokeColor = tintColor.withAlphaComponent(0.8).cgColor
        handle.layer.borderColor = tintColor.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the frame at `rect` (screen points); nil hides it. While dragging, the picture is shown in it (the sheet
    /// leaves it out meanwhile). `actions`: the bar (delete, duplicate, …) beside it.
    func show(_ rect: CGRect?, image: CGImage?, dragging: Bool, actions: Bool = true) {
        guard let rect, rect.width.isFinite, rect.height.isFinite else {
            box.isHidden = true
            handle.isHidden = true
            bar.isHidden = true
            return
        }
        box.isHidden = false
        handle.isHidden = false
        box.frame = rect
        preview.frame = box.bounds
        preview.image = dragging ? image.map { UIImage(cgImage: $0) } : nil
        preview.isHidden = !dragging
        handle.center = CGPoint(x: rect.maxX, y: rect.maxY)
        bar.isHidden = dragging || !actions
        let size = bar.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        var origin = CGPoint(x: rect.midX - size.width / 2, y: rect.minY - size.height - 10)
        if origin.y < safeAreaInsets.top + 4 { origin.y = rect.maxY + Self.handleSize / 2 + 8 }
        origin.x = min(max(origin.x, 8), max(8, bounds.width - size.width - 8))
        origin.y = min(max(origin.y, 8), max(8, bounds.height - size.height - 8))
        bar.frame = CGRect(origin: origin, size: size)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden else { return nil }
        if !box.isHidden {
            if !bar.isHidden, bar.frame.contains(point) { return super.hitTest(point, with: event) }
            if handle.frame.insetBy(dx: -10, dy: -10).contains(point) { return handle }
            if box.frame.contains(point) { return box }
        }
        if editing, isOnSticker?(point) == true { return self }
        return nil
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        onTap?(recognizer.location(in: self))
    }

    @objc private func picked(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            // Where the drag began, not where it is now (it began after a few points).
            let translation = recognizer.translation(in: self)
            let location = recognizer.location(in: self)
            picking = onPickUp?(CGPoint(x: location.x - translation.x, y: location.y - translation.y)) ?? false
            if picking { onMove?(translation, .began) }
        case .changed:
            if picking { onMove?(recognizer.translation(in: self), .changed) }
        default:
            if picking { onMove?(recognizer.translation(in: self), recognizer.state) }
            picking = false
        }
    }

    @objc private func moved(_ recognizer: UIPanGestureRecognizer) {
        onMove?(recognizer.translation(in: self), recognizer.state)
    }

    @objc private func resized(_ recognizer: UIPanGestureRecognizer) {
        onResize?(recognizer.translation(in: self), recognizer.state)
    }
}

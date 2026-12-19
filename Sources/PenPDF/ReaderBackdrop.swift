//
//  ReaderBackdrop.swift
//  PenPDF
//
//  The reader's background ("Hintergrund"): one static view at the bottom of the underlay, under the sheets and the
//  transparent canvas, fixed to the screen (it does not scroll), taking no touches. Black, a colour, the picture
//  chosen in the settings (aspect fill), or the glow of what is on screen; picture and glow under a black veil
//  (dimming). The decisions are ReaderBackground's (ReaderBackgroundLogic.swift). The screen only.
//

import CoreGraphics
import SwiftUI
import UIKit

final class ReaderBackdropView: UIView {
    private let imageView = UIImageView()
    private let veil = UIView()
    /// What is shown (a picture that is missing shows black).
    private(set) var shownKind = ReaderBackground.Kind.black
    /// The glow lies on white (the reader is shown light).
    private(set) var shownLight = false
    /// The picture's stamp it was loaded for (ReaderBackground.Key.imageStamp).
    private var loadedStamp: String?
    private var loadGeneration = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .black
        clipsToBounds = true
        imageView.frame = bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.isHidden = true
        // The glow is a few dozen pixels scaled up: smooth, not blocky.
        imageView.layer.magnificationFilter = .linear
        addSubview(imageView)
        veil.frame = bounds
        veil.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        veil.backgroundColor = .black
        veil.isHidden = true
        addSubview(veil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `settings`; a picture is loaded off the main thread when it changed (`stamp`). `light`: the reader is
    /// shown light (the glow then lies on white, ReaderBackground.lightGround).
    func apply(_ settings: ReaderBackground.Settings, stamp: String?, light: Bool) {
        let kind = settings.kind == .image && !ReaderBackgroundImageStore.exists ? .black : settings.kind
        let rgb = ReaderBackground.rgb(settings.color) ?? (0, 0, 0)
        let white = ReaderBackground.lightGround(kind: kind, light: light)
        backgroundColor = kind == .color ? UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1) : white ? .white : .black
        let veiling = ReaderBackground.veil(kind: kind, dim: settings.dim, light: light)
        veil.backgroundColor = veiling.white ? .white : .black
        veil.alpha = CGFloat(veiling.alpha)
        veil.isHidden = veiling.alpha <= 0
        // A glow made for the other ground would show dark on white (or the other way) until the new one is there.
        if kind != shownKind || white != shownLight {
            imageView.image = nil
            loadedStamp = nil
        }
        shownKind = kind
        shownLight = white
        // A new reader on the light glow starts from the last glow shown (another tab, the document before), so a change
        // of tab or a document opened shows no blank white until its own glow is made; that one fades in over it.
        if kind == .glow, white, imageView.image == nil, let last = Self.lastLightGlow { imageView.image = last }
        switch kind {
        case .black, .color:
            imageView.isHidden = true
        case .glow:
            imageView.isHidden = false
            imageView.contentMode = .scaleToFill
        case .image:
            imageView.isHidden = false
            imageView.contentMode = .scaleAspectFill
            let stamp = stamp ?? ""
            guard stamp != loadedStamp else { return }
            loadedStamp = stamp
            loadGeneration += 1
            let generation = loadGeneration
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let image = ReaderBackgroundImageStore.load()?.preparingForDisplay()
                DispatchQueue.main.async {
                    guard let self, self.loadGeneration == generation, self.shownKind == .image else { return }
                    self.imageView.image = image
                }
            }
        }
    }

    /// The color the corners of the sheets are filled with to look rounded; nil: they must be clipped (a picture
    /// or the glow lies behind them).
    var cornerFill: UIColor? {
        switch shownKind {
        case .black: return .black
        case .color: return backgroundColor
        case .image, .glow: return nil
        }
    }

    /// A fine edge around the sheets where they would melt into the ground: white paper on the light glow.
    /// Black at 14 % on white reads as #DBDBDB, a visible hairline that does not frame the page loudly.
    var sheetOutline: UIColor? { shownKind == .glow && shownLight ? UIColor(white: 0, alpha: 0.14) : nil }

    /// The fine edge of dark sheets ("Dunkles Blatt im Dunkelmodus"): white at 14 % on any ground, so that the sheet is
    /// seen to lie on it.
    static let darkSheetOutline = UIColor(white: 1, alpha: 0.14)
    /// The soft light around dark sheets where the ground is flat (black or a colour).
    static let darkSheetHalo = UIColor(white: 1, alpha: 0.09)

    /// The light glow shown last, in any reader: where the next reader's glow begins (`apply`) and the ground under
    /// the readers while they change (ReaderGround). This run of the app only.
    static var lastLightGlow: UIImage?

    /// Cross-fades to a new glow (the first one too: from the plain ground).
    func showGlow(_ image: CGImage) {
        guard shownKind == .glow else { return }
        let next = UIImage(cgImage: image)
        if shownLight { Self.lastLightGlow = next }
        UIView.transition(with: imageView, duration: ReaderBackground.Glow.fade,
                          options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState]) {
            self.imageView.image = next
        }
    }

    /// The glow made from the visible part of the sheets: `sheets` with their frames (layout units), `visible` the
    /// visible area (layout units), the paper tint as on screen — and the sheets dark as on screen with `dark`, so the
    /// glow comes from what is shown (dimmed by itself: a dark page glows faintly, its colours still show). Any thread;
    /// a few dozen pixels, so cheap.
    nonisolated static func renderGlow(sheets: [(painter: ReaderSheetPainter, frame: CGRect)], visible: CGRect,
                                       paperTint: Double, light: Bool = false, dark: Bool = false) -> CGImage? {
        guard visible.width > 0, visible.height > 0 else { return nil }
        let size = ReaderBackground.Glow.renderSize(width: Double(visible.width), height: Double(visible.height))
        let width = size.width, height = size.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor((light ? UIColor.white : UIColor.black).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Layout space (y down) onto the bitmap; its first row in memory is the top of the screen.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(width) / visible.width, y: -CGFloat(height) / visible.height)
        context.translateBy(x: -visible.minX, y: -visible.minY)
        for (painter, frame) in sheets where frame.intersects(visible) && painter.size.width > 0 {
            let scale = frame.width / painter.size.width
            context.saveGState()
            context.translateBy(x: frame.minX, y: frame.minY)
            context.scaleBy(x: scale, y: scale)
            let shown = frame.intersection(visible)
            let clip = CGRect(x: (shown.minX - frame.minX) / scale, y: (shown.minY - frame.minY) / scale,
                              width: shown.width / scale, height: shown.height / scale)
            painter.draw(in: context, clip: clip, annotations: false)
            context.restoreGState()
        }
        guard let data = context.data else { return nil }
        let count = width * height * 4
        let bytes = data.bindMemory(to: UInt8.self, capacity: count)
        var pixels = Array(UnsafeBufferPointer(start: bytes, count: count))
        if dark {
            pixels.withUnsafeMutableBytes {
                ReaderInvert.Table(tint: paperTint).apply(to: $0.baseAddress!, width: width, height: height,
                                                          bytesPerRow: width * 4, order: .rgba)
            }
        } else if paperTint > 0 {
            pixels.withUnsafeMutableBytes {
                PaperTint.Table(strength: paperTint).apply(to: $0.baseAddress!, width: width, height: height,
                                                           bytesPerRow: width * 4, order: .rgba)
            }
        }
        ReaderBackground.Glow.process(&pixels, width: width, height: height, light: light)
        pixels.withUnsafeBytes { bytes.update(from: $0.bindMemory(to: UInt8.self).baseAddress!, count: count) }
        return context.makeImage()
    }
}

/// The picture chosen for the background, kept on this device only (Application Support/PenPDF), downscaled.
enum ReaderBackgroundImageStore {
    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PenPDF", isDirectory: true)
            .appendingPathComponent(ReaderBackground.imageFileName)
    }

    static var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    static func load() -> UIImage? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    /// Replaces the picture with `data` (any image format UIKit reads), downscaled to `ReaderBackground.imageLongEdge`
    /// and stored as JPEG; the old file is overwritten. Tells the reader (`Key.imageStamp`). Any thread.
    static func save(_ data: Data) -> Bool {
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return false }
        let pixels = (Int((image.size.width * image.scale).rounded()), Int((image.size.height * image.scale).rounded()))
        let fitted = ReaderBackground.fittedSize(width: pixels.0, height: pixels.1)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let size = CGSize(width: fitted.width, height: fitted.height)
        // Drawing applies the picture's orientation, so the stored pixels are upright.
        let scaled = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let jpeg = scaled.jpegData(compressionQuality: 0.88) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpeg.write(to: url, options: .atomic)
        } catch {
            return false
        }
        UserDefaults.standard.set(UUID().uuidString, forKey: ReaderBackground.Key.imageStamp)
        return true
    }

    /// Deletes the picture.
    static func remove() {
        try? FileManager.default.removeItem(at: url)
        UserDefaults.standard.set(UUID().uuidString, forKey: ReaderBackground.Key.imageStamp)
    }
}

/// The reader's plain ground (ReaderBackground.ground) under the sheets while they come and go: follows the
/// background setting and the appearance.
/// On the light glow the last glow shown, under its veil, as the readers' backdrop shows it: a change of tab or of
/// document cross-fades over the same colours instead of a blank ground.
struct ReaderGround: View {
    @Environment(\.appLanguage) private var appLanguage
    @Environment(\.colorScheme) private var scheme
    @AppStorage(ReaderBackground.Key.kind) private var kind = ReaderBackground.Kind.black.rawValue
    @AppStorage(ReaderBackground.Key.color) private var color = ReaderBackground.defaultColor
    @AppStorage(ReaderBackground.Key.dim) private var dim = ReaderBackground.defaultDim

    var body: some View {
        let settings = ReaderBackground.Settings(kind: ReaderBackground.kind(from: kind), color: ReaderBackground.color(from: color))
        let light = scheme != .dark
        let rgb = ReaderBackground.ground(settings, light: light)
        ZStack {
            Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
            if ReaderBackground.lightGround(kind: settings.kind, light: light), let glow = ReaderBackdropView.lastLightGlow {
                Image(uiImage: glow).resizable().interpolation(.medium)
                let veil = ReaderBackground.veil(kind: settings.kind, dim: dim, light: light)
                (veil.white ? Color.white : Color.black).opacity(veil.alpha)
            }
        }
    }
}

import ImageIO
import SwiftUI
import UIKit

//  Playing an animated sticker (`<hex>.gif` beside its PNG, StickerAnimation.swift): the frames decoded off the main
//  thread at the size shown, then a discrete key-frame animation of the layer's contents. Stops when off screen (no
//  window), with "Animierte Sticker abspielen" off or "Bewegung reduzieren" on (then the first frame stands).

final class StickerFrames {
    let images: [CGImage]
    let timing: StickerAnimation.Timing
    /// Bytes of the decoded frames.
    let cost: Int

    init(images: [CGImage], timing: StickerAnimation.Timing) {
        self.images = images
        self.timing = timing
        cost = images.reduce(0) { $0 + $1.bytesPerRow * $1.height }
    }

    /// The frames as a discrete key-frame animation of a layer's contents, repeating.
    func animation() -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = images
        animation.keyTimes = timing.keyTimes.map { NSNumber(value: $0) }
        animation.calculationMode = .discrete
        animation.duration = timing.duration
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        return animation
    }
}

enum StickerAnimationFrames {
    private static let cache: NSCache<NSString, StickerFrames> = {
        let cache = NSCache<NSString, StickerFrames>()
        cache.countLimit = 40
        return cache
    }()

    /// Whether animations play at all.
    @MainActor static var playing: Bool {
        (UserDefaults.standard.object(forKey: StickerAnimation.enabledKey) as? Bool ?? true) && !UIAccessibility.isReduceMotionEnabled
    }

    static func load(_ url: URL, pixels: Int) async -> StickerFrames? {
        let key = "\(url.path)#\(pixels)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let frames = await Task.detached(priority: .utility) { decode(url, pixels: pixels) }.value
        if let frames { cache.setObject(frames, forKey: key) }
        return frames
    }

    /// For the page: one size per picture, as large as `StickerAnimation.pageImageBytes` allows.
    static func decodeForPage(_ url: URL) -> StickerFrames? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let count = min(CGImageSourceGetCount(source), StickerAnimation.maxFrames)
        let edge = StickerAnimation.decodeEdge(width: width, height: height, frames: count)
        return edge > 0 ? decode(url, pixels: edge) : nil
    }

    private static func decode(_ url: URL, pixels: Int) -> StickerFrames? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let count = min(CGImageSourceGetCount(source), StickerAnimation.maxFrames)
        guard count >= 2 else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: min(max(pixels, 32), StickerAnimation.maxEdge),
                                        kCGImageSourceShouldCacheImmediately: true]
        var images: [CGImage] = []
        var delays: [Double] = []
        for index in 0..<count {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { return nil }
            images.append(image)
            delays.append(StickerImport.frameDelay(source, index))
        }
        guard let timing = StickerAnimation.timing(delays) else { return nil }
        return StickerFrames(images: images, timing: timing)
    }
}

/// A view playing one animated sticker, scaled to fit.
final class StickerAnimatedView: UIView {
    private(set) var source: URL?
    private var frames: StickerFrames?
    private var loading: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.contentsGravity = .resizeAspect
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: UserDefaults.didChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        loading?.cancel()
    }

    func play(_ url: URL?, pixels: Int) {
        guard url != source else { return }
        source = url
        frames = nil
        loading?.cancel()
        restart()
        guard let url else { return }
        loading = Task { @MainActor [weak self] in
            let frames = await StickerAnimationFrames.load(url, pixels: pixels)
            guard let self, !Task.isCancelled, self.source == url else { return }
            self.frames = frames
            self.restart()
        }
    }

    func stop() {
        layer.removeAnimation(forKey: "frames")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        restart()
    }

    private var wasPlaying: Bool?

    /// Any setting written (the defaults change often while writing): restarted only when playing turned on or off.
    @objc private nonisolated func settingsChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.wasPlaying != StickerAnimationFrames.playing else { return }
            self.restart()
        }
    }

    private func restart() {
        layer.removeAnimation(forKey: "frames")
        layer.contents = frames?.images.first
        wasPlaying = StickerAnimationFrames.playing
        guard window != nil, let frames, wasPlaying == true else { return }
        layer.add(frames.animation(), forKey: "frames")
    }
}

/// The page's animated stickers' frames: decoded once per picture and shared by every sticker showing it; at most
/// `StickerAnimation.pageCacheBytes`, the least recently used dropped first (never one on screen). Emptied when the
/// document closes and on a memory warning.
@MainActor final class StickerPageFrames {
    static let shared = StickerPageFrames()
    private var frames: [String: StickerFrames] = [:]
    private var budget = StickerAnimation.Budget(limit: StickerAnimation.pageCacheBytes)
    private var loading: Set<String> = []
    /// Unreadable or too large for what is left: not tried again until emptied.
    private var failed: Set<String> = []
    private var onScreen: Set<String> = []
    private var generation = 0

    /// The frames of the animations on screen that are decoded, by path; the others are decoded meanwhile and
    /// `ready` is called when some arrived.
    func request(_ urls: [URL], ready: @escaping @MainActor () -> Void) -> [String: StickerFrames] {
        onScreen = Set(urls.map(\.path))
        var result: [String: StickerFrames] = [:]
        for url in urls {
            let key = url.path
            if let hit = frames[key] {
                budget.touch(key)
                result[key] = hit
                continue
            }
            guard !loading.contains(key), !failed.contains(key) else { continue }
            loading.insert(key)
            let generation = generation
            Task { @MainActor [weak self] in
                let decoded = await Task.detached(priority: .utility) { StickerAnimationFrames.decodeForPage(url) }.value
                guard let self, generation == self.generation else { return }
                self.loading.remove(key)
                guard let decoded else { self.failed.insert(key); return }
                for dropped in self.budget.add(key, cost: decoded.cost, pinned: self.onScreen) { self.frames[dropped] = nil }
                guard self.budget.costs[key] != nil else { self.failed.insert(key); return }
                self.frames[key] = decoded
                ready()
            }
        }
        return result
    }

    func clear() {
        frames.removeAll()
        budget.removeAll()
        loading.removeAll()
        failed.removeAll()
        onScreen.removeAll()
        generation += 1
    }
}

/// An animated sticker in SwiftUI (the picker's grid).
struct AnimatedStickerThumb: UIViewRepresentable {
    let url: URL
    var pixels = 200

    func makeUIView(context: Context) -> StickerAnimatedView { StickerAnimatedView() }

    func updateUIView(_ view: StickerAnimatedView, context: Context) { view.play(url, pixels: pixels) }

    static func dismantleUIView(_ view: StickerAnimatedView, coordinator: ()) { view.stop() }
}

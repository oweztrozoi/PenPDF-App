import Foundation

//  Animated stickers (GIF, animated WebP): the PNG of the first frame stays the sticker everywhere (PDF export,
//  thumbnails, screenshots, Claude); beside it lies `<same 32 hex>.gif`, the animation, played on screen only (in the
//  picker, and on the page as the sticker layer's contents: ReaderSheetView.setStickerFrames).
//  Foundation only: names, bounds, frame timing. Decoding and drawing (ImageIO, UIKit) are in StickerAnimationView.swift.

enum StickerAnimation {
    /// "Animierte Sticker abspielen", on unless switched off; in the configuration.
    static let enabledKey = "animatedStickers"
    static let maxBytes = 5 * 1024 * 1024
    static let maxFrames = 150
    static let maxEdge = 512
    /// GIF's convention (as browsers play it): a delay of 0 or 10 ms is 100 ms.
    static let defaultDelay = 0.1

    /// The animation beside a sticker's PNG: "<hex>.png" → "<hex>.gif".
    static func name(forPNG png: String) -> String? {
        guard ReaderStickerFiles.isValidName(png) else { return nil }
        return String(png.dropLast(4)) + ".gif"
    }

    /// 32 lower-case hex digits and ".gif".
    static func isValidName(_ name: String) -> Bool {
        guard name.count == 36, name.hasSuffix(".gif") else { return false }
        return ReaderStickerFiles.isValidName(String(name.dropLast(4)) + ".png")
    }

    static func isGIF(_ data: Data) -> Bool {
        data.count > 6 && (data.prefix(6) == Data("GIF89a".utf8) || data.prefix(6) == Data("GIF87a".utf8))
    }

    /// Whether the original file can be kept as it is.
    static func fits(bytes: Int, frames: Int, width: Int, height: Int) -> Bool {
        bytes <= maxBytes && frames >= 2 && frames <= maxFrames && max(width, height) <= maxEdge && min(width, height) > 0
    }

    /// The size frames are drawn at: the longest edge at most `maxEdge`.
    static func scaled(width: Int, height: Int) -> (width: Int, height: Int) {
        let longest = max(width, height)
        guard longest > maxEdge, longest > 0 else { return (width, height) }
        let factor = Double(maxEdge) / Double(longest)
        return (max(1, Int((Double(width) * factor).rounded())), max(1, Int((Double(height) * factor).rounded())))
    }

    /// One frame's time from the file (the unclamped delay where given, else the clamped one); 0, 10 ms, missing or
    /// nonsense is 100 ms.
    static func delay(unclamped: Double?, clamped: Double?) -> Double {
        let value = (unclamped ?? 0) > 0 ? unclamped : clamped
        guard let value, value.isFinite, value > 0.011 else { return defaultDelay }
        return min(value, 10)
    }

    /// The frames' timing for a discrete key-frame animation: the whole duration and the start of each frame as a
    /// share of it, with 1 at the end (one more entry than frames).
    struct Timing: Equatable {
        var duration: Double
        var keyTimes: [Double]
    }

    static func timing(_ delays: [Double]) -> Timing? {
        guard delays.count >= 2 else { return nil }
        let total = delays.reduce(0, +)
        guard total > 0 else { return nil }
        var times: [Double] = []
        var start = 0.0
        for delay in delays {
            times.append(start / total)
            start += delay
        }
        times.append(1)
        return Timing(duration: total, keyTimes: times)
    }

    /// Which frames are kept of `count`: all up to `maxFrames`, else evenly picked (the timing adds the dropped ones'
    /// time to the kept one before them).
    static func keptFrames(_ count: Int) -> [Int] {
        guard count > maxFrames else { return Array(0..<max(count, 0)) }
        return (0..<maxFrames).map { $0 * count / maxFrames }
    }

    /// The delays of the kept frames: each the sum of its own and the dropped ones' after it.
    static func keptDelays(_ delays: [Double], kept: [Int]) -> [Double] {
        kept.enumerated().map { index, frame in
            let end = index + 1 < kept.count ? kept[index + 1] : delays.count
            return delays[frame..<max(end, frame + 1)].reduce(0, +)
        }
    }

    // MARK: On the page

    /// Decoded frames kept for the page in all, and the most one picture's frames may take (decoded smaller to fit).
    static let pageCacheBytes = 96 * 1024 * 1024
    static let pageImageBytes = 24 * 1024 * 1024

    /// Which stickers play on the page, by sheet id: those with an animation on the sheets on screen (`visible`, sheet
    /// indices), while the setting is on, Reduce Motion off and the reader active (document open, app in front).
    static func playing(_ sheets: [ReaderSheet], visible: Range<Int>, enabled: Bool, reduceMotion: Bool, active: Bool,
                        hasAnimation: (String) -> Bool) -> [String: Set<String>] {
        guard enabled, !reduceMotion, active else { return [:] }
        var result: [String: Set<String>] = [:]
        for index in visible.clamped(to: 0..<sheets.count) {
            let ids = sheets[index].stickers.filter { hasAnimation($0.image) }.map(\.id)
            if !ids.isEmpty { result[sheets[index].id] = Set(ids) }
        }
        return result
    }

    /// The longest edge a picture's `frames` are decoded at so that all fit `budget` bytes (4 per pixel); at most its
    /// own size and `maxEdge`, at least 16.
    static func decodeEdge(width: Int, height: Int, frames: Int, budget: Int = pageImageBytes) -> Int {
        let longest = max(width, height)
        guard longest > 0, min(width, height) > 0, frames > 0 else { return 0 }
        let full = Double(frames) * 4 * Double(width) * Double(height)
        let factor = min(1, (Double(budget) / full).squareRoot())
        return max(16, min(maxEdge, Int((Double(longest) * factor).rounded(.down))))
    }

    /// A bounded cache's bookkeeping: keys from least to most recently used, with their cost. Adding drops the least
    /// recently used until the total fits `limit`, never a `pinned` key (in use on screen); what cannot fit so is not
    /// kept (the new key itself returned as dropped, nothing else dropped).
    struct Budget {
        let limit: Int
        private(set) var order: [String] = []
        private(set) var costs: [String: Int] = [:]
        private(set) var total = 0

        init(limit: Int) { self.limit = limit }

        mutating func touch(_ key: String) {
            guard costs[key] != nil, let index = order.firstIndex(of: key) else { return }
            order.remove(at: index)
            order.append(key)
        }

        /// The keys dropped.
        mutating func add(_ key: String, cost: Int, pinned: Set<String> = []) -> [String] {
            remove(key)
            let held = order.filter { pinned.contains($0) }.reduce(0) { $0 + (costs[$1] ?? 0) }
            guard cost >= 0, cost <= limit - held else { return [key] }
            var dropped: [String] = []
            var index = 0
            while total + cost > limit, index < order.count {
                let candidate = order[index]
                if pinned.contains(candidate) { index += 1; continue }
                remove(candidate)
                dropped.append(candidate)
            }
            order.append(key)
            costs[key] = cost
            total += cost
            return dropped
        }

        mutating func remove(_ key: String) {
            guard let cost = costs.removeValue(forKey: key) else { return }
            order.removeAll { $0 == key }
            total -= cost
        }

        mutating func removeAll() {
            order = []
            costs = [:]
            total = 0
        }
    }
}

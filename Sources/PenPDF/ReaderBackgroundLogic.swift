import Foundation

//  The reader's background ("Hintergrund"): what lies around and behind the sheets on the screen — black, a colour,
//  a picture, or a glow of the colours on screen. Pure decisions and pixel maths, Foundation only, so they can be
//  checked off the device; the view is ReaderBackdropView (ReaderBackdrop.swift). The screen only: exports,
//  screenshots, pictures to Drive and Claude and thumbnails never show it.

enum ReaderBackground {
    enum Kind: String, CaseIterable, Sendable {
        case black, color, image, glow
    }

    /// UserDefaults keys. Kind, colour and dimming are synced (settings.reader_background…); the picture is not.
    enum Key {
        static let kind = "readerBackground"
        static let color = "readerBackgroundColor"
        static let dim = "readerBackgroundDim"
        /// Changes whenever the picture on this device is replaced or removed (local only): the reader reloads it.
        static let imageStamp = "readerBackgroundImageStamp"
    }

    /// A dark slate blue: a colour the floating bars and the white sheets read well on.
    static let defaultColor = "#1E2A38"
    /// Black over a picture or the glow, so that the sheets stay the focus.
    static let defaultDim = 0.5
    static let maximumDim = 0.8
    /// The picture is kept no larger than this on its long edge (pixels).
    static let imageLongEdge = 2048
    static let imageFileName = "reader-background.jpg"

    struct Settings: Equatable, Sendable {
        var kind = Kind.black
        /// "#RRGGBB".
        var color = ReaderBackground.defaultColor
        /// 0…`maximumDim`.
        var dim = ReaderBackground.defaultDim

        static func load(from defaults: UserDefaults) -> Settings {
            Settings(kind: ReaderBackground.kind(from: defaults.object(forKey: Key.kind)),
                     color: ReaderBackground.color(from: defaults.object(forKey: Key.color)),
                     dim: ReaderBackground.dim(from: defaults.object(forKey: Key.dim)))
        }
    }

    /// A stored or synced kind; anything unknown is black.
    static func kind(from value: Any?) -> Kind {
        (value as? String).flatMap(Kind.init(rawValue:)) ?? .black
    }

    /// A stored or synced colour as "#RRGGBB" (upper case); anything else is the default.
    static func color(from value: Any?) -> String {
        guard let text = value as? String, rgb(text) != nil else { return defaultColor }
        return "#" + text.dropFirst().uppercased()
    }

    /// The components (0…1) of "#RRGGBB"; nil for anything else.
    static func rgb(_ hex: String) -> (red: Double, green: Double, blue: Double)? {
        guard hex.count == 7, hex.hasPrefix("#") else { return nil }
        let digits = hex.dropFirst()
        guard digits.allSatisfy(\.isHexDigit), let value = UInt32(digits, radix: 16) else { return nil }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }

    /// A stored or synced dimming: a number (not a boolean), clamped to 0…`maximumDim`; anything else the default.
    static func dim(from value: Any?) -> Double {
        guard let number = value as? NSNumber, !CFGetTypeIDCompat.isBool(number), number.doubleValue.isFinite else {
            return defaultDim
        }
        return min(max(number.doubleValue, 0), maximumDim)
    }

    /// The size a picture of `width` × `height` pixels is kept at: its long edge at most `longEdge`, its shape kept,
    /// never enlarged, at least 1 × 1.
    static func fittedSize(width: Int, height: Int, longEdge: Int = imageLongEdge) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (1, 1) }
        let long = max(width, height)
        guard long > longEdge, longEdge > 0 else { return (width, height) }
        let scale = Double(longEdge) / Double(long)
        return (max(1, Int(saturating: (Double(width) * scale).rounded())), max(1, Int(saturating: (Double(height) * scale).rounded())))
    }

    // MARK: Light and dark

    /// The glow lies on white when the reader is shown light (the iPad's appearance), on black when dark. Black,
    /// a colour and a picture stay as chosen.
    static func lightGround(kind: Kind, light: Bool) -> Bool { kind == .glow && light }

    /// The plain colour behind the reader while its sheets are not there yet or are on their way (opening, a change of
    /// tab, closing): the backdrop's own ground, so nothing flashes. A colour as chosen, white for the glow when light,
    /// black for black and a picture (which lies under a black veil).
    static func ground(_ settings: Settings, light: Bool) -> (red: Double, green: Double, blue: Double) {
        switch settings.kind {
        case .color: return rgb(settings.color) ?? (0, 0, 0)
        case .glow: return light ? (1, 1, 1) : (0, 0, 0)
        case .black, .image: return (0, 0, 0)
        }
    }

    /// The veil over the background: over a picture always black ("Abdunkeln"); over the glow black when dark, and
    /// white at half the strength when light, so that the colours stay visible on the white ground. Alpha 0: none.
    static func veil(kind: Kind, dim: Double, light: Bool) -> (white: Bool, alpha: Double) {
        let dim = dim.isFinite ? min(max(dim, 0), maximumDim) : 0
        switch kind {
        case .black, .color: return (false, 0)
        case .image: return (false, dim)
        case .glow: return light ? (true, dim * Glow.lightVeilShare) : (false, dim)
        }
    }

    // MARK: The glow

    /// "Leuchten": a small render of what is on screen, blurred, a little more saturated, darker towards the edges,
    /// fills the background. Made anew only when the view has come to rest and shows something else.
    enum Glow {
        /// Long edge of the small render (pixels); shown scaled up.
        static let side = 48
        /// The view must have been still this long (seconds): no glow is made while scrolling or zooming.
        static let restDelay: TimeInterval = 0.35
        /// While a stroke is drawn, asked again after this long (seconds).
        static let strokeRetry: TimeInterval = 0.5
        /// Cross-fade to a new glow (seconds).
        static let fade: TimeInterval = 0.4
        /// A move of at least this share of the visible height shows something else.
        static let moveShare = 0.25
        /// A zoom change of at least this factor shows something else.
        static let zoomFactor = 1.2
        /// Box blur: radius (pixels of the small render) and passes (three come close to a Gaussian).
        static let blurRadius = 4
        static let blurPasses = 3
        /// Saturation (1: unchanged), brightness at the centre, and how much darker the corners are (share).
        static let saturation = 1.4
        static let level = 0.85
        static let vignette = 0.55
        /// On a light ground: how much of the darkness of the page is kept (text becomes a faint grey haze, not a
        /// cloud), a stronger saturation (the colours carry the glow there), and the share of the dimming laid on
        /// as white.
        static let lightLuma = 0.35
        static let lightSaturation = 1.6
        static let lightVeilShare = 0.5

        /// What is on screen, as far as it matters for the glow.
        struct View: Equatable, Sendable {
            /// The sheets in view, by id.
            var sheets: [String]
            /// Top and height of the visible area (layout units).
            var top: Double
            var height: Double
            var zoom: Double
            /// Paper tint and layout version they were shown with.
            var tint: Double
            var version: Int
            /// Made for a light ground (the reader shown light).
            var light = false
            /// Made from dark sheets ("Dunkles Blatt im Dunkelmodus").
            var dark = false
        }

        enum Decision: Equatable {
            /// Make a new glow now.
            case refresh
            /// Ask again after this long (seconds).
            case wait(TimeInterval)
            /// The glow shown is still right.
            case keep
        }

        /// What to do about the glow: `shown` is what the glow on screen was made from, `now` what is on screen,
        /// `sinceMotion` how long the view has been still, `stroke` whether a stroke is being drawn.
        static func decide(shown: View?, now: View, sinceMotion: TimeInterval, stroke: Bool) -> Decision {
            if stroke { return .wait(strokeRetry) }
            if !(sinceMotion >= restDelay) { return .wait(max(0.05, restDelay - (sinceMotion.isFinite ? sinceMotion : 0))) }
            guard let shown else { return .refresh }
            return changed(from: shown, to: now) ? .refresh : .keep
        }

        /// Whether the view shows something noticeably else: other sheets, a move by a quarter of the screen, a
        /// zoom by a fifth, another paper tint or layout.
        static func changed(from a: View, to b: View) -> Bool {
            if a.sheets != b.sheets || a.tint != b.tint || a.version != b.version || a.light != b.light || a.dark != b.dark { return true }
            if abs(a.top - b.top) >= moveShare * max(a.height, b.height, 1) { return true }
            guard a.zoom > 0, b.zoom > 0 else { return a.zoom != b.zoom }
            return max(a.zoom / b.zoom, b.zoom / a.zoom) >= zoomFactor
        }

        /// The size of the small render for a visible area of `width` × `height`: its long edge `side`.
        static func renderSize(width: Double, height: Double) -> (width: Int, height: Int) {
            guard width > 0, height > 0, width.isFinite, height.isFinite else { return (side, side) }
            let scale = Double(side) / max(width, height)
            return (max(1, Int(saturating: (width * scale).rounded())), max(1, Int(saturating: (height * scale).rounded())))
        }

        /// Turns the small render (4 bytes a pixel, colour in the first three in any order, opaque) into the glow,
        /// in place: blurred, saturated, darker towards the edges. Alpha becomes opaque. `light`: for a white ground
        /// (rendered on white): the brightness is lifted towards white, most of all towards the edges, while the
        /// colours keep their strength in the middle; white stays white.
        static func process(_ pixels: inout [UInt8], width: Int, height: Int, light: Bool = false) {
            guard width > 0, height > 0, pixels.count >= width * height * 4 else { return }
            var channels = (0..<3).map { c in (0..<(width * height)).map { Double(pixels[$0 * 4 + c]) } }
            for c in 0..<3 {
                for _ in 0..<blurPasses {
                    channels[c] = boxBlur(channels[c], width: width, height: height, radius: blurRadius)
                }
            }
            let cx = Double(width - 1) / 2, cy = Double(height - 1) / 2
            let reach = max((cx * cx + cy * cy).squareRoot(), 1)
            for i in 0..<(width * height) {
                let x = Double(i % width), y = Double(i / width)
                let d = ((x - cx) * (x - cx) + (y - cy) * (y - cy)).squareRoot() / reach
                let fade = 1 - vignette * d * d
                let r = channels[0][i], g = channels[1][i], b = channels[2][i]
                let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                let lifted = 255 - (255 - luma) * lightLuma * fade
                for (c, value) in [r, g, b].enumerated() {
                    let out = light ? lifted + (value - luma) * lightSaturation * fade
                                    : (luma + (value - luma) * saturation) * level * fade
                    pixels[i * 4 + c] = UInt8(min(max(out.rounded(), 0), 255))
                }
                pixels[i * 4 + 3] = 255
            }
        }

        /// One horizontal and one vertical box blur of `radius`; the edges repeat their last pixel.
        static func boxBlur(_ values: [Double], width: Int, height: Int, radius: Int) -> [Double] {
            guard radius > 0, width > 0, height > 0 else { return values }
            let span = Double(2 * radius + 1)
            var horizontal = values
            for y in 0..<height {
                for x in 0..<width {
                    var sum = 0.0
                    for k in -radius...radius { sum += values[y * width + min(max(x + k, 0), width - 1)] }
                    horizontal[y * width + x] = sum / span
                }
            }
            var result = horizontal
            for y in 0..<height {
                for x in 0..<width {
                    var sum = 0.0
                    for k in -radius...radius { sum += horizontal[min(max(y + k, 0), height - 1) * width + x] }
                    result[y * width + x] = sum / span
                }
            }
            return result
        }
    }
}

/// The floating bars of the reader: dark glass with light symbols, or light glass with dark ones.
enum ReaderChromeLook {
    /// The grey (sRGB, 0…1) the glass itself shows through a chosen colour, dark and light appearance.
    static let darkGlass = 0.18
    static let lightGlass = 0.86
    /// A chosen colour without an opacity of its own lies over the glass at this one (GlassBackdrop).
    static let defaultOpacity = 0.72
    /// Below this luminance white symbols contrast more than black ones (both 4.58 : 1 there).
    static let threshold = 0.179

    /// Whether the bars are dark (white symbols): with a colour chosen for them ("#RRGGBB" or "#RRGGBBAA") by its
    /// brightness over the glass, otherwise as the reader is shown (the iPad's appearance).
    static func dark(chosen: String, systemDark: Bool) -> Bool {
        let digits = chosen.hasPrefix("#") ? String(chosen.dropFirst()) : chosen
        guard digits.count == 6 || digits.count == 8, digits.allSatisfy(\.isHexDigit),
              let value = UInt32(digits.prefix(6), radix: 16) else { return systemDark }
        let opacity = digits.count == 8 ? Double(UInt32(digits.suffix(2), radix: 16) ?? 255) / 255 : defaultOpacity
        let glass = systemDark ? darkGlass : lightGlass
        // The colour laid over the glass (mixed as drawn, in sRGB), then its relative luminance.
        func linear(_ byte: UInt32) -> Double {
            let c = opacity * Double(byte & 0xFF) / 255 + (1 - opacity) * glass
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let shown = 0.2126 * linear(value >> 16) + 0.7152 * linear(value >> 8) + 0.0722 * linear(value)
        return shown < threshold
    }
}

import Foundation

//  "Papierfarbe wärmer": the paper of the reader shown warmer, on the screen only. Pure rule, Foundation only, so it
//  can be checked off the device; the reader's tiles apply it to their bitmaps (ReaderRendering.swift).
//
//  The rule, per pixel: w = min(r, g, b) is its white share; out = c − w · (1 − tint) per channel. Pure white becomes
//  the tint, black and pure saturated colours stay as they are, greys and pastels shift by their white share. Linear
//  in the components, so it holds for premultiplied values just the same (w scales with alpha), and alpha is left
//  alone. The ink is drawn by PencilKit above the page and never passes through it.

enum PaperTint {
    /// UserDefaults key of the strength (0 = off … 1 = full), synced as settings.paper_tint.
    static let key = "paperTint"

    /// The paper at full strength: a soft warm yellow (#F5E6C0).
    static let full: (red: Double, green: Double, blue: Double) = (245.0 / 255, 230.0 / 255, 192.0 / 255)

    /// A strength between 0 and 1; anything else (nonsense included) gives 0 or the nearest bound.
    static func clamp(_ strength: Double) -> Double {
        guard strength.isFinite else { return 0 }
        return min(max(strength, 0), 1)
    }

    /// A stored or synced strength: a number (not a boolean), clamped; anything else is 0.
    static func strength(from value: Any?) -> Double {
        guard let number = value as? NSNumber, !CFGetTypeIDCompat.isBool(number) else { return 0 }
        return clamp(number.doubleValue)
    }

    /// The colour pure white becomes at `strength`: linear from white to `full`.
    static func tint(strength: Double) -> (red: Double, green: Double, blue: Double) {
        let s = clamp(strength)
        return (1 - s * (1 - full.red), 1 - s * (1 - full.green), 1 - s * (1 - full.blue))
    }

    /// One colour (components 0…1, not premultiplied, or premultiplied alike) at `strength`.
    static func apply(red: Double, green: Double, blue: Double,
                      strength: Double) -> (red: Double, green: Double, blue: Double) {
        let t = tint(strength: strength)
        let w = max(0, min(red, green, blue))
        return (red - w * (1 - t.red), green - w * (1 - t.green), blue - w * (1 - t.blue))
    }

    /// Where the colour channels lie in a 4-byte pixel.
    enum ByteOrder {
        /// R, G, B, A in memory (premultipliedLast, big-endian order).
        case rgba
        /// B, G, R, A in memory (premultipliedFirst with byteOrder32Little: iOS's native order, used by the tiles).
        case bgra

        var offsets: (red: Int, green: Int, blue: Int) {
            switch self {
            case .rgba: return (0, 1, 2)
            case .bgra: return (2, 1, 0)
            }
        }
    }

    /// The rule for 8-bit pixels at one strength: per channel, what a white share of w takes off
    /// (round(w · (255 − tint))/255). Built once per strength, immutable, usable from any thread.
    struct Table: Sendable {
        let strength: Double
        private let red: [UInt8]
        private let green: [UInt8]
        private let blue: [UInt8]

        init(strength: Double) {
            self.strength = PaperTint.clamp(strength)
            let t = PaperTint.tint(strength: self.strength)
            func table(_ tint: Double) -> [UInt8] {
                let off = (1 - tint) * 255
                return (0..<256).map { w in UInt8(min(Double(w), max(0, (Double(w) * off / 255).rounded()))) }
            }
            red = table(t.red)
            green = table(t.green)
            blue = table(t.blue)
        }

        /// Nothing to do: the strength is 0.
        var isIdentity: Bool { strength == 0 }

        /// Applies the rule to `height` rows of `width` 4-byte pixels at `pixels`, `bytesPerRow` apart, in place.
        /// Alpha is not touched; premultiplied values work as they are.
        func apply(to pixels: UnsafeMutableRawPointer, width: Int, height: Int, bytesPerRow: Int, order: ByteOrder) {
            guard !isIdentity, width > 0, height > 0, bytesPerRow >= width * 4 else { return }
            let (ro, go, bo) = order.offsets
            red.withUnsafeBufferPointer { rt in
                green.withUnsafeBufferPointer { gt in
                    blue.withUnsafeBufferPointer { bt in
                        for row in 0..<height {
                            var p = pixels.advanced(by: row * bytesPerRow).assumingMemoryBound(to: UInt8.self)
                            for _ in 0..<width {
                                let r = p[ro], g = p[go], b = p[bo]
                                let w = Int(min(r, min(g, b)))
                                if w != 0 {
                                    p[ro] = r &- rt[w]
                                    p[go] = g &- gt[w]
                                    p[bo] = b &- bt[w]
                                }
                                p += 4
                            }
                        }
                    }
                }
            }
        }
    }
}

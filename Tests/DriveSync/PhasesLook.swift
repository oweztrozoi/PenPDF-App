import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: Paper tint
@MainActor
func phasePaper() async throws {
    typealias T = PaperTint
    func near(_ a: (red: Double, green: Double, blue: Double), _ b: (Double, Double, Double), _ tolerance: Double = 1e-9) -> Bool {
        abs(a.red - b.0) <= tolerance && abs(a.green - b.1) <= tolerance && abs(a.blue - b.2) <= tolerance
    }
    // The tone at full strength is #F5E6C0, linear from white.
    check(near(T.tint(strength: 1), (245.0 / 255, 230.0 / 255, 192.0 / 255)) && near(T.tint(strength: 0), (1, 1, 1))
          && near(T.tint(strength: 0.5), (250.0 / 255, 242.5 / 255, 223.5 / 255)), "the tint: white … #F5E6C0")
    check(near(T.apply(red: 1, green: 1, blue: 1, strength: 1), (245.0 / 255, 230.0 / 255, 192.0 / 255))
          && near(T.apply(red: 1, green: 1, blue: 1, strength: 0.5), (250.0 / 255, 242.5 / 255, 223.5 / 255)),
          "white becomes the tint at the given strength")
    check(near(T.apply(red: 0, green: 0, blue: 0, strength: 1), (0, 0, 0)) && near(T.apply(red: 1, green: 0, blue: 0, strength: 1), (1, 0, 0))
          && near(T.apply(red: 0, green: 1, blue: 0, strength: 1), (0, 1, 0)) && near(T.apply(red: 0, green: 0, blue: 1, strength: 1), (0, 0, 1))
          && near(T.apply(red: 1, green: 1, blue: 0, strength: 0.7), (1, 1, 0)), "black and pure colours stay")
    // Grey 50 %: w = 0.5; 0.5 − 0.5·(10, 25, 63)/255.
    check(near(T.apply(red: 0.5, green: 0.5, blue: 0.5, strength: 1), (0.480392157, 0.450980392, 0.376470588), 1e-6), "grey shifts by its white share")
    // Pastel pink (1, 0.8, 0.8): w = 0.8.
    check(near(T.apply(red: 1, green: 0.8, blue: 0.8, strength: 1), (0.968627451, 0.721568627, 0.602352941), 1e-6), "a pastel likewise")
    check(near(T.apply(red: 0.3, green: 0.6, blue: 0.9, strength: 0), (0.3, 0.6, 0.9)), "strength 0: nothing changes")
    check(T.clamp(-0.5) == 0 && T.clamp(1.5) == 1 && T.clamp(.nan) == 0 && T.clamp(.infinity) == 0 && T.clamp(0.35) == 0.35, "clamped to 0…1")
    check(near(T.apply(red: 1, green: 1, blue: 1, strength: 3), (245.0 / 255, 230.0 / 255, 192.0 / 255))
          && near(T.apply(red: 1, green: 1, blue: 1, strength: -1), (1, 1, 1)), "strengths out of range are clamped")
    check(T.strength(from: NSNumber(value: 0.4)) == 0.4 && T.strength(from: 2) == 1 && T.strength(from: true) == 0
          && T.strength(from: "0.5") == 0 && T.strength(from: nil) == 0 && T.strength(from: Double.nan) == 0, "stored values: numbers only")

    // The bytes as the tiles have them: B, G, R, A, premultiplied, rows padded.
    let full = T.Table(strength: 1)
    var bgra: [UInt8] = [255, 255, 255, 255,   0, 0, 0, 255,   0, 0, 255, 255,   9, 9, 9, 9,       // 3 pixels, padding
                         128, 128, 128, 255,   128, 128, 128, 128,   0, 0, 0, 0,   9, 9, 9, 9]
    bgra.withUnsafeMutableBytes { full.apply(to: $0.baseAddress!, width: 3, height: 2, bytesPerRow: 16, order: .bgra) }
    check(Array(bgra[0..<4]) == [192, 230, 245, 255], "white → #F5E6C0 in B, G, R order, alpha kept")
    check(Array(bgra[4..<8]) == [0, 0, 0, 255] && Array(bgra[8..<12]) == [0, 0, 255, 255], "black and pure red stay")
    check(Array(bgra[16..<20]) == [96, 115, 123, 255], "grey 128 → R 123, G 115, B 96")
    check(Array(bgra[20..<24]) == [96, 115, 123, 128], "premultiplied white at half alpha: the same values, alpha untouched")
    check(Array(bgra[24..<28]) == [0, 0, 0, 0] && Array(bgra[12..<16]) == [9, 9, 9, 9] && Array(bgra[28..<32]) == [9, 9, 9, 9],
          "clear pixels and row padding untouched")
    var rgba: [UInt8] = [255, 255, 255, 255, 200, 230, 255, 255]
    rgba.withUnsafeMutableBytes { full.apply(to: $0.baseAddress!, width: 2, height: 1, bytesPerRow: 8, order: .rgba) }
    // (200, 230, 255): w = 200 → R 200 − 8, G 230 − 20, B 255 − 49.
    check(Array(rgba[0..<4]) == [245, 230, 192, 255] && Array(rgba[4..<8]) == [192, 210, 206, 255], "R, G, B, A order")
    var untouched: [UInt8] = [255, 255, 255, 255, 40, 80, 120, 255]
    untouched.withUnsafeMutableBytes { T.Table(strength: 0).apply(to: $0.baseAddress!, width: 2, height: 1, bytesPerRow: 8, order: .bgra) }
    check(untouched == [255, 255, 255, 255, 40, 80, 120, 255] && T.Table(strength: 0).isIdentity && T.Table(strength: .nan).isIdentity,
          "strength 0: the bytes stay")
    // The bytes follow the rule to within one step, over every grey and a spread of colours.
    let half = T.Table(strength: 0.6)
    var worst = 0.0
    for r in stride(from: 0, through: 255, by: 15) { for g in stride(from: 0, through: 255, by: 17) { for b in stride(from: 0, through: 255, by: 51) {
        var pixel: [UInt8] = [UInt8(b), UInt8(g), UInt8(r), 255]
        pixel.withUnsafeMutableBytes { half.apply(to: $0.baseAddress!, width: 1, height: 1, bytesPerRow: 4, order: .bgra) }
        let exact = T.apply(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, strength: 0.6)
        worst = max(worst, abs(Double(pixel[2]) - exact.red * 255), abs(Double(pixel[1]) - exact.green * 255),
                    abs(Double(pixel[0]) - exact.blue * 255))
    } } }
    check(worst <= 0.5 + 1e-9, "bytes within rounding of the rule (worst \(worst))")

    // How fast: one 2000 × 2800 px bitmap (a large tile), white paper with some print on it.
    let width = 2000, height = 2800
    var big = [UInt8](repeating: 255, count: width * height * 4)
    for i in stride(from: 0, to: big.count, by: 4 * 7) { big[i] = 20; big[i + 1] = 20; big[i + 2] = 20 }
    let started = Date()
    big.withUnsafeMutableBytes { T.Table(strength: 0.5).apply(to: $0.baseAddress!, width: width, height: height, bytesPerRow: width * 4, order: .bgra) }
    print("   paper tint: 2000 × 2800 px in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
    check(big[0] == 18 && big[4] == 223 && big[6] == 250, "the big bitmap is tinted")

    // The setting in the configuration file.
    check(ConfigValues().paperTint == 0 && ConfigLogic.values(from: [:]).paperTint == 0, "off unless set")
    var warm = ConfigValues()
    warm.paperTint = 0.35
    let written = ConfigLogic.parse(ConfigLogic.encode(ConfigLogic.compose(raw: [:], values: warm, updatedAt: Date(), appVersion: "test")) ?? Data()) ?? [:]
    check((written["settings"] as? [String: Any])?["paper_tint"] as? Double == 0.35, "written as settings.paper_tint")
    check(ConfigLogic.values(from: written).paperTint == 0.35, "and read back")
    func parsed(_ json: String) -> Double { ConfigLogic.values(from: ConfigLogic.parse(Data(json.utf8)) ?? [:]).paperTint }
    check(parsed(#"{"settings":{"paper_tint":"0.5"}}"#) == 0 && parsed(#"{"settings":{"paper_tint":true}}"#) == 0
          && parsed(#"{"settings":{"paper_tint":null}}"#) == 0, "anything but a number is 0")
    check(parsed(#"{"settings":{"paper_tint":1.7}}"#) == 1 && parsed(#"{"settings":{"paper_tint":-0.2}}"#) == 0
          && parsed(#"{"settings":{"paper_tint":1}}"#) == 1, "numbers are clamped to 0…1")
    var wild = ConfigValues()
    wild.paperTint = 4
    check((ConfigLogic.compose(raw: [:], values: wild, updatedAt: Date(), appVersion: "test")["settings"] as? [String: Any])?["paper_tint"] as? Double == 1,
          "written clamped")
    let paperSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PenPDF")
    func localTint() -> Double? {
        let raw = (try? Data(contentsOf: paperSupport.appendingPathComponent(ConfigLogic.fileName))).flatMap { ConfigLogic.parse($0) }
        return (raw?["settings"] as? [String: Any])?["paper_tint"] as? Double
    }
    let paperStore = ConfigStore(library: library)
    paperStore.collect()
    check(localTint() == 0, "a new installation: 0 in penpdf-config.json")
    defaults.set(0.45, forKey: T.key)
    paperStore.collect()
    check(localTint() == 0.45, "set here: the file follows")
    defaults.set("viel", forKey: T.key)
    paperStore.collect()
    check(localTint() == 0, "nonsense in the settings: 0")
}

// MARK: Reader background
@MainActor
func phaseBackground() async throws {
    typealias B = ReaderBackground
    // The settings as stored or synced; anything invalid gets its default.
    check(B.kind(from: "glow") == .glow && B.kind(from: "image") == .image && B.kind(from: "color") == .color
          && B.kind(from: "black") == .black, "the four kinds")
    check(B.kind(from: "Leuchten") == .black && B.kind(from: 3) == .black && B.kind(from: nil) == .black, "anything else is black")
    check(B.color(from: "#1a2B3c") == "#1A2B3C" && B.color(from: "#FFFFFF") == "#FFFFFF", "a colour, upper case")
    check(B.color(from: "1A2B3C") == B.defaultColor && B.color(from: "#1A2B3") == B.defaultColor && B.color(from: "#1A2B3C4D") == B.defaultColor
          && B.color(from: "#GGHHII") == B.defaultColor && B.color(from: "#+1A2B3") == B.defaultColor && B.color(from: 7) == B.defaultColor
          && B.color(from: nil) == B.defaultColor, "a broken colour: the default")
    check(B.rgb("#FF8000").map { $0.red == 1 && abs($0.green - 128.0 / 255) < 1e-12 && $0.blue == 0 } == true && B.rgb("red") == nil,
          "a colour's components")
    check(B.dim(from: 0.3) == 0.3 && B.dim(from: 0) == 0 && B.dim(from: 0.95) == 0.8 && B.dim(from: -1) == 0, "dimming clamped to 0…80 %")
    check(B.dim(from: true) == B.defaultDim && B.dim(from: "0.3") == B.defaultDim && B.dim(from: nil) == B.defaultDim
          && B.dim(from: Double.nan) == B.defaultDim, "dimming that is no number: the default")
    check(B.Settings() == B.Settings(kind: .black, color: "#1E2A38", dim: 0.5), "black by default")

    // In the configuration file: kind, colour and dimming; the picture is not.
    check(ConfigValues().background == B.Settings() && ConfigLogic.values(from: [:]).background == B.Settings(), "defaults without a file")
    var chosen = ConfigValues()
    chosen.background = B.Settings(kind: .glow, color: "#334455", dim: 0.35)
    let composed = ConfigLogic.compose(raw: [:], values: chosen, updatedAt: Date(), appVersion: "test")
    let reread = ConfigLogic.parse(ConfigLogic.encode(composed) ?? Data()) ?? [:]
    let settings = reread["settings"] as? [String: Any] ?? [:]
    check(settings["reader_background"] as? String == "glow" && settings["reader_background_color"] as? String == "#334455"
          && settings["reader_background_dim"] as? Double == 0.35, "written as settings.reader_background…")
    check(ConfigLogic.values(from: reread).background == chosen.background, "and read back")
    check(!(ConfigLogic.encode(composed).map { String(decoding: $0, as: UTF8.self).contains(B.imageFileName) } ?? true),
          "the picture is not in the file")
    func parsed(_ json: String) -> B.Settings { ConfigLogic.values(from: ConfigLogic.parse(Data(json.utf8)) ?? [:]).background }
    check(parsed(#"{"settings":{"reader_background":"disco","reader_background_color":"pink","reader_background_dim":true}}"#) == B.Settings(),
          "invalid values in the file: the defaults")
    check(parsed(#"{"settings":{"reader_background":"image","reader_background_dim":2}}"#) == B.Settings(kind: .image, dim: 0.8),
          "a picture from another device, dimming clamped")
    let store = ConfigStore(library: library)
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PenPDF")
    func localBackground() -> [String: Any] {
        let raw = (try? Data(contentsOf: support.appendingPathComponent(ConfigLogic.fileName))).flatMap { ConfigLogic.parse($0) }
        return (raw?["settings"] as? [String: Any]) ?? [:]
    }
    store.collect()
    check(localBackground()["reader_background"] as? String == "black", "a new installation: black in penpdf-config.json")
    defaults.set("color", forKey: B.Key.kind)
    defaults.set("#102030", forKey: B.Key.color)
    defaults.set(0.25, forKey: B.Key.dim)
    store.collect()
    check(localBackground()["reader_background"] as? String == "color" && localBackground()["reader_background_color"] as? String == "#102030"
          && localBackground()["reader_background_dim"] as? Double == 0.25, "set here: the file follows")
    check(B.Settings.load(from: defaults) == B.Settings(kind: .color, color: "#102030", dim: 0.25), "read from the settings")

    // The picture is kept at most 2048 px on its long edge, its shape kept, never enlarged.
    check(B.fittedSize(width: 4032, height: 3024) == (2048, 1536) && B.fittedSize(width: 3024, height: 4032) == (1536, 2048),
          "a photo, either way round")
    check(B.fittedSize(width: 1200, height: 800) == (1200, 800) && B.fittedSize(width: 2048, height: 10) == (2048, 10), "small enough: as it is")
    check(B.fittedSize(width: 10000, height: 3) == (2048, 1) && B.fittedSize(width: 0, height: 50) == (1, 1), "extremes")

    // When the glow is made anew: at rest, never during a stroke, only when the view shows something else.
    typealias G = B.Glow
    let page = G.View(sheets: ["a"], top: 0, height: 1400, zoom: 1, tint: 0, version: 1)
    check(G.decide(shown: nil, now: page, sinceMotion: 1, stroke: false) == .refresh, "no glow yet, at rest: make one")
    if case let .wait(delay) = G.decide(shown: nil, now: page, sinceMotion: 0.1, stroke: false) {
        check(abs(delay - 0.25) < 1e-9, "still scrolling: wait for the rest of 0.35 s")
    } else {
        check(false, "still scrolling: wait for rest")
    }
    check(G.decide(shown: nil, now: page, sinceMotion: 5, stroke: true) == .wait(0.5), "a stroke under way: later")
    check(G.decide(shown: page, now: page, sinceMotion: 5, stroke: false) == .keep, "nothing changed: keep")
    var moved = page
    moved.top = 300
    check(G.decide(shown: page, now: moved, sinceMotion: 1, stroke: false) == .keep, "a move by a fifth of the screen: keep")
    moved.top = 350
    check(G.decide(shown: page, now: moved, sinceMotion: 1, stroke: false) == .refresh, "by a quarter: anew")
    var next = page
    next.sheets = ["a", "b"]
    check(G.changed(from: page, to: next), "another sheet in view: anew")
    var zoomed = page
    zoomed.zoom = 1.15
    check(!G.changed(from: page, to: zoomed), "zoomed a little: keep")
    zoomed.zoom = 1.2
    check(G.changed(from: page, to: zoomed) && G.changed(from: zoomed, to: page), "zoomed by a fifth, either way: anew")
    var warmer = page
    warmer.tint = 0.5
    var edited = page
    edited.version = 2
    check(G.changed(from: page, to: warmer) && G.changed(from: page, to: edited), "paper tint or layout changed: anew")
    check(G.decide(shown: page, now: moved, sinceMotion: .nan, stroke: false) == .wait(0.35), "odd times: wait")
    check(G.renderSize(width: 1000, height: 1400) == (34, 48) && G.renderSize(width: 1400, height: 700) == (48, 24)
          && G.renderSize(width: 0, height: 5) == (48, 48), "the small render: 48 px on its long edge")

    // The glow's colours: blurred, saturated, darker towards the edges.
    func image(_ width: Int, _ height: Int, _ color: (Int) -> [UInt8]) -> [UInt8] {
        (0..<(width * height)).flatMap { color($0) }
    }
    var white = image(9, 9) { _ in [255, 255, 255, 255] }
    G.process(&white, width: 9, height: 9)
    let centre = (4 * 9 + 4) * 4
    check(white[centre] == 217 && white[centre + 1] == 217 && white[centre + 2] == 217, "white at the centre: 85 % (no white wall)")
    check(white[0] < white[centre] && white[0] == UInt8((255 * 0.85 * 0.45).rounded()), "the corners darker (vignette)")
    check(white[centre + 3] == 255 && white[3] == 255, "opaque")
    var grey = image(9, 9) { _ in [100, 100, 100, 255] }
    G.process(&grey, width: 9, height: 9)
    check(grey[centre] == grey[centre + 1] && grey[centre + 1] == grey[centre + 2] && grey[centre] == 85, "grey stays grey (saturation leaves it)")
    var teal = image(9, 9) { _ in [40, 160, 160, 255] }
    G.process(&teal, width: 9, height: 9)
    // luma = 0.2126·40 + 0.7152·160 + 0.0722·160 = 134.49; 40 → 134.49 − 94.49·1.4 = 2.21; 160 → 170.18; × 0.85.
    check(teal[centre] == 2 && teal[centre + 1] == 145 && teal[centre + 2] == 145, "a colour more saturated")
    var red = image(3, 3) { _ in [255, 0, 0, 255] }
    G.process(&red, width: 3, height: 3)
    check(red[(1 * 3 + 1) * 4] == 255 && red[(1 * 3 + 1) * 4 + 1] == 0, "saturating is clamped to 0…255")
    var dot = image(15, 15) { $0 == 7 * 15 + 7 ? [255, 255, 255, 255] : [0, 0, 0, 255] }
    G.process(&dot, width: 15, height: 15)
    check(dot[(7 * 15 + 7) * 4] < 20 && dot[(7 * 15 + 9) * 4] > 0 && dot[(7 * 15 + 7) * 4] >= dot[(7 * 15 + 9) * 4], "a bright dot is spread soft")
    let blurred = G.boxBlur([0, 0, 9, 0, 0], width: 5, height: 1, radius: 1)
    check(blurred == [0, 3, 3, 3, 0], "box blur: the mean of the neighbours")
    check(G.boxBlur([1, 2, 3, 4], width: 2, height: 2, radius: 0) == [1, 2, 3, 4], "radius 0: unchanged")
    var short: [UInt8] = [1, 2, 3]
    G.process(&short, width: 2, height: 2)
    check(short == [1, 2, 3], "a buffer too small is left alone")
}

// MARK: Light and dark (the reader follows the iPad's appearance)
@MainActor
func phaseTheme() async throws {
    typealias B = ReaderBackground
    typealias G = B.Glow
    // The ground: only the glow turns white when light.
    check(B.lightGround(kind: .glow, light: true) && !B.lightGround(kind: .glow, light: false), "the glow: white when light, black when dark")
    check(!B.lightGround(kind: .black, light: true) && !B.lightGround(kind: .color, light: true) && !B.lightGround(kind: .image, light: true),
          "black, a colour and a picture stay as chosen")
    // The plain ground while the sheets come and go: the backdrop's own, so a light reader does not flash black.
    func ground(_ kind: B.Kind, _ light: Bool, color: String = B.defaultColor) -> [Double] {
        let g = B.ground(B.Settings(kind: kind, color: color), light: light); return [g.red, g.green, g.blue]
    }
    check(ground(.glow, true) == [1, 1, 1] && ground(.glow, false) == [0, 0, 0], "the glow's ground: white when light, black when dark")
    check(ground(.black, true) == [0, 0, 0] && ground(.image, true) == [0, 0, 0], "black and a picture: black")
    check(ground(.color, true, color: "#FF0000") == [1, 0, 0] && ground(.color, false, color: "#FF0000") == [1, 0, 0],
          "a colour: that colour either way")
    // The veil.
    check(B.veil(kind: .glow, dim: 0.5, light: false) == (false, 0.5), "dark glow: black veil as set")
    check(B.veil(kind: .glow, dim: 0.5, light: true) == (true, 0.25), "light glow: white veil at half")
    check(B.veil(kind: .image, dim: 0.5, light: true) == (false, 0.5), "a picture: black veil either way")
    check(B.veil(kind: .black, dim: 0.5, light: true).alpha == 0 && B.veil(kind: .color, dim: 0.5, light: false).alpha == 0, "no veil on black or a colour")
    check(B.veil(kind: .glow, dim: 2, light: true) == (true, 0.4) && B.veil(kind: .glow, dim: .nan, light: false).alpha == 0, "dimming clamped")

    // The glow on white: white stays white, grey becomes a faint haze lighter towards the edges, colours keep their strength.
    func image(_ width: Int, _ height: Int, _ color: [UInt8]) -> [UInt8] { (0..<(width * height)).flatMap { _ in color } }
    let centre = (4 * 9 + 4) * 4
    var white = image(9, 9, [255, 255, 255, 255])
    G.process(&white, width: 9, height: 9, light: true)
    check(white[centre] == 255 && white[0] == 255 && white[2] == 255 && white[3] == 255, "white stays white, opaque")
    var grey = image(9, 9, [100, 100, 100, 255])
    G.process(&grey, width: 9, height: 9, light: true)
    // 255 − 155 · 0.35 = 200.75 at the centre; × 0.45 of that darkness at the corners: 230.6.
    check(grey[centre] == 201 && grey[0] == 231 && grey[centre] == grey[centre + 2], "grey: a light haze, lighter at the edges, still grey")
    var teal = image(9, 9, [40, 160, 160, 255])
    G.process(&teal, width: 9, height: 9, light: true)
    // luma 134.49, lifted 212.82; 40 → 212.82 − 94.49 · 1.6 = 61.6; 160 → 212.82 + 25.51 · 1.6 = 253.6.
    check(teal[centre] == 62 && teal[centre + 1] == 254 && teal[centre + 2] == 254, "a colour shows clearly on white")
    var dark = image(9, 9, [255, 255, 255, 255])
    G.process(&dark, width: 9, height: 9)
    check(dark[centre] == 217, "dark as before")
    let page = G.View(sheets: ["a"], top: 0, height: 1400, zoom: 1, tint: 0, version: 1)
    var lit = page
    lit.light = true
    check(G.changed(from: page, to: lit) && !G.changed(from: lit, to: lit), "light or dark changed: a new glow")

    // The bars: as the iPad without a colour of their own, else by the colour's brightness over the glass.
    typealias L = ReaderChromeLook
    check(L.dark(chosen: "", systemDark: true) && !L.dark(chosen: "", systemDark: false), "no colour: as the iPad")
    check(L.dark(chosen: "nonsense", systemDark: true) && !L.dark(chosen: "#12345", systemDark: false), "a broken colour: as the iPad")
    check(L.dark(chosen: "#000000", systemDark: false) && L.dark(chosen: "#1E2A38", systemDark: false), "a dark colour: white symbols, light or not")
    check(!L.dark(chosen: "#FFFFFF", systemDark: true) && !L.dark(chosen: "#FFE066", systemDark: true), "a light colour: black symbols, dark or not")
    check(L.dark(chosen: "#3478F6", systemDark: true) && !L.dark(chosen: "#3478F6", systemDark: false), "a middle blue: as the glass under it")
    check(L.dark(chosen: "#FFFFFF00", systemDark: true) && !L.dark(chosen: "#00000000", systemDark: false), "no opacity: the glass decides")
    check(L.dark(chosen: "#000000FF", systemDark: false), "fully opaque black")
}

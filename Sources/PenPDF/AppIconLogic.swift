import Foundation

/// The app's icons (Einstellungen › Darstellung › App-Symbol): one drawing in ten colours. iOS switches only between
/// icons the bundle carries, so a free colour is matched to the nearest of them. Drawn by Icon/make.py.
enum AppIconChoice: String, CaseIterable, Identifiable {
    case abend, blau, tuerkis, gruen, gelb, orange, rot, pink, violett, graphit

    var id: String { rawValue }
    static let standard = AppIconChoice.abend

    /// "App-Symbol": the icon chosen by hand.
    static let key = "appIcon"
    /// "An Akzentfarbe anpassen": the icon follows the accent colour.
    static let followKey = "appIconFollowsAccent"

    var title: String {
        switch self {
        case .abend: return tr("Abend")
        case .blau: return tr("Blau")
        case .tuerkis: return tr("Türkis")
        case .gruen: return tr("Grün")
        case .gelb: return tr("Gelb")
        case .orange: return tr("Orange")
        case .rot: return tr("Rot")
        case .pink: return tr("Pink")
        case .violett: return tr("Violett")
        case .graphit: return tr("Graphit")
        }
    }

    /// The name of the icon in the bundle (CFBundleAlternateIcons); nil for the app's own icon.
    var alternateName: String? { self == Self.standard ? nil : "Icon-\(rawValue)" }
    /// A small picture of the icon for the settings.
    var previewFile: String { "IconPreview-\(rawValue)" }
    /// The icon in full size (1024 px), handed out as a picture: for a shortcut on the home screen, for instance.
    var pictureFile: String { "IconFull-\(rawValue)" }

    /// The hue a coloured icon stands for, in degrees; the standard and graphite stand for none.
    var hue: Double? {
        switch self {
        case .rot: return 355
        case .orange: return 22
        case .gelb: return 45
        case .gruen: return 135
        case .tuerkis: return 182
        case .blau: return 222
        case .violett: return 262
        case .pink: return 318
        case .abend, .graphit: return nil
        }
    }

    static func choice(_ raw: String?) -> AppIconChoice { raw.flatMap(AppIconChoice.init(rawValue:)) ?? standard }

    /// The icon for a colour "#RRGGBB": the nearest hue; graphite for greys, black and white; the standard for none.
    static func nearest(hex: String) -> AppIconChoice {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count >= 6, let value = UInt32(digits.prefix(6), radix: 16) else { return standard }
        let r = Double((value >> 16) & 0xFF) / 255, g = Double((value >> 8) & 0xFF) / 255, b = Double(value & 0xFF) / 255
        let high = max(r, g, b), low = min(r, g, b), spread = high - low
        if spread < 0.12 || high < 0.15 { return .graphit }
        var hue: Double
        if high == r { hue = (g - b) / spread } else if high == g { hue = 2 + (b - r) / spread } else { hue = 4 + (r - g) / spread }
        hue = (hue * 60).truncatingRemainder(dividingBy: 360)
        if hue < 0 { hue += 360 }
        func distance(_ other: Double) -> Double { let d = abs(hue - other); return min(d, 360 - d) }
        return allCases.filter { $0.hue != nil }.min { distance($0.hue!) < distance($1.hue!) } ?? standard
    }

    /// The icon that is to show: the accent colour's when it is followed and one is set, else the one chosen.
    static func wanted(chosen: String?, follows: Bool, accent: String) -> AppIconChoice {
        follows && !accent.isEmpty ? nearest(hex: accent) : choice(chosen)
    }
}

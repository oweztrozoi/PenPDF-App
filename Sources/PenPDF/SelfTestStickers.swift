import ImageIO
import QuartzCore
import UIKit

//  The self test's look at animated stickers on this iPad (SelfTestCore.swift).
//  • "Animiertes GIF abspielen" (automatic): the built-in GIF through the app's own players — the picker's
//    StickerAnimatedView and the frames' key-frame animation the sheets put on their sticker layers — for about a
//    second in the app's window (invisible), checking that the frame shown changes.
//  • "Sticker-Diagnose" (only reads, changes nothing): per pack in the real sticker folder its pictures, what pack.json
//    marks as animated, the .gif files there, their bytes, and the first one through the app's decoding; the switches
//    and system states playing depends on; the stickers folder of the document opened last.

enum SelfTestStickers {
    static var steps: [SelfTestStep] {
        [SelfTestStep(id: "sticker-abspielen", group: SelfTestLogic.stickers, title: "Animiertes GIF abspielen (Bild wechselt)", run: play)]
    }

    @MainActor
    static func window() -> UIWindow? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }

    /// The distinct pictures a layer shows over about a second.
    @MainActor
    static func shown(_ layer: CALayer, samples: Int = 10) async -> Int {
        var seen = Set<ObjectIdentifier>()
        for _ in 0..<samples {
            try? await Task.sleep(nanoseconds: 120_000_000)
            if let contents = (layer.presentation() ?? layer).contents { seen.insert(ObjectIdentifier(contents as AnyObject)) }
        }
        return seen.count
    }

    @MainActor
    static func play(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        guard StickerAnimationFrames.playing else {
            throw SelfTestSkip("Abspielen ist aus: „Animierte Sticker abspielen“ oder „Bewegung reduzieren“")
        }
        let window = try probe.require(window(), "ein Fenster der App")
        let gif = try probe.require(SelfTestDevice.gif(SelfTestDevice.gifColors, delays: [0.15, 0.15, 0.15, 0.15]), "ein GIF entsteht")
        let url = context.folder.appendingPathComponent("0123456789abcdef0123456789abcdef.gif")
        try gif.write(to: url)
        // The picker's player.
        let view = StickerAnimatedView(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        view.alpha = 0.02
        window.addSubview(view)
        defer { view.removeFromSuperview() }
        view.play(url, pixels: 64)
        var waited = 0
        while view.layer.animation(forKey: "frames") == nil, waited < 20 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            waited += 1
        }
        probe.expect(view.layer.animation(forKey: "frames") != nil, "die Auswahl startet die Animation (nach \(waited * 100) ms)")
        let pickerFrames = await shown(view.layer)
        probe.expect(pickerFrames >= 2, "in der Auswahl wechselt das Bild (\(pickerFrames) verschiedene in 1,2 s)")
        view.stop()
        // The sheets' way: the frames decoded for the page, played as a sticker layer's contents.
        let frames = try probe.require(StickerAnimationFrames.decodeForPage(url), "fürs Blatt dekodiert")
        let layer = CALayer()
        layer.frame = CGRect(x: 0, y: 0, width: 40, height: 40)
        layer.opacity = 0.02
        layer.contents = frames.images.first
        window.layer.addSublayer(layer)
        defer { layer.removeFromSuperlayer() }
        layer.add(frames.animation(), forKey: "frames")
        let sheetFrames = await shown(layer)
        probe.expect(sheetFrames >= 2, "auf dem Blatt wechselt das Bild (\(sheetFrames) verschiedene in 1,2 s)")
    }

    // MARK: Diagnosis

    private static func bytes(_ count: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file) }

    /// What the decoding gives for one GIF, the way the sheets decode it.
    private static func decoded(_ url: URL) -> String {
        guard let data = try? Data(contentsOf: url) else { return "nicht lesbar" }
        guard StickerAnimation.isGIF(data) else { return "keine GIF-Bytes (Anfang \(data.prefix(6).map { String(format: "%02x", $0) }.joined()))" }
        guard let frames = StickerAnimationFrames.decodeForPage(url) else {
            let count = CGImageSourceCreateWithURL(url as CFURL, nil).map(CGImageSourceGetCount) ?? 0
            return "Dekodieren fürs Blatt: nil (ImageIO zählt \(count) Bilder)"
        }
        let size = frames.images.first.map { "\($0.width)×\($0.height)" } ?? "?"
        return "\(frames.images.count) Bilder \(size), \(String(format: "%.2f", frames.timing.duration)) s"
    }

    /// The lines of the diagnosis; reads only.
    @MainActor
    static func diagnosis(library: Library) -> [String] {
        var lines: [String] = []
        let defaults = UserDefaults.standard
        let raw = defaults.object(forKey: StickerAnimation.enabledKey)
        let stored = raw.map { "\($0) (\(type(of: $0)))" } ?? "nicht gesetzt (= an)"
        lines.append("Schalter „Animierte Sticker abspielen“: \(stored); in der Drive-Konfiguration als animated_stickers mitgeführt")
        let state: String
        switch UIApplication.shared.applicationState {
        case .active: state = "aktiv"
        case .inactive: state = "inaktiv"
        case .background: state = "Hintergrund"
        @unknown default: state = "?"
        }
        lines.append("Bewegung reduzieren: \(UIAccessibility.isReduceMotionEnabled ? "an" : "aus") · Energiesparmodus: \(ProcessInfo.processInfo.isLowPowerModeEnabled ? "an" : "aus") · App: \(state) · spielt laut App: \(StickerAnimationFrames.playing ? "ja" : "nein")")
        let store = StickerStore.shared
        let fileManager = FileManager.default
        let ids = ((try? fileManager.contentsOfDirectory(atPath: store.directory.path)) ?? []).filter(StickerStore.isValidID).sorted()
        lines.append("Stickerordner: \(ids.count) Pakete")
        let packs = Dictionary(store.packs().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for id in ids {
            let folder = store.folder(id)
            let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
            let pngs = names.filter(ReaderStickerFiles.isValidName)
            let gifs = names.filter(StickerAnimation.isValidName).sorted()
            let json = (try? Data(contentsOf: folder.appendingPathComponent("pack.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let marked = (json?["animated"] as? [Any])?.count
            let sizes = gifs.compactMap { (try? fileManager.attributesOfItem(atPath: folder.appendingPathComponent($0).path))?[.size] as? Int }
            let valid = gifs.filter { name in
                (try? FileHandle(forReadingFrom: folder.appendingPathComponent(name))).flatMap { handle in
                    defer { try? handle.close() }
                    return try? handle.read(upToCount: 8)
                }.map { StickerAnimation.isGIF($0 + Data([0])) } ?? false
            }.count
            let orphans = gifs.filter { gif in !pngs.contains(String(gif.dropLast(4)) + ".png") }.count
            var line = "• \(id.prefix(8)) „\(packs[id]?.name ?? "?")“: \(pngs.count) Bilder, animiert laut pack.json \(marked.map(String.init) ?? "–"), "
                + "laut App \(packs[id]?.animated.count ?? 0), .gif-Dateien \(gifs.count)"
            if !sizes.isEmpty { line += " (\(bytes(sizes.min()!))–\(bytes(sizes.max()!)), \(valid) mit GIF-Kopf\(orphans > 0 ? ", \(orphans) ohne PNG" : ""))" }
            if let first = gifs.first { line += "; erstes: \(decoded(folder.appendingPathComponent(first)))" }
            lines.append(line)
        }
        // The document opened last: does its stickers folder hold the animations beside the pictures?
        if let doc = library.sorted.first {
            let folder = ReaderStickerFiles.folder(in: library.files(for: doc.id).dir)
            let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
            let pngs = names.filter(ReaderStickerFiles.isValidName)
            let gifs = names.filter(StickerAnimation.isValidName)
            let beside = pngs.filter { png in StickerAnimation.name(forPNG: png).map(gifs.contains) ?? false }.count
            let fromPacks = pngs.filter { store.animationURL(forPNG: $0) != nil }.count
            var line = "Zuletzt geöffnetes Dokument: \(pngs.count) Sticker-Bilder, \(gifs.count) .gif, \(beside) Bilder mit Animation daneben, \(fromPacks) mit Animation in einem Paket"
            if let first = gifs.sorted().first { line += "; erstes: \(decoded(folder.appendingPathComponent(first)))" }
            lines.append(line)
        } else {
            lines.append("Zuletzt geöffnetes Dokument: keins")
        }
        return lines
    }
}

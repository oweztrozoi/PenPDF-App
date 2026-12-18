import Foundation

//  Answers from the clipboard (ClipboardAnswer), the sticker picker's lists (StickerPicks), animated stickers'
//  timing (StickerAnimation) and the sticker packs in Drive (StickerCloud). Each phase is a function of its own.

// MARK: Clipboard answers

@MainActor
func phaseClipboard() async throws {
    let store = UserDefaults(suiteName: "clipboard-test")!
    store.removePersistentDomain(forName: "clipboard-test")
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    ClipboardAnswer.expect("sorting", code: "482913", in: store, now: t0)
    ClipboardAnswer.expect("template", code: "730155", in: store, now: t0.addingTimeInterval(10))
    let waiting = ClipboardAnswer.all(in: store, now: t0.addingTimeInterval(20))
    check(waiting.count == 2, "two kinds waited for")

    // The request itself: its text carries the code, but never counts.
    let request = "Bitte erstelle …" + ClipboardAnswer.promptSuffix("730155")
    check(request.hasSuffix("\nPenPDF-Code: 730155") && request.contains("PenPDF-Anfrage"), "the suffix ends with the marker line")
    check(ClipboardAnswer.verdict(request, waiting: waiting) == .ownRequest, "the own request copied back: never an answer")
    var sorting = LibrarySorting.Snapshot(entries: [], folders: [], requestID: "482913")
    check(ClipboardAnswer.verdict(LibrarySorting.chatPrompt(sorting), waiting: waiting) == .ownRequest, "… the sorting's request neither")
    sorting.requestID = nil
    check(!LibrarySorting.chatPrompt(sorting).contains("PenPDF-Code"), "without a code, no suffix")

    // Answers as chats write them.
    let answers: [(String, String?, String)] = [
        ("{\"layers\": []}\nPenPDF-Code: 730155", "template", "plain line"),
        ("```json\n{\"layers\": []}\n```\n\n**PenPDF-Code: 730155**", "template", "bold"),
        ("```\nPenPDF-Code: 730155\n```", "template", "in a code block"),
        ("`PenPDF-Code:` `730155`", "template", "label and code in backticks apart"),
        ("PenPDF Code: 730 155", "template", "translated spacing, digits in groups"),
        ("penpdf-code = 730.155", "template", "lower case, dot in the digits"),
        ("PenPDF-Code: 730\u{202F}155", "template", "narrow no-break space"),
        ("{\"anfrage\": \"482913\", \"folders\": []}", "sorting", "the sorting's code in its JSON"),
        ("Code 730155 steht oben", "template", "the bare number of its own"),
        ("{\"layers\": []}\nPenPDF-Code: 111111", nil, "another code"),
        ("{\"layers\": []}", nil, "no code"),
        ("Zahl 7301559 oder 1730155", nil, "the digits inside longer numbers"),
        ("730 155 ohne Zeile davor", nil, "spaced digits without the label"),
        ("PenPDF-Code: 73015", nil, "five digits"),
        ("PenPDF-Code (alt): 730155", "template", "the bare code still counts after words"),
    ]
    for (text, kind, what) in answers {
        let verdict = ClipboardAnswer.verdict(text, waiting: waiting)
        check(verdict == (kind.map(ClipboardAnswer.Verdict.answer) ?? .noCode), "\(what): \(verdict)")
    }
    check(ClipboardAnswer.labelledCodes(in: "PenPDF-Code: 730 155\nPenPDF-Code:\n123456") == ["730155"], "the label's digits on its own line only")
    // Both codes in one text: the newest request.
    check(ClipboardAnswer.verdict("482913 730155", waiting: waiting) == .answer("template"), "two codes: the newer request wins")

    // Expiry: 24 hours, nothing waited for after that.
    check(ClipboardAnswer.all(in: store, now: t0.addingTimeInterval(24 * 3600 + 5)).count == 1, "the older one expires after 24 h")
    check(!ClipboardAnswer.isWaiting(in: store, now: t0.addingTimeInterval(25 * 3600)), "nothing waited for a day later")
    check(ClipboardAnswer.verdict("PenPDF-Code: 482913", waiting: ClipboardAnswer.all(in: store, now: t0.addingTimeInterval(25 * 3600))) == .noCode,
          "an expired code is no answer")

    // Whether the clipboard is read at all.
    check(!ClipboardAnswer.shouldLook(enabled: true, waiting: false, changeCount: 5, seen: 4, hasStrings: true), "nothing awaited: not read")
    check(!ClipboardAnswer.shouldLook(enabled: false, waiting: true, changeCount: 5, seen: 4, hasStrings: true), "switched off: not read")
    check(!ClipboardAnswer.shouldLook(enabled: true, waiting: true, changeCount: 5, seen: 5, hasStrings: true), "the same content: read once only")
    check(!ClipboardAnswer.shouldLook(enabled: true, waiting: true, changeCount: 6, seen: 5, hasStrings: false), "no text: not read")
    check(ClipboardAnswer.shouldLook(enabled: true, waiting: true, changeCount: 6, seen: 5, hasStrings: true)
          && ClipboardAnswer.shouldLook(enabled: true, waiting: true, changeCount: 1, seen: nil, hasStrings: true), "new text while awaited: read")

    // The manual "Einsetzen": asks only when a code is waited for and missing.
    ClipboardAnswer.expect("sticker", code: "555123", in: store, now: Date())
    check(ClipboardAnswer.needsConfirmation("<svg/>", kind: "sticker", in: store), "no code: asked first")
    check(!ClipboardAnswer.needsConfirmation("<svg/>\nPenPDF-Code: 555123", kind: "sticker", in: store), "with the code: not asked")
    check(!ClipboardAnswer.needsConfirmation("<svg/>", kind: "review", in: store), "nothing awaited of the kind: not asked")

    // Handlers: the open sheet first, then the app's; taken clears the expectation.
    var got: [String] = []
    ClipboardAnswer.register("sticker") { got.append("app:" + $0); return true }
    let token = ClipboardAnswer.attach("sticker") { got.append("sheet:" + $0); return true }
    check(ClipboardAnswer.deliver("a", kind: "sticker", in: store) && got == ["sheet:a"], "the sheet on screen takes it")
    check(ClipboardAnswer.pending("sticker", in: store) == nil, "taken: no longer waited for")
    ClipboardAnswer.detach("sticker", token: UUID())
    ClipboardAnswer.expect("sticker", code: "555123", in: store, now: Date())
    _ = ClipboardAnswer.deliver("b", kind: "sticker", in: store)
    ClipboardAnswer.detach("sticker", token: token)
    _ = ClipboardAnswer.deliver("c", kind: "sticker", in: store)
    check(got == ["sheet:a", "sheet:b", "app:c"], "another token leaves the sheet; closed, the app's handler: \(got)")
    ClipboardAnswer.register("review") { _ in false }
    ClipboardAnswer.expect("review", code: "999111", in: store, now: Date())
    check(!ClipboardAnswer.deliver("x", kind: "review", in: store) && ClipboardAnswer.pending("review", in: store) == "999111",
          "not taken: still waited for")
    check(LibrarySorting.newRequestID().count == 6 && LibrarySorting.newRequestID().allSatisfy(\.isNumber),
          "the sorting uses the six digits")
    store.removePersistentDomain(forName: "clipboard-test")
}

// MARK: Sticker picker lists, animated stickers

func extrasPNG(_ tag: UInt8) -> Data { Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: tag, count: 16) }
func extrasGIF(_ tag: UInt8, _ count: Int = 32) -> Data { Data("GIF89a".utf8) + Data(repeating: tag, count: count) }

func phaseStickerPicks() async throws {
    let a = String(repeating: "a", count: 32) + ".png", b = String(repeating: "b", count: 32) + ".png"
    var list = StickerPicks.toggled("p1/" + a, in: [])
    list = StickerPicks.toggled("p2/" + b, in: list)
    check(list == ["p1/" + a, "p2/" + b], "favourites in the order added")
    check(StickerPicks.toggled("p1/" + a, in: list) == ["p2/" + b], "toggled again: out")
    check(StickerPicks.toggled("../x/" + a, in: list) == list && StickerPicks.toggled("p1/x.png", in: list) == list, "invalid items not taken")
    let full = (0..<StickerPicks.maxFavorites).map { String(format: "p%d/", $0) + a }
    let more = StickerPicks.toggled("q/" + b, in: full)
    check(more.count == StickerPicks.maxFavorites && more.last == "q/" + b && !more.contains("p0/" + a), "full: the oldest goes")
    check(StickerPicks.favorites(["p1/" + a, "p1/" + a, 7, "bad", "p2/" + b] as [Any]) == ["p1/" + a, "p2/" + b], "read back: valid, each once")
    check(StickerPicks.favorites(nil).isEmpty && StickerPicks.collapsed("x").isEmpty, "nothing or no list: empty")
    let packs = [StickerPack(id: "p1", name: "Eins", created: Date(), stickers: [a])]
    check(StickerPicks.shown(list, packs: packs) == ["p1/" + a], "shown: only pictures that are here")
    check(StickerPicks.removingPack("p1", from: list) == ["p2/" + b], "a deleted pack's favourites go")
    var collapsed = StickerPicks.toggledPack("p1", in: [])
    collapsed = StickerPicks.toggledPack("../", in: collapsed)
    check(collapsed == ["p1"] && StickerPicks.toggledPack("p1", in: collapsed).isEmpty, "packs folded and unfolded")
    check(StickerPicks.collapsed((0..<300).map { "p\($0)" }).count == StickerPicks.maxCollapsed, "folded packs bounded")

    // The popover's top row: favourites, else the ones used last; only what is here; bounded.
    let two = [StickerPack(id: "p1", name: "Eins", created: Date(), stickers: [a]), StickerPack(id: "p2", name: "Zwei", created: Date(), stickers: [b])]
    let favRow = StickerPicks.quickRow(favorites: ["p2/" + b, "gone/" + a], recent: ["p1/" + a], packs: two)
    check(favRow.title == "Favoriten" && favRow.items == ["p2/" + b], "row: the favourites that are here (\(favRow))")
    let recentRow = StickerPicks.quickRow(favorites: ["gone/" + a], recent: ["p1/" + a, "p2/" + b, "p1/" + a, "x/" + b], packs: two)
    check(recentRow.title == "Zuletzt benutzt" && recentRow.items == ["p1/" + a, "p2/" + b], "row: no favourites here, the last used, each once (\(recentRow))")
    let emptyRow = StickerPicks.quickRow(favorites: [], recent: [], packs: two)
    check(emptyRow.items.isEmpty && emptyRow.title == "Zuletzt benutzt", "row: nothing yet")
    let many = (0..<40).map { _ in "p1/" + a } + ["p2/" + b]
    check(StickerPicks.quickRow(favorites: [], recent: many, packs: two, limit: 1).items == ["p1/" + a], "row: bounded")
    var favs = StickerPicks.toggled("p1/" + a, in: [])
    check(StickerPicks.quickRow(favorites: favs, recent: ["p2/" + b], packs: two).items == ["p1/" + a], "Zu Favoriten: the row shows it")
    favs = StickerPicks.toggled("p1/" + a, in: favs)
    check(StickerPicks.quickRow(favorites: favs, recent: ["p2/" + b], packs: two).title == "Zuletzt benutzt", "Aus Favoriten entfernen: back to the last used")
    check(StickerPicks.cover(of: two[1]) == "p2/" + b && StickerPicks.cover(of: StickerPack(id: "e", name: "", created: Date(), stickers: [])) == nil,
          "a set's tile shows its first sticker")
    check(ReaderAction.stickers.icon == ReaderAction.stickerIcon && ReaderAction.placePicture.title == "Bild einfügen …"
          && ReaderBarArrangement.standard.more.contains(.placePicture), "the sticker symbol and \"Bild einfügen\" in the menu")

    // In the configuration: both lists go and come back, bounded.
    var values = ConfigValues()
    values.stickerFavorites = list
    values.stickerCollapsed = ["p1"]
    values.clipboardAuto = false
    values.animatedStickers = false
    let raw = ConfigLogic.compose(raw: [:], values: values, updatedAt: Date(), appVersion: "test")
    let back = ConfigLogic.values(from: raw)
    check(back.stickerFavorites == list && back.stickerCollapsed == ["p1"] && !back.clipboardAuto && !back.animatedStickers,
          "favourites, folded packs and the two switches in the configuration")
    check(ConfigLogic.values(from: [:]).stickerFavorites == nil && ConfigLogic.values(from: [:]).clipboardAuto, "an old file: lists untouched, switches on")
}

func phaseStickerAnimation() async throws {
    // Timing: GIF's 0 / 10 ms → 100 ms; key times start at 0, end at 1, one more than frames.
    check(StickerAnimation.delay(unclamped: 0, clamped: 0) == 0.1 && StickerAnimation.delay(unclamped: nil, clamped: 0.01) == 0.1
          && StickerAnimation.delay(unclamped: nil, clamped: nil) == 0.1, "0, 10 ms and none: 100 ms")
    check(StickerAnimation.delay(unclamped: 0.05, clamped: 0.1) == 0.05 && StickerAnimation.delay(unclamped: 0, clamped: 0.07) == 0.07,
          "the unclamped delay first, else the clamped")
    check(StickerAnimation.delay(unclamped: .nan, clamped: nil) == 0.1 && StickerAnimation.delay(unclamped: 99, clamped: nil) == 10, "nonsense bounded")
    let timing = StickerAnimation.timing([0.1, 0.3, 0.1])
    check(timing.map { abs($0.duration - 0.5) < 1e-9 } == true, "duration: the sum")
    check(timing.map { zip($0.keyTimes, [0, 0.2, 0.8, 1]).allSatisfy { abs($0 - $1) < 1e-9 } && $0.keyTimes.count == 4 } == true, "key times: \(String(describing: timing))")
    check(StickerAnimation.timing([0.1]) == nil && StickerAnimation.timing([]) == nil, "one frame: no animation")

    // Bounds.
    check(StickerAnimation.fits(bytes: 1000, frames: 10, width: 512, height: 300), "within bounds: kept as is")
    check(!StickerAnimation.fits(bytes: 6 * 1024 * 1024, frames: 10, width: 100, height: 100) && !StickerAnimation.fits(bytes: 1000, frames: 151, width: 100, height: 100)
          && !StickerAnimation.fits(bytes: 1000, frames: 10, width: 513, height: 10) && !StickerAnimation.fits(bytes: 1000, frames: 1, width: 10, height: 10),
          "too large, too many frames, too wide, a still: drawn anew or none")
    check(StickerAnimation.scaled(width: 1024, height: 512) == (512, 256) && StickerAnimation.scaled(width: 300, height: 200) == (300, 200), "scaled to 512")
    let kept = StickerAnimation.keptFrames(300)
    check(kept.count == 150 && kept.first == 0 && kept.last == 298 && Set(kept).count == 150, "300 frames: every second kept")
    let delays = StickerAnimation.keptDelays(Array(repeating: 0.05, count: 300), kept: kept)
    check(delays.count == 150 && abs(delays.reduce(0, +) - 15) < 1e-9, "… the dropped frames' time added: the same duration")
    check(StickerAnimation.keptFrames(5) == [0, 1, 2, 3, 4], "few frames: all")

    // Names and the pack index.
    let png = String(repeating: "c", count: 32) + ".png"
    check(StickerAnimation.name(forPNG: png) == String(repeating: "c", count: 32) + ".gif" && StickerAnimation.name(forPNG: "x.png") == nil, "the name beside the PNG")
    check(StickerAnimation.isValidName(String(repeating: "c", count: 32) + ".gif") && !StickerAnimation.isValidName("../" + png), "valid names only")

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("anim-\(UUID().uuidString)")
    let store = StickerStore(directory: root.appendingPathComponent("stickers"))
    let name = try store.add(extrasPNG(1), toPack: "p1", name: "Tiere", animation: extrasGIF(1))
    _ = try store.add(extrasPNG(2), toPack: "p1", name: "Tiere", animation: Data("no gif".utf8))
    let pack = store.packs().first
    check(pack?.animated == [name] && pack?.stickers.count == 2, "the pack knows its animated picture, a non-GIF is not kept")
    let index = (try? Data(contentsOf: store.folder("p1").appendingPathComponent("pack.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    check(index?["animated"] as? [String] == [name], "pack.json marks it: \(String(describing: index))")
    // A zip from Drive that lost the animation of a picture it brings: the animation here stays.
    let gifName = StickerAnimation.name(forPNG: name)!
    let gifURL = store.folder("p1").appendingPathComponent(gifName)
    if let p1zip = store.archive("p1"), var withoutGIF = StickerStore.unpack(p1zip) {
        withoutGIF.files[gifName] = nil
        try store.install(withoutGIF, id: "p1", union: false)
        check(store.packs().first?.animated == [name] && (try? Data(contentsOf: gifURL)) == extrasGIF(1),
              "installed from a zip without the animation: the one here kept")
    } else {
        check(false, "p1's zip")
    }
    // An animation here that cannot be read: no zip this time (not one without it as the newest state).
    try Data("kaputt".utf8).write(to: gifURL)
    check(store.archive("p1") == nil, "an unreadable animation: no zip")
    try extrasGIF(1).write(to: gifURL)
    check(store.archive("p1").flatMap(StickerStore.unpack)?.files[gifName] == extrasGIF(1), "readable again: in the zip")

    // Into a document and its copy with notes, and back.
    let doc = root.appendingPathComponent("doc")
    let stored = try ReaderStickerFiles.store(extrasPNG(1), in: doc, packs: store)
    let gif = StickerAnimation.name(forPNG: stored)!
    check(FileManager.default.fileExists(atPath: ReaderStickerFiles.url(gif, in: doc).path), "the document gets the animation too")
    var withPicture = ReaderLayout.original(pageCount: 1, pageSize: { _ in ReaderLayoutMetrics.a4 })
    withPicture.sheets[0].stickers = [ReaderSticker(id: "p", image: stored, x: 0.5, y: 0.5, width: 0.1, height: 0.1)]
    let layout = try JSONEncoder().encode(ReaderLayoutFile(layout: withPicture, inkDigest: "x", strokeCount: 0, modified: true))
    let payload = ReaderStickerFiles.payload(layout: layout, directory: doc)
    check(payload?[gif] == extrasGIF(1) && payload?[stored] == extrasPNG(1), "the copy with notes carries PNG and animation: \(payload?.keys.sorted() ?? [])")
    let other = root.appendingPathComponent("restored")
    check(ReaderStickerFiles.restore(payload, into: other) == 2 && ReaderStickerFiles.restore([gif: Data("evil".utf8)], into: root.appendingPathComponent("x")) == 0,
          "restored: both; a non-GIF under a GIF's name is not")
    check(ReaderStickerFiles.payloadReport(layout: layout, directory: doc).isComplete, "all fits: complete, no warning")
    // Too little room: the pictures in the order of the sheets, animations out before any picture; counted, not silent.
    let eight = try ReaderStickerFiles.store(extrasPNG(8), in: doc, packs: store)
    let nine = try ReaderStickerFiles.store(extrasPNG(9), in: doc, packs: store)
    var three = ReaderLayout.original(pageCount: 2, pageSize: { _ in ReaderLayoutMetrics.a4 })
    three.sheets[0].stickers = [ReaderSticker(id: "n", image: nine, x: 0.5, y: 0.5, width: 0.1, height: 0.1)]
    three.sheets[1].stickers = [ReaderSticker(id: "s", image: stored, x: 0.5, y: 0.5, width: 0.1, height: 0.1),
                                ReaderSticker(id: "e", image: eight, x: 0.5, y: 0.5, width: 0.1, height: 0.1)]
    let threeLayout = try JSONEncoder().encode(ReaderLayoutFile(layout: three, inkDigest: "x", strokeCount: 0, modified: true))
    let pngBytes = extrasPNG(1).count, anim = extrasGIF(1).count
    let tight = ReaderStickerFiles.payloadReport(layout: threeLayout, directory: doc, limit: 3 * pngBytes - 1)
    check(tight.files.map { Set($0.keys) } == [nine, stored] && tight.missingPictures == 1 && tight.missingAnimations == 1
          && tight.warning?.contains("1 Bild") == true, "no room: the first sheets' pictures, the rest counted: \(tight)")
    let noAnimation = ReaderStickerFiles.payloadReport(layout: threeLayout, directory: doc, limit: 3 * pngBytes)
    check(noAnimation.files?.count == 3 && noAnimation.missingPictures == 0 && noAnimation.missingAnimations == 1 && noAnimation.warning != nil,
          "the animation stays out before a picture does, and is reported")
    check(ReaderStickerFiles.payloadReport(layout: threeLayout, directory: doc, limit: 3 * pngBytes + anim).files?.count == 4, "room for all: all four")
    store.deleteSticker(name, inPack: "p1")
    check(!FileManager.default.fileExists(atPath: store.folder("p1").appendingPathComponent(gif).path), "deleted with its picture")
    try? FileManager.default.removeItem(at: root)

    // On the page: the animated stickers of the sheets on screen, while allowed.
    var sheets = ReaderLayout.original(pageCount: 4, pageSize: { _ in ReaderLayoutMetrics.a4 }).sheets
    func sticker(_ id: String, _ image: String) -> ReaderSticker { ReaderSticker(id: id, image: image, x: 0.5, y: 0.5, width: 0.1, height: 0.1) }
    sheets[0].stickers = [sticker("a", "moving"), sticker("b", "still")]
    sheets[1].stickers = [sticker("c", "moving"), sticker("d", "moving")]
    sheets[3].stickers = [sticker("e", "moving")]
    let moving: (String) -> Bool = { $0 == "moving" }
    func playing(_ visible: Range<Int>, enabled: Bool = true, reduceMotion: Bool = false, active: Bool = true) -> [String: Set<String>] {
        StickerAnimation.playing(sheets, visible: visible, enabled: enabled, reduceMotion: reduceMotion, active: active, hasAnimation: moving)
    }
    check(playing(0..<2) == [sheets[0].id: ["a"], sheets[1].id: ["c", "d"]], "sheets on screen: their animated stickers, no still: \(playing(0..<2))")
    check(playing(2..<3).isEmpty && playing(3..<9) == [sheets[3].id: ["e"]], "a sheet without stickers: none; a range past the end: clamped")
    check(playing(0..<4, enabled: false).isEmpty && playing(0..<4, reduceMotion: true).isEmpty && playing(0..<4, active: false).isEmpty,
          "setting off, Reduce Motion, background or closed: none")

    // Decoded size: within the budget per picture, never larger than the picture or 512.
    check(StickerAnimation.decodeEdge(width: 100, height: 50, frames: 10) == 100, "small: its own size")
    let edge = StickerAnimation.decodeEdge(width: 512, height: 512, frames: 150)
    check(edge < 512 && edge * edge * 4 * 150 <= StickerAnimation.pageImageBytes && (edge + 1) * (edge + 1) * 4 * 150 > StickerAnimation.pageImageBytes,
          "150 frames of 512: as large as fits 24 MB (\(edge))")
    check(StickerAnimation.decodeEdge(width: 0, height: 10, frames: 3) == 0 && StickerAnimation.decodeEdge(width: 4000, height: 4000, frames: 150, budget: 1) == 16,
          "nonsense: none; the floor 16")

    // The cache's bound: least recently used out first, never one on screen; too large for what is left: not kept.
    var budget = StickerAnimation.Budget(limit: 100)
    check(budget.add("a", cost: 40).isEmpty && budget.add("b", cost: 40).isEmpty && budget.total == 80, "two fit")
    budget.touch("a")
    check(budget.add("c", cost: 40) == ["b"] && budget.total == 80 && budget.order == ["a", "c"], "the least recently used goes: \(budget.order)")
    check(budget.add("d", cost: 40, pinned: ["a", "c"]) == ["d"] && budget.total == 80 && budget.costs["d"] == nil, "both on screen: the new one is not kept")
    check(budget.add("e", cost: 101) == ["e"] && budget.total == 80, "larger than the bound: never kept, nothing dropped for it")
    budget.remove("c")
    check(budget.add("a", cost: 30).isEmpty && budget.add("a", cost: 50).isEmpty && budget.total == 50 && budget.order == ["a"], "added again: counted once: \(budget.order)")
    budget.removeAll()
    check(budget.total == 0 && budget.order.isEmpty, "emptied")
}

// MARK: Sticker packs in Drive

func phaseStickerCloud() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("cloud-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    func device(_ name: String) -> (StickerStore, UserDefaults) {
        let defaults = UserDefaults(suiteName: "cloud-\(name)")!
        defaults.removePersistentDomain(forName: "cloud-\(name)")
        return (StickerStore(directory: root.appendingPathComponent(name)), defaults)
    }
    func requests() async -> Int { await treeRequests().count }
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let (storeA, a) = device("a")
    let tiere = try storeA.addPack(name: "Tiere", images: [extrasPNG(1), extrasPNG(2)], now: t0)!
    _ = try storeA.add(extrasPNG(3), toPack: StickerStore.ownPack, name: "Eigene", now: t0, animation: extrasGIF(3))

    // The zip goes and comes back.
    let zip = storeA.archive(tiere.id)!
    let unpacked = StickerStore.unpack(zip)
    check(unpacked?.order == tiere.stickers && unpacked?.name == "Tiere" && unpacked?.files.count == 2, "a pack's zip read back")
    check(StickerStore.unpack(Data("PK\u{3}\u{4}kaputt".utf8)) == nil && StickerStore.unpack(StickerZipWriter.stored([("x.png", extrasPNG(1))])!) == nil,
          "a broken zip or one without pack.json: nothing")

    var report = try await StickerCloud.sync(drive: drive, store: storeA, defaults: a, now: t0)
    check(report.uploaded == 2, "both packs up: \(report)")
    let files = await dump()
    let folder = files.first { $0.name == StickerCloud.folderName && !$0.trashed }
    check(folder != nil && live("\(tiere.id).zip", in: files).count == 1 && live("own.zip", in: files).first?.parents == [folder!.id],
          "PenPDF/_sticker/<id>.zip")
    check(StickerCloud.saved(StickerCloud.load(a), packs: storeA.packs()) == 2, "2 of 2 saved")
    var before = await requests()
    report = try await StickerCloud.sync(drive: drive, store: storeA, defaults: a, now: t0.addingTimeInterval(60))
    var after = await requests()
    check(report == StickerCloud.Report() && after == before, "nothing changed: not one request (\(after - before))")

    // A changed pack goes up once, as the same file.
    _ = try storeA.add(extrasPNG(4), toPack: tiere.id, name: "Tiere", now: t0)
    report = try await StickerCloud.sync(drive: drive, store: storeA, defaults: a, now: t0.addingTimeInterval(100))
    var now = await dump()
    check(report.uploaded == 1 && live("\(tiere.id).zip", in: now).count == 1, "changed: one upload, the same file: \(report)")
    before = await requests()
    _ = try await StickerCloud.sync(drive: drive, store: storeA, defaults: a, now: t0.addingTimeInterval(120))
    after = await requests()
    check(after == before, "then quiet again")

    // A fresh installation: the configuration names the packs, they come down once.
    let (storeB, b) = device("b")
    var stateA = StickerCloud.load(a)
    StickerCloud.adopt(list: stateA.list, deleted: stateA.deleted, defaults: b)
    report = try await StickerCloud.sync(drive: drive, store: storeB, defaults: b, now: t0.addingTimeInterval(200))
    check(report.downloaded == 2 && Set(storeB.packs().map(StickerStore.fingerprint)) == Set(storeA.packs().map(StickerStore.fingerprint)),
          "a new iPad gets both packs: \(report)")
    check(storeB.packs().first { $0.id == StickerStore.ownPack }?.animated.count == 1, "… with the animation")
    before = await requests()
    report = try await StickerCloud.sync(drive: drive, store: storeB, defaults: b, now: t0.addingTimeInterval(210))
    after = await requests()
    check(report == StickerCloud.Report() && after == before, "downloaded once, not uploaded back")

    // A fresh installation that adds to "Eigene" before its first pass: Drive's zip is joined in first, never
    // replaced by the smaller pack.
    let (storeG, g) = device("g")
    let ten = try storeG.add(extrasPNG(10), toPack: StickerStore.ownPack, name: "Eigene", now: t0.addingTimeInterval(220))
    StickerCloud.adopt(list: stateA.list, deleted: stateA.deleted, defaults: g)
    let ownBefore = storeA.packs().first { $0.id == StickerStore.ownPack }?.stickers ?? []
    report = try await StickerCloud.sync(drive: drive, store: storeG, defaults: g, now: t0.addingTimeInterval(230))
    let ownG = storeG.packs().first { $0.id == StickerStore.ownPack }?.stickers ?? []
    check(report.downloaded >= 1 && Set(ownG) == Set(ownBefore + [ten]), "fresh, own picture added: Drive's Eigene joined in: \(report)")
    _ = try await StickerCloud.sync(drive: drive, store: storeG, defaults: g, now: t0.addingTimeInterval(240))
    let gZip = try await drive.data(fileID: StickerCloud.load(g).list.first { $0.id == StickerStore.ownPack }?.file ?? "")
    check(Set(StickerStore.unpack(gZip)?.order ?? []) == Set(ownBefore + [ten]), "… and the joined pack goes up, nothing lost in Drive")
    // A picks the joined Eigene up, so the later steps start from one state.
    StickerCloud.adopt(list: StickerCloud.load(g).list, deleted: StickerCloud.load(g).deleted, defaults: a)
    _ = try await StickerCloud.sync(drive: drive, store: storeA, defaults: a, now: t0.addingTimeInterval(250))
    StickerCloud.adopt(list: StickerCloud.load(a).list, deleted: StickerCloud.load(a).deleted, defaults: b)
    _ = try await StickerCloud.sync(drive: drive, store: storeB, defaults: b, now: t0.addingTimeInterval(260))

    // Newer wins: B changes the pack later than A, A takes B's; an older entry does not undo a newer change here.
    _ = try storeB.add(extrasPNG(5), toPack: tiere.id, name: "Tiere")
    _ = try await StickerCloud.sync(drive: drive, store: storeB, defaults: b, now: t0.addingTimeInterval(300))
    let stateB = StickerCloud.load(b)
    StickerCloud.adopt(list: stateB.list, deleted: stateB.deleted, defaults: a)
    report = try await StickerCloud.sync(drive: drive, store: storeA, defaults: a, now: t0.addingTimeInterval(310))
    check(report.downloaded == 1 && storeA.packs().first { $0.id == tiere.id }?.stickers.count == 4, "B's newer pack comes to A: \(report)")
    _ = try storeA.add(extrasPNG(6), toPack: tiere.id, name: "Tiere")
    StickerCloud.adopt(list: stateB.list, deleted: [:], defaults: a)
    report = try await StickerCloud.sync(drive: drive, store: storeA, defaults: a, now: t0.addingTimeInterval(400))
    check(report.downloaded == 0 && report.uploaded == 1 && storeA.packs().first { $0.id == tiere.id }?.stickers.count == 5,
          "A's later change stays and goes up: \(report)")

    // Deleted on A: its file trashed, a tombstone; a fresh iPad does not get it.
    storeA.deletePack(tiere.id)
    report = try await StickerCloud.sync(drive: drive, store: storeA, defaults: a, now: t0.addingTimeInterval(500))
    now = await dump()
    check(report.trashed == 1 && live("\(tiere.id).zip", in: now).isEmpty, "deleted: its file in the trash: \(report)")
    stateA = StickerCloud.load(a)
    check(stateA.deleted[tiere.id] != nil && !stateA.list.contains { $0.id == tiere.id }, "a tombstone, out of the list")
    let (storeC, c) = device("c")
    StickerCloud.adopt(list: stateB.list, deleted: [:], defaults: c)
    StickerCloud.adopt(list: stateA.list, deleted: stateA.deleted, defaults: c)
    report = try await StickerCloud.sync(drive: drive, store: storeC, defaults: c, now: t0.addingTimeInterval(600))
    check(report.downloaded == 1 && storeC.packs().map(\.id) == [StickerStore.ownPack], "an older list naming it does not bring it back: \(report)")

    // A broken zip in Drive: skipped, not asked for again until it changes.
    let bad = await put(["name": "kaputt.zip", "mimeType": "application/zip", "parents": [folder!.id], "text": "kein zip"])
    let (storeD, d) = device("d")
    StickerCloud.adopt(list: [StickerCloudEntry(id: "kaputt", name: "Kaputt", count: 3, hash: "h1", file: bad.id, updated: t0)], deleted: [:], defaults: d)
    report = try await StickerCloud.sync(drive: drive, store: storeD, defaults: d, now: t0.addingTimeInterval(700))
    check(report.skipped == 1 && storeD.packs().isEmpty, "a corrupt zip is skipped: \(report)")
    before = await requests()
    _ = try await StickerCloud.sync(drive: drive, store: storeD, defaults: d, now: t0.addingTimeInterval(710))
    after = await requests()
    check(after == before, "… and not fetched again")

    // A picture deleted from "Eigene" stays deleted: a tombstone of its own, the union leaves it out, the other iPad
    // deletes it too, Drive's zip is updated.
    let seven = try storeA.add(extrasPNG(7), toPack: StickerStore.ownPack, name: "Eigene", now: t0)
    _ = try await StickerCloud.sync(drive: drive, store: storeA, defaults: a, now: t0.addingTimeInterval(800))
    StickerCloud.adopt(list: StickerCloud.load(a).list, deleted: StickerCloud.load(a).deleted, defaults: b)
    _ = try await StickerCloud.sync(drive: drive, store: storeB, defaults: b, now: t0.addingTimeInterval(810))
    func own(_ store: StickerStore) -> [String] { store.packs().first { $0.id == StickerStore.ownPack }?.stickers ?? [] }
    check(own(storeB).contains(seven), "the new picture reaches B")
    storeA.deleteSticker(seven, inPack: StickerStore.ownPack)
    report = try await StickerCloud.sync(drive: drive, store: storeA, defaults: a, now: t0.addingTimeInterval(900))
    let ownFile = StickerCloud.load(a).list.first { $0.id == StickerStore.ownPack }?.file
    let ownZip = try await drive.data(fileID: ownFile ?? "")
    check(report.uploaded == 1 && !own(storeA).contains(seven) && StickerStore.unpack(ownZip)?.order.contains(seven) == false
          && StickerCloud.load(a).deleted[StickerCloud.pictureKey(StickerStore.ownPack, seven)] != nil,
          "deleted from Eigene: still deleted after the sync, a tombstone, Drive's zip without it: \(report)")
    StickerCloud.adopt(list: StickerCloud.load(a).list, deleted: StickerCloud.load(a).deleted, defaults: b)
    _ = try await StickerCloud.sync(drive: drive, store: storeB, defaults: b, now: t0.addingTimeInterval(910))
    check(!own(storeB).contains(seven) && own(storeB).count == own(storeA).count, "the other iPad deletes it too")
    StickerCloud.adopt(list: StickerCloud.load(b).list, deleted: StickerCloud.load(b).deleted, defaults: a)
    _ = try await StickerCloud.sync(drive: drive, store: storeA, defaults: a, now: t0.addingTimeInterval(1000))
    check(!own(storeA).contains(seven), "and does not bring it back to the first")
    // An installation that has the picture itself hears of the tombstone: deleted there too, Eigene joined from Drive.
    let (storeE, e) = device("e")
    _ = try storeE.add(extrasPNG(7), toPack: StickerStore.ownPack, name: "Eigene", now: t0)
    StickerCloud.adopt(list: StickerCloud.load(a).list, deleted: StickerCloud.load(a).deleted, defaults: e)
    _ = try await StickerCloud.sync(drive: drive, store: storeE, defaults: e, now: t0.addingTimeInterval(1100))
    check(!own(storeE).contains(seven) && own(storeE).count == own(storeA).count, "another installation: Eigene without the deleted picture")
    // Added again on A: it stays.
    _ = try storeA.add(extrasPNG(7), toPack: StickerStore.ownPack, name: "Eigene", now: t0)
    _ = try await StickerCloud.sync(drive: drive, store: storeA, defaults: a, now: t0.addingTimeInterval(1200))
    _ = try await StickerCloud.sync(drive: drive, store: storeA, defaults: a, now: t0.addingTimeInterval(1210))
    check(own(storeA).contains(seven), "added again here: kept")
    // The whole of Eigene deleted (the pack's menu): not brought back from Drive, here or on a second installation.
    storeA.deletePack(StickerStore.ownPack)
    _ = try await StickerCloud.sync(drive: drive, store: storeA, defaults: a, now: t0.addingTimeInterval(1300))
    report = try await StickerCloud.sync(drive: drive, store: storeA, defaults: a, now: t0.addingTimeInterval(1310))
    check(own(storeA).isEmpty && report.downloaded == 0, "Eigene deleted: not restored on the next sync: \(report)")
    let (storeF, f) = device("f")
    StickerCloud.adopt(list: StickerCloud.load(a).list, deleted: StickerCloud.load(a).deleted, defaults: f)
    _ = try await StickerCloud.sync(drive: drive, store: storeF, defaults: f, now: t0.addingTimeInterval(1400))
    check(own(storeF).isEmpty, "… nor on a second installation")
    var config = ConfigValues()
    config.stickerPacksDeleted = StickerCloud.load(a).deleted
    check(ConfigLogic.values(from: ConfigLogic.compose(raw: [:], values: config, updatedAt: t0, appVersion: "test")).stickerPacksDeleted
          == StickerCloud.load(a).deleted, "pictures' tombstones go through the configuration")

    // In the configuration file.
    var values = ConfigValues()
    values.stickerPacks = stateA.list
    values.stickerPacksDeleted = stateA.deleted
    let back = ConfigLogic.values(from: ConfigLogic.compose(raw: [:], values: values, updatedAt: t0, appVersion: "test"))
    check(back.stickerPacks?.map(\.id) == stateA.list.map(\.id) && back.stickerPacks?.first?.file == stateA.list.first?.file
          && back.stickerPacksDeleted?.keys.sorted() == [tiere.id], "list and tombstones in penpdf-config.json")
    check(StickerCloud.entries(from: [["id": "../x", "hash": "h", "updated": "2026-01-01T00:00:00Z"], ["id": "ok", "hash": "h"]]).isEmpty,
          "bad ids, missing dates: left out")
    check(DriveTreeSync.reserved.contains(FolderName.key("_sticker")), "the folder mirroring keeps off _sticker")
    // A zip without widths (an app before them, 1.0.1) over a pack with widths here: the widths stay, and the pack is
    // taken as the one in Drive, not handed back.
    let (storeH, h) = device("h")
    let formen = try storeH.addPack(name: "Formen", images: [extrasPNG(11)], now: t0)!
    let picture = formen.stickers[0]
    try storeH.setSize(40, for: picture, inPack: formen.id)
    _ = try await StickerCloud.sync(drive: drive, store: storeH, defaults: h, now: t0.addingTimeInterval(2000))
    let oldJSON = try JSONSerialization.data(withJSONObject: ["name": "Formen", "created": t0.timeIntervalSince1970, "order": [picture]])
    let oldZip = StickerZipWriter.stored([("pack.json", oldJSON), (picture, extrasPNG(11))])!
    let formenFile = StickerCloud.load(h).list.first { $0.id == formen.id }?.file
    let hFolder = (await dump()).first { $0.name == StickerCloud.folderName && !$0.trashed }!.id
    let put = try await drive.putFile(name: "\(formen.id).zip", mimeType: "application/zip", data: oldZip, folderID: hFolder, knownID: formenFile)
    let oldHash = StickerStore.fingerprint(StickerPack(id: formen.id, name: "Formen", created: t0, stickers: [picture]))
    StickerCloud.adopt(list: [StickerCloudEntry(id: formen.id, name: "Formen", count: 1, hash: oldHash, file: put.id, updated: t0.addingTimeInterval(2100))],
                       deleted: [:], defaults: h)
    report = try await StickerCloud.sync(drive: drive, store: storeH, defaults: h, now: t0.addingTimeInterval(2200))
    check(report.downloaded == 1 && storeH.packs().first { $0.id == formen.id }?.sizes == [picture: 40], "an older zip: the widths here kept: \(report)")
    report = try await StickerCloud.sync(drive: drive, store: storeH, defaults: h, now: t0.addingTimeInterval(2300))
    check(report == StickerCloud.Report(), "… and not uploaded back (no back and forth with the older app): \(report)")
    for name in ["a", "b", "c", "d", "e", "f", "g", "h"] { UserDefaults.standard.removePersistentDomain(forName: "cloud-\(name)") }
}

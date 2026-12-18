import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

//  Stickers (StickerZip, StickerStore, StickerModel, StickerSVG, StickerAI): the ZIP reader against archives made
//  here, the packs on disk, size and place, layout.json, following structural edits, the SVG subset, the request to
//  Claude and reading an SVG out of a chat answer. Each phase is a function of its own, called from main.swift.

// MARK: Helpers

private func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
private func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)] }

private struct ZipEntry {
    var name: String
    /// What is stored (deflate stream for method 8).
    var stored: [UInt8]
    var method = 0
    var flags = 0
    var crc: UInt32
    var size: Int
    var cdSize: UInt32? = nil
}

private func stored(_ name: String, _ data: [UInt8]) -> ZipEntry {
    ZipEntry(name: name, stored: data, crc: StickerZip.crc32(data), size: data.count)
}

private func zip(_ entries: [ZipEntry], countOverride: Int? = nil, zip64Locator: Bool = false) -> Data {
    var out: [UInt8] = []
    var central: [UInt8] = []
    for entry in entries {
        let offset = out.count
        let name = Array(entry.name.utf8)
        out += le32(0x0403_4b50) + le16(20) + le16(entry.flags) + le16(entry.method) + le16(0) + le16(0)
        out += le32(entry.crc) + le32(UInt32(entry.stored.count)) + le32(UInt32(entry.size)) + le16(name.count) + le16(0)
        out += name + entry.stored
        central += le32(0x0201_4b50) + le16(20) + le16(20) + le16(entry.flags) + le16(entry.method) + le16(0) + le16(0)
        central += le32(entry.crc) + le32(UInt32(entry.stored.count)) + le32(entry.cdSize ?? UInt32(entry.size))
        central += le16(name.count) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(UInt32(offset)) + name
    }
    let cdOffset = out.count
    out += central
    if zip64Locator { out += le32(0x0706_4b50) + [UInt8](repeating: 0, count: 16) }
    let count = countOverride ?? entries.count
    out += le32(0x0605_4b50) + le16(0) + le16(0) + le16(count) + le16(count) + le32(UInt32(central.count)) + le32(UInt32(cdOffset)) + le16(0)
    return Data(out)
}

private func fakePNG(_ tag: UInt8, _ extra: Int = 16) -> Data {
    Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: tag, count: extra)
}

private func stickerPageSize(_ index: Int) -> CGSize { index == 1 ? CGSize(width: 842, height: 595) : ReaderLayoutMetrics.a4 }

private func sticker(_ id: String, x: Double = 0.5, y: Double, w: Double = 0.1, h: Double = 0.1) -> ReaderSticker {
    ReaderSticker(id: id, image: String(repeating: "a", count: 32) + ".png", x: x, y: y, width: w, height: h)
}

private func near(_ a: Double, _ b: Double, _ tolerance: Double = 1e-6) -> Bool { abs(a - b) <= tolerance }

// MARK: Phase "stickers"

func phaseStickers() async throws {
    checkZip()
    checkPacks()
    checkGeometry()
    checkLayoutFile()
    checkFollowing()
    checkSVG()
}

private func checkZip() {
    let hello = Array("hello hello hello sticker".utf8)
    // Raw deflate made by zlib: fixed codes, and dynamic codes.
    let fixed = [UInt8](Data(base64Encoded: "y0jNyclXyEAii0syk7NTiwA=")!)
    var x: Int64 = 1
    let alphabet = Array("aaaaaaabbbbccd efghij".utf8)
    var long: [UInt8] = []
    for _ in 0..<3000 {
        x = (x * 1_103_515_245 + 12345) % (1 << 31)
        long.append(alphabet[Int(x % 21)])
    }
    let dynamic = [UInt8](Data(base64Encoded: dynamicDeflate)!)
    check((dynamic[0] >> 1) & 3 == 2 && (fixed[0] >> 1) & 3 == 1, "zip: test streams use fixed and dynamic codes")
    check(StickerZip.crc32(long) == 831_556_536 && StickerZip.crc32(hello) == 3_032_416_141, "zip: CRC-32 as zlib's")
    // A deflate stream of stored blocks, made here.
    let blocks: [UInt8] = [0x00] + le16(5) + le16(~5 & 0xFFFF) + Array("12345".utf8) + [0x01] + le16(3) + le16(~3 & 0xFFFF) + Array("678".utf8)

    let archive = zip([
        stored("a/one.png", Array(fakePNG(1))),
        ZipEntry(name: "b/two.webp", stored: fixed, method: 8, crc: StickerZip.crc32(hello), size: hello.count),
        ZipEntry(name: "three.txt", stored: dynamic, method: 8, crc: StickerZip.crc32(long), size: long.count),
        ZipEntry(name: "blocks.bin", stored: blocks, method: 8, crc: StickerZip.crc32(Array("12345678".utf8)), size: 8),
        stored("folder/", []),
    ])
    do {
        let read = try StickerZip.Archive(data: archive)
        check(read.items.map(\.name) == ["a/one.png", "b/two.webp", "three.txt", "blocks.bin"], "zip: files in order, folders left out")
        check(try read.extract(read.items[0]) == fakePNG(1), "zip: a stored entry")
        check(try [UInt8](read.extract(read.items[1])) == hello, "zip: deflate with fixed codes")
        check(try [UInt8](read.extract(read.items[2])) == long, "zip: deflate with dynamic codes")
        check(try read.extract(read.items[3]) == Data("12345678".utf8), "zip: deflate of stored blocks")
        check(read.items[1].pathExtension == "webp" && read.items[0].components == ["a", "one.png"], "zip: extension and folder")
    } catch {
        check(false, "zip: a good archive reads (\(error))")
    }

    func skip(_ entry: ZipEntry) -> StickerZip.Skip? {
        guard let read = try? StickerZip.Archive(data: zip([entry])), let item = read.items.first else { return nil }
        do {
            _ = try read.extract(item)
            return nil
        } catch {
            return error as? StickerZip.Skip
        }
    }
    var badCRC = stored("x.png", hello)
    badCRC.crc ^= 1
    check(skip(badCRC) == .corrupt, "zip: a bad CRC is skipped")
    var encrypted = stored("x.png", hello)
    encrypted.flags = 1
    check(skip(encrypted) == .encrypted, "zip: an encrypted entry is skipped")
    var method = stored("x.png", hello)
    method.method = 12
    check(skip(method) == .method, "zip: another method (bzip2) is skipped")
    var big = stored("x.png", hello)
    big.size = StickerZip.maxEntryBytes + 1
    check(skip(big) == .tooLarge, "zip: an entry over 20 MB is skipped")
    var bomb = ZipEntry(name: "x.png", stored: dynamic, method: 8, crc: StickerZip.crc32(long), size: 100)
    check(skip(bomb) == .corrupt, "zip: deflate giving more than its size is cut off and skipped")
    bomb.stored = Array(dynamic.prefix(200))
    bomb.size = long.count
    check(skip(bomb) == .corrupt, "zip: cut-off deflate data is skipped")
    var garbage = stored("x.png", [0xFF, 0xFF, 0xFF, 0xFF])
    garbage.method = 8
    check(skip(garbage) == .corrupt, "zip: invalid deflate data is skipped")

    func failure(_ data: Data) -> StickerZip.Failure? {
        do {
            _ = try StickerZip.Archive(data: data)
            return nil
        } catch {
            return error as? StickerZip.Failure
        }
    }
    let good = zip([stored("a.png", hello)])
    check(failure(good.prefix(good.count - 10)) == .notZip, "zip: a truncated archive is rejected")
    check(failure(Data("PK no zip at all".utf8)) == .notZip && failure(Data()) == .notZip, "zip: no archive")
    // The local data cut off behind the directory: a directory that points beyond the data.
    var lying = stored("a.png", hello)
    lying.stored = Array(hello.prefix(5))
    check(skip(lying) == .corrupt, "zip: stored data shorter than its size is skipped")
    var zip64 = stored("a.png", hello)
    zip64.cdSize = 0xFFFF_FFFF
    check(failure(zip([zip64])) == .zip64 && failure(zip([stored("a.png", hello)], zip64Locator: true)) == .zip64, "zip: ZIP64 rejected")
    check(failure(zip((0...StickerZip.maxEntries).map { stored("\($0).png", [1]) })) == .tooManyEntries, "zip: more than 500 entries rejected")
    let huge = (0..<11).map { index -> ZipEntry in
        var entry = stored("\(index).png", hello)
        entry.size = StickerZip.maxEntryBytes
        return entry
    }
    check(failure(zip(huge)) == .tooLarge, "zip: more than 200 MB unpacked rejected")

    // Hostile names are names only: kept as text, never a path.
    let hostile = zip([stored("../../evil.png", Array(fakePNG(7))), stored("/etc/passwd.png", Array(fakePNG(8))),
                       stored("..\\..\\win.png", Array(fakePNG(9)))])
    if let read = try? StickerZip.Archive(data: hostile) {
        check(read.items.map(\.components) == [["evil.png"], ["etc", "passwd.png"], ["win.png"]], "zip: .. and / never reach a path")
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("stickers-\(UUID().uuidString)")
        let store = StickerStore(directory: base.appendingPathComponent("library"))
        let images = read.items.compactMap { try? read.extract($0) }
        let pack = try? store.addPack(name: "../../böse\n\u{7}", images: images)
        let inside = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
        let files = pack.map { (try? FileManager.default.contentsOfDirectory(atPath: store.folder($0.id).path)) ?? [] } ?? []
        check(inside == ["library"] && files.count == 4 && files.allSatisfy { $0 == "pack.json" || ReaderStickerFiles.isValidName($0) },
              "zip: stored under names of its own, nothing outside the library")
        check(pack?.name == "../../böse" && pack?.stickers.count == 3, "zip: the pack name cleaned, a name only")
        try? FileManager.default.removeItem(at: base)
    } else {
        check(false, "zip: hostile names read")
    }
}

private func checkPacks() {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("packs-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    let store = StickerStore(directory: base)
    check(store.packs().isEmpty, "packs: none at first")
    let pack = try? store.addPack(name: "Tiere", images: [fakePNG(1), fakePNG(2), fakePNG(1), Data("no png".utf8), fakePNG(3)],
                                  now: Date(timeIntervalSince1970: 100))
    check(pack?.stickers == [fakePNG(1), fakePNG(2), fakePNG(3)].map(ReaderStickerFiles.name(for:)) && pack?.name == "Tiere",
          "packs: PNGs in order, each once, others left out")
    check((try? store.addPack(name: "Leer", images: [Data("x".utf8)])) == nil, "packs: no pack without a picture")
    _ = try? store.add(fakePNG(4), toPack: StickerStore.ownPack, name: "Eigene", now: Date(timeIntervalSince1970: 200))
    _ = try? store.add(fakePNG(4), toPack: StickerStore.ownPack, name: "Eigene")
    _ = try? store.add(fakePNG(5), toPack: StickerStore.ownPack, name: "Eigene")
    var packs = store.packs()
    check(packs.map(\.name) == ["Tiere", "Eigene"] && packs[1].stickers.count == 2, "packs: own pictures once each, packs by age")
    guard let id = pack?.id else { return }
    // A broken index: the pack stays, named plainly, its pictures in name order.
    try? Data("{ broken".utf8).write(to: store.folder(id).appendingPathComponent("pack.json"))
    packs = store.packs()
    check(packs.count == 2 && packs.contains { $0.id == id && $0.name == "Paket" && $0.stickers == $0.stickers.sorted() && $0.stickers.count == 3 },
          "packs: a broken pack.json loses only name and order")
    // The order names a file that is gone; a file not in the order.
    let order = [ReaderStickerFiles.name(for: fakePNG(3)), String(repeating: "f", count: 32) + ".png", ReaderStickerFiles.name(for: fakePNG(1))]
    try? JSONSerialization.data(withJSONObject: ["name": "Tiere", "created": 100, "order": order])
        .write(to: store.folder(id).appendingPathComponent("pack.json"))
    packs = store.packs()
    check(packs.first { $0.id == id }?.stickers == [fakePNG(3), fakePNG(1), fakePNG(2)].map(ReaderStickerFiles.name(for:)),
          "packs: missing files dropped from the order, new ones at its end")
    try? FileManager.default.createDirectory(at: base.appendingPathComponent("not valid", isDirectory: true), withIntermediateDirectories: true)
    try? Data().write(to: base.appendingPathComponent("loose.png"))
    check(store.packs().count == 2, "packs: folders with other names and loose files are no packs")
    try? store.rename(id, to: "  Neue\nTiere  ")
    check(store.packs().first { $0.id == id }?.name == "Neue Tiere", "packs: renamed, cleaned")
    store.deleteSticker(ReaderStickerFiles.name(for: fakePNG(4)), inPack: StickerStore.ownPack)
    store.deleteSticker(ReaderStickerFiles.name(for: fakePNG(5)), inPack: StickerStore.ownPack)
    check(store.packs().map(\.id) == [id], "packs: a pack goes with its last picture")
    store.deletePack("..")
    check(store.packs().map(\.id) == [id], "packs: an invalid id deletes nothing")
    check(StickerRecent.noting("a/b", in: ["c/d", "a/b"]) == ["a/b", "c/d"]
          && StickerRecent.noting("x", in: (0..<30).map(String.init)).count == StickerRecent.limit, "recent: in front, once, bounded")
}

private func checkGeometry() {
    let formats = [CGSize(width: 595.28, height: 841.89), CGSize(width: 841.89, height: 595.28), CGSize(width: 419.53, height: 595.28),
                   CGSize(width: 1024, height: 576), CGSize(width: 612, height: 792)]
    let images = [CGSize(width: 512, height: 512), CGSize(width: 1000, height: 500), CGSize(width: 300, height: 900)]
    var areaOK = true, aspectOK = true
    for format in formats {
        for image in images {
            let size = ReaderStickerGeometry.defaultSize(share: 0.03, imageSize: image, format: format)
            let area = size.width * format.width * size.height * format.width
            if !near(area, 0.03 * format.width * format.height, 1e-6 * format.width * format.height) { areaOK = false }
            if !near(size.width / size.height, image.width / image.height, 1e-9) { aspectOK = false }
        }
    }
    check(areaOK, "geometry: a new sticker covers the share of the sheet's area on every format")
    check(aspectOK, "geometry: the picture's aspect kept")
    let a4 = formats[0]
    let big = ReaderStickerGeometry.defaultSize(share: 5, imageSize: CGSize(width: 1, height: 1), format: a4)
    check(near(big.width * a4.width * big.height * a4.width, 0.25 * a4.width * a4.height, 1e-3), "geometry: the share clamped to 25 %")
    let thin = ReaderStickerGeometry.defaultSize(share: 0.25, imageSize: CGSize(width: 100_000, height: 1), format: a4)
    check(thin.width <= 0.95 + 1e-9 && near(thin.width / thin.height, 20, 1e-6), "geometry: extreme aspect clamped, never wider than the sheet")
    check(ReaderStickerGeometry.clampShare(0) == 0.005 && ReaderStickerGeometry.clampShare(1.0) == 0.25
          && ReaderStickerGeometry.clampShare("x") == 0.03 && ReaderStickerGeometry.clampShare(Double.nan) == 0.03
          && ReaderStickerGeometry.clampShare(nil) == 0.03 && ReaderStickerGeometry.clampShare("0.1") == 0.1, "geometry: the share read leniently")
    let clamped = ReaderStickerGeometry.clamped(sticker("s", x: 4, y: -2, w: 50, h: 25), sheetHeight: 1.4)
    check(clamped.x == 1 && clamped.y == 0 && clamped.width == ReaderStickerGeometry.maxSide && near(clamped.width / clamped.height, 2),
          "geometry: centre on the sheet, size in range, aspect kept")
    let tiny = ReaderStickerGeometry.clamped(sticker("s", y: 9, w: 0.0001, h: 0.0002), sheetHeight: 1.4)
    check(tiny.y == 1.4 && tiny.width == ReaderStickerGeometry.minSide && near(tiny.height, 2 * ReaderStickerGeometry.minSide), "geometry: tiny grows to the least")
    let rect = sticker("s", x: 0.5, y: 0.2).rect(in: CGRect(x: 0, y: 100, width: 1000, height: 1414))
    check(near(rect.minX, 450, 1e-9) && near(rect.minY, 250, 1e-9) && near(rect.width, 100, 1e-9) && near(rect.height, 100, 1e-9),
          "geometry: relative ↔ layout rect")
}

private func checkLayoutFile() {
    var layout = ReaderLayout.original(pageCount: 2, pageSize: stickerPageSize)
    check(!layout.isModified(pageCount: 2, pageSize: stickerPageSize), "layout: untouched")
    layout.sheets[0].stickers = [sticker("one", y: 0.3), sticker("two", x: 0.2, y: 0.9, w: 0.3, h: 0.15)]
    check(layout.isModified(pageCount: 2, pageSize: stickerPageSize), "layout: a sticker counts as a change (exported, synced)")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let file = ReaderLayoutFile(layout: layout, inkDigest: "d", strokeCount: 0, modified: true)
    if let data = try? encoder.encode(file), let back = try? JSONDecoder().decode(ReaderLayoutFile.self, from: data) {
        check(back.layout == layout, "layout.json: stickers round trip")
        let text = String(decoding: data, as: UTF8.self)
        check(text.components(separatedBy: "\"stickers\"").count == 2, "layout.json: only a sheet with stickers names them")
    } else {
        check(false, "layout.json: written and read")
    }
    // An older file: no stickers, written again without the key.
    let old = #"{"version":2,"sheets":[{"id":"a","page":0,"segments":[{"top":0,"bottom":841.89}]}],"inkDigest":"x","strokeCount":0,"modified":false}"#
    if let file = try? JSONDecoder().decode(ReaderLayoutFile.self, from: Data(old.utf8)) {
        check(file.layout.sheets[0].stickers.isEmpty, "layout.json: an older file reads without stickers")
        let again = String(decoding: (try? encoder.encode(ReaderLayoutFile(layout: file.layout, inkDigest: "x", strokeCount: 0, modified: false))) ?? Data(), as: UTF8.self)
        check(!again.contains("stickers"), "layout.json: a file without stickers stays as it was")
    } else {
        check(false, "layout.json: an older file reads")
    }
    // Hostile values: never unreadable, clamped, the impossible dropped.
    let name = String(repeating: "b", count: 32) + ".png"
    let many = (0..<300).map { #"{"id":"m\#($0)","image":"\#(name)","x":0.5,"y":0.5,"w":0.1,"h":0.1}"# }.joined(separator: ",")
    let hostile = #"""
    {"version":2,"sheets":[
     {"id":"a","page":0,"segments":[{"top":0,"bottom":841.89}],"stickers":"nonsense"},
     {"id":"b","width":595,"height":842,"stickers":[
       {"id":"ok","image":"\#(name)","x":5,"y":-3,"w":1e300,"h":1e300},
       {"id":"path","image":"../../etc/passwd","x":0.5,"y":0.5,"w":0.1,"h":0.1},
       {"id":"neg","image":"\#(name)","x":0.5,"y":0.5,"w":-1,"h":0.1},
       {"id":"str","image":"\#(name)","x":"a","y":0.5,"w":0.1,"h":0.1},
       12, null, [1],
       {"image":"\#(name)","x":0.5,"y":2e9,"w":0.1,"h":0.1}]},
     {"id":"c","width":595,"height":842,"stickers":[\#(many)]}
    ],"inkDigest":"x","strokeCount":0,"modified":true}
    """#
    if let file = try? JSONDecoder().decode(ReaderLayoutFile.self, from: Data(hostile.utf8)) {
        let sheets = file.layout.sheets
        check(sheets.count == 3 && sheets[0].stickers.isEmpty, "layout.json: stickers that are no list are none")
        let b = sheets[1].stickers
        check(b.count == 2 && b[0].id == "ok" && b[0].x == 1 && b[0].y == 0 && b[0].width == ReaderStickerGeometry.maxSide
              && b[1].y == ReaderStickerGeometry.maxY && !b[1].id.isEmpty, "layout.json: hostile numbers clamped, bad entries dropped")
        check(sheets[2].stickers.count == ReaderStickerGeometry.maxPerSheet, "layout.json: at most 200 stickers a sheet")
        let clean = file.layout.sanitized(pageCount: 1, pageSize: stickerPageSize)
        check(clean.sheets[1].stickers.count == 2 && clean.sheets[1].stickers[1].y <= 842.0 / 595.0 + 1e-9,
              "layout: sanitized keeps stickers, on their sheet")
    } else {
        check(false, "layout.json: a hostile file still reads")
    }
    check(ReaderStickerFiles.isValidName(ReaderStickerFiles.name(for: Data("x".utf8)))
          && !ReaderStickerFiles.isValidName("../" + String(repeating: "a", count: 29) + ".png")
          && !ReaderStickerFiles.isValidName(String(repeating: "A", count: 32) + ".png"), "files: content names only")

    // The pictures of a document travel in the copy with notes: only those named, only PNGs, only valid names.
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("doc-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    let named = (try? ReaderStickerFiles.store(fakePNG(1), in: base)) ?? ""
    _ = try? ReaderStickerFiles.store(fakePNG(2), in: base)
    var withPicture = ReaderLayout.original(pageCount: 1, pageSize: stickerPageSize)
    withPicture.sheets[0].stickers = [ReaderSticker(id: "p", image: named, x: 0.5, y: 0.5, width: 0.1, height: 0.1)]
    let layoutData = (try? encoder.encode(ReaderLayoutFile(layout: withPicture, inkDigest: "x", strokeCount: 0, modified: true))) ?? Data()
    let payload = ReaderStickerFiles.payload(layout: layoutData, directory: base)
    check(payload?.keys.sorted() == [named] && payload?[named] == fakePNG(1), "payload: the named pictures, nothing else")
    let other = base.appendingPathComponent("other")
    let written = ReaderStickerFiles.restore([named: fakePNG(1), "../x.png": fakePNG(3), String(repeating: "c", count: 32) + ".png": Data("no".utf8)],
                                             into: other)
    let restored = (try? FileManager.default.contentsOfDirectory(atPath: ReaderStickerFiles.folder(in: other).path)) ?? []
    check(written == 1 && restored == [named], "payload: restored only valid PNGs under valid names")
}

private func checkFollowing() {
    let stickers = [sticker("top", y: 0.1), sticker("mid", y: 0.6), sticker("low", y: 1.2)]
    let shifted = ReaderStickerMoves.shifted(stickers, threshold: 500, delta: 100)
    check(shifted.map(\.y).enumerated().allSatisfy { near($0.element, [0.1, 0.7, 1.3][$0.offset]) }, "follow: room inserted moves what lies below")
    let shrunk = ReaderStickerMoves.shifted(stickers, threshold: 500, delta: -800)
    check(shrunk[1].y == 0 && near(shrunk[2].y, 0.4), "follow: room taken away, never above the sheet")
    let parts = ReaderStickerMoves.split(stickers, at: 600)
    check(parts.upper.map(\.id) == ["top"] && parts.lower.map(\.id) == ["mid", "low"] && near(parts.lower[0].y, 0) && near(parts.lower[1].y, 0.6),
          "follow: divided — the part its centre lies in, as far higher up")
    let joined = ReaderStickerMoves.joined(parts.upper, parts.lower, upperHeight: 600)
    check(joined.map(\.id) == stickers.map(\.id) && zip(joined, stickers).allSatisfy { near($0.y, $1.y) }, "follow: joined again — as before")
    // Reordering moves sheets whole: stickers stay on theirs.
    var layout = ReaderLayout.original(pageCount: 3, pageSize: { _ in ReaderLayoutMetrics.a4 })
    layout.sheets[0].stickers = [sticker("first", y: 0.2)]
    layout.sheets[2].stickers = [sticker("third", y: 0.5)]
    let geometry = ReaderGeometry(layout: layout, pageSize: { _ in ReaderLayoutMetrics.a4 })
    if let plan = ReaderReorder.plan(layout: layout, geometry: geometry, moving: [layout.sheets[0].id], to: .end) {
        check(plan.layout.sheets.last?.stickers.map(\.id) == ["first"] && plan.layout.sheets[1].stickers.map(\.id) == ["third"],
              "follow: reordered with their sheets")
    } else {
        check(false, "follow: reorder planned")
    }
    // A deleted sheet takes its stickers along.
    var deleted = layout
    deleted.sheets.remove(at: 0)
    check(deleted.sheets.flatMap(\.stickers).map(\.id) == ["third"], "follow: gone with a deleted sheet")
}

private func checkSVG() {
    func segments(_ d: String) -> [SVGSegment] { StickerSVG.pathSegments(d) }
    func p(_ x: Double, _ y: Double) -> SVGPoint { SVGPoint(x: x, y: y) }
    check(segments("M10 10 L20 20 H30 V40 Z") == [.move(p(10, 10)), .line(p(20, 20)), .line(p(30, 20)), .line(p(30, 40)), .close],
          "svg: M L H V Z absolute")
    check(segments("m10 10 l10 10 h10 v20 z m5 5") == [.move(p(10, 10)), .line(p(20, 20)), .line(p(30, 20)), .line(p(30, 40)), .close,
                                                       .move(p(15, 15))], "svg: relative, and after Z from the subpath's start")
    check(segments("M0 0 10 0 10 10") == [.move(p(0, 0)), .line(p(10, 0)), .line(p(10, 10))], "svg: pairs after M are lines")
    check(segments("M0,0C1,2,3,4,5,6S9,10,11,12") == [.move(p(0, 0)), .cubic(p(1, 2), p(3, 4), p(5, 6)), .cubic(p(7, 8), p(9, 10), p(11, 12))],
          "svg: C and S (reflected control)")
    check(segments("M0 0Q5 5 10 0T20 0") == [.move(p(0, 0)), .quad(p(5, 5), p(10, 0)), .quad(p(15, -5), p(20, 0))], "svg: Q and T")
    check(segments("M0 0c1 1 2 2 3 3s1 1 2 2q1 1 2 2t1 1") == [.move(p(0, 0)), .cubic(p(1, 1), p(2, 2), p(3, 3)), .cubic(p(4, 4), p(4, 4), p(5, 5)),
                                                         .quad(p(6, 6), p(7, 7)), .quad(p(8, 8), p(8, 8))], "svg: c s q t relative")
    check(segments("M1.5.5-1-2e1") == [.move(p(1.5, 0.5)), .line(p(-1, -20))], "svg: packed numbers")
    let arc = segments("M0 0 A10 10 0 0 1 20 0")
    if arc.count >= 2, case let .cubic(_, _, end) = arc.last! {
        check(end == p(20, 0) && arc.count == 3, "svg: an arc ends exactly at its end point")
    } else {
        check(false, "svg: an arc becomes curves")
    }
    let packed = segments("M0 0a10 10 0 1020 0")
    if case let .cubic(_, _, end)? = packed.last { check(end == p(20, 0), "svg: arc flags without separators") } else { check(false, "svg: packed arc flags") }
    check(segments("M0 0 A0 5 0 0 1 10 10") == [.move(p(0, 0)), .line(p(10, 10))], "svg: an arc of radius 0 is a line")
    // Quarter circle: the curve's middle lies on the circle.
    if case let .cubic(a, b, c)? = segments("M10 0 A10 10 0 0 1 0 10").last {
        let t = 0.5
        let mx = pow(1 - t, 3) * 10 + 3 * pow(1 - t, 2) * t * a.x + 3 * (1 - t) * t * t * b.x + t * t * t * c.x
        let my = pow(1 - t, 3) * 0 + 3 * pow(1 - t, 2) * t * a.y + 3 * (1 - t) * t * t * b.y + t * t * t * c.y
        check(near((mx * mx + my * my).squareRoot(), 10, 0.01), "svg: arc geometry (quarter circle)")
    }
    check(segments("M0 0 L5 5 X 9 9 L1 1") == [.move(p(0, 0)), .line(p(5, 5))], "svg: an unknown command ends the path")
    check(segments("M1e400 -1e400") == [.move(p(StickerSVG.maxNumber, -StickerSVG.maxNumber))], "svg: huge numbers clamped")

    // Transforms.
    let t = StickerSVG.parseTransform("translate(10 20) scale(2) rotate(90)")
    check(near(t.apply(p(1, 0)).x, 10) && near(t.apply(p(1, 0)).y, 22), "svg: translate, scale, rotate in order")
    check(StickerSVG.parseTransform("matrix(1 2 3 4 5 6)") == SVGTransform(a: 1, b: 2, c: 3, d: 4, e: 5, f: 6), "svg: matrix")
    let around = StickerSVG.parseTransform("rotate(180 5 5)")
    check(near(around.apply(p(0, 0)).x, 10) && near(around.apply(p(0, 0)).y, 10), "svg: rotate about a centre")
    check(StickerSVG.parseTransform("bogus(1) translate(") == .identity, "svg: unknown transforms ignored")

    // Colours.
    check(StickerSVG.color("#f00") == SVGColor(red: 1, green: 0, blue: 0) && StickerSVG.color("RED") == SVGColor(red: 1, green: 0, blue: 0),
          "svg: #rgb and names")
    check(StickerSVG.color("#ff000080").map { near($0.alpha, 128.0 / 255) } == true && StickerSVG.color("rgb(0, 51, 255)").map { near($0.green, 0.2) && $0.blue == 1 } == true,
          "svg: #rrggbbaa and rgb()")
    check(StickerSVG.color("rgb(100%,0%,0%)") == SVGColor(red: 1, green: 0, blue: 0) && StickerSVG.color("rgba(0,0,0,0.5)")?.alpha == 0.5, "svg: percent and rgba")
    check(StickerSVG.color("none") == nil && StickerSVG.color("#ggg") == nil && StickerSVG.color("chartreusish") == nil, "svg: none and unknown")
    check(StickerSVG.paint("url(#g)", current: nil) == nil && StickerSVG.paint("url(#g) blue", current: nil) == SVGColor(red: 0, green: 0, blue: 1),
          "svg: gradients drawn only by their fallback colour")

    // Documents.
    let doc = """
    <?xml version="1.0"?><!-- a comment with <svg> inside -->
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512">
      <defs><linearGradient id="g"><stop offset="0" stop-color="red"/></linearGradient></defs>
      <style>.a { fill: red }</style>
      <g fill="#00f" stroke="black" stroke-width="4" transform="translate(10,0)" opacity="0.5">
        <rect x="0" y="0" width="10" height="10" style="fill: #0f0; stroke: none"/>
        <circle cx="50" cy="50" r="20"/>
        <g transform="scale(2)"><line x1="0" y1="0" x2="5" y2="5"/></g>
        <text x="0" y="0">Hallo</text>
        <polygon points="0,0 10,0 5,8"/>
        <path d="M0 0 L5 5" fill="none" display="none"/>
      </g>
      <ellipse cx="1" cy="1" rx="1" ry="2" fill="url(#g)" stroke="red"/>
    </svg>
    """
    if let picture = StickerSVG.parse(doc) {
        check(picture.viewBox == SVGBox(x: 0, y: 0, width: 512, height: 512), "svg: viewBox")
        check(picture.shapes.count == 5, "svg: rect, circle, line, polygon, ellipse; text, defs, style and hidden skipped")
        let rect = picture.shapes[0]
        check(rect.fill.map { $0.green == 1 && near($0.alpha, 0.5) } == true && rect.stroke == nil, "svg: style= wins, group opacity applies")
        check(rect.segments.first == .move(p(10, 0)), "svg: the group's transform applied")
        let circle = picture.shapes[1]
        check(circle.fill.map { $0.blue == 1 } == true && circle.stroke != nil && circle.strokeWidth == 4, "svg: inherited fill and stroke")
        let line = picture.shapes[2]
        check(line.fill == nil && line.strokeWidth == 8 && line.segments.last == .line(p(20, 10)), "svg: a line has no fill; stroke width scales")
        check(picture.shapes[4].fill == nil && picture.shapes[4].stroke == SVGColor(red: 1, green: 0, blue: 0), "svg: a gradient fill is not drawn")
    } else {
        check(false, "svg: a document reads")
    }
    check(StickerSVG.parse("<svg width=\"20px\" height=\"10\"><rect width=\"5\" height=\"5\"/>")?.viewBox == SVGBox(x: 0, y: 0, width: 20, height: 10),
          "svg: width/height without viewBox, unclosed svg")
    check(StickerSVG.parse("<svg><circle cx=\"50\" cy=\"20\" r=\"10\"/></svg>")?.viewBox == SVGBox(x: 40, y: 10, width: 20, height: 20),
          "svg: no size at all — the drawing's bounds")
    check(StickerSVG.parse("") == nil && StickerSVG.parse("<html><rect width=\"5\" height=\"5\"/></html>") == nil
          && StickerSVG.parse("<svg viewBox=\"0 0 10 10\"><text> </text><defs><text>x</text></defs></svg>") == nil, "svg: nothing to draw is nil")
    check(StickerSVG.parse("<svg viewBox=\"0 0 10 10\"><path d=\"M0 0 L10 10\" stroke=\"red\"") == nil
          && StickerSVG.parse("<svg viewBox=\"0 0 10 10\"><rect width=\"5\" height=\"5\"/><path d=\"M0 0 L10 10\" stroke=\"red") != nil,
          "svg: a tag cut off is dropped, what came before kept")
    let deep = "<svg viewBox=\"0 0 10 10\">" + String(repeating: "<g>", count: 20_000) + "<rect width=\"5\" height=\"5\"/>" + String(repeating: "</g>", count: 20_000) + "</svg>"
    check(StickerSVG.parse(deep) == nil, "svg: nesting beyond the limit is skipped, no crash")
    let wide = "<svg viewBox=\"0 0 10 10\">" + String(repeating: "<rect width=\"5\" height=\"5\"/>", count: 8000) + "</svg>"
    check((StickerSVG.parse(wide)?.shapes.count ?? 0) < StickerSVG.maxElements, "svg: elements bounded")
    let script = "<svg viewBox=\"0 0 10 10\"><script>alert('<rect width=\"5\" height=\"5\"/>')</script><rect width=\"1\" height=\"1\" onclick=\"x\"/></svg>"
    check(StickerSVG.parse(script)?.shapes.count == 1, "svg: script skipped with what is inside")
    check(StickerSVG.parse("<svg viewBox=\"0 0 10 10\"><rect width=\"1e999\" height=\"5\" transform=\"scale(1e300)\"/></svg>")?.shapes.first?.segments
        .allSatisfy { if case let .line(q) = $0 { return q.x.isFinite } else { return true } } == true, "svg: hostile sizes stay finite")
    stickerHitAndReport()
}

// Which sticker a touch is on, and what an import says.
private func stickerHitAndReport() {
    typealias H = ReaderStickerHit
    func sticker(_ id: String, x: Double, y: Double, side: Double) -> ReaderSticker {
        ReaderSticker(id: id, image: "a", x: x, y: y, width: side, height: side)
    }
    // Two sheets 1000 wide, a gap of 20; the second divided into two parts (sheets of their own).
    let first = H.Sheet(frame: CGRect(x: 0, y: 0, width: 1000, height: 1414),
                        stickers: [sticker("low", x: 0.5, y: 0.5, side: 0.2), sticker("top", x: 0.55, y: 0.55, side: 0.2)])
    let upper = H.Sheet(frame: CGRect(x: 0, y: 1434, width: 1000, height: 600), stickers: [sticker("u", x: 0.2, y: 0.3, side: 0.1)])
    let lower = H.Sheet(frame: CGRect(x: 0, y: 2054, width: 1000, height: 814),
                        stickers: [sticker("tiny", x: 0.8, y: 0.1, side: 0.01)])
    let sheets = [first, upper, lower]
    func hit(_ p: CGPoint, zoom: CGFloat = 1) -> String? {
        H.sticker(at: p, sheets: sheets, zoom: zoom).map { sheets[$0.sheet].stickers[$0.sticker].id }
    }
    check(hit(CGPoint(x: 560, y: 560)) == "top" && hit(CGPoint(x: 420, y: 420)) == "low", "hit: overlapping — the topmost where both lie")
    check(hit(CGPoint(x: 200, y: 1434 + 300)) == "u", "hit: a sticker on the upper part of a divided sheet")
    check(hit(CGPoint(x: 800, y: 2054 + 100)) == "tiny", "hit: a sticker on the lower part")
    check(hit(CGPoint(x: 800 + 15, y: 2054 + 100)) == "tiny", "hit: a tiny sticker is hit beside it (44 pt target)")
    check(hit(CGPoint(x: 800 + 15, y: 2054 + 100), zoom: 4) == nil, "hit: zoomed in, the target is no larger on screen")
    check(hit(CGPoint(x: 900, y: 900)) == nil && hit(CGPoint(x: 500, y: 1424)) == nil, "hit: beside every sticker, in the gap: none")
    check(hit(CGPoint(x: 250 + 11, y: 1434 + 300)) == "u" && hit(CGPoint(x: 250 + 13, y: 1434 + 300)) == nil, "hit: 12 pt margin at zoom 1")
    check(hit(CGPoint(x: 250 + 5, y: 1434 + 300), zoom: 2) == "u" && hit(CGPoint(x: 250 + 7, y: 1434 + 300), zoom: 2) == nil,
          "hit: the margin is screen points (6 layout units at zoom 2)")
    // Margin of both: the nearer wins.
    let pair = [H.Sheet(frame: CGRect(x: 0, y: 0, width: 1000, height: 1000),
                        stickers: [sticker("left", x: 0.1, y: 0.1, side: 0.1), sticker("right", x: 0.2155, y: 0.1, side: 0.1)])]
    let between = H.sticker(at: CGPoint(x: 152, y: 100), sheets: pair, zoom: 1).map { pair[0].stickers[$0.sticker].id }
    check(between == "left", "hit: between two, the nearer one")
    // Screen and layout, zoomed and scrolled (the "frei bewegen" offset is negative x).
    let offset = CGPoint(x: -120, y: 2300)
    for zoom in [0.5, 1, 2.5] as [CGFloat] {
        let layoutPoint = CGPoint(x: 815, y: 2154)
        let screen = CGPoint(x: layoutPoint.x * zoom - offset.x, y: layoutPoint.y * zoom - offset.y)
        let back = H.layoutPoint(screen, zoom: zoom, offset: offset)
        check(abs(back.x - layoutPoint.x) < 0.001 && abs(back.y - layoutPoint.y) < 0.001, "hit: screen to layout and back at zoom \(zoom)")
        let rect = H.screenRect(CGRect(x: 790, y: 2149, width: 10, height: 10), zoom: zoom, offset: offset)
        check(abs(rect.minX - (790 * zoom + 120)) < 0.001 && abs(rect.width - 10 * zoom) < 0.001, "hit: rect on screen at zoom \(zoom)")
    }
    check(H.layoutPoint(CGPoint(x: 10, y: 10), zoom: 0, offset: .zero) == CGPoint(x: 10, y: 10), "hit: a zero zoom does not divide by zero")

    // What an import says.
    typealias R = StickerImportReport
    let one = R.message([R.File(name: "Katzen.zip", packs: [R.Pack(id: "p1", name: "Katzen", count: 24)])])
    check(one.text == "Stickerpaket „Katzen“ importiert: 24 Sticker" && one.detail == nil && !one.failed && one.pack == "p1", "report: one pack")
    let many = R.message([R.File(name: "a.zip", packs: [R.Pack(id: "a", name: "A", count: 20), R.Pack(id: "b", name: "B", count: 21)]),
                          R.File(name: "c.zip", packs: [R.Pack(id: "c", name: "C", count: 20)])])
    check(many.text == "3 Pakete, 61 Sticker importiert" && many.pack == "a", "report: several packs")
    let skipped = R.message([R.File(name: "x.zip", packs: [R.Pack(id: "x", name: "X", count: 3)], skipped: [.tooLarge: 1, .encrypted: 2])])
    check(skipped.detail == "3 übersprungen (2 verschlüsselt, 1 zu groß)" && !skipped.failed, "report: skipped, with reasons")
    let own = R.message([R.File(name: "a.png", packs: [R.Pack(id: "own", name: "Eigene", count: 1)]),
                         R.File(name: "b.png", packs: [R.Pack(id: "own", name: "Eigene", count: 1)])])
    check(own.text == "Stickerpaket „Eigene“ importiert: 2 Sticker", "report: single pictures counted in one pack")
    let zip64 = R.message([R.File(name: "big.zip", failure: .zip64)])
    check(zip64.failed && zip64.text == "„big.zip“ nicht importiert: ZIP64 wird nicht unterstützt" && zip64.detail == nil && zip64.pack == nil,
          "report: a failure, with its reason")
    let empty = R.message([R.File(name: "leer.zip", failure: .noPictures)])
    check(empty.text.hasSuffix("Keine Bilder im Archiv gefunden"), "report: no pictures")
    let locked = R.message([R.File(name: "zu.zip", skipped: [.encrypted: 4], failure: .encrypted)])
    check(locked.text.hasSuffix("Archiv ist verschlüsselt") && locked.detail == "4 übersprungen (4 verschlüsselt)", "report: encrypted, with the count")
    let mixed = R.message([R.File(name: "ok.zip", packs: [R.Pack(id: "o", name: "OK", count: 5)]), R.File(name: "huge.zip", failure: .tooLarge)])
    check(!mixed.failed && mixed.detail == "„huge.zip“: Datei zu groß (höchstens 200 MB)", "report: a failure beside a success")
    let two = R.message([R.File(name: "a.zip", failure: .notZip), R.File(name: "b.zip", failure: .tooManyEntries)])
    check(two.failed && two.text == "Keine Sticker importiert" && two.detail?.contains("„a.zip“: Kein lesbares ZIP-Archiv") == true, "report: two failures")
    check(R.Failure.allCases.allSatisfy { !R.reason($0).isEmpty }, "report: every failure has a reason")
}

// MARK: Phase "sticker-ai"

func phaseStickerAI() async throws {
    let choice = ClaudeUse.sticker.defaults
    check(choice == ClaudeChoice(model: "claude-haiku-5-5", effort: "low") && ClaudeUse.sticker.modelKey == "stickerModel"
          && ClaudeUse.sticker.effortKey == "stickerEffort", "own model and strength, Haiku 5.5 at low by default")
    let wish = "Eine lachende Sonne mit Sonnenbrille"
    let body = StickerAI.body(wish: wish, model: choice.model, effort: choice.effort, fallbacks: false)
    check(Set(body.keys) == ["model", "max_tokens", "stream", "thinking", "system", "output_config", "messages"], "body: only the known fields")
    let messages = body["messages"] as? [[String: Any]] ?? []
    let content = messages.first?["content"] as? [[String: Any]] ?? []
    check(messages.count == 1 && content.count == 1 && content[0]["type"] as? String == "text" && content[0]["text"] as? String == "Wunsch:\n" + wish,
          "body: one user text, the wish alone")
    let output = body["output_config"] as? [String: Any] ?? [:]
    check(Set(output.keys) == ["effort"] && output["effort"] as? String == "low", "body: the strength, no answer format")
    check((body["thinking"] as? [String: Any])?["type"] as? String == "disabled", "body: Haiku without thinking (cheapest)")
    let sonnet = StickerAI.body(wish: wish, model: "claude-sonnet-5-5", effort: "low", fallbacks: true)
    check((sonnet["thinking"] as? [String: Any])?["type"] as? String == "adaptive" && sonnet["fallbacks"] as? String == "default",
          "body: other models think; fallback when asked")
    let system = body["system"] as? String ?? ""
    check(system.hasPrefix(StickerAI.formatDescription) && system.contains("viewBox=\"0 0 512 512\"") && system.contains("Verläufe")
          && system.contains("ausschließlich mit dem SVG-Code"), "body: the subset, 512 viewBox, SVG only")
    check(StickerAI.userText(wish: String(repeating: "a", count: 5000)).count == "Wunsch:\n".count + StickerAI.maxWish, "the wish is cut")
    check(StickerAI.chatPrompt(wish: wish).contains(wish) && StickerAI.chatPrompt(wish: wish).hasPrefix(StickerAI.formatDescription), "the copied prompt")
    check(ClaudeUse.sticker.maxTokens("low") == 16_000 && ClaudeUse.sticker.maxTokens("max") == 128_000, "max_tokens by strength")
    do {
        _ = try await StickerAI.generate(wish: "  ", apiKey: "k", choice: choice, endpoint: URL(string: "http://127.0.0.1:9")!)
        check(false, "no wish: nothing sent")
    } catch let failure as StickerAI.Failure {
        check(failure == .emptyWish, "no wish: nothing sent")
    }
    do {
        _ = try await StickerAI.generate(wish: wish, apiKey: nil, choice: choice, endpoint: URL(string: "http://127.0.0.1:9")!)
    } catch let failure as StickerAI.Failure {
        check(failure == .noKey && failure.errorDescription?.contains("Prompt kopieren") == true, "no key: the way without the API is named")
    }

    // An SVG out of chat answers.
    let svg = "<svg viewBox=\"0 0 512 512\"><circle cx=\"256\" cy=\"256\" r=\"200\" fill=\"gold\"/></svg>"
    check(StickerSVG.extract(from: "Hier ist dein Sticker:\n```svg\n\(svg)\n```\nViel Spaß!") == svg, "extract: from prose and a code fence")
    check(StickerSVG.extract(from: "<SVG viewBox=\"0 0 1 1\"></SVG>") != nil, "extract: any case")
    check(StickerSVG.extract(from: "Kein Bild hier.") == nil && StickerSVG.extract(from: "<svgx></svg>") == nil
          && StickerSVG.extract(from: "</svg> <svg>") == nil, "extract: nothing that is no svg")
    check(StickerSVG.extract(from: svg).flatMap(StickerSVG.parse)?.shapes.count == 1, "extract: and read")

    // The settings travel with the configuration file.
    let values = ConfigLogic.values(from: ["settings": ["sticker_size": 0.9, "sticker_model": "claude-gpt-9", "sticker_effort": "ultra"]])
    check(values.stickerSize == 0.25 && values.stickerModel == "claude-haiku-5-5" && values.stickerEffort == "low", "config: clamped, unknown model falls back")
    var custom = ConfigValues()
    custom.stickerSize = 0.05
    let settings = ConfigLogic.compose(raw: [:], values: custom, updatedAt: Date(), appVersion: "t")["settings"] as? [String: Any]
    check(settings?["sticker_size"] as? Double == 0.05 && ConfigLogic.values(from: ["settings": settings ?? [:]]).stickerSize == 0.05,
          "config: sticker_size round trip")
}

/// zlib's raw deflate (dynamic codes) of the 3000 letters made in checkZip.
private let dynamicDeflate = "NZYBeiwhCIOv4tUAUeT+B+gfZtvvvXZ2RxFCEqzYdsL8urnZsu3L+HR5sLC1w8wi/PCuLS3W1feesVh+nlnFvvxinds12/wpC7dmX61dO10hOs4712sZsZr/mwB7FXs4W8vZ5+XZtqutiKzg2uu5rMt8nq3fMXJ8O+5SqkE6Lw/pe/CBB+NEL75t1w974qXOseTNfYq6KeiWEjOVf3xTO8mlTmVPRPJ2PY9DjnzDUYTraAWnCPOdFLtr2ZdZgxbA2N4gdyujqd+P0Eowy0i22Nle2/cNEgO9UNDBxx8P6VVCHRjZqWz0SiU9Fvazy/Z2IqXwchMCAi7Vpn02h/pqJQwIqbNJcRJUzq6wZX2o/mnj5kj6T2wSSTKyOfYkGJsgfi5GTCtIdAtkt3c6fKkHtq/ghgtTRZO9K/CpFtyCQ1RQ2jG1rgctmkIq3sDGzlh91WLbz1tLbbjos4KESZb2lpK8g8fa79pjM0lsdebS+dstujRk+posTtHYj9DUu1j0QhQtVUYcAQM6L7epWVtvwooAqWQphjR76EsrN6HXFV/ENA6FLyL+KgiiSo5q57mGLFDZ89DUHQsISCuaFQjgqIqTZ+mvX/XQjS/vW+BdjxZ0rVQ1wqDXutLInHv5nkJpa8fHgA1iS/Sl6Ek1KY6TqEYHQcEQm60opHyvuKclZR/K+A2p2yQ/2C3miXN0QjIVICWm2xxlIyeaCLAo6s7a6YNW6EfsdX1y/6lCIYh+7w5gl0KlzAH7qc0f90UqkHwhrY2VDLmHpEimBGB8glMDz5cOyxoA6BEBFJViYAmAfNngAKjgUbRJizGWZGrc1OMypcCGnovRNNC1gzOaRwLVQQwALwSXZPjrvQL78JqVMHD5p1LJG2ae0TuMHP673E0ndsUYiaLVgYsEAfFRahP+JjIYZ4yrxuFGH/OsNzHoTZbIRPvAXaynhyMJ6b2Kw9cWH+heCSYxEHTEvempndMpycrmaXrslun9YFSmdTh94cF25fU+bZL+ndRxwp2N1m30xEcZyFOSPiaWHx/kVuogC48qlgsdnLH23bfE6DU41nSp4uMWqxHrQcqAIB/2kYf9d5ye4pfKRKewgFCyxFHAEva8XBlTuRgvN1ixp2czO+Jd5Zp4ffmv7tC/N672fNrBNmaFLJVOYoNsf1SaQPVe5cfr6eudwaiz/MfZliw1riTlJ5T9PrxOA0aU75WjjMFqJuG7p9Zn+PlBAsnIY1WqJVu0ZBLL3pmkH+dJUTNH9UjnB6tbMudU5bhD6kiXOmE/zFFq6spR3TlyZK88FuuQUaqPTwCMH/jM2BzdcswSoiGbNm1JzCmuQGWIAONT5Rhz4zPYnKybFPBKtWm9J2/JQTqlzDqjev2gilM5hcDTNwN/RgiC+ZwNKmxJGkTkFOMFmhOlWc/QefiBgooAOVnGDCoJRK/1hzsC9qvtUBkdKa/+XAemC2oGCw5jSqG3vM2/mXqStXEDOwX5EbRIWnSDR/qzv/Nm1r51n7jCZIsUeZko6eMQ96PxTHJg/G5UtP9pe52xItsxTpz3zrAO3St6ZmKce0705zWZgngapglzliwdSYl2Yri4qvFIT54MFgZRkYK/7x50QT25HyBeRvhcIkQP7JkzN/5Dn5gPw/B7Phd+8RXAXWjbOJgEGUfUP5L3bzSA6/4mxG+0pK5Q0oOLYyV3Gf2JSRBSlIpvAnAj0oneDF5dHIIRN/P+MftbFoEV3xZHOU6UeLCVoRfVP2Qn2J47xs/5vhGBRWiMfnZ2l66xVCb51ifN71a58AZd1cSdYQv3NIxLlGZoUSQ3WZzzyrsupOBoOh/xjT78NUtDKr8DlIurer7r77IbiVNrssx95eCNr3B9QhF95RkrGi6LEIxXEixE3Cfvr8S52cot5oQ/"

// MARK: Phase "tool-alpha": the colours of the tool bar with their opacity, and the accent colour

func phaseToolAlpha() async throws {
    check(ToolBarState.clampedRGBA([0.1, 0.2, 0.3, 0.4]) == [0.1, 0.2, 0.3, 0.4], "alpha: kept as chosen")
    check(ToolBarState.clampedRGBA([2, -1, 0.5, 0]) == [1, 0, 0.5, ToolBarState.minAlpha]
          && ToolBarState.clampedRGBA([0, 0, 0, 7]) == [0, 0, 0, 1], "alpha: clamped to 5…100 %, colours to 0…1")
    check(ToolBarState.clampedRGBA([0, 0, .nan, 1]) == nil && ToolBarState.clampedRGBA([0, 0, 0]) == nil
          && ToolBarState.clampedRGBA([0, 0, 0, .infinity]) == nil, "alpha: no colour from what is none")
    var state = ToolBarState()
    state.inks["pen"]?.rgba = [0.1, 0.2, 0.3, 0.4]
    state.inks["marker"]?.rgba = [1, 0.86, 0.1, 0.6]
    var palette = state.palette
    palette[2] = [0.85, 0.12, 0.12, 0.5]
    state.palette = palette
    if let data = try? JSONEncoder().encode(state), let back = try? JSONDecoder().decode(ToolBarState.self, from: data) {
        check(back == state && back.inks["pen"]?.rgba[3] == 0.4 && back.palette[2][3] == 0.5, "alpha: state round trip per ink and colour")
    } else {
        check(false, "alpha: state written and read")
    }
    let old = #"{"kind":"pen","pixelEraser":false,"inks":{"pen":{"rgba":[0,0,1,1],"level":1},"marker":{"rgba":[1,1,0,1],"level":2},"pencil":{"rgba":[0,0,0,1],"level":0}}}"#
    let oldState = try? JSONDecoder().decode(ToolBarState.self, from: Data(old.utf8))
    check(oldState?.inks["pen"]?.rgba == [0, 0, 1, 1] && oldState?.palette == ToolBarState.defaultPalette, "alpha: an older state reads as it was (opaque)")
    let hostile = #"{"kind":"pen","pixelEraser":false,"colors":[[0,0,0,0],[0,0,0,1],[0,0,0,1],[0,0,0,1],[0,0,0,1],[0,0,0,9]],"inks":{"pen":{"rgba":[0,0,1,-4],"level":1},"marker":{"rgba":[1,1,0,1],"level":2},"pencil":{"rgba":[0,0,0,1],"level":0}}}"#
    let hostileState = try? JSONDecoder().decode(ToolBarState.self, from: Data(hostile.utf8))
    check(hostileState?.inks["pen"]?.rgba[3] == ToolBarState.minAlpha && hostileState?.palette[0][3] == ToolBarState.minAlpha
          && hostileState?.palette[5][3] == 1, "alpha: out of range clamped when read")

    // The accent colour: "#RRGGBB" or empty (system blue), synced as accent_color.
    check(AccentTint.valid("#1a2B3c") == "#1A2B3C" && AccentTint.valid("") == "" && AccentTint.valid("blue") == ""
          && AccentTint.valid("#12345") == "" && AccentTint.valid(nil) == "" && AccentTint.valid(42) == "", "accent: validated")
    let values = ConfigLogic.values(from: ["settings": ["accent_color": "#FF8800"]])
    check(values.accentTint == "#FF8800" && ConfigLogic.values(from: ["settings": ["accent_color": "red"]]).accentTint == "", "accent: read from the file")
    var custom = ConfigValues()
    custom.accentTint = "#00AA55"
    let settings = ConfigLogic.compose(raw: [:], values: custom, updatedAt: Date(), appVersion: "t")["settings"] as? [String: Any]
    check(settings?["accent_color"] as? String == "#00AA55" && ConfigLogic.values(from: ["settings": settings ?? [:]]).accentTint == "#00AA55",
          "accent: round trip")
}

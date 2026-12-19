import Foundation

//  The sticker packs on this iPad, in Application Support/PenPDF/stickers/<pack id>/: the pictures as `<32 hex>.png`
//  (named by content, so a pack holds each picture once) and `pack.json` ({"name", "created", "order"}). The folders
//  are the index: listed anew each time, so a pack.json that cannot be read leaves the pack with a plain name and its
//  pictures in name order, a picture missing from the order is put at its end, a name in the order without its file is
//  dropped. Pictures arrive normalised (StickerImport.swift); this only stores them. Foundation only.
//  A picture may have a width on the sheet of its own ("Größe auf dem Blatt", millimetres): pack.json "sizes"
//  ({"<hex>.png": 40}), optional, so older versions read the file as before. It goes with the pack into its zip in Drive.

struct StickerPack: Identifiable, Equatable {
    var id: String
    var name: String
    var created: Date
    /// File names, in order.
    var stickers: [String]
    /// Those with an animation beside them (`<hex>.gif`, StickerAnimation.swift).
    var animated: Set<String> = []
    /// Pictures with a width on the sheet of their own (millimetres; ReaderStickerGeometry.fixedSize).
    var sizes: [String: Double] = [:]

    /// The name as shown: the two fixed packs in the app's language unless the user named them otherwise (the name in the
    /// file and in Drive stays the same in every language).
    var title: String {
        switch (id, name) {
        case (StickerStore.ownPack, "Eigene"): return tr("Eigene")
        case (StickerStore.aiPack, "KI"): return tr("KI")
        default: return name
        }
    }
}

final class StickerStore: @unchecked Sendable {
    /// Packs of fixed ids: single pictures ("Eigene") and Claude's ("KI").
    static let ownPack = "own"
    static let aiPack = "ai"
    static let maxNameLength = 80
    /// Posted (on the main thread) after any change.
    static let didChange = Notification.Name("PenPDF.stickersChanged")

    let directory: URL
    private let lock = NSLock()

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PenPDF", isDirectory: true).appendingPathComponent("stickers", isDirectory: true)
    }

    static let shared = StickerStore(directory: defaultDirectory)

    init(directory: URL) {
        self.directory = directory
    }

    /// Letters, digits and "-", 1…64 of them.
    static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" }
    }

    static func cleanName(_ name: String) -> String {
        let flat = name.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = String(String.UnicodeScalarView(flat.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
        return String(visible.prefix(maxNameLength))
    }

    func folder(_ pack: String) -> URL { directory.appendingPathComponent(pack, isDirectory: true) }

    func imageURL(pack: String, name: String) -> URL { folder(pack).appendingPathComponent(name) }

    private struct PackFile: Codable {
        var name: String?
        var created: Double?
        var order: [String]?
        /// The pictures with an animation beside them; the files decide, this marks them for other readers.
        var animated: [String]? = nil
        /// Widths on the sheet of their own (millimetres), by picture; nil when none has one.
        var sizes: [String: Double]? = nil

        init(name: String?, created: Double?, order: [String]?, animated: [String]? = nil, sizes: [String: Double]? = nil) {
            self.name = name
            self.created = created
            self.order = order
            self.animated = animated
            self.sizes = sizes
        }

        private enum CodingKeys: String, CodingKey { case name, created, order, animated, sizes }

        /// Each field on its own: one that cannot be read (a "sizes" of another kind) leaves the others as they are.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try? c.decodeIfPresent(String.self, forKey: .name)
            created = try? c.decodeIfPresent(Double.self, forKey: .created)
            order = try? c.decodeIfPresent([String].self, forKey: .order)
            animated = try? c.decodeIfPresent([String].self, forKey: .animated)
            // Entry by entry: what is no number is left out.
            let numbers = ((try? c.decodeIfPresent([String: Number].self, forKey: .sizes)) ?? nil)?.compactMapValues(\.value) ?? [:]
            sizes = numbers.isEmpty ? nil : numbers
        }

        private struct Number: Decodable {
            var value: Double?
            init(from decoder: Decoder) throws { value = try? decoder.singleValueContainer().decode(Double.self) }
        }
    }

    /// The widths that belong to pictures of `order`, clamped; nil when none is left.
    private static func sizes(_ sizes: [String: Double]?, in order: [String]) -> [String: Double]? {
        var result: [String: Double] = [:]
        let names = Set(order)
        for (name, value) in sizes ?? [:] where names.contains(name) {
            if let mm = ReaderStickerGeometry.fixedWidth(value) { result[name] = mm }
        }
        return result.isEmpty ? nil : result
    }

    // MARK: Reading

    func packs() -> [StickerPack] {
        lock.lock()
        defer { lock.unlock() }
        return unlockedPacks() ?? []
    }

    /// The packs, or nil when the folder is there but cannot be listed: then nothing may be taken for deleted
    /// (StickerCloud.swift). No folder at all is no pack.
    func listPacks() -> [StickerPack]? {
        lock.lock()
        defer { lock.unlock() }
        return unlockedPacks()
    }

    private func unlockedPacks() -> [StickerPack]? {
        let fileManager = FileManager.default
        let names: [String]
        do {
            names = try fileManager.contentsOfDirectory(atPath: directory.path)
        } catch {
            var isDirectory: ObjCBool = false
            return fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory) ? nil : []
        }
        var packs: [StickerPack] = []
        for id in names where Self.isValidID(id) {
            guard let pack = readPack(id) else { continue }
            packs.append(pack)
        }
        return packs.sorted { ($0.created, $0.id) < ($1.created, $1.id) }
    }

    private func readPack(_ id: String) -> StickerPack? {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: folder(id).path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        let all = (try? fileManager.contentsOfDirectory(atPath: folder(id).path)) ?? []
        let files = Set(all.filter(ReaderStickerFiles.isValidName))
        let gifs = Set(all.filter(StickerAnimation.isValidName))
        let stored = (try? Data(contentsOf: folder(id).appendingPathComponent("pack.json")))
            .flatMap { try? JSONDecoder().decode(PackFile.self, from: $0) }
        var order: [String] = []
        var seen = Set<String>()
        for name in stored?.order ?? [] where files.contains(name) && seen.insert(name).inserted { order.append(name) }
        order += files.subtracting(seen).sorted()
        let fallback: String
        switch id {
        case Self.ownPack: fallback = "Eigene"
        case Self.aiPack: fallback = "KI"
        default: fallback = tr("Paket")
        }
        let name = Self.cleanName(stored?.name ?? "")
        let created = stored?.created.flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0) : nil }
            ?? ((try? fileManager.attributesOfItem(atPath: folder(id).path))?[.creationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
        let animated = Set(order.filter { png in StickerAnimation.name(forPNG: png).map(gifs.contains) ?? false })
        return StickerPack(id: id, name: name.isEmpty ? fallback : name, created: created, stickers: order, animated: animated,
                           sizes: Self.sizes(stored?.sizes, in: order) ?? [:])
    }

    // MARK: Writing

    /// A new pack of `images` (PNG data, each kept once). Nil if none of them is a PNG.
    @discardableResult
    func addPack(name: String, images: [Data], now: Date = Date()) throws -> StickerPack? {
        let valid = images.filter(ReaderStickerFiles.isPNG)
        guard !valid.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let work = directory.appendingPathComponent(".new-\(id)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
            var order: [String] = []
            for data in valid {
                let file = ReaderStickerFiles.name(for: data)
                guard !order.contains(file) else { continue }
                try data.write(to: work.appendingPathComponent(file))
                order.append(file)
            }
            let clean = Self.cleanName(name)
            try writePackFile(PackFile(name: clean.isEmpty ? tr("Paket") : clean, created: now.timeIntervalSince1970, order: order), in: work)
            try fileManager.moveItem(at: work, to: folder(id))
        } catch {
            try? fileManager.removeItem(at: work)
            throw error
        }
        notify()
        return readPack(id)
    }

    /// Adds a picture to a pack of a fixed id (made when missing), with its animation (a GIF within StickerAnimation's
    /// bounds) beside it. Returns its file name.
    @discardableResult
    func add(_ data: Data, toPack id: String, name: String, now: Date = Date(), notify: Bool = true, animation: Data? = nil) throws -> String {
        guard ReaderStickerFiles.isPNG(data), Self.isValidID(id) else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        lock.lock()
        defer { lock.unlock() }
        try FileManager.default.createDirectory(at: folder(id), withIntermediateDirectories: true)
        let file = ReaderStickerFiles.name(for: data)
        let target = folder(id).appendingPathComponent(file)
        if !FileManager.default.fileExists(atPath: target.path) { try data.write(to: target, options: .atomic) }
        if let animation, StickerAnimation.isGIF(animation), animation.count <= StickerAnimation.maxBytes, let gif = StickerAnimation.name(forPNG: file) {
            try? animation.write(to: folder(id).appendingPathComponent(gif), options: .atomic)
        }
        forgetDeletion(packs: [id], pictures: [id + "/" + file])
        let current = readPack(id)
        var order = current?.stickers.filter { $0 != file } ?? []
        order.append(file)
        try writePackFile(PackFile(name: current?.name ?? name, created: (current?.created ?? now).timeIntervalSince1970, order: order,
                                   animated: animatedList(order, id), sizes: Self.sizes(current?.sizes, in: order)),
                          in: folder(id))
        if notify { self.notify() }
        return file
    }

    func rename(_ id: String, to name: String) throws {
        let clean = Self.cleanName(name)
        guard !clean.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let pack = readPack(id) else { return }
        try writePackFile(PackFile(name: clean, created: pack.created.timeIntervalSince1970, order: pack.stickers,
                                   animated: animatedList(pack.stickers, id), sizes: Self.sizes(pack.sizes, in: pack.stickers)), in: folder(id))
        notify()
    }

    /// Gives a picture of a pack its own width on the sheet (millimetres), or takes it away (nil: the default size).
    func setSize(_ widthMM: Double?, for name: String, inPack id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard Self.isValidID(id), let pack = readPack(id), pack.stickers.contains(name) else { return }
        var sizes = pack.sizes
        sizes[name] = widthMM.flatMap(ReaderStickerGeometry.fixedWidth)
        guard sizes != pack.sizes else { return }
        try writePackFile(PackFile(name: pack.name, created: pack.created.timeIntervalSince1970, order: pack.stickers,
                                   animated: animatedList(pack.stickers, id), sizes: Self.sizes(sizes, in: pack.stickers)), in: folder(id))
        notify()
    }

    /// The own width (millimetres) of the pack picture at `url` (a file of this store), nil if it has none.
    func fixedWidth(forPictureAt url: URL) -> Double? {
        let name = url.lastPathComponent
        let pack = url.deletingLastPathComponent().lastPathComponent
        guard url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
              Self.isValidID(pack), ReaderStickerFiles.isValidName(name) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return readPack(pack)?.sizes[name]
    }

    func deletePack(_ id: String, now: Date = Date()) {
        guard Self.isValidID(id) else { return }
        lock.lock()
        noteDeletion(packs: [id], pictures: [], now: now)
        try? FileManager.default.removeItem(at: folder(id))
        lock.unlock()
        notify()
    }

    func deleteSticker(_ name: String, inPack id: String, now: Date = Date()) {
        guard Self.isValidID(id), ReaderStickerFiles.isValidName(name) else { return }
        lock.lock()
        noteDeletion(packs: [], pictures: [id + "/" + name], now: now)
        try? FileManager.default.removeItem(at: imageURL(pack: id, name: name))
        if let gif = StickerAnimation.name(forPNG: name) { try? FileManager.default.removeItem(at: folder(id).appendingPathComponent(gif)) }
        if let pack = readPack(id) {
            if pack.stickers.isEmpty {
                noteDeletion(packs: [id], pictures: [], now: now)
                try? FileManager.default.removeItem(at: folder(id))
            } else {
                try? writePackFile(PackFile(name: pack.name, created: pack.created.timeIntervalSince1970, order: pack.stickers,
                                            animated: animatedList(pack.stickers, id), sizes: Self.sizes(pack.sizes, in: pack.stickers)),
                                   in: folder(id))
            }
        }
        lock.unlock()
        notify()
    }

    // MARK: What was deleted here (StickerCloud.swift)

    /// Packs and pictures ("pack/picture") the user deleted on this iPad, and when: only these become tombstones that
    /// delete them on the other iPads and in Drive. A pack or picture that is merely missing (a folder lost, another
    /// data container) is fetched again instead. Kept beside the packs, in `.deletions.json`.
    struct Deletions: Codable, Equatable {
        var packs: [String: Date] = [:]
        var pictures: [String: Date] = [:]
    }

    static let maxDeletions = 600

    private var deletionsURL: URL { directory.appendingPathComponent(".deletions.json") }

    func deletions() -> Deletions {
        lock.lock()
        defer { lock.unlock() }
        return readDeletions()
    }

    private func readDeletions() -> Deletions {
        (try? Data(contentsOf: deletionsURL)).flatMap { try? JSONDecoder().decode(Deletions.self, from: $0) } ?? Deletions()
    }

    /// Under the lock.
    private func noteDeletion(packs: [String], pictures: [String], now: Date) {
        var record = readDeletions()
        for id in packs { record.packs[id] = now }
        for key in pictures { record.pictures[key] = now }
        writeDeletions(record)
    }

    /// Under the lock: a pack or picture that is here again is no longer deleted here.
    private func forgetDeletion(packs: [String], pictures: [String]) {
        var record = readDeletions()
        let before = record
        for id in packs { record.packs[id] = nil }
        for key in pictures { record.pictures[key] = nil }
        if record != before { writeDeletions(record) }
    }

    private func writeDeletions(_ record: Deletions) {
        var record = record
        func bounded(_ list: [String: Date]) -> [String: Date] {
            guard list.count > Self.maxDeletions else { return list }
            return Dictionary(uniqueKeysWithValues: list.sorted { $0.value > $1.value }.prefix(Self.maxDeletions).map { ($0.key, $0.value) })
        }
        record.packs = bounded(record.packs)
        record.pictures = bounded(record.pictures)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(record) { try? data.write(to: deletionsURL, options: .atomic) }
    }

    // MARK: Packs as one file (StickerCloud.swift)

    /// A pack as a stored zip: pack.json, the pictures and their animations. Nil when the pack is not here.
    func archive(_ id: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard let pack = readPack(id) else { return nil }
        var entries: [(String, Data)] = []
        let file = PackFile(name: pack.name, created: pack.created.timeIntervalSince1970, order: pack.stickers,
                            animated: pack.animated.isEmpty ? nil : pack.stickers.filter(pack.animated.contains),
                            sizes: Self.sizes(pack.sizes, in: pack.stickers))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let json = try? encoder.encode(file) else { return nil }
        entries.append(("pack.json", json))
        for name in pack.stickers {
            guard let data = try? Data(contentsOf: imageURL(pack: id, name: name)) else { continue }
            entries.append((name, data))
            if pack.animated.contains(name), let gif = StickerAnimation.name(forPNG: name) {
                // An animation here that cannot be read: no zip this time, rather than one without it published as
                // the newest state (the other iPads would lose the animation).
                guard let animation = try? Data(contentsOf: folder(id).appendingPathComponent(gif)), StickerAnimation.isGIF(animation) else { return nil }
                entries.append((gif, animation))
            }
        }
        return StickerZipWriter.stored(entries)
    }

    /// A pack from such a zip, as it is read: nil when it is none (no pack.json, no picture).
    struct Unpacked {
        var name: String
        var created: Double
        var files: [String: Data]
        var order: [String]
        var sizes: [String: Double] = [:]
    }

    static func unpack(_ data: Data) -> Unpacked? {
        guard let archive = try? StickerZip.Archive(data: data),
              let item = archive.items.first(where: { $0.name == "pack.json" }),
              let json = try? archive.extract(item, maxBytes: 1_000_000),
              let file = try? JSONDecoder().decode(PackFile.self, from: json) else { return nil }
        var files: [String: Data] = [:]
        for item in archive.items where item.components.count == 1 {
            let name = item.name
            if ReaderStickerFiles.isValidName(name) {
                guard let data = try? archive.extract(item), ReaderStickerFiles.isPNG(data), ReaderStickerFiles.name(for: data) == name else { continue }
                files[name] = data
            } else if StickerAnimation.isValidName(name) {
                guard let data = try? archive.extract(item, maxBytes: StickerAnimation.maxBytes), StickerAnimation.isGIF(data) else { continue }
                files[name] = data
            }
        }
        let order = (file.order ?? []).filter { files[$0] != nil }
        guard !order.isEmpty else { return nil }
        return Unpacked(name: cleanName(file.name ?? ""), created: file.created ?? Date().timeIntervalSince1970, files: files, order: order,
                        sizes: sizes(file.sizes, in: order) ?? [:])
    }

    /// Puts a pack from Drive in place: replaces the pack of that id, or (`union`, the fixed packs "Eigene" and "KI" that
    /// every iPad has) adds the pictures it lacks.
    func install(_ unpacked: Unpacked, id: String, union: Bool) throws {
        guard Self.isValidID(id) else { return }
        lock.lock()
        defer { lock.unlock() }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        forgetDeletion(packs: [id], pictures: unpacked.order.map { id + "/" + $0 })
        if union, let current = readPack(id) {
            for (name, data) in unpacked.files where !fileManager.fileExists(atPath: folder(id).appendingPathComponent(name).path) {
                try data.write(to: folder(id).appendingPathComponent(name), options: .atomic)
            }
            let order = current.stickers + unpacked.order.filter { !current.stickers.contains($0) }
            // The newer file's widths win where it has one; the others stay.
            let sizes = current.sizes.merging(unpacked.sizes) { _, newer in newer }
            try writePackFile(PackFile(name: current.name, created: current.created.timeIntervalSince1970, order: order,
                                       animated: animatedList(order, id), sizes: Self.sizes(sizes, in: order)), in: folder(id))
        } else {
            let work = directory.appendingPathComponent(".in-\(UUID().uuidString)", isDirectory: true)
            do {
                try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
                for (name, data) in unpacked.files { try data.write(to: work.appendingPathComponent(name)) }
                var gifs = Set(unpacked.files.keys.filter(StickerAnimation.isValidName))
                // An animation here whose picture the zip brings (the same name, so the same picture) without its own
                // animation stays: a zip that lost its animations does not take them from this iPad.
                for png in unpacked.order {
                    guard let gif = StickerAnimation.name(forPNG: png), !gifs.contains(gif),
                          let data = try? Data(contentsOf: folder(id).appendingPathComponent(gif)), StickerAnimation.isGIF(data) else { continue }
                    try data.write(to: work.appendingPathComponent(gif))
                    gifs.insert(gif)
                }
                let animated = unpacked.order.filter { StickerAnimation.name(forPNG: $0).map(gifs.contains) ?? false }
                // A zip without widths (written by an app before them, 1.0.1): the widths here stay.
                let sizes = unpacked.sizes.isEmpty ? (readPack(id)?.sizes ?? [:]) : unpacked.sizes
                try writePackFile(PackFile(name: unpacked.name.isEmpty ? tr("Paket") : unpacked.name, created: unpacked.created, order: unpacked.order,
                                           animated: animated.isEmpty ? nil : animated, sizes: Self.sizes(sizes, in: unpacked.order)),
                                  in: work)
                if fileManager.fileExists(atPath: folder(id).path) { try fileManager.removeItem(at: folder(id)) }
                try fileManager.moveItem(at: work, to: folder(id))
            } catch {
                try? fileManager.removeItem(at: work)
                throw error
            }
        }
        notify()
    }

    /// What a pack is, as a short text: name, pictures in order, animations. Its hash tells a changed pack (the
    /// pictures are named by their content).
    static func fingerprint(_ pack: StickerPack) -> String {
        // Widths only when there are any: the fingerprint of a pack without them is as before.
        let sizes = pack.stickers.compactMap { name in pack.sizes[name].map { "size:\(name)=\(String(format: "%.1f", $0))" } }
        let text = ([pack.name] + pack.stickers + pack.stickers.filter(pack.animated.contains).map { "anim:" + $0 } + sizes)
            .joined(separator: "\n")
        return GoogleAuth.sha256(Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func animatedList(_ order: [String], _ id: String) -> [String]? {
        let list = order.filter { png in
            StickerAnimation.name(forPNG: png).map { FileManager.default.fileExists(atPath: folder(id).appendingPathComponent($0).path) } ?? false
        }
        return list.isEmpty ? nil : list
    }

    /// The animation beside a pack's picture, if there is one.
    func animationURL(pack: String, name: String) -> URL? {
        guard let gif = StickerAnimation.name(forPNG: name) else { return nil }
        let url = folder(pack).appendingPathComponent(gif)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The animation of a picture in any pack (pictures are named by content, so the same name is the same picture).
    func animationURL(forPNG name: String) -> URL? {
        guard let gif = StickerAnimation.name(forPNG: name) else { return nil }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for id in names where Self.isValidID(id) {
            let url = folder(id).appendingPathComponent(gif)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    private func writePackFile(_ file: PackFile, in folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(file).write(to: folder.appendingPathComponent("pack.json"), options: .atomic)
    }

    /// Tells the views (after adds with `notify: false`).
    func notify() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }
}

import Foundation

//  The sticker packs in Drive: one stored zip per pack, `PenPDF/_sticker/<pack id>.zip` (StickerStore.archive), and
//  their list in the configuration ("sticker_packs": id, name, count, hash, Drive file, updated; "sticker_packs_deleted":
//  id → when), so that another iPad knows what there is without listing Drive. The packs on this iPad stay the ones
//  used: a pack goes up when it changed (on the sync, never per sticker), comes down once when the list names one this
//  iPad lacks or holds older, and nothing is asked of Drive when nothing changed. Deleted here: its file is trashed
//  (only the app's own) and a tombstone keeps it from coming back. A newer change wins by `updated`; the fixed packs
//  ("Eigene", "KI") are joined instead, and a picture deleted from one of them gets a tombstone of its own
//  ("own/<picture>.png" among the pack tombstones, kept 90 days): it is left out when joining and deleted on the other
//  iPads, so the union never brings it back. Foundation only.

struct StickerCloudEntry: Codable, Equatable {
    var id: String
    var name: String
    var count: Int
    var hash: String
    var file: String?
    var updated: Date
}

struct StickerCloudState: Codable, Equatable {
    struct Local: Codable, Equatable {
        var hash: String
        var updated: Date
        /// A fixed pack's pictures as last seen (to tell which were deleted here); nil: not known yet.
        var stickers: [String]? = nil
    }

    /// What the configuration names (merged with this iPad's own).
    var list: [StickerCloudEntry] = []
    /// Packs deleted, and when: not brought back by an older entry.
    var deleted: [String: Date] = [:]
    /// This iPad's packs as last seen: their hash and when it last changed.
    var local: [String: Local] = [:]
    /// The hash last uploaded per pack.
    var uploaded: [String: String] = [:]
    /// A remote pack (id → hash) that could not be read: not tried again until its hash changes.
    var corrupt: [String: String] = [:]
    /// Pictures added here again after their tombstone (key → when): the tombstone no longer counts here (tombstones
    /// are only ever joined, never taken back).
    var revived: [String: Date] = [:]

    /// The picture's tombstone counts: deleted later than it was added again here.
    func isDeleted(_ pack: String, _ name: String) -> Bool {
        let key = StickerCloud.pictureKey(pack, name)
        guard let at = deleted[key] else { return false }
        return revived[key].map { at > $0 } ?? true
    }
}

enum StickerCloud {
    static let folderName = "_sticker"
    static let stateKey = "stickerCloud"
    static let maxEntries = 300
    static let maxTombstones = 600
    /// A deleted picture's tombstone is kept this long.
    static let pictureTombstoneLife: TimeInterval = 90 * 24 * 3600
    /// The hash noted for a fixed pack emptied here.
    static let emptyHash = "empty"
    /// A pack's zip larger than this stays on the iPad only.
    static let maxZipBytes = 60 * 1024 * 1024
    static let fixedPacks: Set<String> = [StickerStore.ownPack, StickerStore.aiPack]

    static func load(_ defaults: UserDefaults = .standard) -> StickerCloudState {
        defaults.data(forKey: stateKey).flatMap { try? JSONDecoder().decode(StickerCloudState.self, from: $0) } ?? StickerCloudState()
    }

    static func save(_ state: StickerCloudState, _ defaults: UserDefaults = .standard) {
        guard state != load(defaults), let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: stateKey)
    }

    /// Saves a pass's state, joined with a list the configuration brought meanwhile (`adopt`).
    private static func commit(_ state: inout StickerCloudState, _ defaults: UserDefaults) {
        let stored = load(defaults)
        state.deleted = joined(stored.deleted, state.deleted)
        state.list = merged(stored.list, state.list, deleted: state.deleted)
        save(state, defaults)
    }

    // MARK: The list in the configuration

    static func entries(from value: Any?) -> [StickerCloudEntry] {
        var result: [StickerCloudEntry] = []
        for case let item as [String: Any] in value as? [Any] ?? [] where result.count < maxEntries {
            guard let id = item["id"] as? String, StickerStore.isValidID(id), !result.contains(where: { $0.id == id }),
                  let hash = item["hash"] as? String, hash.count <= 64, let updated = ConfigLogic.date(item["updated"]) else { continue }
            let file = (item["file"] as? String).flatMap { $0.isEmpty || $0.count > 200 ? nil : $0 }
            result.append(StickerCloudEntry(id: id, name: StickerStore.cleanName(item["name"] as? String ?? ""), count: max(0, item["count"] as? Int ?? 0),
                                            hash: hash, file: file, updated: updated))
        }
        return result
    }

    static func tombstones(from value: Any?) -> [String: Date] {
        var result: [String: Date] = [:]
        for (id, at) in value as? [String: Any] ?? [:] where StickerStore.isValidID(id) || picture(of: id) != nil {
            if let date = ConfigLogic.date(at) { result[id] = date }
        }
        return bounded(result)
    }

    /// The tombstone key of a picture deleted from a fixed pack.
    static func pictureKey(_ pack: String, _ name: String) -> String { pack + "/" + name }

    /// (pack, picture) of a picture's tombstone key.
    static func picture(of key: String) -> (pack: String, name: String)? {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, fixedPacks.contains(String(parts[0])), ReaderStickerFiles.isValidName(String(parts[1])) else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    /// The pictures of the fixed packs present here that tombstones from elsewhere delete: known here before (a
    /// picture added since, or unknown until now, is not).
    static func removals(_ state: StickerCloudState, packs: [StickerPack]) -> [(pack: String, name: String)] {
        var result: [(pack: String, name: String)] = []
        for pack in packs where fixedPacks.contains(pack.id) {
            let known = state.local[pack.id]?.stickers.map(Set.init)
            for name in pack.stickers where state.isDeleted(pack.id, name) && (known?.contains(name) ?? true) {
                result.append((pack.id, name))
            }
        }
        return result
    }

    /// A downloaded fixed pack without the pictures deleted somewhere.
    static func withoutDeleted(_ unpacked: StickerStore.Unpacked, pack id: String, state: StickerCloudState) -> StickerStore.Unpacked {
        guard fixedPacks.contains(id) else { return unpacked }
        var result = unpacked
        let gone = Set(unpacked.order.filter { state.isDeleted(id, $0) })
        guard !gone.isEmpty else { return unpacked }
        result.order = unpacked.order.filter { !gone.contains($0) }
        for name in gone {
            result.files[name] = nil
            if let gif = StickerAnimation.name(forPNG: name) { result.files[gif] = nil }
        }
        return result
    }

    static func json(_ entries: [StickerCloudEntry]) -> [[String: Any]] {
        entries.map { entry in
            var item: [String: Any] = ["id": entry.id, "name": entry.name, "count": entry.count, "hash": entry.hash,
                                       "updated": ConfigLogic.isoString(entry.updated)]
            if let file = entry.file { item["file"] = file }
            return item
        }
    }

    static func json(_ tombstones: [String: Date]) -> [String: Any] { tombstones.mapValues { ConfigLogic.isoString($0) } }

    private static func bounded(_ tombstones: [String: Date]) -> [String: Date] {
        guard tombstones.count > maxTombstones else { return tombstones }
        return Dictionary(uniqueKeysWithValues: tombstones.sorted { $0.value > $1.value }.prefix(maxTombstones).map { ($0.key, $0.value) })
    }

    /// Two lists as one: per pack the newer entry, none a tombstone as new or newer covers; tombstones joined.
    static func merged(_ a: [StickerCloudEntry], _ b: [StickerCloudEntry], deleted: [String: Date]) -> [StickerCloudEntry] {
        var result: [StickerCloudEntry] = []
        for entry in a + b {
            if let at = deleted[entry.id], at >= entry.updated { continue }
            if let index = result.firstIndex(where: { $0.id == entry.id }) {
                if entry.updated > result[index].updated || entry.updated == result[index].updated && entry.hash > result[index].hash {
                    result[index] = entry
                }
            } else {
                result.append(entry)
            }
        }
        return Array(result.sorted { ($0.updated, $0.id) < ($1.updated, $1.id) }.suffix(maxEntries))
    }

    /// Joined, without pictures' tombstones past their time (packs' stay).
    static func joined(_ a: [String: Date], _ b: [String: Date], now: Date = Date()) -> [String: Date] {
        bounded(a.merging(b) { max($0, $1) }.filter { picture(of: $0.key) == nil || now.timeIntervalSince($0.value) < pictureTombstoneLife })
    }

    /// The configuration's list taken in (it was the newer file): joined with what this iPad knows.
    static func adopt(list: [StickerCloudEntry], deleted: [String: Date], defaults: UserDefaults = .standard) {
        var state = load(defaults)
        state.deleted = joined(state.deleted, deleted)
        state.list = merged(state.list, list, deleted: state.deleted)
        save(state, defaults)
    }

    // MARK: What to do (pure)

    struct Plan: Equatable {
        var uploads: [String] = []
        var downloads: [StickerCloudEntry] = []
        /// Drive files of packs deleted here.
        var trash: [String] = []
        var isEmpty: Bool { uploads.isEmpty && downloads.isEmpty && trash.isEmpty }
    }

    /// Notes the packs on this iPad (changed ones get `now`, deleted ones a tombstone) and works out what to move.
    /// Only what the user deleted here (`deletedHere`, StickerStore.Deletions) gets a tombstone: a pack or picture that
    /// is merely missing (its folder lost, a new data container with this iPad's settings) is fetched again, never
    /// deleted on the other iPads and in Drive.
    static func plan(_ state: inout StickerCloudState, packs: [StickerPack], deletedHere: StickerStore.Deletions, now: Date) -> Plan {
        var plan = Plan()
        let present = Dictionary(packs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Pictures' tombstones expire; those deleted here from a fixed pack get one, one added (again) loses it.
        state.deleted = state.deleted.filter { picture(of: $0.key) == nil || now.timeIntervalSince($0.value) < pictureTombstoneLife }
        state.revived = state.revived.filter { now.timeIntervalSince($0.value) < pictureTombstoneLife }
        /// Fixed packs that lack pictures nobody deleted here: fetched again (joined), not uploaded smaller.
        var lacking = Set<String>()
        for id in fixedPacks {
            guard let known = state.local[id]?.stickers.map(Set.init) else { continue }
            let current = Set(present[id]?.stickers ?? [])
            for name in known.subtracting(current) {
                if deletedHere.pictures[pictureKey(id, name)] != nil || deletedHere.packs[id] != nil {
                    state.deleted[pictureKey(id, name)] = now
                } else {
                    lacking.insert(id)
                }
            }
            for name in current.subtracting(known) where state.isDeleted(id, name) { state.revived[pictureKey(id, name)] = now }
        }
        for pack in packs {
            let hash = StickerStore.fingerprint(pack)
            let names = fixedPacks.contains(pack.id) ? pack.stickers : nil
            // A fixed pack never compared yet (a fresh installation, pictures added before the first pass) while Drive
            // has one: joined with Drive's first, never uploaded over it smaller.
            let unknownFixed = fixedPacks.contains(pack.id) && state.local[pack.id] == nil
                && state.list.contains { $0.id == pack.id && $0.file != nil }
            if lacking.contains(pack.id) || unknownFixed {
                // As if never changed here: the zip in Drive is newer and is joined in.
                state.local[pack.id] = .init(hash: hash, updated: .distantPast, stickers: names)
                state.uploaded[pack.id] = nil
            } else if state.local[pack.id]?.hash != hash {
                state.local[pack.id] = .init(hash: hash, updated: now, stickers: names)
            } else if state.local[pack.id]?.stickers != names {
                state.local[pack.id]?.stickers = names
            }
        }
        for id in state.local.keys where present[id] == nil {
            guard deletedHere.packs[id] != nil else {
                // Missing without being deleted here: forgotten, so that it comes down again.
                state.local[id] = nil
                state.uploaded[id] = nil
                continue
            }
            // A fixed pack ("Eigene", "KI") empties when its last picture goes; it is not deleted everywhere, but noted
            // as empty here (its pictures have tombstones), so its older zip does not come back.
            if fixedPacks.contains(id) {
                if state.local[id]?.hash != emptyHash { state.local[id] = .init(hash: emptyHash, updated: now, stickers: []) }
                state.uploaded[id] = nil
                continue
            }
            state.local[id] = nil
            state.uploaded[id] = nil
            state.deleted[id] = now
            if let file = state.list.first(where: { $0.id == id })?.file { plan.trash.append(file) }
        }
        state.deleted = bounded(state.deleted)
        state.list = merged(state.list, [], deleted: state.deleted)
        for entry in state.list {
            if let local = state.local[entry.id] {
                guard local.hash != entry.hash, entry.updated > local.updated, entry.file != nil, state.corrupt[entry.id] != entry.hash else { continue }
                plan.downloads.append(entry)
            } else if entry.file != nil, state.corrupt[entry.id] != entry.hash {
                plan.downloads.append(entry)
            }
        }
        let downloading = Set(plan.downloads.map(\.id))
        for pack in packs where !downloading.contains(pack.id) {
            guard let local = state.local[pack.id], state.uploaded[pack.id] != local.hash else { continue }
            let listed = state.list.first { $0.id == pack.id }
            if let listed, listed.hash == local.hash, listed.file != nil {
                state.uploaded[pack.id] = local.hash
                continue
            }
            plan.uploads.append(pack.id)
        }
        return plan
    }

    /// How many of this iPad's packs lie in Drive as they are here.
    static func saved(_ state: StickerCloudState, packs: [StickerPack]) -> Int {
        packs.filter { pack in state.local[pack.id].map { state.uploaded[pack.id] == $0.hash } ?? false }.count
    }

    // MARK: Doing it

    struct Report: Equatable {
        var uploaded = 0
        var downloaded = 0
        var trashed = 0
        var skipped = 0
    }

    /// One pass: nothing asked of Drive when the plan is empty. Throws when Drive fails (the rest waits for the next).
    @discardableResult
    static func sync(drive: DriveClient, store: StickerStore = .shared, defaults: UserDefaults = .standard, now: Date = Date()) async throws -> Report {
        var state = load(defaults)
        // Packs that cannot be listed are not taken for deleted: the pass waits.
        guard let listed = store.listPacks() else { return Report() }
        // Pictures deleted from a fixed pack on another iPad go here too, before anything is compared.
        for (pack, name) in removals(state, packs: listed) { store.deleteSticker(name, inPack: pack, now: now) }
        guard let current = store.listPacks() else { return Report() }
        let plan = plan(&state, packs: current, deletedHere: store.deletions(), now: now)
        commit(&state, defaults)
        var report = Report()
        guard !plan.isEmpty else { return report }

        for file in plan.trash {
            // Only the app's own file, not already in the trash.
            if let item = try await drive.treeItem(file), item.own, !item.trashed, item.name.hasSuffix(".zip") {
                try await drive.treeTrash(file)
                report.trashed += 1
            }
        }
        for entry in plan.downloads {
            guard let file = entry.file else { continue }
            let data: Data
            do {
                data = try await drive.data(fileID: file)
            } catch DriveError.notFound {
                state.corrupt[entry.id] = entry.hash
                report.skipped += 1
                commit(&state, defaults)
                continue
            }
            guard data.count <= maxZipBytes, let unpacked = StickerStore.unpack(data) else {
                state.corrupt[entry.id] = entry.hash
                report.skipped += 1
                commit(&state, defaults)
                continue
            }
            let fixed = fixedPacks.contains(entry.id)
            let kept = withoutDeleted(unpacked, pack: entry.id, state: state)
            if !kept.order.isEmpty { try store.install(kept, id: entry.id, union: fixed) }
            if let pack = store.packs().first(where: { $0.id == entry.id }) {
                let hash = StickerStore.fingerprint(pack)
                // A zip without widths (an app before them, 1.0.1) whose pack is the same but for the widths kept here:
                // taken as in Drive, so the two iPads do not hand it back and forth.
                var bare = pack
                bare.sizes = [:]
                let same = hash == entry.hash || unpacked.sizes.isEmpty && StickerStore.fingerprint(bare) == entry.hash
                // Joined (a fixed pack) or without deleted pictures: its own change, to go up again.
                state.local[entry.id] = .init(hash: hash, updated: same ? entry.updated : now, stickers: fixed ? pack.stickers : nil)
                if same { state.uploaded[entry.id] = hash }
            } else if fixed {
                // All its pictures deleted: noted as empty, not fetched again until it changes.
                state.local[entry.id] = .init(hash: emptyHash, updated: entry.updated, stickers: [])
            }
            report.downloaded += 1
            commit(&state, defaults)
        }
        var folder: String?
        let packs = store.packs()
        for id in plan.uploads {
            guard let pack = packs.first(where: { $0.id == id }), let local = state.local[id] else { continue }
            guard let data = store.archive(id), data.count <= maxZipBytes else {
                report.skipped += 1
                continue
            }
            if folder == nil {
                let app = try await drive.ensureFolder(named: Config.appFolderName)
                folder = try await drive.ensureFolder(named: folderName, in: app.id).id
            }
            let known = state.list.first { $0.id == id }?.file
            let file = try await drive.putFile(name: "\(id).zip", mimeType: "application/zip", data: data, folderID: folder!, knownID: known)
            state.uploaded[id] = local.hash
            let entry = StickerCloudEntry(id: id, name: pack.name, count: pack.stickers.count, hash: local.hash, file: file.id, updated: local.updated)
            state.list = merged(state.list.filter { $0.id != id }, [entry], deleted: state.deleted)
            report.uploaded += 1
            commit(&state, defaults)
        }
        commit(&state, defaults)
        return report
    }
}

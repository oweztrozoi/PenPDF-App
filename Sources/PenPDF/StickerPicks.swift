import Foundation

//  The picker's own lists, kept on this iPad and in the configuration: the favourites ("pack/<hex>.png", in the order
//  added) and the packs folded shut (pack ids). Bounded, checked when read. Foundation only.

enum StickerPicks {
    static let favoritesKey = "stickerFavorites"
    static let collapsedKey = "stickerCollapsed"
    static let maxFavorites = 120
    static let maxCollapsed = 200

    /// "pack/<32 hex>.png" with a valid pack id.
    static func isValidItem(_ item: String) -> Bool {
        let parts = item.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 2 && StickerStore.isValidID(parts[0]) && ReaderStickerFiles.isValidName(parts[1])
    }

    /// Valid entries, each once, in order, at most `limit` (the first ones kept).
    static func cleaned(_ value: Any?, valid: (String) -> Bool, limit: Int) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for case let item as String in value as? [Any] ?? [] where result.count < limit && valid(item) && seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    static func favorites(_ value: Any?) -> [String] { cleaned(value, valid: isValidItem, limit: maxFavorites) }
    static func collapsed(_ value: Any?) -> [String] { cleaned(value, valid: StickerStore.isValidID, limit: maxCollapsed) }

    /// Added at the end, or taken out when there. A full list drops its oldest.
    static func toggled(_ item: String, in list: [String], limit: Int = maxFavorites) -> [String] {
        if list.contains(item) { return list.filter { $0 != item } }
        guard isValidItem(item) else { return list }
        return Array((list + [item]).suffix(limit))
    }

    static func toggledPack(_ id: String, in list: [String]) -> [String] {
        if list.contains(id) { return list.filter { $0 != id } }
        guard StickerStore.isValidID(id) else { return list }
        return Array((list + [id]).suffix(maxCollapsed))
    }

    /// The favourites shown: those whose picture is in a pack here (others stay listed, a pack may still come).
    static func shown(_ list: [String], packs: [StickerPack]) -> [String] {
        let known = Set(packs.flatMap { pack in pack.stickers.map { pack.id + "/" + $0 } })
        return list.filter(known.contains)
    }

    /// The one row at the top of the sticker popover: the favourites shown here, or while there are none the stickers
    /// used last ("pack/<hex>.png", newest first) that are still here; at most `limit`. Empty items: neither.
    static func quickRow(favorites: [String], recent: [String], packs: [StickerPack], limit: Int = 24) -> (title: String, items: [String]) {
        let favored = shown(favorites, packs: packs)
        if !favored.isEmpty { return (tr("Favoriten"), Array(favored.prefix(limit))) }
        var seen = Set<String>()
        let used = shown(recent, packs: packs).filter { seen.insert($0).inserted }
        return (tr("Zuletzt benutzt"), Array(used.prefix(limit)))
    }

    /// The picture a pack shows on its tile in the popover: its first sticker ("pack/<hex>.png"); nil for an empty pack.
    static func cover(of pack: StickerPack) -> String? { pack.stickers.first.map { pack.id + "/" + $0 } }

    /// A deleted pack's entries go (a pack deleted here is gone everywhere).
    static func removingPack(_ id: String, from list: [String]) -> [String] { list.filter { !$0.hasPrefix(id + "/") && $0 != id } }
}

import Foundation

//  A document's table of contents ("Inhaltsverzeichnis") as data, Foundation only (checked off the device:
//  Tests/DriveSync, phase "outline").
//
//  Entries stand in a flat list in reading order; `level` (0 = top) makes the nesting, as in an indented list. An entry
//  points at a sheet by the sheet's id (ReaderSheet.id, stable under moving, inserting and deleting other sheets), and
//  keeps two hints for when that id is not found: the PDF page the sheet showed (a document never touched has no
//  layout.json yet and gets new sheet ids at every opening; its pages are found again by their page) and the position
//  the sheet last had. An entry whose sheet is gone (a deleted blank page) is never dropped: it points at the sheet now
//  in that position (the next one) and is marked "Seite fehlt" until it gets a target again.
//
//  Stored as outline.json in the document's folder (OutlineStore). Missing or unreadable: no table of contents, never
//  an error. `origin` "pdf" is the outline read from the PDF itself and not changed since; as soon as the user changes
//  anything it is "user" and is never replaced by the PDF's again.
//
//  {"version":1,"origin":"user","entries":[{"id":"…","title":"Kapitel 1","level":0,"sheet":"…","page":0,"position":0}]}

struct OutlineEntry: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    /// 0 for the top, at most `OutlineModel.maxLevel`.
    var level: Int
    /// The sheet's id (ReaderSheet.id); nil when it was never known.
    var sheet: String?
    /// The original PDF page (0-based) the sheet showed; nil for a blank sheet.
    var page: Int?
    /// The sheet's position (0-based) when the entry was last written.
    var position: Int

    init(id: String = UUID().uuidString, title: String, level: Int = 0, sheet: String?, page: Int?, position: Int) {
        self.id = id
        self.title = title
        self.level = level
        self.sheet = sheet
        self.page = page
        self.position = position
    }

    private enum CodingKeys: String, CodingKey { case id, title, level, sheet, page, position }

    /// Lenient: a field that is missing or of the wrong kind reads as a default, never as a broken file.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decode(String.self, forKey: .id)).flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
        title = (try? container.decode(String.self, forKey: .title)) ?? ""
        level = (try? container.decode(Int.self, forKey: .level)) ?? 0
        sheet = try? container.decode(String.self, forKey: .sheet)
        page = try? container.decode(Int.self, forKey: .page)
        position = (try? container.decode(Int.self, forKey: .position)) ?? 0
    }
}

/// One sheet as the table of contents sees it.
struct OutlineSheetRef: Equatable, Sendable {
    var id: String
    /// The original PDF page it shows (nil: blank).
    var page: Int?
}

struct OutlineModel: Codable, Equatable, Sendable {
    enum Origin: String, Codable, Sendable {
        /// Read from the PDF's own outline and not changed since.
        case pdf
        /// Made or changed by the user.
        case user
    }

    static let version = 1
    /// Deepest level (0-based): six levels.
    static let maxLevel = 5
    /// Longest title kept.
    static let maxTitle = 300
    /// Most entries kept (a broken or hostile file cannot grow without end).
    static let maxEntries = 5000

    var version = OutlineModel.version
    var origin: Origin
    var entries: [OutlineEntry]

    init(origin: Origin, entries: [OutlineEntry]) {
        self.origin = origin
        self.entries = entries
    }

    private enum CodingKeys: String, CodingKey { case version, origin, entries }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? container.decode(Int.self, forKey: .version)) ?? Self.version
        origin = (try? container.decode(Origin.self, forKey: .origin)) ?? .user
        // Entries that do not read are left out, the others kept.
        let raw = (try? container.decode([Lenient].self, forKey: .entries)) ?? []
        entries = raw.compactMap(\.entry)
        self = normalized()
    }

    private struct Lenient: Decodable {
        var entry: OutlineEntry?
        init(from decoder: Decoder) throws { entry = try? OutlineEntry(from: decoder) }
    }

    var isEmpty: Bool { entries.isEmpty }

    /// Levels that make a proper tree (the first at 0, none deeper than one below the one before it, none beyond
    /// `maxLevel`), titles trimmed to `maxTitle`, ids unique, at most `maxEntries`.
    func normalized() -> OutlineModel {
        var result = self
        var seen = Set<String>()
        var previous = -1
        result.entries = []
        for var entry in entries.prefix(Self.maxEntries) {
            entry.level = min(max(entry.level, 0), previous + 1, Self.maxLevel)
            if entry.title.count > Self.maxTitle { entry.title = String(entry.title.prefix(Self.maxTitle)) }
            if !seen.insert(entry.id).inserted { entry.id = UUID().uuidString; seen.insert(entry.id) }
            entry.position = max(entry.position, 0)
            previous = entry.level
            result.entries.append(entry)
        }
        return result
    }

    // MARK: Where the entries point

    struct Resolved: Equatable, Sendable {
        var entry: OutlineEntry
        /// The sheet (0-based position) it leads to; nil only when there are no sheets.
        var sheet: Int?
        /// Its own sheet is gone: it leads to the one now in that place.
        var missing: Bool
    }

    /// Each entry with the sheet it leads to: by id, else (id not found) the first sheet showing its PDF page, else the
    /// sheet now at its last position (marked missing).
    static func resolve(_ entry: OutlineEntry, in sheets: [OutlineSheetRef], index: [String: Int]? = nil) -> Resolved {
        guard !sheets.isEmpty else { return Resolved(entry: entry, sheet: nil, missing: true) }
        if let id = entry.sheet, let found = index?[id] ?? sheets.firstIndex(where: { $0.id == id }) {
            return Resolved(entry: entry, sheet: found, missing: false)
        }
        if let page = entry.page, let found = sheets.firstIndex(where: { $0.page == page }) {
            return Resolved(entry: entry, sheet: found, missing: false)
        }
        return Resolved(entry: entry, sheet: min(max(entry.position, 0), sheets.count - 1), missing: true)
    }

    func resolved(in sheets: [OutlineSheetRef]) -> [Resolved] {
        var index: [String: Int] = [:]
        for (position, sheet) in sheets.enumerated() where index[sheet.id] == nil { index[sheet.id] = position }
        return entries.map { Self.resolve($0, in: sheets, index: index) }
    }

    /// The entries bound to the sheets as they are now (id, page and position of the sheet they lead to); a missing one
    /// keeps what it had. Done before writing, so the stored ids are those of the layout on disk.
    func rebound(to sheets: [OutlineSheetRef]) -> OutlineModel {
        var result = self
        result.entries = resolved(in: sheets).map { item in
            var entry = item.entry
            if !item.missing, let sheet = item.sheet {
                entry.sheet = sheets[sheet].id
                entry.page = sheets[sheet].page
                entry.position = sheet
            }
            return entry
        }
        return result
    }

    /// The titles shown on the sheets of the overview: sheet id → titles of the entries that lead there (missing ones
    /// aside).
    func titlesBySheet(_ sheets: [OutlineSheetRef]) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for item in resolved(in: sheets) where !item.missing {
            guard let sheet = item.sheet else { continue }
            result[sheets[sheet].id, default: []].append(item.entry.title)
        }
        return result
    }

    // MARK: Changing (every change makes it the user's)

    /// The entries `index` and everything nested below it.
    func subtree(at index: Int) -> Range<Int> {
        guard entries.indices.contains(index) else { return index..<index }
        let level = entries[index].level
        var end = index + 1
        while end < entries.count, entries[end].level > level { end += 1 }
        return index..<end
    }

    private func changed(_ body: (inout [OutlineEntry]) -> Void) -> OutlineModel {
        var result = self
        body(&result.entries)
        result.origin = .user
        return result.normalized()
    }

    /// A new entry for sheet `sheet` of `sheets`: after the last entry leading to that sheet or one before it (so the
    /// list stays in page order), at the level of the entry before it. Returns the model and the new entry's index.
    func adding(title: String, sheet: Int, sheets: [OutlineSheetRef]) -> (model: OutlineModel, index: Int) {
        guard sheets.indices.contains(sheet) else { return (self, entries.count) }
        let targets = resolved(in: sheets)
        var at = 0
        for (position, item) in targets.enumerated() where (item.sheet ?? 0) <= sheet { at = position + 1 }
        let level = at > 0 ? entries[at - 1].level : 0
        let entry = OutlineEntry(title: Self.cleanTitle(title, fallback: tr("Seite \(sheet + 1)")), level: level,
                                 sheet: sheets[sheet].id, page: sheets[sheet].page, position: sheet)
        let model = changed { $0.insert(entry, at: at) }
        return (model, at)
    }

    func renaming(_ id: String, to title: String) -> OutlineModel {
        changed { entries in
            guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
            entries[index].title = Self.cleanTitle(title, fallback: entries[index].title)
        }
    }

    /// Removes the entry; what was nested below it moves up one level.
    func deleting(_ id: String) -> OutlineModel {
        changed { entries in
            guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
            let range = OutlineModel(origin: .user, entries: entries).subtree(at: index)
            for child in range.dropFirst() { entries[child].level -= 1 }
            entries.remove(at: index)
        }
    }

    func canIndent(_ id: String) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }), index > 0 else { return false }
        let range = subtree(at: index)
        let deepest = entries[range].map(\.level).max() ?? entries[index].level
        return entries[index].level <= entries[index - 1].level && deepest < Self.maxLevel
    }

    func canOutdent(_ id: String) -> Bool {
        entries.first(where: { $0.id == id }).map { $0.level > 0 } ?? false
    }

    /// One level deeper, with everything nested below it.
    func indenting(_ id: String) -> OutlineModel {
        guard canIndent(id), let index = entries.firstIndex(where: { $0.id == id }) else { return self }
        let range = subtree(at: index)
        return changed { entries in for position in range { entries[position].level += 1 } }
    }

    /// One level up, with everything nested below it.
    func outdenting(_ id: String) -> OutlineModel {
        guard canOutdent(id), let index = entries.firstIndex(where: { $0.id == id }) else { return self }
        let range = subtree(at: index)
        return changed { entries in for position in range { entries[position].level -= 1 } }
    }

    /// The entry at `from` with everything nested below it moved to before the entry now at `to` (`entries.count`: the
    /// end), as a list's drag does it. A place inside the moved part changes nothing.
    func moving(from: Int, to: Int) -> OutlineModel {
        guard entries.indices.contains(from) else { return self }
        let range = subtree(at: from)
        let target = min(max(to, 0), entries.count)
        if target >= range.lowerBound && target <= range.upperBound { return self }
        return changed { entries in
            let block = Array(entries[range])
            entries.removeSubrange(range)
            let at = target > range.lowerBound ? target - range.count : target
            entries.insert(contentsOf: block, at: at)
        }
    }

    /// The entry now leads to sheet `sheet`.
    func retargeting(_ id: String, to sheet: Int, sheets: [OutlineSheetRef]) -> OutlineModel {
        guard sheets.indices.contains(sheet) else { return self }
        return changed { entries in
            guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
            entries[index].sheet = sheets[sheet].id
            entries[index].page = sheets[sheet].page
            entries[index].position = sheet
        }
    }

    static func cleanTitle(_ title: String, fallback: String) -> String {
        let clean = title.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return String((clean.isEmpty ? fallback : clean).prefix(maxTitle))
    }

    // MARK: From the PDF and into it

    /// A node of a PDF's outline as read (OutlinePDF.swift): its title, the page (0-based) it leads to, its children.
    struct PDFNode: Equatable, Sendable {
        var title: String
        var page: Int?
        var children: [PDFNode]

        init(title: String, page: Int?, children: [PDFNode] = []) {
            self.title = title
            self.page = page
            self.children = children
        }
    }

    /// The PDF's outline as a table of contents (origin "pdf"): nesting deeper than `maxLevel` is put at `maxLevel`;
    /// an entry without a page leads to the page of the entry before it (or the first). Nil when it has no entries.
    static func fromPDF(_ nodes: [PDFNode], sheets: [OutlineSheetRef]) -> OutlineModel? {
        var entries: [OutlineEntry] = []
        var lastPage = 0
        func walk(_ nodes: [PDFNode], level: Int) {
            for node in nodes where entries.count < maxEntries {
                let page = node.page ?? lastPage
                lastPage = page
                let sheet = sheets.firstIndex(where: { $0.page == page })
                entries.append(OutlineEntry(title: cleanTitle(node.title, fallback: tr("Seite \(page + 1)")), level: min(level, maxLevel),
                                            sheet: sheet.map { sheets[$0].id }, page: page, position: sheet ?? 0))
                walk(node.children, level: level + 1)
            }
        }
        walk(nodes, level: 0)
        guard !entries.isEmpty else { return nil }
        return OutlineModel(origin: .pdf, entries: entries).normalized()
    }

    /// A node of the outline written into an exported PDF: its title, the page (1-based, of the export) it leads to.
    struct ExportNode: Equatable, Sendable {
        var title: String
        var page: Int
        var children: [ExportNode]
    }

    /// The tree written into an export: only entries whose sheet is in it (`pageOfSheet`: sheet position → first page
    /// of the export, 1-based; nil when not exported), their nesting made whole again after leaving some out.
    func exportTree(sheets: [OutlineSheetRef], pageOfSheet: (Int) -> Int?) -> [ExportNode] {
        var flat: [(level: Int, node: ExportNode)] = []
        var levelMap: [Int] = []   // stack of original levels of the kept ancestors
        for item in resolved(in: sheets) {
            guard let sheet = item.sheet, let page = pageOfSheet(sheet) else { continue }
            let original = item.entry.level
            while let last = levelMap.last, last >= original { levelMap.removeLast() }
            flat.append((levelMap.count, ExportNode(title: item.entry.title, page: page, children: [])))
            levelMap.append(original)
        }
        // Flat list with proper levels → tree.
        func build(_ start: inout Int, level: Int) -> [ExportNode] {
            var nodes: [ExportNode] = []
            while start < flat.count, flat[start].level >= level {
                if flat[start].level > level {
                    // Deeper than expected cannot happen after the stack above; be safe and attach.
                    let children = build(&start, level: flat[start].level)
                    if nodes.isEmpty { nodes.append(contentsOf: children) } else { nodes[nodes.count - 1].children += children }
                    continue
                }
                var node = flat[start].node
                start += 1
                node.children = build(&start, level: level + 1)
                nodes.append(node)
            }
            return nodes
        }
        var start = 0
        return build(&start, level: 0)
    }

    // MARK: Stored form

    var data: Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }

    /// Nil for anything that is not a table of contents.
    static func load(_ data: Data?) -> OutlineModel? {
        guard let data, !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(OutlineModel.self, from: data)
    }
}

/// outline.json in a document's folder.
enum OutlineStore {
    static let fileName = "outline.json"

    static func url(in directory: URL) -> URL { directory.appendingPathComponent(fileName) }

    /// The stored table of contents; nil when there is none or it cannot be read (never an error).
    static func load(in directory: URL) -> OutlineModel? {
        OutlineModel.load(try? Data(contentsOf: url(in: directory)))
    }

    /// The file's bytes as they are, for the copy with notes (nil: none, or not a table of contents).
    static func data(in directory: URL) -> Data? {
        guard let data = try? Data(contentsOf: url(in: directory)), OutlineModel.load(data) != nil else { return nil }
        return data
    }

    /// Written atomically.
    @discardableResult
    static func save(_ model: OutlineModel, in directory: URL) -> Bool {
        guard let data = model.data else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url(in: directory), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// The table of contents carried in a copy with notes, put into `directory` unless one is there already (the one on
    /// the device is never replaced). False when nothing was written.
    @discardableResult
    static func restore(_ data: Data?, into directory: URL) -> Bool {
        guard let data, OutlineModel.load(data) != nil,
              !FileManager.default.fileExists(atPath: url(in: directory).path) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url(in: directory), options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

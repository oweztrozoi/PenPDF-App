import Foundation

//  The templates kept on this iPad, in Application Support/PenPDF/templates/: a template of one's own is
//  `<id>.json` ({"id", "updated", "spec": the template}), a PDF template `<id>.pdf` beside `<id>.pdf.json`
//  ({"id", "name", "pages", "updated"}). The folder itself is the index: listed anew each time, so a file that
//  cannot be read is skipped and nothing else is lost. The built-in templates are not files (TemplateOptions).
//  Own templates (not PDFs) travel with penpdf-config.json to the other devices: at most `maxSynced`, each at most
//  `maxSyncedBytes` as text; the configuration's list replaces this iPad's when the configuration is the newer one.
//  Foundation only, so it is checked off the device.

struct TemplateEntry: Identifiable, Equatable {
    enum Kind: Equatable {
        case spec(TemplateSpec)
        /// A PDF kept as template, with its number of pages.
        case pdf(pages: Int)
    }

    var id: String
    var name: String
    var kind: Kind
    var updated: Date

    var spec: TemplateSpec? {
        if case let .spec(spec) = kind { return spec }
        return nil
    }
}

/// An own template as penpdf-config.json carries it.
struct ConfigTemplate: Equatable {
    var id: String
    var updated: Date?
    var spec: TemplateSpec
}

final class TemplateStore: @unchecked Sendable {
    static let maxSynced = 50
    static let maxSyncedBytes = 16 * 1024
    /// Most pages of a PDF template.
    static let maxPDFPages = 200
    /// Posted (on the main thread) after any change, so the configuration file takes it over.
    static let didChange = Notification.Name("PenPDF.templatesChanged")
    /// UserDefaults: the template of the last page inserted from one (its text), and whether it took the format of
    /// the page before it.
    static let lastPageKey = "templateLastPage"
    static let matchFormatKey = "templateMatchFormat"

    let directory: URL
    private let lock = NSLock()

    /// The template of the last page inserted from one, if it can be read.
    static var lastPageSpec: TemplateSpec? {
        guard let text = UserDefaults.standard.string(forKey: lastPageKey),
              case let .success(reading) = TemplateSpec.parse(text: text) else { return nil }
        return reading.spec
    }

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PenPDF", isDirectory: true).appendingPathComponent("templates", isDirectory: true)
    }

    static let shared = TemplateStore(directory: defaultDirectory)

    init(directory: URL) {
        self.directory = directory
    }

    /// An id usable as a file name: letters, digits and "-", 1…64 of them.
    static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" }
    }

    static func newID() -> String { UUID().uuidString }

    private func specURL(_ id: String) -> URL { directory.appendingPathComponent("\(id).json") }
    func pdfURL(_ id: String) -> URL { directory.appendingPathComponent("\(id).pdf") }
    private func pdfMetaURL(_ id: String) -> URL { directory.appendingPathComponent("\(id).pdf.json") }

    // MARK: Reading

    /// Every readable template, by name.
    func entries() -> [TemplateEntry] {
        lock.lock()
        defer { lock.unlock() }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var result: [TemplateEntry] = []
        for name in names {
            if name.hasSuffix(".pdf.json") {
                let id = String(name.dropLast(".pdf.json".count))
                guard Self.isValidID(id), FileManager.default.fileExists(atPath: pdfURL(id).path),
                      let meta = read(pdfMetaURL(id)) else { continue }
                let title = TemplateRead.cleanText(TemplateRead.string(meta["name"]) ?? "", limit: TemplateSpec.maxNameLength)
                let pages = Int(saturating: TemplateRead.number(meta["pages"]) ?? 1)
                result.append(TemplateEntry(id: id, name: title.isEmpty ? tr("PDF-Vorlage") : title,
                                            kind: .pdf(pages: min(max(pages, 1), Self.maxPDFPages)),
                                            updated: ConfigLogic.date(TemplateRead.string(meta["updated"])) ?? .distantPast))
            } else if name.hasSuffix(".json") {
                let id = String(name.dropLast(".json".count))
                guard Self.isValidID(id), let file = read(specURL(id)), let value = file["spec"],
                      case let .success(reading) = TemplateSpec.parse(value) else { continue }
                result.append(TemplateEntry(id: id, name: reading.spec.name, kind: .spec(reading.spec),
                                            updated: ConfigLogic.date(TemplateRead.string(file["updated"])) ?? .distantPast))
            }
        }
        return result.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    func entry(_ id: String) -> TemplateEntry? { entries().first { $0.id == id } }

    private func read(_ url: URL) -> JSONValue? {
        guard let data = try? Data(contentsOf: url), data.count <= TemplateSpec.maxInputBytes,
              let value = try? JSONDecoder().decode(JSONValue.self, from: data), case .object = value else { return nil }
        return value
    }

    // MARK: Changing

    /// Saves `spec` as a template of one's own (anew, or over the one with `id`).
    @discardableResult
    func save(_ spec: TemplateSpec, id: String? = nil, now: Date = Date()) throws -> TemplateEntry {
        let id = id.flatMap { Self.isValidID($0) ? $0 : nil } ?? Self.newID()
        let spec = spec.normalized
        try write(spec, id: id, updated: now)
        notify()
        return TemplateEntry(id: id, name: spec.name, kind: .spec(spec), updated: now)
    }

    private func write(_ spec: TemplateSpec, id: String, updated: Date) throws {
        lock.lock()
        defer { lock.unlock() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = JSONValue.object([JSONMember("id", .string(id)), JSONMember("updated", .string(ConfigLogic.isoString(updated))),
                                     JSONMember("spec", spec.json)])
        try Data(file.text(pretty: true).utf8).write(to: specURL(id), options: .atomic)
    }

    /// Keeps a PDF as a template: copied in, with its page count (worked out by the caller, which can open PDFs).
    @discardableResult
    func addPDF(from source: URL, name: String, pages: Int, now: Date = Date()) throws -> TemplateEntry {
        let id = Self.newID()
        let title = TemplateRead.cleanText(name, limit: TemplateSpec.maxNameLength)
        lock.lock()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: pdfURL(id))
            try writeMeta(id: id, name: title.isEmpty ? tr("PDF-Vorlage") : title, pages: pages, updated: now)
        } catch {
            try? FileManager.default.removeItem(at: pdfURL(id))
            lock.unlock()
            throw error
        }
        lock.unlock()
        notify()
        return TemplateEntry(id: id, name: title.isEmpty ? tr("PDF-Vorlage") : title,
                             kind: .pdf(pages: min(max(pages, 1), Self.maxPDFPages)), updated: now)
    }

    private func writeMeta(id: String, name: String, pages: Int, updated: Date) throws {
        let meta = JSONValue.object([JSONMember("id", .string(id)), JSONMember("name", .string(name)),
                                     JSONMember("pages", .number(Double(min(max(pages, 1), Self.maxPDFPages)))),
                                     JSONMember("updated", .string(ConfigLogic.isoString(updated)))])
        try Data(meta.text(pretty: true).utf8).write(to: pdfMetaURL(id), options: .atomic)
    }

    func rename(_ id: String, to name: String, now: Date = Date()) throws {
        let title = TemplateRead.cleanText(name, limit: TemplateSpec.maxNameLength)
        guard !title.isEmpty, let entry = entry(id) else { return }
        switch entry.kind {
        case var .spec(spec):
            spec.name = title
            try write(spec.normalized, id: id, updated: now)
        case let .pdf(pages):
            lock.lock()
            defer { lock.unlock() }
            try writeMeta(id: id, name: title, pages: pages, updated: now)
        }
        notify()
    }

    @discardableResult
    func duplicate(_ id: String, now: Date = Date()) throws -> TemplateEntry? {
        guard let entry = entry(id) else { return nil }
        let name = TemplateRead.cleanText(entry.name + tr(" (Kopie)"), limit: TemplateSpec.maxNameLength)
        switch entry.kind {
        case var .spec(spec):
            spec.name = name
            return try save(spec, now: now)
        case let .pdf(pages):
            return try addPDF(from: pdfURL(id), name: name, pages: pages, now: now)
        }
    }

    func delete(_ id: String) {
        guard Self.isValidID(id) else { return }
        lock.lock()
        for url in [specURL(id), pdfURL(id), pdfMetaURL(id)] { try? FileManager.default.removeItem(at: url) }
        lock.unlock()
        notify()
    }

    /// Counts every change made through this store, so that a reader can keep what it read until the next one.
    var generation: Int {
        lock.lock()
        defer { lock.unlock() }
        return changes
    }

    private var changes = 0

    private func notify() {
        lock.lock()
        changes += 1
        lock.unlock()
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }

    // MARK: Sync

    /// The own templates for penpdf-config.json: by name, at most `maxSynced`, each small enough.
    func synced() -> [ConfigTemplate] {
        var result: [ConfigTemplate] = []
        for entry in entries() {
            guard case let .spec(spec) = entry.kind, result.count < Self.maxSynced,
                  spec.json.text(pretty: false).utf8.count <= Self.maxSyncedBytes else { continue }
            result.append(ConfigTemplate(id: entry.id, updated: entry.updated == .distantPast ? nil : entry.updated, spec: spec))
        }
        return result
    }

    /// Makes this iPad's own templates the configuration's: written where they differ, removed where it has them no
    /// more, but of those only the ones in `removable` (nil: any; ConfigStore names the ones it sent or took before,
    /// so that one never sent stays). PDF templates stay as they are.
    func adopt(_ templates: [ConfigTemplate], removable: Set<String>? = nil) {
        let wanted = Dictionary(templates.prefix(Self.maxSynced).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var changed = false
        for entry in entries() {
            guard case let .spec(spec) = entry.kind else { continue }
            if let template = wanted[entry.id] {
                if template.spec != spec {
                    try? write(template.spec, id: entry.id, updated: template.updated ?? Date())
                    changed = true
                }
            } else if removable?.contains(entry.id) ?? true {
                lock.lock()
                try? FileManager.default.removeItem(at: specURL(entry.id))
                lock.unlock()
                changed = true
            }
        }
        let present = Set(entries().map(\.id))
        for template in templates.prefix(Self.maxSynced) where !present.contains(template.id) && Self.isValidID(template.id) {
            try? write(template.spec, id: template.id, updated: template.updated ?? Date())
            changed = true
        }
        if changed { notify() }
    }
}

extension ConfigTemplate {
    /// From the configuration file's list: entries without a valid id or template are left out, as are those past
    /// `TemplateStore.maxSynced` or larger than `maxSyncedBytes`; ids appear once.
    static func list(from value: Any?) -> [ConfigTemplate]? {
        guard let items = value as? [Any] else { return nil }
        var result: [ConfigTemplate] = []
        var ids = Set<String>()
        for item in items.prefix(TemplateStore.maxSynced * 4) {
            guard result.count < TemplateStore.maxSynced, let entry = item as? [String: Any],
                  let id = entry["id"] as? String, TemplateStore.isValidID(id), !ids.contains(id),
                  let json = JSONValue(any: entry["spec"]), json.text(pretty: false).utf8.count <= TemplateStore.maxSyncedBytes,
                  case let .success(reading) = TemplateSpec.parse(json) else { continue }
            ids.insert(id)
            result.append(ConfigTemplate(id: id, updated: ConfigLogic.date(entry["updated"]), spec: reading.spec))
        }
        return result
    }

    var configEntry: [String: Any] {
        var entry: [String: Any] = ["id": id, "spec": spec.json.any]
        if let updated { entry["updated"] = ConfigLogic.isoString(updated) }
        return entry
    }
}

// MARK: - New documents

enum TemplateNewDocument {
    static let pageRange = 1...50

    static func clampPages(_ pages: Int) -> Int { min(max(pages, pageRange.lowerBound), pageRange.upperBound) }

    /// The name offered: the template's name and today's date ("Kariert 25.11.2026").
    static func suggestedName(template: String, date: Date) -> String {
        let day = date.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year().locale(AppLanguage.locale))
        return TemplateRead.cleanText("\(template) \(day)", limit: 100)
    }

    /// The file the new PDF is staged as: the name without what a file name cannot hold, at most 100 characters,
    /// "Neues Dokument" when nothing is left; ".pdf" added.
    static func fileName(for name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|")
        var cleaned = String(String.UnicodeScalarView(TemplateRead.cleanText(name, limit: 200).unicodeScalars.map {
            forbidden.contains($0) ? "-" : $0
        }))
        cleaned = cleaned.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        if cleaned.lowercased().hasSuffix(".pdf") { cleaned = String(cleaned.dropLast(4)).trimmingCharacters(in: .whitespaces) }
        cleaned = String(cleaned.prefix(100)).trimmingCharacters(in: .whitespaces)
        return (cleaned.isEmpty ? tr("Neues Dokument") : cleaned) + ".pdf"
    }

    /// Which pages of a PDF template go into a new document, in order (0-based): the chosen page `count` times, or
    /// the whole template once.
    static func pdfPages(templatePages: Int, chosen: Int, count: Int, whole: Bool) -> [Int] {
        let total = min(max(templatePages, 1), TemplateStore.maxPDFPages)
        if whole { return Array(0..<total) }
        return Array(repeating: min(max(chosen, 0), total - 1), count: clampPages(count))
    }
}

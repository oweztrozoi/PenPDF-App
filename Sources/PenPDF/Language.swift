import Foundation

//  The language of the app (Foundation only). The code holds every text in German, inside `tr("…")`; that German text
//  is the key of its translation. English comes with the app (Sprachen/en.json, the same pairs the AI gets when the
//  user has a further language made, LanguageAI.swift), languages of the user's own lie in LanguageStore. A text
//  without a translation shows in English, and in German where even that is missing.
//
//  What is *not* translated: what is written into files or read back from them (file names such as
//  "… (Notizen).pdf", the fixed sticker packs, keys), the self test and the diagnostics. The requests to an AI are no
//  texts of this table: they come in German and in English (EnglishPrompts.swift).
//  Sprachen/pruefen.py compares the texts of the code with Sprachen/en.json.

/// A text as the code holds it: the German words, and what is put into them. `"\(n) Seiten"` has the key "{1} Seiten";
/// a translation may put the numbers in another order.
struct Phrase: ExpressibleByStringInterpolation {
    struct StringInterpolation: StringInterpolationProtocol {
        fileprivate var key: String
        fileprivate var values: [String] = []

        init(literalCapacity: Int, interpolationCount: Int) {
            key = ""
            key.reserveCapacity(literalCapacity + interpolationCount * 3)
            values.reserveCapacity(interpolationCount)
        }

        mutating func appendLiteral(_ literal: String) { key += literal }

        mutating func appendInterpolation<Value>(_ value: Value) {
            values.append(String(describing: value))
            key += "{\(values.count)}"
        }
    }

    let key: String
    let values: [String]

    init(stringLiteral value: String) { (key, values) = (value, []) }

    init(stringInterpolation: StringInterpolation) { (key, values) = (stringInterpolation.key, stringInterpolation.values) }

    /// `text` with the values in place of "{1}", "{2}" …; a number without a value stays as it is.
    static func fill(_ text: String, with values: [String]) -> String {
        guard !values.isEmpty else { return text }
        var result = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "{") {
            result += rest[..<open]
            let inner = rest[rest.index(after: open)...]
            if let close = inner.firstIndex(of: "}"), let number = Int(inner[..<close]), values.indices.contains(number - 1) {
                result += values[number - 1]
                rest = inner[inner.index(after: close)...]
            } else {
                result.append("{")
                rest = inner
            }
        }
        return result + rest
    }

    /// The numbers in `text` that stand for a value, sorted: a translation must hold the same ones as its original.
    static func slots(in text: String) -> [Int] {
        var found: [Int] = []
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "{") {
            rest = rest[rest.index(after: open)...]
            if let close = rest.firstIndex(of: "}"), !rest[..<close].isEmpty, rest[..<close].allSatisfy({ $0.isASCII && $0.isNumber }),
               let number = Int(rest[..<close]) {
                found.append(number)
                rest = rest[rest.index(after: close)...]
            }
        }
        return found.sorted()
    }
}

/// `phrase` in the language of the app. From any thread.
func tr(_ phrase: Phrase) -> String {
    Phrase.fill(AppLanguage.active.text(phrase.key), with: phrase.values)
}

/// One text in German and in English, as Sprachen/en.json holds it.
struct LanguagePair: Codable, Equatable, Sendable {
    var de: String
    var en: String
}

enum AppLanguage {
    /// UserDefaults and the configuration file: "system", "de", "en" or the id of a language of one's own ("own:…").
    static let key = "appLanguage"
    static let system = "system"
    static let german = "de"
    static let english = "en"
    static let ownPrefix = "own:"

    /// The language texts are shown in right now.
    struct Active: Sendable {
        /// "de", "en" or "own:…"; never "system".
        var id: String
        /// Its code ("de", "en", "tr"); nil for one the system does not know.
        var code: String?
        /// What it is called in German, for the requests to an AI ("Deutsch", "Englisch", "Türkisch").
        var germanName: String
        /// The translations by German text, the language's own first; empty for German.
        var tables: [[String: String]] = []

        /// The name as its speakers read it.
        var ownName: String { id == "de" ? "Deutsch" : id == "en" ? "English" : germanName }

        func text(_ german: String) -> String {
            for table in tables { if let text = table[german] { return text } }
            return german
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var current: Active?
    /// English, read once.
    nonisolated(unsafe) private static var englishPairs: [LanguagePair]?
    /// Where Sprachen/en.json lies; the tests put their own place here.
    nonisolated(unsafe) static var englishURL: URL? = Bundle.main.url(forResource: "en", withExtension: "json")
    nonisolated(unsafe) static var store = LanguageStore(directory: LanguageStore.defaultDirectory)

    static var active: Active {
        lock.lock()
        defer { lock.unlock() }
        if let current { return current }
        let loaded = load(UserDefaults.standard.string(forKey: key))
        current = loaded
        return loaded
    }

    /// Every text of the app in German and English, in the order of the code.
    static var pairs: [LanguagePair] {
        lock.lock()
        defer { lock.unlock() }
        return readPairs()
    }

    private static func readPairs() -> [LanguagePair] {
        if let englishPairs { return englishPairs }
        let pairs = englishURL.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([LanguagePair].self, from: $0) } ?? []
        englishPairs = pairs
        return pairs
    }

    /// The choice as it may be stored; anything else is "system".
    static func valid(_ choice: String?) -> String {
        guard let choice else { return system }
        if [german, english].contains(choice) { return choice }
        if choice.hasPrefix(ownPrefix), LanguageStore.isValidID(String(choice.dropFirst(ownPrefix.count))) { return choice }
        return system
    }

    /// The languages of the iPad; the tests put their own here.
    nonisolated(unsafe) static var preferred: [String] = Locale.preferredLanguages

    /// German on an iPad in German, English on any other.
    static func systemLanguage() -> String {
        (preferred.first ?? german).lowercased().hasPrefix("de") ? german : english
    }

    private static func load(_ choice: String?) -> Active {
        let choice = valid(choice)
        if choice.hasPrefix(ownPrefix), let own = store.language(String(choice.dropFirst(ownPrefix.count))) {
            return Active(id: choice, code: own.code, germanName: own.name, tables: [own.texts, englishTable()])
        }
        // "system", and a language that is not (or not yet) on this iPad.
        let id = [german, english].contains(choice) ? choice : systemLanguage()
        return id == german ? Active(id: german, code: "de", germanName: "Deutsch")
            : Active(id: english, code: "en", germanName: "Englisch", tables: [englishTable()])
    }

    private static func englishTable() -> [String: String] {
        Dictionary(readPairs().map { ($0.de, $0.en) }, uniquingKeysWith: { first, _ in first })
    }

    /// Reads the choice and the texts anew: after a choice, an own language written or deleted, and after the
    /// configuration file brought another choice. True when the app now speaks another language or other words.
    @discardableResult
    static func reload() -> Bool {
        lock.lock()
        let before = current
        let loaded = load(UserDefaults.standard.string(forKey: key))
        current = loaded
        lock.unlock()
        return before?.id != loaded.id || before?.tables != loaded.tables
    }

    static var isGerman: Bool { active.id == german }

    /// Dates and numbers in the app's language: the iPad's own way of writing them where it speaks that language,
    /// else the language's, and for English on a foreign iPad the European one (day before month, 24 hours).
    static var locale: Locale {
        let code = active.code
        if code == german { return Locale(identifier: "de") }
        guard let code else { return .current }
        if Locale.current.identifier.lowercased().hasPrefix(code) { return .current }
        return Locale(identifier: code == english ? "en_GB" : code)
    }

    /// What SwiftUI writes dates and numbers of its own with: the iPad's locale as long as it speaks the app's language.
    static var viewLocale: Locale {
        guard let code = active.code else { return .current }
        return Locale.current.identifier.lowercased().hasPrefix(code) ? .current : locale
    }

    /// A formatter for a date: German in the app's own pattern, any other language with the same parts in its own order.
    static func formatter(_ german: String, other parts: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        if isGerman { formatter.dateFormat = german } else { formatter.setLocalizedDateFormatFromTemplate(parts) }
        return formatter
    }

    // MARK: What an AI is told

    /// A request's words: German when the app speaks German, else English (EnglishPrompts), also for a language of
    /// one's own, whose answer `answerRule` asks for.
    static func prompt(_ german: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
        isGerman ? german() : english()
    }

    /// "English", or a language of one's own as a clause of an English sentence.
    private static var answerLanguage: String { active.id == english ? "English" : "the language “\(active.germanName)”" }

    /// The last sentence of a request whose answer the user reads.
    static var answerRule: String {
        if isGerman { return "Antworte auf Deutsch." }
        if active.id == english { return "Answer in English." }
        return "Answer in \(answerLanguage): everything the person reads is in this language, including the text fields in the JSON "
            + "and the lettering in sketches. Field names and codes stay as they are."
    }

    /// `what` (an English clause that ends where "in English" follows) as a further sentence of a request; nothing in
    /// German, where the request's own language says enough.
    static func note(_ what: String) -> String { isGerman ? "" : "\n\n\(what) in \(answerLanguage)." }

    // MARK: Changing it

    /// Posted on the main thread when the app speaks another language, or its own one has new words.
    static let didChange = Notification.Name("PenPDF.languageChanged")

    /// Takes `choice` ("system", "de", "en", "own:…") from now on.
    static func choose(_ choice: String, in defaults: UserDefaults = .standard) {
        defaults.set(valid(choice), forKey: key)
        refresh()
    }

    /// Reads choice and texts anew and says so where that changed anything.
    static func refresh() {
        guard reload() else { return }
        if Thread.isMainThread {
            NotificationCenter.default.post(name: didChange, object: nil)
        } else {
            DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: nil) }
        }
    }
}

// MARK: - Languages of one's own

/// A language made by an AI (or read from a file): the translations by German text.
struct OwnLanguage: Codable, Equatable, Identifiable, Sendable {
    var id: String
    /// As the user typed it: "Türkisch".
    var name: String
    var code: String?
    var updated: Date
    var texts: [String: String]

    /// Texts of the app it has no translation for (they show in English).
    func missing(of pairs: [LanguagePair]) -> [LanguagePair] { pairs.filter { texts[$0.de] == nil } }
}

/// The own languages, a file each ("<id>.json"). The same form goes out and comes in as a file to pass on.
final class LanguageStore: @unchecked Sendable {
    static let formatKey = "penpdf_language"
    static let version = 1
    static let maxBytes = 4 * 1024 * 1024
    static let maxNameLength = 40
    static let maxTextLength = 8000

    let directory: URL
    private let lock = NSLock()

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PenPDF", isDirectory: true).appendingPathComponent("languages", isDirectory: true)
    }

    init(directory: URL) { self.directory = directory }

    static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }
    }

    private func url(_ id: String) -> URL { directory.appendingPathComponent("\(id).json") }

    /// By name.
    func languages() -> [OwnLanguage] {
        lock.lock()
        defer { lock.unlock() }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.compactMap { read(String($0.dropLast(5))) }
            .sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    func language(_ id: String) -> OwnLanguage? {
        lock.lock()
        defer { lock.unlock() }
        return read(id)
    }

    private func read(_ id: String) -> OwnLanguage? {
        guard Self.isValidID(id), let data = try? Data(contentsOf: url(id)), var language = Self.decode(data) else { return nil }
        language.id = id
        return language
    }

    func save(_ language: OwnLanguage) throws {
        guard Self.isValidID(language.id) else { return }
        lock.lock()
        defer { lock.unlock() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.encode(language).write(to: url(language.id), options: .atomic)
    }

    func delete(_ id: String) {
        guard Self.isValidID(id) else { return }
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: url(id))
    }

    // MARK: The file

    static func encode(_ language: OwnLanguage) throws -> Data {
        var object: [String: Any] = [formatKey: version, "id": language.id, "name": language.name,
                                     "updated": ISO8601DateFormatter().string(from: language.updated), "texts": language.texts]
        if let code = language.code { object["code"] = code }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
    }

    /// A file of a language, one's own or somebody else's: only texts with the same placeholders as their German
    /// original are taken. Nil for anything that is none.
    static func decode(_ data: Data) -> OwnLanguage? {
        guard data.count <= maxBytes, let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              object[formatKey] != nil, let raw = object["texts"] as? [String: Any] else { return nil }
        let name = cleanName(object["name"] as? String ?? "")
        guard !name.isEmpty else { return nil }
        var texts: [String: String] = [:]
        for (german, value) in raw {
            if let text = value as? String, let fitted = fit(text, to: german) { texts[german] = fitted }
        }
        let code = (object["code"] as? String).flatMap { $0.count <= 12 && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0 == "-" || $0 == "_") } && !$0.isEmpty ? $0 : nil }
        let id = object["id"] as? String ?? ""
        return OwnLanguage(id: isValidID(id) ? id : UUID().uuidString, name: name, code: code,
                           updated: (object["updated"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) } ?? .distantPast, texts: texts)
    }

    /// A name on one line, at most 40 characters, without characters that could turn a line around.
    static func cleanName(_ name: String) -> String {
        let visible = String(String.UnicodeScalarView(name.unicodeScalars.map {
            $0.properties.generalCategory == .control || $0.properties.generalCategory == .format || $0.properties.isWhitespace ? " " : $0
        }))
        return String(visible.split(separator: " ").joined(separator: " ").prefix(maxNameLength)).trimmingCharacters(in: .whitespaces)
    }

    /// `text` as a translation of `german`: the same white space around it, and nil when it is empty, far too long or
    /// its placeholders are not those of the original.
    static func fit(_ text: String, to german: String) -> String? {
        let core = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty, core.count <= maxTextLength, Phrase.slots(in: core) == Phrase.slots(in: german) else { return nil }
        let lead = german.prefix { $0.isWhitespace }
        let trail = german.count == lead.count ? "" : String(german.reversed().prefix { $0.isWhitespace }.reversed())
        return lead + core + trail
    }

    /// The code of the language the user typed ("Türkisch", "turkish", "Türkçe", "tr"); nil for one the system has none
    /// for ("Plattdeutsch"), which is fine, too.
    static func code(for name: String) -> String? {
        let wanted = cleanName(name).lowercased()
        guard !wanted.isEmpty else { return nil }
        let german = Locale(identifier: "de"), english = Locale(identifier: "en")
        for code in Locale.LanguageCode.isoLanguageCodes.map(\.identifier) where code.count == 2 {
            if code == wanted || german.localizedString(forLanguageCode: code)?.lowercased() == wanted
                || english.localizedString(forLanguageCode: code)?.lowercased() == wanted
                || Locale(identifier: code).localizedString(forLanguageCode: code)?.lowercased() == wanted { return code }
        }
        return nil
    }
}

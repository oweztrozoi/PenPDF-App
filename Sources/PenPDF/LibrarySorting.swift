import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  The library sorted into its own folders by Claude, with as few tokens as possible: one request for the whole
//  library (batches of 400 documents above that, sharing the folders decided so far), each document one short line
//  (a number, its name, its folder, where its original lies, the start of page 1), the answer a list of folders with
//  the numbers that go into each (no names repeated, so few output tokens), Haiku at the lowest strength without
//  thinking. The answer is checked hard (`read`): whatever is not clearly usable keeps its folder. The same task goes
//  as one text to the clipboard for an ordinary Claude chat ("Sortieren per Copy-and-paste"), and the chat's answer
//  comes back through the same check. A new document is filed with one tiny request of the same kind (`AutoFiler`).
//  Sent are only the names, the folders and the start of page 1, with e-mail addresses, links and long IDs taken out:
//  no Drive IDs, no key, no account. Foundation only; the tests run it against the stand-in Claude API.

enum LibrarySorting {
    static let defaultModel = "claude-haiku-5-5"
    static let defaultEffort = "low"
    /// The deepest folder a document may be put into.
    static let maxDepth = 3
    /// Documents of a burst the automatic filing collects into one run (`AutoFiler`); the run itself goes in
    /// blocks (`blockSize`, SortingBlocks.swift).
    static let batchSize = 400
    /// Characters of the start of page 1 sent along (more are kept on the document).
    static let textLength = 300
    static let keptTextLength = 600
    static let nameLength = 120

    /// One document as Claude sees it, by its number.
    struct Entry: Codable, Equatable, Sendable {
        var index: Int
        var id: UUID
        var name: String
        /// Its folder now ([] the top).
        var folder: [String]
        /// Where its original lies, as the default rule names it (LibraryTree.defaultFolder); [] when not known.
        var origin: [String]
        var text: String
    }

    /// What was asked: the documents by number, the folders there were. Kept until the answer comes (the chat's may
    /// come after the app was gone).
    struct Snapshot: Codable, Equatable, Sendable {
        var entries: [Entry]
        var folders: [[String]]
        /// The short code a request copied for a chat carries and its answer must give back (`chatPrompt`); nil for
        /// the API, whose answer belongs to its request anyway.
        var requestID: String?
    }

    /// A code for one copied request: the six digits of ClipboardAnswer, so that the clipboard's answer is found
    /// by the same code.
    static func newRequestID() -> String { ClipboardAnswer.newCode() }

    /// Folder names as they are sent: scrubbed like the documents' names (`clean`); a name that changes gets a
    /// number of its own ("Rechnung [E-Mail] #1"), so that an answer naming it is read back to the folder it stands
    /// for.
    struct Aliases {
        private(set) var shown: [String: String] = [:]
        private(set) var real: [String: String] = [:]

        init(_ paths: [[String]]) {
            for name in Set(paths.joined()).sorted() {
                let cleaned = LibrarySorting.clean(name, limit: LibrarySorting.nameLength)
                guard cleaned != name else { continue }
                let alias = "\(cleaned) #\(real.count + 1)"
                shown[name] = alias
                real[alias] = name
            }
        }

        init(_ snapshot: Snapshot) { self.init(snapshot.folders + snapshot.entries.map(\.folder)) }

        func show(_ path: [String]) -> [String] { path.map { shown[$0] ?? $0 } }

        /// A name from an answer: the folder an alias stands for, else the name as it is.
        func read(_ item: Any) -> Any { (item as? String).flatMap { real[$0] } ?? item }
    }

    /// A document to move.
    struct Move: Codable, Equatable, Identifiable, Sendable {
        var id: UUID
        var name: String
        var from: [String]
        var to: [String]
    }

    /// Why a document keeps its folder.
    enum Reason: Error, Equatable, Sendable {
        case missing
        case duplicate
        case invalidName(String)
        case tooDeep
        /// Spelt like a folder there except in case: it would merge two folders the answer tells apart.
        case caseClash(String)
        /// Its folder would be one more new folder than a run may make (`maxNewFolders`).
        case folderLimit
        /// Its block got no usable answer (the reason).
        case notSorted(String)

        var text: String {
            switch self {
            case .missing: return tr("nicht in der Antwort")
            case .duplicate: return tr("mehrfach in der Antwort")
            case let .invalidName(name): return tr("„\(name)“ geht als Ordnername nicht")
            case .tooDeep: return tr("Ordner tiefer als \(LibrarySorting.maxDepth) Ebenen")
            case let .caseClash(name): return tr("„\(name)“ unterscheidet sich von einem Ordner nur in Groß-/Kleinschreibung")
            case .folderLimit: return tr("mehr als \(LibrarySorting.maxNewFolders) neue Ordner in einem Lauf")
            case let .notSorted(why): return tr("nicht sortiert: \(why)")
            }
        }
    }

    struct Kept: Equatable, Sendable {
        var id: UUID
        var name: String
        var reason: Reason
    }

    /// What an answer proposes, checked.
    struct Proposal: Equatable, Sendable {
        var moves: [Move] = []
        /// Documents that stay where they are because the answer has nothing usable for them.
        var kept: [Kept] = []
        /// Numbers the answer gave that no document has.
        var unknown: [Int] = []
        /// Folders the moves make, as spelt.
        var newFolders: [[String]] = []
        /// Documents the answer leaves where they are.
        var unchanged = 0
        /// Blocks asked in all, and those without a usable answer (their documents in `kept`, `notSorted`).
        var blocks = 1
        var failedBlocks: [Int] = []

        mutating func append(_ other: Proposal) {
            moves += other.moves
            kept += other.kept
            unknown += other.unknown
            failedBlocks += other.failedBlocks
            for path in other.newFolders where !newFolders.contains(where: { FolderName.keys($0) == FolderName.keys(path) }) {
                newFolders.append(path)
            }
            unchanged += other.unchanged
        }
    }

    /// An answer that cannot be used at all.
    enum Problem: Error, Equatable, Sendable {
        case empty
        case noJSON
        case truncated
        case wrongShape
        /// No number in it belongs to the list asked about.
        case foreignNumbers
        /// The copied request itself, pasted back instead of the chat's answer.
        case ownRequest
        /// The answer gives another request's code: an answer to an earlier copy.
        case otherRequest(String)
        /// The answer does not give the request's code.
        case missingRequest(String)

        var message: String {
            switch self {
            case .empty:
                return tr("Es ist nichts da: Kopiere zuerst Claudes Antwort.")
            case .noJSON:
                return tr("In der Antwort steht kein JSON. Bitte Claude, nur mit dem JSON zu antworten, wie am Ende der kopierten Anfrage beschrieben.")
            case .truncated:
                return tr("Die Antwort bricht mitten im JSON ab. Kopiere die ganze Antwort oder bitte Claude, sie vollständig zu wiederholen.")
            case .wrongShape:
                return tr("Das JSON hat nicht die erwartete Form {\"anfrage\": …, \"folders\": [{\"path\": [\"…\"], \"docs\": [1, 2]}]}.")
            case .foreignNumbers:
                return tr("Keine Nummer in der Antwort gehört zur kopierten Liste. Gehört die Antwort zu einer älteren Anfrage? Kopiere die Anfrage neu.")
            case .ownRequest:
                return tr("Das ist die kopierte Anfrage selbst. Füge sie in einen Claude-Chat ein und kopiere dann Claudes Antwort.")
            case let .otherRequest(code):
                return tr("Die Antwort gehört zu einer anderen Anfrage (Kennung „\(code)“). Kopiere Claudes Antwort auf die zuletzt kopierte Anfrage oder kopiere die Anfrage neu.")
            case let .missingRequest(code):
                return tr("In der Antwort fehlt die Kennung „\(code)“ dieser Anfrage. Kopiere die ganze Antwort oder bitte Claude, das JSON mit \"anfrage\": \"\(code)\" zu wiederholen.")
            }
        }
    }

    // MARK: What is sent

    /// Things in names and page text that are nothing Claude needs, nor anything to send: e-mail addresses, links,
    /// API keys, long IDs (letters and digits mixed, like Drive's).
    private static let scrubbed: [(pattern: String, replacement: String)] = [
        ("[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)*\\.[A-Za-z]{2,}", "[E-Mail]"),
        ("(?i)\\b(https?://|www\\.)\\S+", "[Link]"),
        ("sk-ant-[A-Za-z0-9_-]+", "[Schlüssel]"),
        ("(?<![A-Za-z0-9_-])(?=[A-Za-z0-9_-]*[0-9])(?=[A-Za-z0-9_-]*[A-Za-z])[A-Za-z0-9_-]{20,}(?![A-Za-z0-9_-])", "[ID]"),
    ]

    /// White space and control characters as single spaces, invisible format characters left out, at most `limit`
    /// characters.
    static func collapse(_ raw: String, limit: Int) -> String {
        let text = FolderName.visible(raw).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.count > limit ? String(text.prefix(limit)).trimmingCharacters(in: .whitespaces) : text
    }

    /// A name or a text as it is sent: scrubbed (`scrubbed`), collapsed, cut to `limit` characters.
    static func clean(_ raw: String, limit: Int) -> String {
        var text = raw
        for (pattern, replacement) in scrubbed {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return collapse(text, limit: limit)
    }

    /// A document's entry.
    static func entry(_ doc: Doc, index: Int) -> Entry {
        Entry(index: index, id: doc.id, name: clean(doc.name, limit: nameLength), folder: LibraryTree.folder(of: doc),
              origin: doc.location.map { LibraryTree.defaultFolder(for: $0) }.map { $0.map { clean($0, limit: nameLength) } } ?? [],
              text: clean(doc.firstPageText ?? "", limit: textLength))
    }

    /// The documents by number (sorted by folder and name, so that what belongs together stands together) and the
    /// folders there are.
    static func snapshot(of docs: [Doc], folders: [[String]]) -> Snapshot {
        let sorted = docs.sorted { a, b in
            let (x, y) = (FolderName.keys(LibraryTree.folder(of: a)).joined(separator: "/"), FolderName.keys(LibraryTree.folder(of: b)).joined(separator: "/"))
            if x != y { return x < y }
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id.uuidString < b.id.uuidString : order == .orderedAscending
        }
        return Snapshot(entries: sorted.enumerated().map { entry($0.element, index: $0.offset + 1) }, folders: folders)
    }

    /// One document as one line: number, name, folder (as `aliases` sends it), origin ("=" when it is the folder,
    /// "-" when there is none), start of page 1; a tab between.
    static func line(_ entry: Entry, aliases: Aliases = Aliases([[String]]())) -> String {
        let folder = entry.folder.isEmpty ? "-" : aliases.show(entry.folder).joined(separator: "/")
        let origin = entry.origin.isEmpty ? "-" : FolderName.keys(entry.origin) == FolderName.keys(entry.folder) ? "=" : entry.origin.joined(separator: "/")
        return [String(entry.index), entry.name, folder, origin, entry.text.isEmpty ? "-" : entry.text].joined(separator: "\t")
    }

    static func folderList(_ folders: [[String]], aliases: Aliases = Aliases([[String]]())) -> String {
        folders.isEmpty ? AppLanguage.prompt("(noch keine)", "(none yet)") : folders.map { aliases.show($0).joined(separator: "/") }.joined(separator: "\n")
    }

    static var rules: String { AppLanguage.prompt(germanRules, EnglishPrompts.sortingRules(maxDepth: maxDepth, maxNewFolders: maxNewFolders)) }
    private static let germanRules = """
    Du ordnest die PDF-Bibliothek eines Studenten in Ordner: Vorlesungsunterlagen wie Skripten, Folien, \
    Übungsblätter, Prüfungen.
    - Ordne nach Lehrveranstaltung oder Fach, darunter nach Art (Übungen, Skripten, Prüfungen …), aber nur, wo es \
    genug Dokumente dafür gibt (etwa vier oder mehr).
    - Wenige, klare Ordner, höchstens \(maxDepth) Ebenen tief, kurze Namen (ein bis drei Wörter, kein „/“).
    - Bevorzuge die vorhandenen Ordner (auch die in diesem Lauf schon neu vorgeschlagenen) und nutze sie in genau \
    ihrer Schreibweise.
    - Einen neuen Ordner nur, wenn mindestens zwei Dokumente hineinpassen oder klar ein eigenes Fach oder Thema \
    vorliegt; höchstens \(maxNewFolders) neue Ordner im ganzen Lauf.
    - Neue Ordner im Stil der vorhandenen benennen (Sprache, Schreibweise, Abkürzungen, Nummern). Keine \
    Beinahe-Doppelten: nicht „Übung“ neben „Übungen“, „mathe“ neben „Mathe“, „Mech“ neben „Mechanik“.
    - Jede Nummer genau einmal. Erfinde keine Nummern. Im Zweifel bleibt ein Dokument in seinem jetzigen Ordner \
    (gib diesen an): lieber unsortiert als falsch einsortiert.
    - Dokumente werden nicht umbenannt.
    """

    /// What new folders are called where the library shows no language of its own yet; nothing in German.
    private static var folderLanguage: String { AppLanguage.note("Where there are no folders yet whose language you could follow, name new ones") }

    static var systemPrompt: String {
        rules + folderLanguage + AppLanguage.prompt("""

        Antwort: {"folders": [{"path": ["Fach", "Art"], "docs": [Nummern]}]}; path [] ist die oberste Ebene.
        """, EnglishPrompts.sortingForm)
    }

    /// The line that heads the documents of a request; a pasted text with it is the request, not an answer.
    static var documentsHeading: String { AppLanguage.prompt(germanHeading, EnglishPrompts.sortingHeading) }
    private static let germanHeading = "Dokumente, je Zeile: Nummer, Name, Ordner, Herkunft (= wie Ordner), Anfang von Seite 1; Tabulator dazwischen, - für leer:"

    /// The documents of one request and the folders there are. `block`: which block of how many, and how many
    /// folders the blocks before it made new (said only when the run has more than one).
    static func request(_ snapshot: Snapshot, block: (number: Int, of: Int, newSoFar: Int)? = nil) -> String {
        let aliases = Aliases(snapshot)
        var head = ""
        if let block, block.of > 1 {
            head = AppLanguage.prompt("Block \(block.number) von \(block.of) der Bibliothek. Neue Ordner in diesem Lauf bisher: \(block.newSoFar) von höchstens \(maxNewFolders) (sie stehen schon unter „Ordner“).\n\n",
                                      EnglishPrompts.sortingBlock(block.number, of: block.of, newSoFar: block.newSoFar, maxNewFolders: maxNewFolders))
        }
        return head + """
        \(AppLanguage.prompt("Ordner:", "Folders:"))
        \(folderList(snapshot.folders, aliases: aliases))

        \(documentsHeading)
        \(snapshot.entries.map { line($0, aliases: aliases) }.joined(separator: "\n"))
        """
    }

    /// The whole task as one text for an ordinary Claude chat, with the answer's form spelt out: the request's code
    /// first (`requestID`), the form with placeholders that are no JSON, so that nothing but Claude's answer reads.
    static func chatPrompt(_ snapshot: Snapshot) -> String {
        let code = snapshot.requestID ?? ""
        return rules + folderLanguage + "\n\n" + request(snapshot) + AppLanguage.prompt("""


        Antworte ausschließlich mit einem JSON-Objekt, ohne Text davor oder danach, weil die Antwort von einem \
        Programm gelesen wird. Darin zuerst die Kennung dieser Anfrage, "anfrage": "\(code)", dann "folders": die \
        Ordner, jeder mit "path" (die Namen von oben nach unten, [] ist die oberste Ebene) und "docs" (die Nummern \
        der Dokumente darin). Jede Nummer kommt genau einmal vor. Die Form, mit Platzhaltern in spitzen Klammern:

        {"anfrage": "\(code)", "folders": [{"path": [<Ordner>, <Unterordner>], "docs": [<Nummer>, <Nummer>]}]}
        """, EnglishPrompts.sortingChatForm(code)) + (code.isEmpty ? "" : ClipboardAnswer.promptSuffix(code))
    }

    static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "folders": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "array", "items": ["type": "string"]],
                        "docs": ["type": "array", "items": ["type": "integer"]],
                    ],
                    "required": ["path", "docs"],
                    "additionalProperties": false,
                ] as [String: Any],
            ] as [String: Any],
        ],
        "required": ["folders"],
        "additionalProperties": false,
    ]

    /// About how many tokens a text costs: German names and text come to roughly 3.5 characters a token.
    static func tokens(_ text: String) -> Int { Int((Double(text.unicodeScalars.count) / 3.5).rounded(.up)) }

    /// The documents of a snapshot in blocks of at most `size`, as even as can be: sizes differ by one at most, so
    /// no last block of one or two.
    static func batches(_ entries: [Entry], size: Int = blockSize) -> [[Entry]] {
        let size = max(size, 1)
        guard entries.count > size else { return [entries] }
        let count = (entries.count + size - 1) / size
        let base = entries.count / count, larger = entries.count % count
        var blocks: [[Entry]] = []
        var start = 0
        for number in 0..<count {
            let length = base + (number < larger ? 1 : 0)
            blocks.append(Array(entries[start..<start + length]))
            start += length
        }
        return blocks
    }

    /// What sorting the library costs, before it is sent: documents, and tokens in and out (the answer: a few per
    /// document and per folder).
    static func estimate(_ snapshot: Snapshot, size: Int = blockSize) -> (documents: Int, tokens: Int) {
        var total = 0
        for batch in batches(snapshot.entries, size: size) {
            let part = Snapshot(entries: batch, folders: snapshot.folders)
            total += tokens(systemPrompt) + tokens(request(part)) + 80
            total += 20 + batch.count * 2 + max(8, snapshot.folders.count / 2) * 12
        }
        return (snapshot.entries.count, total)
    }

    // MARK: Reading an answer

    /// The JSON in an answer copied out of a chat: in a code block or bare, with text around it, trailing commas
    /// and typographic quotes as delimiters forgiven.
    static func extractJSON(_ raw: String) -> Result<Any, Problem> {
        let text = raw.replacingOccurrences(of: "\u{FEFF}", with: "").replacingOccurrences(of: "\u{200B}", with: "")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failure(.empty) }
        var candidates: [String] = []
        if let fence = try? NSRegularExpression(pattern: "```[A-Za-z]*[ \\t]*\\r?\\n?([\\s\\S]*?)```") {
            let range = NSRange(text.startIndex..., in: text)
            for match in fence.matches(in: text, range: range) {
                if let inner = Range(match.range(at: 1), in: text) { candidates.append(String(text[inner])) }
            }
        }
        candidates.append(text)
        var first: Any?
        var open = false
        for candidate in candidates {
            let (spans, unclosed) = jsonSpans(candidate)
            open = open || unclosed
            for span in spans {
                guard let value = parse(span) else { continue }
                if looksLikeAnswer(value) { return .success(value) }
                if first == nil { first = value }
            }
        }
        if let first { return .success(first) }
        return .failure(open ? .truncated : .noJSON)
    }

    /// The outermost {…} and […] in a text, in order (strings respected), and whether one was left open.
    private static func jsonSpans(_ text: String) -> (spans: [String], unclosed: Bool) {
        var spans: [String] = []
        var depth = 0
        var start: String.Index?
        var inString = false, escaped = false
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if inString {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
            } else if character == "\"" {
                if depth > 0 { inString = true }
            } else if character == "{" || character == "[" {
                if depth == 0 { start = index }
                depth += 1
            } else if character == "}" || character == "]" {
                if depth > 0 {
                    depth -= 1
                    if depth == 0, let begin = start {
                        spans.append(String(text[begin...index]))
                        start = nil
                    }
                }
            }
            index = text.index(after: index)
        }
        return (spans, depth > 0)
    }

    private static func parse(_ json: String) -> Any? {
        var attempts = [json]
        // Trailing commas, as people (and chats) write them.
        let trimmed = json.replacingOccurrences(of: ",\\s*([}\\]])", with: "$1", options: .regularExpression)
        attempts.append(trimmed)
        // Typographic quotes as delimiters, where no plain ones are.
        if !json.contains("\"") {
            attempts.append(trimmed.replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\""))
        }
        for attempt in attempts {
            if let value = try? JSONSerialization.jsonObject(with: Data(attempt.utf8)) { return value }
        }
        return nil
    }

    private static func looksLikeAnswer(_ value: Any) -> Bool {
        if let object = value as? [String: Any] { return object["folders"] != nil || object["path"] != nil }
        if let list = value as? [[String: Any]] { return list.contains { $0["path"] != nil && $0["docs"] != nil } }
        return false
    }

    /// Whether an answer belongs to the request with `code`: the code it gives ("anfrage"), or, where it gives none,
    /// the code somewhere in the text around it. Nil when it does.
    private static func checkCode(_ code: String, in value: Any, text: String) -> Problem? {
        if let object = value as? [String: Any], let given = (object["anfrage"] ?? object["request"]) as? String {
            let tidy = given.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            return tidy == code ? nil : .otherRequest(given.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let pattern = "(?<![A-Za-z0-9])" + NSRegularExpression.escapedPattern(for: code) + "(?![A-Za-z0-9])"
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) == nil ? .missingRequest(code) : nil
    }

    /// The folders of an answer: path and numbers of each; nil when it has not that form.
    private static func groups(_ value: Any) -> [(path: [Any], docs: [Any])]? {
        let list: [Any]
        if let object = value as? [String: Any] {
            guard let folders = object["folders"] as? [Any] else { return nil }
            list = folders
        } else if let array = value as? [Any] {
            list = array
        } else {
            return nil
        }
        var result: [(path: [Any], docs: [Any])] = []
        for item in list {
            guard let group = item as? [String: Any], let docs = group["docs"] as? [Any] else { return nil }
            let path: [Any]
            if let names = group["path"] as? [Any] { path = names } else if let name = group["path"] as? String { path = [name] } else { return nil }
            result.append((path, docs))
        }
        return result
    }

    /// A number as the answer gives it: 3, 3.0 or "3"; nil for anything that is no whole number an Int holds (the
    /// answer may carry anything a PDF's first page made Claude write, or anything pasted).
    static func number(_ value: Any) -> Int? {
        if let text = value as? String { return Int(text.trimmingCharacters(in: .whitespaces)) }
        if let number = value as? NSNumber, !CFGetTypeIDCompat.isBool(number) {
            return Int(exactly: number.doubleValue)
        }
        return nil
    }

    /// Folder paths as the library knows them so far: every folder and the ones above, by keys.
    private struct Known {
        private var spelt: [[String]: [String]] = [:]

        init(_ folders: [[String]]) {
            for path in folders { add(path) }
        }

        mutating func add(_ path: [String]) {
            for depth in path.indices {
                let prefix = Array(path[...depth])
                if spelt[FolderName.keys(prefix)] == nil { spelt[FolderName.keys(prefix)] = prefix }
            }
        }

        /// The path as the library spells it, or why it cannot be used: too deep, a name that is no folder name, or
        /// a name spelt like a folder there except in case.
        func check(_ raw: [Any]) -> Result<[String], Reason> {
            guard raw.count <= LibrarySorting.maxDepth else { return .failure(.tooDeep) }
            var path: [String] = []
            for item in raw {
                guard let name = item as? String else { return .failure(.invalidName("\(item)")) }
                guard case let .success(valid) = FolderName.validate(name) else { return .failure(.invalidName(name)) }
                let next = path + [valid]
                if let known = spelt[FolderName.keys(next)] {
                    guard let existing = known.last,
                          existing.precomposedStringWithCanonicalMapping == valid.precomposedStringWithCanonicalMapping else {
                        return .failure(.caseClash(valid))
                    }
                    path = known
                } else {
                    path = next
                }
            }
            return .success(path)
        }

        func exists(_ path: [String]) -> Bool { path.isEmpty || spelt[FolderName.keys(path)] != nil }
    }

    /// Checks an answer against what was asked: every number once, folder names that are folder names, at most
    /// `maxDepth` deep, spelt like the folders there (case aside is no match: it would merge what the answer tells
    /// apart; a new folder spelt two ways counts once, as first spelt). Whatever is not usable keeps its folder.
    /// `tolerant` reads an answer copied out of a chat (`extractJSON`); the API's structured answer is read as it is.
    /// `merge`: a folder name that nearly repeats one there or one the answer used before (case, plural,
    /// abbreviation: `FolderMerge`) is read as that folder, instead of keeping the document out.
    static func read(_ text: String, snapshot: Snapshot, tolerant: Bool, merge: Bool = false) -> Result<Proposal, Problem> {
        let value: Any
        if tolerant {
            // The request itself pasted back (its example is no JSON, but its lines would be read as nothing).
            if text.contains(germanHeading) || text.contains(EnglishPrompts.sortingHeading) { return .failure(.ownRequest) }
            switch extractJSON(text) {
            case let .success(found): value = found
            case let .failure(problem): return .failure(problem)
            }
            if let code = snapshot.requestID, let problem = checkCode(code, in: value, text: text) { return .failure(problem) }
        } else {
            guard let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else {
                return .failure(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .empty : .noJSON)
            }
            value = parsed
        }
        guard let answered = Self.groups(value) else { return .failure(.wrongShape) }
        // Folder names sent as aliases (scrubbed) stand for the folders they were made from.
        let aliases = Aliases(snapshot)
        let groups = answered.map { (path: $0.path.map(aliases.read), docs: $0.docs) }
        let byIndex = Dictionary(snapshot.entries.map { ($0.index, $0) }, uniquingKeysWith: { a, _ in a })
        var seen: [Int: Int] = [:]
        var unknown: [Int] = []
        for group in groups {
            for raw in group.docs {
                guard let index = number(raw), byIndex[index] != nil else {
                    if let index = number(raw) { unknown.append(index) }
                    continue
                }
                seen[index, default: 0] += 1
            }
        }
        if !groups.isEmpty, seen.isEmpty, !unknown.isEmpty { return .failure(.foreignNumbers) }

        var known = Known(snapshot.folders)
        var proposal = Proposal()
        proposal.unknown = Array(Array(Set(unknown)).sorted().prefix(20))
        var target: [Int: [String]] = [:]
        var reasons: [Int: Reason] = [:]
        var spelt = snapshot.folders
        for group in groups {
            let indices = group.docs.compactMap(number).filter { byIndex[$0] != nil }
            var raw = group.path
            if merge, let names = raw as? [String] { raw = FolderMerge.canonical(names, among: spelt) }
            switch known.check(raw) {
            case let .success(path):
                if !known.exists(path) { proposal.newFolders.append(path) }
                known.add(path)
                spelt.append(path)
                for index in indices where seen[index] == 1 { target[index] = path }
            case let .failure(reason):
                for index in indices where seen[index] == 1 { reasons[index] = reason }
            }
        }
        for entry in snapshot.entries {
            if let path = target[entry.index] {
                if FolderName.keys(path) == FolderName.keys(entry.folder) {
                    proposal.unchanged += 1
                } else {
                    proposal.moves.append(Move(id: entry.id, name: entry.name, from: entry.folder, to: path))
                }
            } else {
                let reason = reasons[entry.index] ?? ((seen[entry.index] ?? 0) > 1 ? .duplicate : .missing)
                proposal.kept.append(Kept(id: entry.id, name: entry.name, reason: reason))
            }
        }
        // Only folders a move goes into are new.
        proposal.newFolders = proposal.newFolders.filter { path in
            proposal.moves.contains { OwnFolders.path($0.to, isIn: path) }
        }
        return .success(proposal)
    }

    // MARK: Asking Claude

    enum Failure: Error, Equatable, Sendable {
        case noKey
        case invalidKey
        case noCredit
        case refused
        case truncated
        case network
        case lost(ClaudeAPI.Loss)
        case aborted(String)
        case api(status: Int, message: String)
        case unreadable(Problem)
        /// Apple Intelligence on the iPad could not answer.
        case onDevice(AppleIntelligence.Failure)
        /// Called off before all blocks were asked.
        case cancelled

        /// A few words, for the documents of a block that failed.
        var shortReason: String {
            switch self {
            case .noKey: return tr("kein API-Key")
            case .invalidKey: return tr("API-Key ungültig")
            case .noCredit: return tr("Guthaben aufgebraucht")
            case .refused: return tr("abgelehnt")
            case .truncated: return tr("Antwort abgeschnitten")
            case .network: return tr("keine Verbindung")
            case .lost: return tr("Verbindung abgerissen")
            case .aborted: return tr("Antwort abgebrochen")
            case let .api(status, _): return tr("API-Fehler \(status)")
            case .unreadable: return tr("Antwort unbrauchbar")
            case .onDevice(.tooLong): return tr("zu lang für Apple Intelligence")
            case .onDevice(.refused): return tr("von Apple Intelligence abgelehnt")
            case .onDevice: return tr("Apple Intelligence ohne Antwort")
            case .cancelled: return tr("abgebrochen")
            }
        }

        var message: String {
            switch self {
            case let .onDevice(failure): return failure.message
            case .cancelled: return tr("Abgebrochen.")
            case .noKey: return tr("Kein Claude-API-Key hinterlegt (Einstellungen › Claude). Ohne Key geht „Sortieren per Copy-and-paste“.")
            case .invalidKey: return tr("Der Claude-API-Key ist ungültig.")
            case .noCredit: return tr("Das Guthaben der Claude-API ist aufgebraucht.")
            case .refused: return tr("Claude hat die Sortierung abgelehnt. Ein anderes Modell (Einstellungen › Claude › Sortieren) kann helfen.")
            case .truncated: return tr("Claudes Antwort wurde abgeschnitten. Eine niedrigere Stärke (Einstellungen › Claude › Sortieren) hilft.")
            case .network: return tr("Die Claude-API ist nicht erreichbar. Besteht eine Internetverbindung?")
            case .lost: return tr("Die Verbindung zu Claude ist während der Antwort abgerissen. Die Anfrage wird nicht von selbst wiederholt, damit sie nicht doppelt bezahlt wird.")
            case .aborted("overloaded_error"): return tr("Claude war überlastet und hat die Antwort abgebrochen. Versuch es gleich noch einmal.")
            case let .aborted(type): return tr("Claude hat die Antwort abgebrochen (\(type)).")
            case let .api(status, message):
                switch status {
                case 429: return tr("Zu viele Anfragen an die Claude-API. Versuch es später noch einmal.")
                case 529: return tr("Claude ist gerade überlastet. Versuch es gleich noch einmal.")
                default: return message.isEmpty ? tr("Claude-API-Fehler \(status).") : tr("Claude-API-Fehler \(status): \(message)")
                }
            case let .unreadable(problem): return tr("Claudes Antwort war nicht zu gebrauchen: \(problem.message)")
            }
        }

        init(_ failure: ClaudeAPI.Failure) {
            switch failure {
            case let .status(status, error):
                if status == 401 || error.type == "authentication_error" { self = .invalidKey; return }
                if status == 402 || error.type == "billing_error" || error.code == "enforced_spend_limit_reached"
                    || error.message.lowercased().contains("credit balance") { self = .noCredit; return }
                self = .api(status: status, message: String(error.message.prefix(200)))
            case let .event(error): self = .aborted(error.type)
            case .unreachable: self = .network
            case let .lost(loss): self = .lost(loss)
            case .cancelled: self = .lost(.connection)
            }
        }
    }

    /// The request body: the structured answer, the strength chosen, thinking off where the model allows it.
    static func body(system: String, text: String, schema: [String: Any], choice: ClaudeChoice, thinking: Bool, fallbacks: Bool,
                     maxTokens: Int) -> [String: Any] {
        var output: [String: Any] = ["format": ["type": "json_schema", "schema": schema]]
        if let effort = choice.effort { output["effort"] = effort }
        var body: [String: Any] = [
            "model": choice.model,
            "max_tokens": maxTokens,
            "stream": true,
            "thinking": thinking ? ["type": "adaptive"] : ["type": "disabled"],
            "system": system,
            "output_config": output,
            "messages": [["role": "user", "content": [["type": "text", "text": text]]]],
        ]
        if fallbacks { body["fallbacks"] = "default" }
        return body
    }

    /// One request, its answer's text. A 400 that names an option (fallback, thinking, strength) is asked once
    /// more without it; busy or unreachable: asked again after a wait (ClaudeAPI), never after the request went out.
    static func ask(system: String, text: String, schema: [String: Any], key: String, choice: ClaudeChoice, use: ClaudeUse = .sorting,
                    endpoint: URL = ClaudeAPI.endpoint, waits: [TimeInterval] = [2, 6],
                    idle: TimeInterval = ClaudeAPI.idleTimeout) async -> Result<String, Failure> {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .failure(.noKey) }
        let model = ClaudeModels.model(choice.model)
        var fallbacks = model?.fallbacks ?? false
        var effort = choice.effort
        var thinking = !(model?.skipsThinking(at: effort) ?? false)
        while true {
            let request = body(system: system, text: text, schema: schema, choice: ClaudeChoice(model: choice.model, effort: effort),
                               thinking: thinking, fallbacks: fallbacks, maxTokens: use.maxTokens(effort))
            switch await ClaudeAPI.request(request, key: key, beta: fallbacks ? ClaudeClient.fallbackBeta : nil, endpoint: endpoint,
                                           waits: waits, idle: idle) {
            case let .success(answer):
                if answer.stopReason == "refusal" { return .failure(.refused) }
                if answer.stopReason == "max_tokens" || answer.stopReason == "model_context_window_exceeded" { return .failure(.truncated) }
                return .success(answer.text)
            case let .failure(.status(400, error)):
                let message = error.message.lowercased()
                if fallbacks, message.contains("fallback") {
                    fallbacks = false
                } else if !thinking, message.contains("thinking") {
                    thinking = true
                } else if effort != nil, message.contains("effort") {
                    effort = nil
                } else {
                    return .failure(.api(status: 400, message: error.message))
                }
            case let .failure(failure):
                return .failure(Failure(failure))
            }
        }
    }

    /// One block asked of Apple Intelligence on the iPad, its answer read like the API's (JSON along the same
    /// shape). A block too large for the small context is halved, and the halves asked one after the other.
    static func proposeOnDevice(_ part: Snapshot, block: (number: Int, of: Int, newSoFar: Int)) async -> Result<Proposal, Failure> {
        let asked = Snapshot(entries: compact(part.entries), folders: part.folders)
        let answer = min(1200, 150 + part.entries.count * 40)
        switch await AppleIntelligence.respond(instructions: systemPrompt, prompt: request(asked, block: block), shape: answerShape,
                                               answerTokens: answer, temperature: 0.2) {
        case let .success(text):
            return read(text, snapshot: part, tolerant: true, merge: true).mapError { .unreadable($0) }
        case .failure(.tooLong) where part.entries.count > 2:
            let half = part.entries.count / 2
            var whole = Proposal()
            for entries in [Array(part.entries[..<half]), Array(part.entries[half...])] {
                switch await proposeOnDevice(Snapshot(entries: entries, folders: part.folders + whole.newFolders), block: block) {
                case let .success(proposal): whole.append(proposal)
                case let .failure(failure): return .failure(failure)
                }
            }
            return .success(whole)
        case let .failure(failure):
            return .failure(.onDevice(failure))
        }
    }

    /// Sorts the library in blocks (`batches`: at most 15 documents each for Claude, 8 for Apple Intelligence),
    /// one request each, each told the folders there are with those the blocks before it proposed, and how many
    /// new ones are left; the answers checked (`read`, near-duplicate names merged), held to the folder limit
    /// (`limitNewFolders`) and put together into one proposal. A block that fails costs only its own documents
    /// (kept, `notSorted`); a failure every further block would meet too (no key, bad key, no credit, Apple
    /// Intelligence not available) ends the run there. Only when no block came through is it a failure.
    /// Cancelled, it stops before the next block. `progress` hears the block under way and how many there are.
    static func propose(_ snapshot: Snapshot, key: String, choice: ClaudeChoice, endpoint: URL = ClaudeAPI.endpoint,
                        waits: [TimeInterval] = [2, 6], idle: TimeInterval = ClaudeAPI.idleTimeout,
                        progress: (Int, Int) -> Void = { _, _ in }) async -> Result<Proposal, Failure> {
        var folders = snapshot.folders
        var total = Proposal()
        var used = 0
        var firstFailure: Failure?
        let parts = batches(snapshot.entries, size: blockSize(for: choice))
        total.blocks = parts.count
        for (number, batch) in parts.enumerated() {
            if Task.isCancelled { return .failure(.cancelled) }
            let part = Snapshot(entries: batch, folders: folders)
            let outcome: Result<Proposal, Failure>
            if let firstFailure, endsRun(firstFailure) {
                outcome = .failure(firstFailure)
            } else {
                progress(number + 1, parts.count)
                let block = (number: number + 1, of: parts.count, newSoFar: used)
                if choice.provider == .apple {
                    outcome = await proposeOnDevice(part, block: block)
                } else {
                    switch await ask(system: systemPrompt, text: request(part, block: block), schema: schema, key: key, choice: choice,
                                     endpoint: endpoint, waits: waits, idle: idle) {
                    case let .failure(failure): outcome = .failure(failure)
                    case let .success(text): outcome = read(text, snapshot: part, tolerant: false, merge: true).mapError { .unreadable($0) }
                    }
                }
            }
            switch outcome {
            case let .failure(failure):
                if Task.isCancelled { return .failure(.cancelled) }
                firstFailure = firstFailure ?? failure
                var lost = Proposal()
                lost.failedBlocks = [number + 1]
                let why = parts.count > 1 ? tr("Block \(number + 1) ohne Antwort (\(failure.shortReason))") : failure.shortReason
                lost.kept = batch.map { Kept(id: $0.id, name: $0.name, reason: .notSorted(why)) }
                total.append(lost)
            case let .success(proposal):
                let limited = limitNewFolders(proposal, folders: folders, used: used)
                used += newFolderCount(limited.accepted, among: folders)
                total.append(limited.proposal)
                for path in limited.accepted where !folders.contains(where: { FolderName.keys($0) == FolderName.keys(path) }) {
                    folders.append(path)
                }
            }
        }
        if total.failedBlocks.count == parts.count, let firstFailure { return .failure(firstFailure) }
        return .success(total)
    }

    // MARK: One new document

    /// Model and strength of the automatic filing, whatever the sorting is set to: a small task, done often and
    /// without anyone waiting for it, so the cheapest (Haiku 5.5, low).
    static let autoChoice = ClaudeChoice(model: defaultModel, effort: defaultEffort)

    static var autoSystemPrompt: String {
        rules + folderLanguage + AppLanguage.prompt("""

        Hier kommt ein einzelnes neues Dokument: In welchen Ordner gehört es? Antwort: {"path": ["Fach", "Art"]}; [] ist \
        die oberste Ebene.
        """, EnglishPrompts.sortingOne)
    }

    static let autoSchema: [String: Any] = [
        "type": "object",
        "properties": ["path": ["type": "array", "items": ["type": "string"]]],
        "required": ["path"],
        "additionalProperties": false,
    ]

    static func autoRequest(_ entry: Entry, folders: [[String]]) -> String {
        var line = entry
        line.index = 1
        let aliases = Aliases(folders + [entry.folder])
        return """
        \(AppLanguage.prompt("Ordner:", "Folders:"))
        \(folderList(folders, aliases: aliases))

        \(AppLanguage.prompt("Neues Dokument: Nummer, Name, Ordner, Herkunft (= wie Ordner), Anfang von Seite 1; Tabulator dazwischen, - für leer:", EnglishPrompts.sortingOneHeading))
        \(LibrarySorting.line(line, aliases: aliases))
        """
    }

    /// The folder of an answer for one document, checked like `read`; nil when it is not usable. Filed without a
    /// look first, so at most one folder level is new (`newLevels`).
    static func readPath(_ text: String, folders: [[String]], entryFolder: [String] = []) -> [String]? {
        let aliases = Aliases(folders + [entryFolder])
        guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let path = object["path"] as? [Any], case let .success(checked) = Known(folders).check(path.map(aliases.read)),
              newLevels(checked, among: folders) <= 1 else { return nil }
        return checked
    }

    /// How many folders of `path` (it and those above) are not there yet.
    static func newLevels(_ path: [String], among folders: [[String]]) -> Int {
        let known = Known(folders)
        return path.indices.filter { !known.exists(Array(path[...$0])) }.count
    }
}

// MARK: - Applying it

extension LibrarySorting {
    /// What a sorting changed, to put it back once: the folder of every document it moved, where it put each, the
    /// folders there were, the folders it made.
    struct Undo: Codable, Equatable, Sendable {
        var documents: [UUID: [String]]
        var folders: [[String]]
        var made: [[String]]
        var date: Date
        /// Where the sorting put each document; nil in an undo kept by an earlier build.
        var placed: [UUID: [String]]?
    }
}

extension Library {
    /// The moves chosen, as one change (the folders in Drive follow it); nil when none is left to make.
    func applySorting(_ moves: [LibrarySorting.Move]) -> LibrarySorting.Undo? {
        var targets: [UUID: [String]] = [:]
        var before: [UUID: [String]] = [:]
        for move in moves {
            guard let doc = doc(move.id) else { continue }
            targets[move.id] = move.to
            before[move.id] = LibraryTree.folder(of: doc)
        }
        guard !targets.isEmpty else { return nil }
        let list = folders
        let change = moveDocuments(targets)
        return LibrarySorting.Undo(documents: before.filter { change.documents[$0.key] != nil }, folders: list, made: change.created, date: now(),
                                   placed: change.documents.mapValues(\.to))
    }

    /// Puts a sorting back, as far as nothing was changed by hand since: a document still where the sorting put it
    /// goes back into its folder before (made again if it is gone); one moved since stays. The folders the sorting
    /// made go once nothing lies in them; no other folder comes back, none made since goes. Returns how many
    /// documents went back.
    @discardableResult
    func undoSorting(_ undo: LibrarySorting.Undo) -> Int {
        var targets: [UUID: [String]] = [:]
        for (id, before) in undo.documents {
            guard let doc = doc(id) ?? trashed(id) else { continue }
            if let placed = undo.placed?[id] {
                guard FolderName.keys(LibraryTree.folder(of: doc)) == FolderName.keys(placed) else { continue }
            } else if let moved = doc.folderChanged, moved > undo.date {
                continue
            }
            targets[id] = before
        }
        changeFolders { tree in
            var change = FolderChange()
            for (id, folder) in targets.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
                let one = tree.move(documents: [id], to: folder)
                change.documents.merge(one.documents) { _, new in new }
                change.created += one.created
            }
            for path in undo.made.sorted(by: { $0.count > $1.count }) {
                guard let spelt = tree.existing(path), tree.children(of: spelt).isEmpty,
                      !tree.documents.values.contains(where: { OwnFolders.path($0, isIn: spelt) }) else { continue }
                change.folders += tree.delete(spelt).folders
            }
            return change
        }
        return targets.count
    }
}

/// Files new documents: one small request with a document's line and the folders there are, the answer applied at
/// once. One request at a time, each seeing the folders the ones before it made; documents that come in a burst
/// (several within `settle` seconds) go as one request of the library's kind. Always Haiku 5.5 at "low"
/// (`LibrarySorting.autoChoice`), whatever the sorting is set to; at most one new folder level per document. Only
/// for what the user brought in (not for documents restored from the configuration, the trash, or found on disk);
/// without the setting, a key, a network or a usable answer a document stays where the default rule put it,
/// silently.
@MainActor
final class AutoFiler {
    let library: Library
    /// "Neue PDFs automatisch einsortieren".
    var enabled: () -> Bool = { true }
    var key: () -> String? = { nil }
    /// Reads the start of page 1 into the document (PDFKit on the iPad).
    var readText: (UUID) async -> Void = { _ in }
    /// Looks up where its original lies in Drive (its origin, and its first folder by the default rule).
    var locate: (UUID) async -> Void = { _ in }
    var endpoint = ClaudeAPI.endpoint
    var waits: [TimeInterval] = [2, 6]
    var idle: TimeInterval = 60
    /// How long a document waits for others coming right after it (an import of many).
    var settle: TimeInterval = 3
    /// Told where documents went (the first, and how many more): the status line with "Ändern".
    var filed: ((UUID, [String], Int) -> Void)?
    /// Documents waiting, and the one task working through them.
    private var waiting: [UUID] = []
    private var worker: Task<Void, Never>?

    init(library: Library) {
        self.library = library
    }

    /// `library.documentAdded` calls this.
    func added(_ doc: Doc, origin: Library.AddOrigin) {
        guard origin == .imported else { return }
        waiting.append(doc.id)
        if worker == nil { worker = Task { await drain() } }
    }

    /// Works through what waits, one request at a time; a burst as one request.
    private func drain() async {
        while !waiting.isEmpty {
            var count = 0
            while count != waiting.count, waiting.count < LibrarySorting.batchSize {
                count = waiting.count
                try? await Task.sleep(nanoseconds: UInt64(max(settle, 0) * 1_000_000_000))
            }
            let ids = Array(waiting.prefix(LibrarySorting.batchSize))
            waiting.removeFirst(ids.count)
            if ids.count == 1 { await file(ids[0]) } else { await file(ids) }
        }
        worker = nil
    }

    /// Where the document went; nil when it was not filed.
    @discardableResult
    func file(_ id: UUID) async -> [String]? {
        guard enabled(), let key = key(), !key.isEmpty, library.doc(id) != nil else { return nil }
        await readText(id)
        if library.doc(id)?.location == nil { await locate(id) }
        guard let doc = library.doc(id) else { return nil }
        let before = LibraryTree.folder(of: doc)
        let folders = library.folders
        guard case let .success(text) = await LibrarySorting.ask(
            system: LibrarySorting.autoSystemPrompt, text: LibrarySorting.autoRequest(LibrarySorting.entry(doc, index: 1), folders: folders),
            schema: LibrarySorting.autoSchema, key: key, choice: LibrarySorting.autoChoice, endpoint: endpoint, waits: waits, idle: idle),
              let path = LibrarySorting.readPath(text, folders: folders, entryFolder: before) else { return nil }
        // Moved by the user meanwhile, or gone into the trash: left alone.
        guard let now = library.doc(id), FolderName.keys(LibraryTree.folder(of: now)) == FolderName.keys(before) else { return nil }
        if FolderName.keys(path) != FolderName.keys(before) { library.moveDocuments([id], to: path) }
        let placed = library.doc(id).map(LibraryTree.folder(of:)) ?? path
        filed?(id, placed, 0)
        return placed
    }

    /// Documents that came together, as one request of the library's kind; what the answer proposes is applied at
    /// once (at most one new folder level each, none moved by the user meanwhile). Where each went.
    @discardableResult
    func file(_ ids: [UUID]) async -> [UUID: [String]] {
        guard enabled(), let key = key(), !key.isEmpty else { return [:] }
        for id in ids where library.doc(id) != nil {
            await readText(id)
            if library.doc(id)?.location == nil { await locate(id) }
        }
        let docs = ids.compactMap { library.doc($0) }
        guard !docs.isEmpty else { return [:] }
        let before = Dictionary(docs.map { ($0.id, FolderName.keys(LibraryTree.folder(of: $0))) }, uniquingKeysWith: { a, _ in a })
        let folders = library.folders
        guard case let .success(proposal) = await LibrarySorting.propose(LibrarySorting.snapshot(of: docs, folders: folders), key: key,
                                                                          choice: LibrarySorting.autoChoice, endpoint: endpoint,
                                                                          waits: waits, idle: idle) else { return [:] }
        var moves: [UUID: [String]] = [:]
        for move in proposal.moves where LibrarySorting.newLevels(move.to, among: folders) <= 1 {
            guard let now = library.doc(move.id), before[move.id] == FolderName.keys(LibraryTree.folder(of: now)) else { continue }
            moves[move.id] = move.to
        }
        if !moves.isEmpty { library.moveDocuments(moves) }
        var placed: [UUID: [String]] = [:]
        for doc in docs { if let now = library.doc(doc.id), moves[doc.id] != nil { placed[doc.id] = LibraryTree.folder(of: now) } }
        if let first = docs.first(where: { placed[$0.id] != nil }) { filed?(first.id, placed[first.id] ?? [], placed.count - 1) }
        return placed
    }
}

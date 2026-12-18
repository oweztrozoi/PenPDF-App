import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  Sorting the library with Claude (LibrarySorting.swift): what is sent and what never is, the token estimate, the
//  answer checked, batches, answers copied out of a chat, applying and undoing; the requests at the stand-in Claude
//  API, new documents filed, the settings. Each phase is a function of its own, called from main.swift.

/// The bodies the stand-in Claude API was sent, as they came.
func claudeRaw() async -> [String] {
    let (data, _) = try! await URLSession.shared.data(from: URL(string: base + "/_claude")!)
    let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
    return list.map { $0["raw"] as? String ?? "" }
}

/// Text that must never leave the iPad: Drive IDs, the key, e-mail addresses.
func leaks(_ text: String, ids: [String]) -> [String] {
    var found = ids.filter { !$0.isEmpty && text.contains($0) }
    if text.contains("sk-ant-") { found.append("API-Key") }
    if text.range(of: "[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)*\\.[A-Za-z]{2,}", options: .regularExpression) != nil {
        found.append("E-Mail")
    }
    return found
}

private func driveID(_ n: Int) -> String { "1AbCdEfGhIjKlMnOpQrStUvWx\(String(format: "%05d", n))yz" }

/// A library as the app has it: names, folders, where the originals lie, the start of page 1, Drive IDs.
@MainActor
func sortingLibrary(_ name: String) throws -> (Library, [Doc]) {
    let lib = Library(root: scratch(name).appendingPathComponent("PenPDF"), defaults: suite(name))
    try lib.createFolder(named: "Archiv", in: [])
    let long = String(repeating: "Grenzwerte und Stetigkeit, ", count: 40)
    let specs: [(name: String, folder: [String], location: DriveLocation?, text: String?)] = [
        ("Mathe 1 Übungsblatt 3", ["Uni"], DriveLocation(root: .myDrive, folders: [DriveFolderRef(id: "F1", name: "Uni")]),
         "Übungsblatt 3\n\nzur Vorlesung   Mathematik 1 für Maschinenbau. Fragen an prof.mueller@example.org"),
        ("Mathe 1 Skriptum", ["Uni"], DriveLocation(root: .myDrive, folders: [DriveFolderRef(id: "F1", name: "Uni")]), long),
        ("Mechanik Prüfung 2025", [], DriveLocation(root: .sharedDrive, driveID: "0AD", driveName: "Fachschaft",
                                                     folders: [DriveFolderRef(id: "F2", name: "Skripten")]), "Prüfung Mechanik 1, 12.3.2025"),
        ("Mechanik Übung 1", ["Importiert"], .imported,
         "Siehe https://drive.google.com/file/d/1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789/view und Datei 1QwErTyUiOpAsDfGhJkLzXcVbNm123456"),
        ("Rechnung max.mustermann@example.org", ["Archiv"], nil, ""),
        ("Notizen", [], nil, nil),
        ("Schlüssel sk-ant-api03-geheim-123", [], nil, "sk-ant-api03-noch-einer"),
        ("Physik Formelsammlung", ["Uni", "Physik"], nil, "Formelsammlung Physik"),
    ]
    var docs: [Doc] = []
    for (n, spec) in specs.enumerated() {
        var doc = Doc(name: spec.name, driveFileID: driveID(n), driveParentID: driveID(300 + n))
        doc.annotatedFileID = driveID(100 + n)
        doc.originalCopyID = driveID(200 + n)
        doc.folder = spec.folder
        doc.location = spec.location
        doc.firstPageText = spec.text.map { LibrarySorting.collapse($0, limit: LibrarySorting.keptTextLength) }
        docs.append(lib.add(doc))
    }
    return (lib, docs)
}

// MARK: What is sent, the answer checked, apply and undo
@MainActor
func phaseSorting() async throws {
    let (lib, docs) = try sortingLibrary("sorting")
    let ids = docs.flatMap { [$0.driveFileID, $0.annotatedFileID ?? "", $0.originalCopyID ?? "", $0.driveParentID ?? ""] }
    let snapshot = LibrarySorting.snapshot(of: lib.docs, folders: lib.folders)
    let byName = Dictionary(snapshot.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    check(snapshot.entries.map(\.index) == Array(1...docs.count), "every document a number, from 1")
    check(snapshot.entries.first.map { LibraryTree.folder(of: lib.doc($0.id)!) } == [], "sorted by folder: the top first")

    // One line per document: number, name, folder, origin ("=" when it is the folder), text; "-" for nothing.
    let first = byName[docs[0].id]!
    check(LibrarySorting.line(first) == "\(first.index)\tMathe 1 Übungsblatt 3\tUni\t=\tÜbungsblatt 3 zur Vorlesung Mathematik 1 für Maschinenbau. Fragen an [E-Mail]",
          "the line of a document: \(LibrarySorting.line(first))")
    let shared = byName[docs[2].id]!
    check(LibrarySorting.line(shared).hasSuffix("\tMechanik Prüfung 2025\t-\tFachschaft/Skripten\tPrüfung Mechanik 1, 12.3.2025"),
          "at the top, from a shared drive: \(LibrarySorting.line(shared))")
    let bare = byName[docs[5].id]!
    check(LibrarySorting.line(bare) == "\(bare.index)\tNotizen\t-\t-\t-", "nothing known: dashes")
    check(byName[docs[1].id]!.text.count <= LibrarySorting.textLength && byName[docs[1].id]!.text.count >= LibrarySorting.textLength - 1,
          "the text of page 1 cut to \(LibrarySorting.textLength) characters")
    check(byName[docs[3].id]!.text == "Siehe [Link] und Datei [ID]", "links and long IDs taken out: \(byName[docs[3].id]!.text)")
    check(byName[docs[4].id]!.name == "Rechnung [E-Mail]" && byName[docs[6].id]!.name == "Schlüssel [Schlüssel]",
          "e-mail addresses and keys taken out of names too")

    // The request and the clipboard text: nothing but the listed fields.
    let text = LibrarySorting.request(snapshot)
    let body = LibrarySorting.body(system: LibrarySorting.systemPrompt, text: text, schema: LibrarySorting.schema,
                                   choice: ClaudeUse.sorting.defaults, thinking: false, fallbacks: false, maxTokens: 16_000)
    let bodyText = String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self)
    check(leaks(bodyText, ids: ids).isEmpty, "no Drive ID, key or e-mail address in the request: \(leaks(bodyText, ids: ids))")
    var asked = snapshot
    asked.requestID = "K7Q2M"
    let chat = LibrarySorting.chatPrompt(asked)
    check(leaks(chat, ids: ids).isEmpty, "… nor in the text for the clipboard: \(leaks(chat, ids: ids))")
    check(chat.contains("ausschließlich mit einem JSON-Objekt") && chat.contains("{\"anfrage\": \"K7Q2M\", \"folders\": [{\"path\": [<Ordner>, <Unterordner>]"),
          "the clipboard text spells out the answer's form, with the request's code")
    check(LibrarySorting.read(chat, snapshot: asked, tolerant: true) == .failure(.ownRequest), "the copied request pasted back: told so, not read")
    let example = chat.components(separatedBy: "\n").last ?? ""
    check(LibrarySorting.read(example, snapshot: asked, tolerant: true) == .failure(.noJSON), "the example of the form is no answer (\(example))")
    check(text.contains("Ordner:\nArchiv\nImportiert\nUni\nUni/Physik\n"), "the folders there are, one per line")
    check(!text.contains(docs[0].id.uuidString), "the documents' own IDs stay on the iPad")
    check(body["model"] as? String == "claude-haiku-5-5" && (body["output_config"] as? [String: Any])?["effort"] as? String == "low"
          && (body["thinking"] as? [String: Any])?["type"] as? String == "disabled", "Haiku 5.5 at the lowest strength, no thinking")

    // The estimate for 50 documents (each with a name and 300 characters of page 1).
    var fifty: [Doc] = []
    for n in 0..<50 {
        var doc = Doc(name: "Vorlesung \(n % 7) Übungsblatt \(n)", driveFileID: driveID(500 + n), driveParentID: nil)
        doc.folder = n % 3 == 0 ? ["Uni", "Fach \(n % 7)"] : []
        doc.location = DriveLocation(root: .myDrive, folders: [DriveFolderRef(id: "U", name: "Uni"), DriveFolderRef(id: "S\(n % 4)", name: "Semester \(n % 4)")])
        doc.firstPageText = String(repeating: "Aufgabe \(n): Berechnen Sie den Grenzwert der Folge. ", count: 8)
        fifty.append(doc)
    }
    let fiftySnapshot = LibrarySorting.snapshot(of: fifty, folders: [["Uni"], ["Uni", "Fach 0"], ["Uni", "Fach 3"]])
    let estimate = LibrarySorting.estimate(fiftySnapshot)
    let requestTokens = LibrarySorting.tokens(LibrarySorting.systemPrompt) + LibrarySorting.tokens(LibrarySorting.request(fiftySnapshot))
    print("   50 documents: ~\(estimate.tokens) tokens in all, \(requestTokens) of them the request; a line: \(LibrarySorting.line(fiftySnapshot.entries[3]))")
    check(estimate.documents == 50 && estimate.tokens > requestTokens && estimate.tokens < 9_000, "the estimate for 50 documents: \(estimate.tokens)")
    print(LibrarySorting.request(fiftySnapshot).split(separator: "\n", omittingEmptySubsequences: false).prefix(9).map { "   | " + $0 }.joined(separator: "\n"))

    // Blocks: at most 15, evenly (sizes differ by one at most: no last block of one or two).
    func entries(_ count: Int) -> [LibrarySorting.Entry] {
        (1...count).map { LibrarySorting.Entry(index: $0, id: UUID(), name: "D\($0)", folder: [], origin: [], text: "") }
    }
    check(LibrarySorting.batches(entries(15)).map(\.count) == [15], "15 documents: one block")
    check(LibrarySorting.batches(entries(16)).map(\.count) == [8, 8], "16: two of eight")
    check(LibrarySorting.batches(entries(31)).map(\.count) == [11, 10, 10], "31: three")
    let odd = LibrarySorting.batches(entries(211)).map(\.count)
    check(odd.count == 15 && odd.max()! <= 15 && odd.min()! >= 14 && odd.reduce(0, +) == 211, "211: fifteen of 14 or 15 (\(odd))")
    let flat = LibrarySorting.batches(entries(950)).flatMap { $0.map(\.index) }
    check(flat == Array(1...950), "every document once, in order")
    check(LibrarySorting.batches(entries(20), size: LibrarySorting.appleBlockSize).map(\.count) == [7, 7, 6], "Apple Intelligence: blocks of at most 8")

    // The answer checked.
    func answer(_ groups: [(path: [String], docs: [Any])]) -> String {
        let object: [String: Any] = ["folders": groups.map { ["path": $0.path, "docs": $0.docs] as [String: Any] }]
        return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }
    let index = Dictionary(snapshot.entries.map { ($0.id, $0.index) }, uniquingKeysWith: { a, _ in a })
    let n = docs.map { index[$0.id]! }
    var result = LibrarySorting.read(answer([(["Uni", "Mathe 1"], [n[0], n[1]]), (["Uni", "Mechanik"], [n[2], n[3]]),
                                             (["Archiv"], [n[4]]), ([], [n[5], n[6]]), (["Uni", "Physik"], [n[7]])]),
                                     snapshot: snapshot, tolerant: false)
    guard case var .success(proposal) = result else { check(false, "a good answer is read: \(result)"); return }
    check(proposal.moves.count == 4 && proposal.unchanged == 4 && proposal.kept.isEmpty, "a good answer: 4 moves, 4 stay: \(proposal.moves.map(\.name))")
    check(proposal.newFolders.map { $0.joined(separator: "/") }.sorted() == ["Uni/Mathe 1", "Uni/Mechanik"], "the new folders: \(proposal.newFolders)")
    check(proposal.moves.first { $0.id == docs[0].id }.map { $0.from == ["Uni"] && $0.to == ["Uni", "Mathe 1"] } == true, "a move from where to where")

    // Numbers missing, twice, unknown.
    result = LibrarySorting.read(answer([(["Uni", "Mathe 1"], [n[0], n[1], 99]), (["Archiv"], [n[1], n[2]]), (["Uni"], ["\(n[3])", Double(n[4])])]),
                                 snapshot: snapshot, tolerant: false)
    guard case let .success(partial) = result else { check(false, "a partial answer is read"); return }
    let reasons = Dictionary(partial.kept.map { ($0.id, $0.reason) }, uniquingKeysWith: { a, _ in a })
    check(reasons[docs[1].id] == .duplicate && reasons[docs[5].id] == .missing && partial.unknown == [99],
          "twice: kept where it is; missing: kept; unknown numbers named: \(partial.kept.map { "\($0.name): \($0.reason.text)" })")
    check(partial.moves.contains { $0.id == docs[3].id } && partial.moves.contains { $0.id == docs[4].id },
          "numbers as text or as 4.0 count")
    check(LibrarySorting.read(answer([(["Uni"], [97, 98])]), snapshot: snapshot, tolerant: false) == .failure(.foreignNumbers),
          "no number of the list: the answer belongs to another one")

    // Names that are no folder names, too deep, spelt like a folder there but for case.
    result = LibrarySorting.read(answer([(["Uni/Mathe"], [n[0]]), ([".."], [n[1]]), (["A", "B", "C", "D"], [n[2]]), (["uni", "Neu"], [n[3]]),
                                         (["Physik 2"], [n[4]]), (["physik 2"], [n[5]]), (["Archiv", "  Alte   Klausuren "], [n[6]]),
                                         (["Uni", "Physik"], [n[7]])]),
                                 snapshot: snapshot, tolerant: false)
    guard case let .success(strict) = result else { check(false, "an answer with bad names is read"); return }
    let why = Dictionary(strict.kept.map { ($0.id, $0.reason) }, uniquingKeysWith: { a, _ in a })
    check(why[docs[0].id] == .invalidName("Uni/Mathe") && why[docs[1].id] == .invalidName(".."), "a name with / or only dots: kept where it is")
    check(why[docs[2].id] == .tooDeep, "four levels: too deep")
    check(why[docs[3].id] == .caseClash("uni"), "spelt like a folder there but for case: kept (\(String(describing: why[docs[3].id])))")
    check(why[docs[5].id] == .caseClash("physik 2") && strict.moves.contains { $0.id == docs[4].id && $0.to == ["Physik 2"] },
          "a new folder spelt two ways: the first spelling counts, the other is kept out")
    check(strict.moves.contains { $0.id == docs[6].id && $0.to == ["Archiv", "Alte Klausuren"] }, "white space made tidy")
    let decomposed = "U\u{0308}bungen"
    try lib.createFolder(named: "Übungen", in: ["Uni"])
    let later = LibrarySorting.snapshot(of: lib.docs, folders: lib.folders)
    let laterIndex = later.entries.first { $0.id == docs[0].id }!.index
    check(LibrarySorting.read(answer([(["Uni", decomposed], [laterIndex])]), snapshot: later, tolerant: false).map { $0.moves.first?.to } == .success(["Uni", "Übungen"]),
          "the same name in another Unicode form is the same folder")
    check(LibrarySorting.read("{\"ordner\": []}", snapshot: snapshot, tolerant: false) == .failure(.wrongShape), "another form: refused")
    check(LibrarySorting.read("Leider nicht", snapshot: snapshot, tolerant: false) == .failure(.noJSON), "no JSON: refused")

    // Answers copied out of chats.
    let good = answer([(["Uni", "Mathe 1"], [n[0]])])
    let chats: [(String, String, Bool)] = [
        ("bare", good, true),
        ("fenced json", "```json\n\(good)\n```", true),
        ("fenced plain", "```\n\(good)\n```", true),
        ("prose around", "Hier ist die Sortierung:\n\n```json\n\(good)\n```\n\nViel Erfolg beim Lernen!", true),
        ("prose, no fence", "Gern! \(good) Sag Bescheid, wenn du etwas ändern willst.", true),
        ("trailing commas", "{\"folders\": [{\"path\": [\"Uni\", \"Mathe 1\",], \"docs\": [\(n[0]),],},],}", true),
        ("a list without the object", "[{\"path\": [\"Uni\", \"Mathe 1\"], \"docs\": [\(n[0])]}]", true),
        ("an example first", "Die Form ist {\"path\": [...]}. Hier:\n```json\n\(good)\n```", true),
        ("typographic quotes", "{“folders”: [{“path”: [“Uni”, “Mathe 1”], “docs”: [\(n[0])]}]}", true),
        ("extra keys and CRLF", "{\r\n  \"hinweis\": \"Vorschlag\",\r\n  \"folders\": [{\"path\": [\"Uni\", \"Mathe 1\"], \"docs\": [\(n[0])], \"grund\": \"Mathe\"}]\r\n}", true),
        ("German quotes in a name", "{\"folders\": [{\"path\": [\"„Uni“\"], \"docs\": [\(n[0])]}]}", true),
        ("cut off", "```json\n{\"folders\": [{\"path\": [\"Uni\"], \"docs\": [1, 2", false),
        ("no JSON", "Ich kann die Dateien leider nicht sehen.", false),
        ("empty", "  \n ", false),
    ]
    for (label, text, usable) in chats {
        let outcome = LibrarySorting.read(text, snapshot: snapshot, tolerant: true)
        switch outcome {
        case let .success(found): check(usable && !found.moves.isEmpty, "chat answer, \(label): read")
        case let .failure(problem): check(!usable, "chat answer, \(label): \(problem.message)")
        }
    }
    check(LibrarySorting.read("{\"folders\": [{\"path\": [\"Uni\"], \"docs\": [1, 2", snapshot: snapshot, tolerant: true) == .failure(.truncated),
          "cut off: told so")
    check(LibrarySorting.read("Leider nein.", snapshot: snapshot, tolerant: true) == .failure(.noJSON)
          && LibrarySorting.read("", snapshot: snapshot, tolerant: true) == .failure(.empty), "no JSON, nothing: told so")
    check(!LibrarySorting.Problem.noJSON.message.isEmpty && LibrarySorting.Problem.foreignNumbers.message.contains("älteren Anfrage"),
          "the messages say what is wrong")

    // A copied request's answer must give its code back: an answer to an earlier copy is not taken.
    func coded(_ code: String?) -> String {
        var object: [String: Any] = ["folders": [["path": ["Uni", "Mathe 1"], "docs": [n[0]]] as [String: Any]]]
        if let code { object["anfrage"] = code }
        return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }
    check((try? LibrarySorting.read(coded("K7Q2M"), snapshot: asked, tolerant: true).get())?.moves.count == 1
          && (try? LibrarySorting.read(coded(" k7q2m "), snapshot: asked, tolerant: true).get()) != nil, "the answer with the code: read")
    check(LibrarySorting.read(coded("ZZZZZ"), snapshot: asked, tolerant: true) == .failure(.otherRequest("ZZZZZ")), "another request's code: refused")
    check(LibrarySorting.read(coded(nil), snapshot: asked, tolerant: true) == .failure(.missingRequest("K7Q2M")), "no code at all: refused")
    check((try? LibrarySorting.read("Antwort auf Anfrage K7Q2M:\n```json\n\(coded(nil))\n```", snapshot: asked, tolerant: true).get()) != nil,
          "the code beside the JSON is taken too")
    check(LibrarySorting.newRequestID().count == 6 && LibrarySorting.newRequestID() != LibrarySorting.newRequestID(), "a code of six digits, new each copy")

    // Numbers no Int holds, or no whole ones (Claude may write anything a PDF's first page asks for): passed over.
    check(LibrarySorting.number(NSNumber(value: 1e300)) == nil && LibrarySorting.number(NSNumber(value: -1e300)) == nil
          && LibrarySorting.number(NSNumber(value: 9.3e18)) == nil && LibrarySorting.number(NSNumber(value: 4.0)) == 4
          && LibrarySorting.number(NSNumber(value: 2.5)) == nil && LibrarySorting.number(NSNumber(value: true)) == nil
          && LibrarySorting.number("99999999999999999999") == nil, "only whole numbers an Int holds")
    let wild = "{\"folders\": [{\"path\": [\"Uni\"], \"docs\": [1e300, -1e300, 9.3e18, 1.5, \(n[0])]}]}"
    let wildResult = LibrarySorting.read(wild, snapshot: snapshot, tolerant: false)
    check((try? wildResult.get())?.moves.count == 0 && (try? wildResult.get())?.unchanged == 1, "an answer with numbers out of range is read without a crash: \(wildResult)")

    // Folder names go scrubbed like the documents' names, as aliases the answer is read back from.
    let privateLib = Library(root: scratch("sorting-alias").appendingPathComponent("PenPDF"), defaults: suite("sorting-alias"))
    try privateLib.createFolder(named: "Rechnungen max@example.org", in: [])
    var billed = Doc(name: "Strom", driveFileID: "S1", driveParentID: nil)
    billed.folder = []
    billed = privateLib.add(billed)
    let aliased = LibrarySorting.snapshot(of: privateLib.docs, folders: privateLib.folders)
    let sentText = LibrarySorting.request(aliased) + LibrarySorting.autoRequest(aliased.entries[0], folders: privateLib.folders)
    check(leaks(sentText, ids: []).isEmpty && sentText.contains("Rechnungen [E-Mail] #1"), "a folder name with an e-mail address goes as an alias")
    let viaAlias = "{\"folders\": [{\"path\": [\"Rechnungen [E-Mail] #1\"], \"docs\": [1]}]}"
    check((try? LibrarySorting.read(viaAlias, snapshot: aliased, tolerant: false).get())?.moves.first?.to == ["Rechnungen max@example.org"]
          && LibrarySorting.readPath("{\"path\": [\"Rechnungen [E-Mail] #1\"]}", folders: privateLib.folders) == ["Rechnungen max@example.org"],
          "an answer naming the alias means the folder it stands for")

    // Applied as one change, undone exactly.
    let foldersBefore = lib.folders
    let placesBefore = Dictionary(lib.docs.map { ($0.id, LibraryTree.folder(of: $0)) }, uniquingKeysWith: { a, _ in a })
    var told: [FolderChange] = []
    lib.foldersDidChange = { told.append($0) }
    lib.moveToTrash(docs[7].id)
    proposal.moves.append(LibrarySorting.Move(id: docs[7].id, name: docs[7].name, from: ["Uni", "Physik"], to: ["Uni", "Mathe 1"]))
    guard let undo = lib.applySorting(proposal.moves) else { check(false, "applied"); return }
    check(told.count == 1 && told.first?.documents.count == 4 && told.first?.created.contains(["Uni", "Mathe 1"]) == true,
          "applied as one change (\(told.count)), the folders made with it")
    check(lib.doc(docs[0].id)?.folder == ["Uni", "Mathe 1"] && lib.doc(docs[2].id)?.folder == ["Uni", "Mechanik"],
          "every document where the answer put it")
    check(lib.trashed(docs[7].id)?.folder == ["Uni", "Physik"], "one gone into the trash meanwhile is not moved")
    try lib.createFolder(named: "Selbst gemacht", in: [])
    lib.undoSorting(undo)
    let expectedFolders = Set((foldersBefore + [["Selbst gemacht"]]).map { $0.joined(separator: "/") })
    check(Set(lib.folders.map { $0.joined(separator: "/") }) == expectedFolders, "undone: the folders as they were, one made since stays: \(lib.folders)")
    check(lib.docs.allSatisfy { LibraryTree.folder(of: $0) == placesBefore[$0.id] }, "… every document back where it was")
    let undoData = try JSONEncoder().encode(undo)
    check(try JSONDecoder().decode(LibrarySorting.Undo.self, from: undoData) == undo, "what undoes it survives a restart")

    // Undone after changes by hand: a document moved since stays where the user put it; a folder deleted or renamed
    // since comes back only where a document goes back into it; the sorting's own folders go once empty.
    guard let again = lib.applySorting(proposal.moves.filter { $0.id != docs[7].id }) else { check(false, "applied again"); return }
    lib.moveDocuments([docs[0].id], to: ["Eigene Wahl"])
    lib.deleteFolder(["Selbst gemacht"])
    try lib.renameFolder(["Importiert"], to: "Import alt")
    let back = lib.undoSorting(again)
    let names = Set(lib.folders.map { $0.joined(separator: "/") })
    check(lib.doc(docs[0].id)?.folder == ["Eigene Wahl"] && back == 3, "a document moved by hand since stays where it is (\(back) went back)")
    check(lib.doc(docs[1].id)?.folder == ["Uni"] && lib.doc(docs[3].id)?.folder == ["Importiert"] && LibraryTree.folder(of: lib.doc(docs[2].id)!) == [],
          "the others go back, into a folder made again where it was renamed since")
    check(!names.contains("Selbst gemacht") && names.contains("Import alt") && names.contains("Eigene Wahl"),
          "a folder deleted since stays deleted, one renamed since stays: \(names.sorted())")
    check(!names.contains("Uni/Mathe 1") && !names.contains("Uni/Mechanik"), "the sorting's own folders go once empty")
}

// MARK: At the stand-in Claude API, new documents filed, the settings
@MainActor
func phaseSortingClaude() async throws {
    let (lib, docs) = try sortingLibrary("sorting-claude")
    let ids = docs.flatMap { [$0.driveFileID, $0.annotatedFileID ?? "", $0.originalCopyID ?? ""] }
    let snapshot = LibrarySorting.snapshot(of: lib.docs, folders: lib.folders)
    let haiku = ClaudeUse.sorting.defaults

    // One request, streamed, with the structured answer.
    var start = await claudeCalls().count
    var progressSeen: [Int] = []
    let result = await LibrarySorting.propose(snapshot, key: "good", choice: haiku, endpoint: claudeURL, waits: [0.05], idle: 10,
                                              progress: { done, _ in progressSeen.append(done) })
    var sent = await calls(since: start)
    guard case let .success(proposal) = result else { check(false, "sorted: \(result)"); return }
    check(sent.count == 1 && progressSeen == [1], "one request for the whole library")
    let call = sent.first
    check(call?.model == "claude-haiku-5-5" && call?.effort == "low" && call?.stream == true && call?.format == "json_schema",
          "Haiku 5.5, lowest strength, streamed, structured")
    check(call?.thinking == ClaudeCall.Thinking(type: "disabled", display: nil) && call?.fallbacks == nil && call?.max_tokens == 16_000,
          "no thinking, no fallback (Haiku has none), 16k room")
    check(call?.system?.contains("Lehrveranstaltung") == true && call?.text.count == 1, "the rules as system prompt, the list as one text")
    check(proposal.moves.count == docs.count && proposal.moves.allSatisfy { $0.to.first == "Sortiert" }, "the answer read: \(proposal.moves.count) moves")
    let raw = Array(await claudeRaw().dropFirst(start))
    check(raw.count == 1 && leaks(raw[0], ids: ids).isEmpty, "the request carries no Drive ID, key or e-mail address: \(raw.first.map { leaks($0, ids: ids) } ?? [])")

    // Opus: thinking adaptive, the fallback asked for.
    start = await claudeCalls().count
    _ = await LibrarySorting.propose(snapshot, key: "good", choice: ClaudeChoice(model: "claude-opus-5-5", effort: "medium"), endpoint: claudeURL,
                                     waits: [0.05], idle: 10)
    sent = await calls(since: start)
    check(sent.first?.thinking?.type == "adaptive" && sent.first?.fallbacks == "default" && sent.first?.beta == ClaudeClient.fallbackBeta,
          "another model thinks (it must) and asks for the fallback")

    // A model that will not go without thinking: asked once more with it.
    start = await claudeCalls().count
    let rethought = await LibrarySorting.propose(snapshot, key: "nothinking", choice: haiku, endpoint: claudeURL, waits: [0.05], idle: 10)
    sent = await calls(since: start)
    check(sent.count == 2 && sent[1].thinking?.type == "adaptive", "thinking refused off: asked again with it")
    if case .success = rethought {} else { check(false, "… and answered") }

    // Failures as words.
    check(await LibrarySorting.propose(snapshot, key: "bad", choice: haiku, endpoint: claudeURL, waits: [], idle: 10) == .failure(.invalidKey), "a bad key")
    check(await LibrarySorting.propose(snapshot, key: "", choice: haiku, endpoint: claudeURL, waits: [], idle: 10) == .failure(.noKey), "no key")
    check(await LibrarySorting.propose(snapshot, key: "good", choice: haiku, endpoint: nowhere, waits: [], idle: 10) == .failure(.network), "no network")
    await post("/_sorting", ["answers": ["Ich sortiere das gern, aber ohne JSON."]])
    check(await LibrarySorting.propose(snapshot, key: "good", choice: haiku, endpoint: claudeURL, waits: [], idle: 10) == .failure(.unreadable(.noJSON)),
          "an unusable answer: told so")
    await post("/_sorting", ["answers": ["{\"folders\": [{\"path\": [\"A/B\"], \"docs\": [1]}, {\"path\": [\"Gut\"], \"docs\": [2]}]}"]])
    if case let .success(checked) = await LibrarySorting.propose(snapshot, key: "good", choice: haiku, endpoint: claudeURL, waits: [], idle: 10) {
        check(checked.moves.count == 1 && checked.kept.contains { $0.reason == .invalidName("A/B") }, "what is invalid keeps its folder, the rest is proposed")
    } else {
        check(false, "a partly good answer is used")
    }
    check(!LibrarySorting.Failure.noKey.message.isEmpty, "a message without a key")

    // A larger library in blocks of at most 15, each told the folders the ones before it made.
    var many: [Doc] = []
    for n in 0..<40 { many.append(Doc(name: "Fach\(n % 4) Blatt \(n)", driveFileID: "M\(n)", driveParentID: nil)) }
    let big = LibrarySorting.snapshot(of: many, folders: [["Uni"]])
    start = await claudeCalls().count
    var batches: [Int] = []
    let bigResult = await LibrarySorting.propose(big, key: "good", choice: haiku, endpoint: claudeURL, waits: [0.05], idle: 20,
                                                 progress: { done, total in batches.append(done * 10 + total) })
    sent = await calls(since: start)
    check(sent.count == 3 && batches == [13, 23, 33], "40 documents: three blocks (\(batches))")
    check(sent.count == 3 && sent[1].text.first?.contains("Sortiert/Fach") == true && sent[0].text.first?.contains("Sortiert/Fach") == false,
          "the second is told the folders the first made")
    check(sent.count == 3 && sent[2].text.first?.contains("Block 3 von 3") == true && sent[2].text.first?.contains("bisher: 4") == true,
          "… and which block it is and how many folders are new so far")
    if case let .success(all) = bigResult {
        check(all.moves.count == 40 && Set(all.moves.map(\.id)).count == 40 && all.blocks == 3 && all.failedBlocks.isEmpty,
              "every document once in the one proposal")
    } else {
        check(false, "the blocks answered")
    }

    // A new document filed, with Haiku at "low" whatever the sorting is set to.
    defaults.set("claude-opus-5-5", forKey: ConfigStore.Key.sortingModel)
    defaults.set("max", forKey: ConfigStore.Key.sortingEffort)
    let filer = AutoFiler(library: lib)
    filer.key = { "good" }
    filer.endpoint = claudeURL
    filer.waits = [0.05]
    filer.idle = 10
    filer.settle = 0.2
    var shown: [[String]] = []
    filer.filed = { _, path, _ in shown.append(path) }
    var fresh = Doc(name: "Thermodynamik Skript", driveFileID: "1ThermoDriveIdXyZ987654321", driveParentID: nil)
    fresh.firstPageText = "Thermodynamik 1, Kapitel 1"
    fresh.location = .imported
    fresh = lib.add(fresh)
    check(fresh.folder == ["Importiert"], "it comes into the folder the default rule gives")
    start = await claudeCalls().count
    await post("/_sorting", ["answers": ["{\"path\": [\"Uni\", \"Thermodynamik\"]}"]])
    let filed = await filer.file(fresh.id)
    sent = await calls(since: start)
    check(filed == ["Uni", "Thermodynamik"] && lib.doc(fresh.id)?.folder == ["Uni", "Thermodynamik"] && shown == [["Uni", "Thermodynamik"]],
          "filed at once, and told")
    check(sent.count == 1 && sent[0].format == "json_schema" && sent[0].text.first?.components(separatedBy: "\n").filter { $0.hasPrefix("1\t") }.count == 1,
          "one tiny request: its line and the folders")
    check(sent.first?.model == "claude-haiku-5-5" && sent.first?.effort == "low", "Haiku at low, though the sorting is set to Opus at max")
    // At most one new folder level; nothing that only looks like a folder there (case, invisible characters).
    check(LibrarySorting.readPath("{\"path\": [\"Neu A\", \"Neu B\"]}", folders: lib.folders) == nil
          && LibrarySorting.readPath("{\"path\": [\"Uni\", \"Neu\"]}", folders: lib.folders) == ["Uni", "Neu"], "at most one new folder level")
    check(LibrarySorting.readPath("{\"path\": [\"uni\"]}", folders: lib.folders) == nil
          && LibrarySorting.readPath("{\"path\": [\"U\u{200B}ni\u{202E}\"]}", folders: lib.folders) == ["Uni"],
          "case differs: refused; invisible characters: the folder itself")
    check(FolderName.validate("Ma\u{200B}the\u{202E}\u{2066}") == .success("Mathe") && FolderName.key("Mathe\u{FEFF}") == FolderName.key("mathe")
          && MirrorNames.clean("Blatt\u{202E}fdp.exe") == "Blattfdp.exe" && LibrarySorting.collapse("a\u{200B}b\u{202E}c", limit: 10) == "abc",
          "format characters (Cf) are left out of folder names, Files app names and what is sent")
    let small = Array(await claudeRaw().dropFirst(start))
    check(small.count == 1 && small[0].count < 4_000 && leaks(small[0], ids: ids + ["1ThermoDriveIdXyZ987654321"]).isEmpty, "… small, and nothing but the fields: \(small.first?.count ?? 0) bytes")

    // Silently not: no key, switched off, offline, an unusable answer; never for what comes back from the
    // configuration or the trash.
    func newDoc(_ name: String) -> Doc {
        var doc = Doc(name: name, driveFileID: name, driveParentID: nil)
        doc.location = .imported
        return lib.add(doc)
    }
    start = await claudeCalls().count
    filer.key = { nil }
    let noKey = newDoc("Ohne Key")
    check(await filer.file(noKey.id) == nil && lib.doc(noKey.id)?.folder == ["Importiert"], "no key: stays where it came")
    filer.key = { "good" }
    filer.enabled = { false }
    let off = newDoc("Ausgeschaltet")
    check(await filer.file(off.id) == nil, "switched off: not filed")
    check(await calls(since: start).isEmpty, "… and nothing asked")
    filer.enabled = { true }
    filer.endpoint = nowhere
    let offline = newDoc("Offline")
    check(await filer.file(offline.id) == nil && lib.doc(offline.id)?.folder == ["Importiert"], "offline: stays, silently")
    filer.endpoint = claudeURL
    await post("/_sorting", ["answers": ["{\"path\": [\"a/b\"]}"]])
    let bad = newDoc("Schlechte Antwort")
    check(await filer.file(bad.id) == nil && lib.doc(bad.id)?.folder == ["Importiert"], "an unusable answer: stays")
    start = await claudeCalls().count
    lib.documentAdded = { doc, origin in filer.added(doc, origin: origin) }
    var restored = Doc(name: "Wiederhergestellt", driveFileID: "R1", driveParentID: nil)
    restored.location = .imported
    restored = lib.add(restored, origin: .restored)
    var recovered = Doc(name: "Gefunden", driveFileID: "R2", driveParentID: nil)
    recovered.location = .imported
    lib.add(recovered, origin: .recovered)
    try await Task.sleep(nanoseconds: 400_000_000)
    check(await calls(since: start).isEmpty && lib.doc(restored.id)?.folder == ["Importiert"], "restored from the configuration or found on disk: not filed")
    await post("/_sorting", ["answers": ["{\"path\": [\"Uni\", \"Aus dem Hook\"]}"]])
    let hooked = newDoc("Neu importiert")
    var waited = 0
    while lib.doc(hooked.id)?.folder != ["Uni", "Aus dem Hook"], waited < 50 {
        try await Task.sleep(nanoseconds: 100_000_000)
        waited += 1
    }
    check(lib.doc(hooked.id)?.folder == ["Uni", "Aus dem Hook"], "imported: filed through the one place new documents pass")
    // Many at once (an import of a whole folder): one request of the library's kind, not one each.
    start = await claudeCalls().count
    await post("/_sorting", ["answers": ["{\"folders\": [{\"path\": [\"Uni\", \"Stapel\"], \"docs\": [1, 2, 3, 4, 5, 6]}]}"]])
    let pile = (0..<6).map { newDoc("Stapel \($0)") }
    waited = 0
    while !pile.allSatisfy({ lib.doc($0.id)?.folder == ["Uni", "Stapel"] }), waited < 60 {
        try await Task.sleep(nanoseconds: 100_000_000)
        waited += 1
    }
    sent = await calls(since: start)
    check(pile.allSatisfy { lib.doc($0.id)?.folder == ["Uni", "Stapel"] } && sent.count == 1, "six imported at once: one request (\(sent.count)), all filed")
    check(sent.first?.model == "claude-haiku-5-5" && sent.first?.text.first?.components(separatedBy: "\n").filter { $0.contains("\tStapel ") }.count == 6,
          "… with Haiku, all six in it")
    lib.documentAdded = nil
    // Moved by the user while Claude answers: left where the user put it.
    await post("/_sorting", ["answers": ["{\"path\": [\"Uni\", \"Zu spät\"]}"]])
    filer.key = { "pings" }
    let moved = newDoc("Schon verschoben")
    async let late = filer.file(moved.id)
    try await Task.sleep(nanoseconds: 50_000_000)
    lib.moveDocuments([moved.id], to: ["Eigene Wahl"])
    let lateResult = await late
    check(lateResult == nil && lib.doc(moved.id)?.folder == ["Eigene Wahl"], "moved by the user meanwhile: left alone")

    // The settings: model and strength of the sorting, the two switches, through the configuration file.
    check(ClaudeUse.sorting.defaults == ClaudeChoice(model: "claude-haiku-5-5", effort: "low"), "Haiku 5.5, low by default")
    check(ClaudeModels.model("claude-haiku-5-5")?.efforts == ClaudeModels.efforts, "Haiku takes every strength")
    check(ClaudeModels.model("claude-haiku-5-5")?.skipsThinking(at: "low") == true && ClaudeModels.model("claude-haiku-5-5")?.skipsThinking(at: "max") == false
          && ClaudeModels.model("claude-opus-5-5")?.skipsThinking(at: "low") == false, "only Haiku goes without thinking, up to high")
    check(ClaudeUse.sorting.valid(model: "gpt-4", effort: "ultra") == ClaudeChoice(model: "claude-haiku-5-5", effort: "low"), "what this version does not offer: the default")
    var values = ConfigValues()
    check(values.sortingModel == "claude-haiku-5-5" && values.sortingEffort == "low" && values.autoSort && !values.driveOriginalCopies, "the defaults")
    values.sortingModel = "claude-opus-5-5"
    values.sortingEffort = "max"
    values.autoSort = false
    values.driveOriginalCopies = true
    let composed = ConfigLogic.compose(raw: [:], values: values, updatedAt: Date(), appVersion: "t")
    let back = ConfigLogic.values(from: composed)
    check(back.sortingModel == "claude-opus-5-5" && back.sortingEffort == "max" && !back.autoSort && back.driveOriginalCopies, "through the file and back")
    let settings = composed["settings"] as? [String: Any] ?? [:]
    check(settings["sorting_model"] as? String == "claude-opus-5-5" && settings["auto_sort"] as? Bool == false
          && settings["drive_original_copies"] as? Bool == true, "under their names in the file")
    let older = ConfigLogic.values(from: ["settings": ["review_model": "claude-opus-5-5"]])
    check(older.sortingModel == "claude-haiku-5-5" && older.autoSort && !older.driveOriginalCopies, "a file without them: the defaults")
    check(ConfigLogic.baseline(["settings": [:]]) == ConfigLogic.baseline(ConfigLogic.compose(raw: [:], values: ConfigValues(), updatedAt: Date(), appVersion: "")),
          "a file from before is no change of its own")

    // Through ConfigStore, as the app keeps them, to Drive and back on another iPad.
    defaults.set("claude-sonnet-5-5", forKey: ConfigStore.Key.sortingModel)
    defaults.set("medium", forKey: ConfigStore.Key.sortingEffort)
    defaults.set(false, forKey: ConfigStore.Key.autoSort)
    let store = ConfigStore(library: library)
    store.drive = { drive }
    await store.reconcile()
    store.collect()
    await store.push()
    let remote = await remoteConfig()?.json["settings"] as? [String: Any] ?? [:]
    check(remote["sorting_model"] as? String == "claude-sonnet-5-5" && remote["sorting_effort"] as? String == "medium" && remote["auto_sort"] as? Bool == false,
          "in Drive: \(remote["sorting_model"] ?? "–"), \(remote["sorting_effort"] ?? "–"), \(remote["auto_sort"] ?? "–")")
    check(ClaudeUse.sorting.current == ClaudeChoice(model: "claude-sonnet-5-5", effort: "medium"), "the choice as the settings hold it")
}

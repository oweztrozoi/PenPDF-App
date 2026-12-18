import Foundation

//  Sorting in blocks (SortingBlocks.swift): near-duplicate folder names merged, the limit on new folders, a block
//  that fails costing only its own documents, a run called off; and Apple Intelligence as a model of the API way
//  (AppleIntelligence.swift), which in this build (no Foundation Models framework on Linux) is "not in this build".

private func blockEntries(_ count: Int, folder: [String] = []) -> [LibrarySorting.Entry] {
    (1...count).map { LibrarySorting.Entry(index: $0, id: UUID(), name: "Dokument \($0)", folder: folder, origin: [], text: "Text \($0)") }
}

private func blockAnswer(_ groups: [(path: [String], docs: [Int])]) -> String {
    let object: [String: Any] = ["folders": groups.map { ["path": $0.path, "docs": $0.docs] as [String: Any] }]
    return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}

@MainActor
func phaseSortingBlocks() async throws {
    // Names that nearly repeat each other.
    let same: [(String, String)] = [("Übungen", "Übung"), ("Mathe", "mathe"), ("Mech", "Mechanik"), ("Uebungen", "Übungen"),
                                    ("LA", "Lineare Algebra"), ("LA 1", "Lineare Algebra 1"), ("Skripten", "Skript"), ("Prüfungen", "Pruefung")]
    for (a, b) in same { check(FolderMerge.similar(a, b), "„\(a)“ and „\(b)“ are one folder") }
    let apart: [(String, String)] = [("Mathe 1", "Mathe 2"), ("Physik", "Chemie"), ("Physik", "Physik 2"), ("LA", "Analysis"), ("Ab", "Abgaben")]
    for (a, b) in apart { check(!FolderMerge.similar(a, b), "„\(a)“ and „\(b)“ stay two folders") }
    let known = [["Uni"], ["Uni", "Übungen"], ["Archiv"]]
    check(FolderMerge.canonical(["uni", "Übung"], among: known) == ["Uni", "Übungen"], "a near-duplicate path spelt as the folder there")
    check(FolderMerge.canonical(["Archiv", "Übung"], among: known) == ["Archiv", "Übung"], "only beside the folder at its own place")
    check(FolderMerge.canonical(["Neu"], among: known) == ["Neu"], "a new name stays as it is")

    // An answer read with the merge: into the folder there, a new one spelt two ways counts once.
    let three = LibrarySorting.Snapshot(entries: blockEntries(3), folders: known)
    let mixed = blockAnswer([(["uni", "Übung"], [1]), (["Mathematik"], [2]), (["mathematik"], [3])])
    if case let .success(merged) = LibrarySorting.read(mixed, snapshot: three, tolerant: false, merge: true) {
        check(merged.moves.count == 3 && merged.moves[0].to == ["Uni", "Übungen"] && merged.moves[2].to == ["Mathematik"]
              && merged.newFolders == [["Mathematik"]], "merged: \(merged.moves.map(\.to)) new \(merged.newFolders)")
    } else {
        check(false, "the merged answer read")
    }
    if case let .success(strict) = LibrarySorting.read(mixed, snapshot: three, tolerant: false) {
        check(strict.kept.contains { $0.reason == .caseClash("uni") }, "without the merge the reading stays as strict as before")
    }

    // At most maxNewFolders new folders in a run: the fullest first, the documents of the others keep their folder.
    var many = LibrarySorting.Proposal()
    let ids = (0..<12).map { _ in UUID() }
    for n in 0..<12 {
        let folder = n < 3 ? "Voll" : "Einzeln \(n)"
        many.moves.append(LibrarySorting.Move(id: ids[n], name: "D\(n)", from: [], to: [folder]))
        if n == 0 || n >= 3 { many.newFolders.append([folder]) }
    }
    let limited = LibrarySorting.limitNewFolders(many, folders: [], used: 0)
    check(limited.accepted.count == LibrarySorting.maxNewFolders && limited.accepted.first == ["Voll"], "the fullest new folder first: \(limited.accepted)")
    check(limited.proposal.moves.count == 3 + LibrarySorting.maxNewFolders - 1
          && limited.proposal.kept.count == 12 - 3 - (LibrarySorting.maxNewFolders - 1)
          && limited.proposal.kept.allSatisfy { $0.reason == .folderLimit }, "the rest kept: \(limited.proposal.kept.count)")
    let later = LibrarySorting.limitNewFolders(many, folders: [], used: LibrarySorting.maxNewFolders)
    check(later.proposal.moves.isEmpty && later.accepted.isEmpty, "with the limit used up by earlier blocks, nothing new")

    // The rules in the prompt: existing folders first, two documents or an own subject, the style, no near-duplicates.
    for phrase in ["Bevorzuge die vorhandenen Ordner", "mindestens zwei Dokumente", "höchstens \(LibrarySorting.maxNewFolders) neue Ordner",
                   "Beinahe-Doppelten", "lieber unsortiert"] {
        check(LibrarySorting.systemPrompt.contains(phrase) && LibrarySorting.chatPrompt(three).contains(phrase), "the rules say „\(phrase)“")
    }

    // A block that fails costs only its own documents; the run goes on and ends in one proposal.
    let twenty = LibrarySorting.Snapshot(entries: blockEntries(20), folders: [])
    let haiku = ClaudeUse.sorting.defaults
    await post("/_sorting", ["answers": [blockAnswer([(["Alpha"], Array(1...10))]), "Leider kein JSON."]])
    var start = await claudeCalls().count
    var seen: [String] = []
    let partly = await LibrarySorting.propose(twenty, key: "good", choice: haiku, endpoint: claudeURL, waits: [], idle: 10,
                                              progress: { done, total in seen.append("\(done)/\(total)") })
    var sent = await calls(since: start)
    check(sent.count == 2 && seen == ["1/2", "2/2"], "two blocks asked: \(seen)")
    if case let .success(proposal) = partly {
        check(proposal.moves.count == 10 && proposal.failedBlocks == [2] && proposal.blocks == 2, "the first block's moves stay, the second failed")
        check(proposal.kept.count == 10 && proposal.kept.allSatisfy { if case .notSorted = $0.reason { return true } else { return false } },
              "its documents reported as not sorted: \(proposal.kept.first.map { $0.reason.text } ?? "")")
    } else {
        check(false, "a failed block does not end the run: \(partly)")
    }

    // Every block failing is a failure; one that every further block would meet too (a bad key) ends the run.
    await post("/_sorting", ["answers": ["nichts", "auch nichts"]])
    check(await LibrarySorting.propose(twenty, key: "good", choice: haiku, endpoint: claudeURL, waits: [], idle: 10) == .failure(.unreadable(.noJSON)),
          "no block through: told why")
    start = await claudeCalls().count
    check(await LibrarySorting.propose(twenty, key: "bad", choice: haiku, endpoint: claudeURL, waits: [], idle: 10) == .failure(.invalidKey),
          "a bad key: told so")
    sent = await calls(since: start)
    check(sent.count == 1, "… after one request, not one per block (\(sent.count))")

    // Called off: no block asked.
    start = await claudeCalls().count
    let run = Task { await LibrarySorting.propose(twenty, key: "good", choice: haiku, endpoint: claudeURL, waits: [], idle: 10) }
    run.cancel()
    check(await run.value == .failure(.cancelled), "called off before the first block")
    sent = await calls(since: start)
    check(sent.isEmpty, "… and nothing sent")
}

@MainActor
func phaseAppleModel() async throws {
    let apple = ClaudeModels.apple
    check(AppleIntelligence.status == .notInBuild && AppleIntelligence.status.reason != nil, "without the framework: not in this build, with why")
    check(ClaudeModels.model(AppleIntelligence.modelID) == apple && ClaudeModels.offered.last == apple && !ClaudeModels.all.contains(apple),
          "listed after the Claude models")
    check(apple.provider == .apple && apple.efforts.isEmpty && !apple.readsImages && !apple.fallbacks, "no strength, no pictures, no fallback")

    // Chosen for what goes with text; never for a call with pictures.
    for use in [ClaudeUse.sorting, .template, .sticker] {
        let choice = use.valid(model: apple.id, effort: "low")
        check(choice == ClaudeChoice(model: apple.id, effort: nil) && choice.provider == .apple, "\(use): Apple Intelligence can be chosen")
        check(use.unavailableReason(apple, apple: .available) == nil, "\(use): selectable where available")
        check(use.unavailableReason(apple, apple: .notEnabled) == AppleModelStatus.notEnabled.reason, "\(use): greyed with the reason when off")
    }
    for use in [ClaudeUse.review, .transcription] {
        check(use.valid(model: apple.id, effort: nil) == use.defaults, "\(use): a stored Apple choice falls back to the default Claude model")
        check(use.unavailableReason(apple, apple: .available) == AppleIntelligence.imagesMessage, "\(use): the hint on pictures")
    }
    check(ClaudeUse.review.unavailableReason(ClaudeModels.all[0], apple: .notInBuild) == nil, "Claude models stay selectable")
    check(SettingsSummary.choice(ClaudeChoice(model: apple.id, effort: nil)) == AppleIntelligence.name, "shown by its name")
    check(ClaudeUse.sorting.current.provider == .claude, "Claude stays the default")

    // Asked without a key and without the framework: told why, nothing sent to Claude.
    let start = await claudeCalls().count
    let choice = ClaudeChoice(model: apple.id, effort: nil)
    let snapshot = LibrarySorting.Snapshot(entries: blockEntries(20), folders: [["Uni"]])
    check(await LibrarySorting.propose(snapshot, key: "", choice: choice, endpoint: claudeURL, waits: [], idle: 10)
          == .failure(.onDevice(.unavailable(.notInBuild))), "sorting: not available, told why")
    do {
        _ = try await StickerAI.generate(wish: "Eine Katze", apiKey: nil, choice: choice, endpoint: claudeURL, waits: [], idle: 10)
        check(false, "a sticker without the model")
    } catch let failure as StickerAI.Failure {
        check(failure == .onDevice(.unavailable(.notInBuild)) && failure.errorDescription == AppleModelStatus.notInBuild.reason,
              "sticker: no key asked for, the reason told")
    }
    do {
        _ = try await TemplateAI.generate(wish: "Karos", base: nil, apiKey: nil, choice: choice, endpoint: claudeURL, waits: [], idle: 10)
        check(false, "a template without the model")
    } catch let failure as TemplateAI.Failure {
        check(failure == .onDevice(.unavailable(.notInBuild)), "template: the reason told")
    }
    check(await calls(since: start).isEmpty, "nothing went to the Claude API")

    // A block fits the small context: rules, 30 folders, eight documents with long names and text, the answer.
    let folders = (1...30).map { ["Fach \($0)", "Übungen"] }
    let long = (1...8).map {
        LibrarySorting.Entry(index: $0, id: UUID(), name: String(repeating: "Langer Dateiname ", count: 8), folder: ["Fach 1"], origin: [],
                             text: String(repeating: "Berechnen Sie den Grenzwert ", count: 12))
    }
    let block = LibrarySorting.Snapshot(entries: LibrarySorting.compact(long), folders: folders)
    let used = AppleIntelligence.tokens(LibrarySorting.systemPrompt) + AppleIntelligence.tokens(LibrarySorting.request(block, block: (1, 5, 3)))
        + min(1200, 150 + 8 * 40)
    check(used < AppleIntelligence.contextTokens, "eight documents fit Apple Intelligence's context: \(used) of \(AppleIntelligence.contextTokens) tokens")
    check(LibrarySorting.blockSize(for: choice) == LibrarySorting.appleBlockSize && LibrarySorting.blockSize(for: ClaudeUse.sorting.defaults) == 15,
          "smaller blocks on the iPad")
    let template = AppleIntelligence.tokens(TemplateAI.systemPrompt) + AppleIntelligence.tokens(TemplateAI.userText(wish: "Karos 5 mm", base: nil))
    let sticker = AppleIntelligence.tokens(StickerAI.systemPrompt) + AppleIntelligence.tokens(StickerAI.userText(wish: "Eine Katze"))
    check(template < 2000 && sticker < 1500, "template and sticker prompts leave room for the answer: \(template), \(sticker) tokens")
}

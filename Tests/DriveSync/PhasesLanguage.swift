import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  The app's language (Language.swift) and a language made by an AI (LanguageAI.swift).

/// The app in `choice`, with own languages in `store`.
private func speak(_ choice: String, _ store: LanguageStore? = nil) {
    if let store { AppLanguage.store = store }
    AppLanguage.choose(choice)
}

func phaseLanguage() async throws {
    let store = LanguageStore(directory: scratch("languages"))
    speak("system", store)

    // The texts as the code holds them.
    check(ClaudeModels.offered.last?.name == "Apple Intelligence (auf dem Gerät)", "the model's name in German")
    let count = 3, name = "Mathe {2}"
    check(tr("\(count) Dokumente") == "3 Dokumente" && tr("Fertig") == "Fertig", "German as written")
    let phrase: Phrase = "„\(name)“ und \(count) weitere"
    check(phrase.key == "„{1}“ und {2} weitere" && phrase.values == ["Mathe {2}", "3"], "the key and what is put in")
    check(Phrase.fill("{2} × {1}", with: ["a", "b"]) == "b × a" && Phrase.fill("{1} {3} { {x}", with: ["{2}"]) == "{2} {3} { {x}",
          "another order; what is put in is not looked through; unknown braces stay")
    check(Phrase.slots(in: "{2} a {1} {1} {x} { {10}") == [1, 1, 2, 10], "the placeholders of a text")

    // English, and the iPad's own choice.
    check(AppLanguage.pairs.count > 1300 && AppLanguage.pairs.allSatisfy { Phrase.slots(in: $0.de) == Phrase.slots(in: $0.en) }, "English is there, placeholders and all")
    speak("en")
    check(tr("Fertig") == "Done" && tr("\(count) Dokumente") == "3 documents" && !AppLanguage.isGerman, "English")
    check(ClaudeModels.offered.last?.name == "Apple Intelligence (on device)", "names in lists follow, too")
    check(tr("Diesen Text gibt es nicht") == "Diesen Text gibt es nicht", "without a translation: German")
    AppLanguage.preferred = ["en-US", "de-AT"]
    speak("system")
    check(tr("Fertig") == "Done" && AppLanguage.active.id == "en", "an iPad in English")
    AppLanguage.preferred = ["de-AT"]
    speak("system")
    check(tr("Fertig") == "Fertig" && AppLanguage.active.id == "de", "an iPad in German")
    check(AppLanguage.valid(nil) == "system" && AppLanguage.valid("fr") == "system" && AppLanguage.valid("own:../x") == "system" && AppLanguage.valid("own:A-1") == "own:A-1",
          "only choices that can be")

    // A fit translation.
    check(LanguageStore.fit("  2 {1}\n", to: " ({1} Seiten) ") == " 2 {1} " && LanguageStore.fit("{1}", to: "a") == nil && LanguageStore.fit("x", to: "{1}") == nil
          && LanguageStore.fit(" ", to: "a") == nil && LanguageStore.fit("{1} {1}", to: "{1}") == nil && LanguageStore.fit("a", to: "\n\nb") == "\n\na",
          "the white space of the original, the same placeholders, never empty")

    // A language of one's own: stored, shown, English where it lacks a text.
    var own = OwnLanguage(id: "A-1", name: "Türkisch", code: LanguageStore.code(for: "Türkisch"), updated: Date(timeIntervalSince1970: 1_800_000_000),
                          texts: ["Fertig": "Bitti", "{1} Dokumente": "{1} belge"])
    check(own.code == "tr" && LanguageStore.code(for: "turkish") == "tr" && LanguageStore.code(for: "Plattdeutsch") == nil, "the code of a language: \(own.code ?? "-")")
    try store.save(own)
    check(store.languages() == [own] && store.language("A-1") == own && store.language("../A-1") == nil, "stored and read")
    speak("own:A-1")
    check(tr("Fertig") == "Bitti" && tr("\(count) Dokumente") == "3 belge" && tr("Abbrechen") == "Cancel", "shown, the rest in English")
    check(own.missing(of: AppLanguage.pairs).count == AppLanguage.pairs.count - 2, "what it lacks")
    own.texts["Abbrechen"] = "İptal"
    try store.save(own)
    AppLanguage.refresh()
    check(tr("Abbrechen") == "İptal", "new words show without another choice")
    store.delete("A-1")
    AppLanguage.refresh()
    check(tr("Fertig") == "Fertig", "deleted: the iPad's language")

    // Files from others.
    let file = try LanguageStore.encode(own)
    check(LanguageStore.decode(file) == own, "out and in again")
    let foreign = Data(#"{"penpdf_language": 1, "id": "../../x", "name": "  Böse\u202e\nSprache ", "code": "t r", "texts": {"Fertig": "Ok", "{1} Dokumente": "viele", "Name": 3}}"#.utf8)
    let read = LanguageStore.decode(foreign)
    check(read?.name == "Böse Sprache" && read?.code == nil && read?.texts == ["Fertig": "Ok"] && read.map { LanguageStore.isValidID($0.id) } == true,
          "a file from outside: a safe id, a clean name, only texts that fit (\(String(describing: read)))")
    check(LanguageStore.decode(Data("[]".utf8)) == nil && LanguageStore.decode(Data(#"{"texts": {}}"#.utf8)) == nil, "anything else is none")

    // What is written into files stays the same in every language.
    speak("en")
    check(Config.annotatedName(for: "Mathe") == "Mathe (Notizen).pdf" && MirrorNames.readmeName == "Über diesen Ordner.txt", "file names stay")

    // The AI is asked to answer in the language; in German nothing changes.
    let english = CorrectionPrompt.system(.both), englishText = ClaudeClient.systemPrompt, englishSort = LibrarySorting.systemPrompt
    try store.save(own)
    speak("own:A-1")
    let turkish = CorrectionPrompt.system(.both)
    speak("de")
    let german = CorrectionPrompt.system(.both)
    check(german.hasSuffix("statt zu raten. Antworte auf Deutsch.") && ClaudeClient.systemPrompt.hasSuffix("statt zu raten. Antworte auf Deutsch."), "German requests as before")
    check(english.hasSuffix("instead of guessing. Answer in English.") && englishText.hasSuffix("instead of guessing. Answer in English."), "English requests ask for English answers")
    check(turkish.contains("Answer in the language “Türkisch”: everything") && turkish.hasPrefix(String(english.prefix(500))), "a language of one's own: the English request, the answer in that language")
    check(englishSort.contains("name new ones in English.") && !LibrarySorting.systemPrompt.contains("name new ones"), "new folders, too")
    check(CorrectionPrompt.formatHash(.both) != { speak("en"); defer { speak("de") }; return CorrectionPrompt.formatHash(.both) }(), "a chat's short requests start over in another language")

    // In the configuration file.
    var values = ConfigValues()
    values.language = "en"
    let written = ConfigLogic.compose(raw: [:], values: values, updatedAt: Date(), appVersion: "1")
    check((written["settings"] as? [String: Any])?["app_language"] as? String == "en" && ConfigLogic.values(from: written).language == "en"
          && ConfigLogic.values(from: [:]).language == "system", "the choice is in the file")
}

func phaseLanguageAI() async throws {
    let pairs = AppLanguage.pairs

    // Portions: everything once, in order, none too long.
    let portions = LanguageAI.portions(pairs, size: LanguageAI.apiPortion)
    check(portions.flatMap { $0 } == pairs && portions.allSatisfy { !$0.isEmpty }, "every text in one portion")
    check(portions.allSatisfy { $0.count == 1 || $0.reduce(0) { $0 + $1.de.count + 12 } <= LanguageAI.apiPortion }, "\(portions.count) portions, none too long")
    let chats = LanguageAI.portions(pairs, size: LanguageAI.chatPortion)
    check(chats.count < portions.count && chats.count <= 9, "\(chats.count) for a chat")
    let longest = chats.map { LanguageAI.chatPrompt($0, language: "Türkisch", code: "123456").count }.max() ?? 0
    print("   \(pairs.count) texts, \(portions.count) portions for the API, \(chats.count) for a chat, the longest chat request \(longest) characters")

    // A chat's request and its answers.
    let portion = [LanguagePair(de: "Fertig", en: "Done"), LanguagePair(de: "\n\nAchtung: „{1}“", en: "\n\nCareful: “{1}”"), LanguagePair(de: "{1} von {2}", en: "{1} of {2}")]
    let prompt = LanguageAI.chatPrompt(portion, language: "Türkisch", code: "123456")
    check(prompt.contains("„Türkisch“") && prompt.contains(#"{"n": 2, "de": "\n\nAchtung: „{1}“""#) && prompt.contains("\"code\": \"123456\"") && ClipboardAnswer.isOwnRequest(prompt)
          && ClipboardAnswer.carries(prompt, code: "123456"), "the request with numbers, code and mark")
    let want = ["Fertig": "Bitti", "\n\nAchtung: „{1}“": "\n\nDikkat: “{1}”", "{1} von {2}": "{2} / {1}"]
    let answer = "{\"code\": \"123456\", \"texts\": {\"1\": \"Bitti\", \"2\": \"Dikkat: “{1}”\", \"3\": \"{2} / {1}\"}}"
    check(LanguageAI.read(answer, portion: portion) == want, "the table read")
    check(LanguageAI.read("Klar! {hier} kommt sie:\n```json\n\(answer)\n```\nPenPDF-Code: 123456", portion: portion) == want, "with a chat's words around it")
    check(LanguageAI.read("Hier {\"a\": 1} und\n\(answer)\nfertig {gut}", portion: portion) == want, "with other braces around it")
    check(LanguageAI.read(#"{"texts": [{"n": 1, "t": "Bitti"}, {"n": "3", "text": "{1}"}, {"n": 9, "t": "x"}, {"n": 2}]}"#, portion: portion) == ["Fertig": "Bitti"],
          "the list read; what does not fit or is not asked for is left out")
    check(LanguageAI.read("Das mache ich nicht.", portion: portion) == nil && LanguageAI.read(#"{"feedback": "…"}"#, portion: portion) == nil && LanguageAI.read("{\"texts\": {\"1\": \"Bit", portion: portion) == nil,
          "no table: none")

    // The portion waited for, across a restart.
    let suite = suite("language-ai")
    let request = LanguageChatRequest(code: "123456", language: "A", texts: portion.map(\.de))
    request.keep(in: suite)
    check(LanguageChatRequest.waiting(in: suite) == request && request.portion(of: pairs).map(\.de) == portion.map(\.de), "kept")
    LanguageChatRequest.forget(in: suite)
    check(LanguageChatRequest.waiting(in: suite) == nil, "forgotten")

    // Through the API.
    actor Bag {
        var texts: [String: String] = [:], calls = 0
        func take(_ new: [String: String]) { texts.merge(new) { _, new in new }; calls += 1 }
    }
    let choice = ClaudeUse.translation.defaults
    check(choice == ClaudeChoice(model: "claude-sonnet-5-5", effort: "low") && ClaudeUse.translation.valid(model: ClaudeModels.apple.id, effort: nil).model == "claude-sonnet-5-5"
          && ClaudeUse.translation.unavailableReason(ClaudeModels.apple, apple: .available) != nil, "Sonnet, never the small model on the iPad")
    var start = await claudeCalls().count
    let all = Bag()
    let failure = await LanguageAI.run(pairs, to: "Türkisch", key: "good", choice: choice, endpoint: claudeURL, waits: [0.05], idle: 10) { await all.take($0) }
    var sent = await calls(since: start)
    let texts = await all.texts
    check(failure == nil && texts.count == pairs.count && sent.count == portions.count, "every text translated with \(sent.count) requests")
    check(texts["Fertig"] == "«Done»" && pairs.allSatisfy { texts[$0.de].map(Phrase.slots(in:)) == Phrase.slots(in: $0.de) }, "each with its placeholders")
    check(sent.allSatisfy { $0.format == "json_schema" && $0.stream && $0.max_tokens == 32_000 && $0.system?.contains("„Türkisch“") == true && $0.images == 0 }, "structured, streamed")

    // Left out texts are asked for once more; broken ones stay away.
    start = await claudeCalls().count
    let gaps = Bag()
    check(await LanguageAI.run(pairs, to: "Türkisch", key: "gaps", choice: choice, endpoint: claudeURL, waits: [0.05], idle: 10) { await gaps.take($0) } == nil, "gaps: no failure")
    sent = await calls(since: start)
    check(await gaps.texts.count == pairs.count && sent.count == portions.count + 1, "the gaps closed with one request more (\(sent.count))")
    let broken = Bag()
    _ = await LanguageAI.run(portion, to: "Türkisch", key: "slots", choice: choice, endpoint: claudeURL, waits: [0.05], idle: 10) { await broken.take($0) }
    check(await broken.texts == ["Fertig": "«Done»"], "texts without their placeholders are not taken")

    // Failures stop the run and say why.
    start = await claudeCalls().count
    let bad = Bag()
    check(await LanguageAI.run(pairs, to: "Türkisch", key: "bad", choice: choice, endpoint: claudeURL, waits: [], idle: 10) { await bad.take($0) } == .invalidKey, "a bad key")
    sent = await calls(since: start)
    check(sent.count <= LanguageAI.parallel, "… not asked for every portion (\(sent.count))")
    check(await LanguageAI.run(portion, to: "Türkisch", key: "", choice: choice, endpoint: claudeURL, waits: [], idle: 10) { _ in } == .noKey, "no key")
    check(await LanguageAI.run(portion, to: "Türkisch", key: "refuse", choice: choice, endpoint: claudeURL, waits: [], idle: 10) { _ in } == .refused, "refused")
    check(!LanguageAI.message(.refused).contains("Sortierung") && !LanguageAI.message(.truncated).contains("Sortieren"), "said in words that fit")
}

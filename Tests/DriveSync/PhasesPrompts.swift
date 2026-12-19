import Foundation

//  The requests to an AI in German and in English (EnglishPrompts.swift): the English one must name the same fields,
//  LaTeX commands, SVG elements, codes and limits as the German one, since the app reads the answers of both the same
//  way. With PENPDF_DUMP the German ones are written into that file, to compare them with another version's.

/// Every request the app can make, by name, in the language it speaks.
@MainActor
private func requests() -> [(name: String, text: String)] {
    let code = "482913"
    var finding = CorrectionFinding(id: "b1.1", kind: "error", headline: "X", text: "Y", steps: [])
    finding.status = .open
    var hint = finding
    hint.id = "b1.2"
    hint.kind = "hint"
    hint.status = .improved
    let example = CorrectionExample(id: "b1", title: "T 1", region: "r1", summary: "S", findings: [finding, hint], sections: [], ok: [])
    let set = CorrectionSet(examples: [example])
    let entry = LibrarySorting.Entry(index: 1, id: UUID(), name: "N", folder: [], origin: [], text: "")
    var snapshot = LibrarySorting.Snapshot(entries: [entry], folders: [])
    snapshot.requestID = code
    let pairs = [LanguagePair(de: "A {1}", en: "B {1}")]
    var all: [(String, String)] = []
    for mode in CorrectionAnswerMode.allCases {
        all.append(("system \(mode)", CorrectionPrompt.system(mode)))
        all.append(("system \(mode) code", CorrectionPrompt.system(mode, code: code)))
        for images in [1, 3] {
            for short in [false, true] {
                all.append(("chat \(mode) \(images) \(short)", CorrectionPrompt.chat(mode: mode, images: images, context: "C", extra: "E", task: nil, code: code, short: short)))
            }
        }
    }
    for brief in [false, true] {
        all.append(("recheck \(brief)", CorrectionPrompt.recheckTask([example], brief: brief)))
        all.append(("context \(brief)", CorrectionPrompt.context(set, pictured: ["r1"], brief: brief)))
    }
    all.append(("review chat", ClaudeClient.chatPrompt(history: [], extra: "E")))
    all.append(("sorting", LibrarySorting.systemPrompt))
    all.append(("sorting request", LibrarySorting.request(snapshot, block: (2, 3, 4))))
    all.append(("sorting chat", LibrarySorting.chatPrompt(snapshot)))
    all.append(("sorting one", LibrarySorting.autoSystemPrompt))
    all.append(("sorting one request", LibrarySorting.autoRequest(entry, folders: [])))
    all.append(("template", TemplateAI.systemPrompt))
    all.append(("template wish", TemplateAI.userText(wish: "W", base: nil)))
    all.append(("template chat", TemplateSpec.chatPrompt(wish: "W", base: nil, code: code)))
    all.append(("template chat plain", TemplateSpec.chatPrompt(wish: "W", base: nil)))
    all.append(("sticker", StickerAI.systemPrompt))
    all.append(("sticker wish", StickerAI.userText(wish: "W")))
    all.append(("sticker chat", StickerAI.chatPrompt(wish: "W", code: code)))
    all.append(("sticker chat plain", StickerAI.chatPrompt(wish: "W")))
    all.append(("rewrite", RewriteFormat.systemPrompt))
    all.append(("rewrite task", RewriteFormat.task))
    all.append(("rewrite chat", RewriteFormat.chatPrompt(pictures: 3, code: code)))
    all.append(("transcription", Transcription.systemPrompt))
    all.append(("translation", LanguageAI.systemPrompt("L") + LanguageAI.answerForm))
    all.append(("translation chat", LanguageAI.chatPrompt(pairs, language: "L", code: code)))
    return all
}

private func tokens(_ pattern: String, in text: String) -> [String] {
    let regex = try! NSRegularExpression(pattern: pattern)
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { String(text[Range($0.range, in: text)!]) }
}

@MainActor
func phasePrompts() async throws {
    AppLanguage.store = LanguageStore(directory: scratch("prompts"))
    AppLanguage.choose("de")
    let german = requests()
    if let path = ProcessInfo.processInfo.environment["PENPDF_DUMP"] {
        let data = try JSONSerialization.data(withJSONObject: german.map { [$0.name, $0.text] }, options: [.prettyPrinted])
        try data.write(to: URL(fileURLWithPath: path))
    }
    AppLanguage.choose("en")
    let english = requests()
    check(german.map(\.name) == english.map(\.name) && german.count > 35, "\(german.count) requests in both languages")

    // What the app reads out of an answer, or draws, is the same in both.
    let patterns: [(what: String, pattern: String)] = [
        ("field names", #""[a-z_][a-z_0-9]*"(?=:)"#), ("LaTeX", #"\\[a-zA-Z]+"#), ("SVG", #"</?[a-z]+[ >]"#),
        ("the fence", "```[a-z\\-]*"), ("colours and placeholders", #"#[0-9A-Fa-f]{6}|\{\d\}"#), ("the code", "PenPDF-Code: \\d+|482913"),
    ]
    for ((name, de), (_, en)) in zip(german, english) {
        for (what, pattern) in patterns {
            let a = Set(tokens(pattern, in: de)), b = Set(tokens(pattern, in: en))
            check(a == b, "\(name): \(what) differ: only German \(a.subtracting(b).sorted()), only English \(b.subtracting(a).sorted())")
        }
        let a = tokens(#"\d+(?:\.\d+)?"#, in: de).sorted(), b = tokens(#"\d+(?:\.\d+)?"#, in: en).sorted()
        check(Set(a) == Set(b), "\(name): other numbers: \(Set(a).symmetricDifference(Set(b)).sorted())")
        // No German left in it (file and field names aside).
        var rest = en
        for kept in ["(Notizen)", "(bearbeitet)", "\"anfrage\"", "penpdf-korrektur"] { rest = rest.replacingOccurrences(of: kept, with: "") }
        let left = tokens(#"(?i)\b(der|die|das|und|oder|nicht|ist|mit|für|eine?|Antworte|Aufgabe|Bild|Seite)\b|\w*[äöüß]\w*|„"#, in: rest).filter { !["die", "α"].contains($0) }
        check(left.isEmpty, "\(name): German in the English request: \(left.prefix(8))")
        check(Double(en.count) > Double(de.count) * 0.75 && en.count < de.count * 5 / 4 + 40, "\(name): of about the same length (\(de.count), \(en.count))")
    }

    // The request itself is never taken for its answer, in whichever language it was copied.
    let asked = english.first { $0.name == "sorting chat" }!.text, earlier = german.first { $0.name == "sorting chat" }!.text
    var snapshot = LibrarySorting.Snapshot(entries: [LibrarySorting.Entry(index: 1, id: UUID(), name: "N", folder: [], origin: [], text: "")], folders: [])
    snapshot.requestID = "482913"
    for language in ["de", "en"] {
        AppLanguage.choose(language)
        check(ClipboardAnswer.isOwnRequest(asked) && ClipboardAnswer.isOwnRequest(earlier), "\(language): both known as requests")
        check(LibrarySorting.read(asked, snapshot: snapshot, tolerant: true) == .failure(.ownRequest)
              && LibrarySorting.read(earlier, snapshot: snapshot, tolerant: true) == .failure(.ownRequest), "\(language): … of the sorting, too")
        check(CorrectionChatPicture.label(2) == (language == "de" ? "Bild 2" : "Image 2"), "the picture carries the name the request uses")
    }
    check(english.first { $0.name.hasPrefix("chat both 3 false") }!.text.contains("image 0 to image 2"), "… and names it")
    AppLanguage.choose("en")
    check(TemplateSpec.cornellExample.name == "Cornell notes", "the example template in English")
    if case let .success(reading) = TemplateSpec.parse(text: TemplateSpec.formatDescription) {
        check(reading.spec == TemplateSpec.cornellExample, "the description reads as its example")
    } else { check(false, "the description reads as a template") }
    check(Transcription.uncertainCount(in: "a\nUncertain spots: 3") == 3 && Transcription.uncertainCount(in: "[?x] [illegible]") == 2
          && Transcription.uncertainCount(in: "a\nUnsichere Stellen: 4") == 4, "uncertain spots counted in both languages")
}

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  The Claude API: the stream, the transcription, the review.
//  Each phase is a function of its own, called from main.swift (one phase per process).

// MARK: The stream of the Messages API, piece by piece, and what is asked again
@MainActor
func phaseStream() async throws {
    // A stream as the documentation shows it, with a thinking block first; lines end in CRLF here.
    let events: [(String, String)] = [
        ("message_start", #"{"type":"message_start","message":{"id":"msg_1","type":"message","role":"assistant","content":[],"model":"claude-opus-5-5","stop_reason":null,"usage":{"input_tokens":25,"output_tokens":1}}}"#),
        ("content_block_start", #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#),
        ("ping", #"{"type":"ping"}"#),
        ("content_block_delta", #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Erst lesen."}}"#),
        ("content_block_delta", #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"EqQB"}}"#),
        ("content_block_stop", #"{"type":"content_block_stop","index":0}"#),
        ("content_block_start", #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#),
        ("content_block_delta", #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Grenzwert für h "}}"#),
        ("future_event", #"{"type":"future_event","whatever":1}"#),
        ("content_block_delta", #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"→ 0: ½"}}"#),
        ("content_block_stop", #"{"type":"content_block_stop","index":1}"#),
        ("message_delta", #"{"type":"message_delta","delta":{"stop_reason":"end_turn","stop_sequence":null},"usage":{"output_tokens":15}}"#),
        ("message_delta", #"{"type":"message_delta","delta":{},"usage":{"output_tokens":42}}"#),
        ("message_stop", #"{"type":"message_stop"}"#),
    ]
    let wire = Data((": a comment\r\n" + events.map { "event: \($0.0)\r\ndata: \($0.1)\r\n\r\n" }.joined()).utf8)
    var whole = ClaudeStreamReader()
    whole.feed(wire)
    whole.finish()
    check(whole.answer == ClaudeAPI.Answer(text: "Grenzwert für h → 0: ½", stopReason: "end_turn", model: "claude-opus-5-5",
                                          usage: ClaudeAPI.Usage(input: 25, output: 42), refusal: nil) && whole.stopped && whole.thinking == 1,
          "the text of the text blocks, the stop reason, the model, the last (cumulative) token count")
    var bytewise = ClaudeStreamReader()
    for byte in wire { bytewise.feed(Data([byte])) }
    bytewise.finish()
    check(bytewise.answer == whole.answer && bytewise.stopped, "the same when it arrives byte by byte, characters of several bytes cut apart")
    var cut = ClaudeStreamReader()
    cut.feed(Data(#"event: message_start\#ndata: {"type":"message_start","message":{"model":"claude-haiku-5-5"}}\#n\#nevent: message_delta\#ndata: {"type":"message_delta","delta":{"stop_reason":"max_tokens"}}"#.utf8))
    check(cut.answer.stopReason.isEmpty, "an event counts only once it is complete")
    cut.finish()
    check(cut.answer.model == "claude-haiku-5-5" && cut.answer.stopReason == "max_tokens" && !cut.stopped, "the last event at the end of the stream counts; without message_stop it is not complete")
    var split = ClaudeStreamReader()
    split.feed(Data("data: {\"type\":\"content_block_delta\",\ndata: \"delta\":{\"type\":\"text_delta\",\"text\":\"zwei Zeilen\"}}\n\n".utf8))
    check(split.answer.text == "zwei Zeilen", "data over several lines is one event; the type comes from the data")
    var fallen = ClaudeStreamReader()
    fallen.feed(Data((events.prefix(1).map { "event: \($0.0)\ndata: \($0.1)\n\n" }.joined()
        + "event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\",\"text\":\"{\\\"a\\\":\"}}\n\n"
        + "event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":1,\"content_block\":{\"type\":\"fallback\",\"from\":{\"model\":\"claude-opus-5-5\"},\"to\":{\"model\":\"claude-opus-4-8\"}}}\n\n"
        + "event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":2,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}\n\n"
        + "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":2,\"delta\":{\"type\":\"text_delta\",\"text\":\"1}\"}}\n\n").utf8))
    check(fallen.answer.text == #"{"a":1}"# && fallen.answer.model == "claude-opus-4-8", "a fallback in the middle: the text goes on, the model is the one that took over")
    var served = ClaudeStreamReader()
    served.feed(Data("event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":9,\"iterations\":[{\"type\":\"message\",\"model\":\"claude-fable-5-2\"},{\"type\":\"fallback_message\",\"model\":\"claude-opus-5\"}]}}\n\n".utf8))
    check(served.answer.model == "claude-opus-5", "the model that served, from the iterations of the usage")
    var refused = ClaudeStreamReader()
    refused.feed(Data("event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"refusal\",\"stop_details\":{\"type\":\"refusal\",\"category\":\"cyber\",\"explanation\":\"x\"}}}\n\n".utf8))
    check(refused.answer.stopReason == "refusal" && refused.answer.refusal == "cyber", "a refusal with its category")
    var broken = ClaudeStreamReader()
    broken.feed(Data((events.prefix(2).map { "event: \($0.0)\ndata: \($0.1)\n\n" }.joined()
        + "event: error\ndata: {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"Overloaded\"}}\n\n"
        + events.suffix(1).map { "event: \($0.0)\ndata: \($0.1)\n\n" }.joined()).utf8))
    check(broken.error == ClaudeAPI.APIError(type: "overloaded_error", message: "Overloaded") && !broken.stopped, "an error event ends the stream; nothing after it counts")

    // What is asked again: only what cannot have been paid for.
    let api = { (type: String) in ClaudeAPI.APIError(type: type, message: "") }
    check(ClaudeAPI.delay(after: .unreachable, planned: 2) == 2, "no connection: again, after the planned wait")
    check(ClaudeAPI.delay(after: .status(529, api("overloaded_error")), planned: 6) == 6 && ClaudeAPI.delay(after: .status(500, api("api_error")), planned: 2) == 2
          && ClaudeAPI.delay(after: .status(429, api("rate_limit_error")), planned: 2) == 2, "429 and 5xx before the answer: again")
    var later = api("rate_limit_error")
    later.retryAfter = 7
    check(ClaudeAPI.delay(after: .status(429, later), planned: 2) == 7, "retry-after: that long")
    later.retryAfter = 600
    check(ClaudeAPI.delay(after: .status(429, later), planned: 2) == nil, "a retry-after of ten minutes: not waited for")
    var capped = api("rate_limit_error")
    capped.code = "enforced_spend_limit_reached"
    check(ClaudeAPI.delay(after: .status(429, capped), planned: 2) == nil, "a spend limit reached: not again")
    check([ClaudeAPI.Failure.status(400, api("invalid_request_error")), .status(401, api("authentication_error")), .event(api("overloaded_error")),
           .lost(.silence), .lost(.connection), .lost(.background), .cancelled].allSatisfy { ClaudeAPI.delay(after: $0, planned: 2) == nil },
          "a 4xx, an error in the middle of the answer, a lost answer: never again")

    // Over the wire.
    let quick = ["model": "claude-haiku-5-5", "max_tokens": 1024, "messages": [["role": "user", "content": [["type": "text", "text": "Hallo"]]]]] as [String: Any]
    var start = (await claudeCalls()).count
    let streamed = await ClaudeAPI.send(quick, key: "good", endpoint: claudeURL)
    if case let .success(answer) = streamed {
        check(answer.text == "ok" && answer.stopReason == "end_turn" && answer.model == "claude-haiku-5-5" && answer.usage.output > 0, "a streamed answer")
    } else { check(false, "a streamed answer: \(streamed)") }
    let sent = (await calls(since: start)).first
    check(sent?.stream == true && sent?.version == "2026-10-21", "sent with stream: true and the current version")
    var sampled = quick
    sampled["temperature"] = 0
    if case let .failure(.status(400, error)) = await ClaudeAPI.send(sampled, key: "good", endpoint: claudeURL) {
        check(error.message.contains("temperature"), "the stand-in turns temperature down, as the API does on 2026-10-21")
    } else { check(false, "temperature is a 400") }
    start = (await claudeCalls()).count
    let alive = await ClaudeAPI.send(quick, key: "pings", endpoint: claudeURL, idle: 1)
    if case .success = alive {} else { check(false, "pings keep a stream alive past the idle time (\(alive))") }
    check(await ClaudeAPI.send(quick, key: "pings", endpoint: claudeURL, idle: 1, total: 1.5) == .failure(.lost(.tooLong)),
          "the whole answer is bounded, too (the backstop, here 1.5 s)")
    check(ClaudeAPI.totalTimeout >= 3600 && ClaudeAPI.idleTimeout >= 120, "on the device: minutes of silence, hours for the whole answer")
    check(await ClaudeAPI.send(quick, key: "silent", endpoint: claudeURL, idle: 1) == .failure(.lost(.silence)), "silence after the start: lost")
    check(await ClaudeAPI.send(quick, key: "drop", endpoint: claudeURL) == .failure(.lost(.connection)), "broken off in the middle: lost")
    check(await ClaudeAPI.send(quick, key: "hang", endpoint: claudeURL, idle: 1) == .failure(.lost(.silence)), "no answer after the request went out: lost")
    check(await ClaudeAPI.send(quick, key: "good", endpoint: nowhere) == .failure(.unreachable), "nothing listens: unreachable")
    let again = await ClaudeAPI.request(quick, key: "silent", endpoint: claudeURL, waits: [0.05, 0.05], idle: 1)
    let silent = (await calls(since: start)).filter { $0.key == "silent" }.count
    check(again == .failure(.lost(.silence)) && silent == 2, "a lost answer is not asked again (one request each time)")
    if case let .failure(.status(401, error)) = await ClaudeAPI.send(quick, key: "bad", endpoint: claudeURL) {
        check(error.type == "authentication_error", "an error status with its type")
    } else { check(false, "401") }
}

// MARK: Transcription
@MainActor
func phaseTranscription() async throws {
    let uploader = ScreenshotUploader()
    var doc = addDoc("Mathe Übung 3", fileID: "ORIGINAL", page: 5, zoom: nil)
    library.update(doc.id) { $0.annotatedFileID = "NOTIZEN" }
    doc = library.doc(doc.id)!
    let main = Data([0x89, 0x50] + Array(repeating: 7, count: 900))
    let upper = Data([0x89, 0x50] + Array(repeating: 1, count: 300)), lower = Data([0x89, 0x50] + Array(repeating: 2, count: 500))
    let small = Data([0x89, 0x50] + Array(repeating: 3, count: 100)), small1 = Data(repeating: 4, count: 40), small2 = Data(repeating: 5, count: 60)
    let secret = "sk-ant-geheim-0815"
    apiKey = secret

    // Pure parts.
    check(ScreenshotLogic.isTall(0.1...0.9, aspect: 0.707) && !ScreenshotLogic.isTall(0.3...0.6, aspect: 0.707), "higher than wide")
    let parts = ScreenshotLogic.halves(of: 0.2...0.8)
    check(abs(parts.upper.upperBound - 0.53) < 1e-9 && abs(parts.lower.lowerBound - 0.47) < 1e-9 && parts.upper.lowerBound == 0.2 && parts.lower.upperBound == 0.8, "halves overlap by a tenth")
    check(Transcription.uncertainCount(in: "a [?x] b\nUnsichere Stellen: 4") == 4 && Transcription.uncertainCount(in: "a [?x] [unlesbar] [?y]") == 3, "uncertain places counted")
    check(Transcription.systemPrompt.hasPrefix("WICHTIGSTE REGEL: Du bist ein Abschreiber, kein Korrektor.") && Transcription.systemPrompt.contains(#"$\frac{0}{-h}=1$"#)
          && Transcription.systemPrompt.hasSuffix("„Keine Handschrift auf dieser Seite.“"), "system prompt as given")

    // One picture, Sonnet.
    var start = (await claudeCalls()).count
    try uploader.enqueue(item(doc, page: 6, rows: 0.31...0.62, transcribe: true), pictures: pictures(main, transcript: [small]))
    var outcome = try await flush(uploader, drive)
    var files = await dump()
    var asked = await calls(since: start)
    check(asked.count == 1 && asked[0].version == "2026-10-21" && asked[0].model == "claude-sonnet-5-5" && asked[0].max_tokens == 16000
          && asked[0].sampling.isEmpty && asked[0].effort == "low" && asked[0].system == Transcription.systemPrompt, "request as specified, without temperature")
    check(asked.first?.stream == true && asked.first?.thinking == ClaudeCall.Thinking(type: "adaptive", display: "summarized"),
          "streamed, the thinking summarised")
    check(asked.first?.images == 1 && asked.first?.sizes == [small.count] && asked.first?.media == ["image/png"] && asked.first?.text == ["Transkribiere diese Seite."], "the small picture and the task")
    let md = live("aktuell.md", in: files), txt = live("aktuell.txt", in: files)
    let png = live("aktuell.png", in: files)
    check(md.count == 1 && md[0].mimeType == "text/markdown", "aktuell.md uploaded as markdown")
    let head = md.first?.text ?? ""
    check(head.hasPrefix("pdf_name: Mathe Übung 3 (Notizen).pdf\npdf_drive_file_id: NOTIZEN\nseite: 6 / seiten_gesamt: 12\nzeitpunkt: ")
          && head.contains("\nmodell: claude-sonnet-5-5\napp_version: \(Config.appVersion)\n---\n"), "head of aktuell.md")
    check(head.contains(#"$\frac{0}{-h}=1$"#) && head.contains("$a_[?n] = 2$") && head.contains("Grenzwert für h → 0:") && head.hasSuffix("Unsichere Stellen: 2\n"),
          "the mistake, the marks and every character arrive unchanged, pieced together from the stream")
    var info = txt.first?.text ?? ""
    check(info.contains("pdf_name: Mathe Übung 3 (Notizen).pdf\n") && info.contains("pdf_drive_file_id: NOTIZEN\n"), "aktuell.txt names the notes file and its ID")
    check(info.contains("bilder: 1\n") && info.contains("ausschnitt: 31–62\n") && info.contains("transkript: ja\n") && info.contains("modell: claude-sonnet-5-5\n"), "new fields of aktuell.txt")
    check((png.first?.id ?? "z") < (md.first?.id ?? "") && (md.first?.id ?? "z") < (txt.first?.id ?? ""), "order: picture, transcript, description last")
    if case .some(.some(.done(let result))) = outcome { check(result.uncertain == 2, "2 uncertain places reported") } else { check(false, "transcript done") }
    let mdID = md.first?.id, txtID = txt.first?.id

    // A high part: two halves, both to Claude in one request, top first.
    start = (await claudeCalls()).count
    try uploader.enqueue(item(doc, page: 6, rows: 0.1...0.95, transcribe: true), pictures: pictures(main, halves: (upper, lower), transcript: [small1, small2]))
    outcome = try await flush(uploader, drive)
    files = await dump(); asked = await calls(since: start)
    check(asked.count == 1 && asked.first?.images == 2 && asked.first?.sizes == [small1.count, small2.count], "both halves in one request, in order")
    check(live("aktuell_1.png", in: files).first?.size == String(upper.count) && live("aktuell_2.png", in: files).first?.size == String(lower.count), "aktuell_1 and aktuell_2 uploaded")
    info = live("aktuell.txt", in: files).first?.text ?? ""
    check(info.contains("bilder: 2\n") && info.contains("ausschnitt: 10–95\n"), "two pictures noted")
    check(files.filter { $0.name == "aktuell.md" }.count == 1 && live("aktuell.md", in: files).first?.id == mdID
          && files.filter { $0.name == "aktuell.txt" }.count == 1 && live("aktuell.txt", in: files).first?.id == txtID
          && files.filter { $0.name.hasPrefix("aktuell") && $0.name.hasSuffix(".png") }.count == 3, "pressed twice: one md, one txt, three pictures, same IDs")

    // Back to a flat part: the halves go away.
    try uploader.enqueue(item(doc, page: 6, rows: 0.3...0.5, transcribe: true), pictures: pictures(main, transcript: [small]))
    _ = try await flush(uploader, drive)
    files = await dump()
    check(live("aktuell_1.png", in: files).isEmpty && live("aktuell_2.png", in: files).isEmpty && live("aktuell.png", in: files).count == 1, "old halves are removed")
    check((live("aktuell.txt", in: files).first?.text ?? "").contains("bilder: 1\n"), "one picture noted again")

    // Every model of the settings: one request, none with a sampling parameter (all four reject it).
    for model in ClaudeModels.all.map(\.id) {
        start = (await claudeCalls()).count
        try uploader.enqueue(item(doc, page: 6, transcribe: true, model: model), pictures: pictures(main, transcript: [small]))
        outcome = try await flush(uploader, drive)
        asked = await calls(since: start)
        check(asked.count == 1 && asked.first?.sampling == [] && asked.first?.model == model && asked.first?.effort == "low", "\(model): one request, no temperature")
        files = await dump()
        check((live("aktuell.md", in: files).first?.text ?? "").contains("modell: \(model)\n") && (live("aktuell.txt", in: files).first?.text ?? "").contains("modell: \(model)\n"), "\(model) is named")
    }

    // A model that turned the strength down (a made-up key stands in for it): asked again without it.
    start = (await claudeCalls()).count
    let plain = await Transcription.run(images: [small], model: "claude-haiku-5-5", key: "noeffort", endpoint: claudeURL, waits: [])
    asked = await calls(since: start)
    if case .success = plain {
        check(asked.count == 2 && asked[0].effort == "low" && asked[1].effort == nil, "without effort after the refusal")
    } else { check(false, "transcript without effort") }

    // Busy twice, then fine.
    apiKey = "flaky"
    start = (await claudeCalls()).count
    try uploader.enqueue(item(doc, page: 6, transcribe: true), pictures: pictures(main, transcript: [small]))
    outcome = try await flush(uploader, drive)
    if case .some(.some(.done)) = outcome { check((await calls(since: start)).count == 3, "two more tries, then success") } else { check(false, "success after two busy answers") }

    // A rate limit with retry-after: waited for that long, though the planned waits are shorter.
    start = (await claudeCalls()).count
    let limited = await Transcription.run(images: [small], model: "claude-sonnet-5-5", key: "busy", endpoint: claudeURL, waits: [0.05])
    asked = await calls(since: start)
    if case .success = limited { check(asked.count == 2 && asked[1].at - asked[0].at >= 0.95, "retry-after honoured (\(asked.count > 1 ? asked[1].at - asked[0].at : 0) s)") } else { check(false, "success after retry-after") }

    // Failures: the picture stays, the description says why, the old transcript is gone.
    for (key, failure, reason, requests) in [(nil, Transcription.Failure.noKey, "kein API-Key", 0), ("bad", .invalidKey, "API-Key ungültig", 1),
                                             ("broke", .noCredit, "API-Guthaben aufgebraucht", 1), ("spendcap", .noCredit, "API-Guthaben aufgebraucht", 1),
                                             ("down", .api(status: 529, message: "Overloaded"), "API-Fehler 529", 3),
                                             ("overload", .aborted("overloaded_error"), "Claude überlastet, Antwort abgebrochen", 1),
                                             ("drop", .lost(.connection), "Verbindung während der Antwort abgerissen", 1),
                                             ("refuse", .refused, "von Claude abgelehnt", 1)] as [(String?, Transcription.Failure, String, Int)] {
        // A transcript from before, so that there is something outdated to remove.
        apiKey = secret
        try uploader.enqueue(item(doc, page: 6, transcribe: true), pictures: pictures(main, transcript: [small]))
        _ = try await flush(uploader, drive)
        check(live("aktuell.md", in: await dump()).count == 1, "\(reason): a transcript from before exists")
        apiKey = key
        start = (await claudeCalls()).count
        let fresh = Data([0x89, 0x50] + Array(reason.utf8))
        try uploader.enqueue(item(doc, page: 7, transcribe: true), pictures: pictures(fresh, transcript: [small]))
        outcome = try await flush(uploader, drive)
        files = await dump()
        if case .some(.some(.failed(let got))) = outcome { check(got == failure, "\(reason): reported as such (\(got))") } else { check(false, "\(reason): reported") }
        check(live("aktuell.md", in: files).isEmpty, "\(reason): no outdated aktuell.md left")
        check(live("aktuell.png", in: files).first?.b64.flatMap { Data(base64Encoded: $0) } == fresh, "\(reason): the picture is uploaded all the same")
        check((live("aktuell.txt", in: files).first?.text ?? "").contains("transkript: nein (\(reason))\n") && (live("aktuell.txt", in: files).first?.text ?? "").contains("seite: 7\n"), "\(reason): aktuell.txt says why")
        check(uploader.pending.isEmpty, "\(reason): nothing left waiting")
        let count = (await claudeCalls()).count - start
        check(count == requests, "\(reason): \(requests) request(s), not more (\(count))")
    }
    check(Transcription.Failure.noKey.message == "Kein Claude API-Key eingestellt – Einstellungen → Claude API-Key", "message without a key")
    check(Transcription.Failure.refused.message.contains("anderes Modell") && Transcription.Failure.truncated.message.contains("niedrigere Stärke")
          && Transcription.Failure.truncated.message.contains("kleinerer Ausschnitt"), "refusal and cut-off answer in words")

    // Gone silent after the request went out, or no answer at all: not sent again. Pings keep it alive.
    for (key, loss) in [("silent", ClaudeAPI.Loss.silence), ("hang", .silence)] {
        start = (await claudeCalls()).count
        let quiet = await Transcription.run(images: [small], model: "claude-sonnet-5-5", key: key, endpoint: claudeURL, waits: [0.05, 0.05], idle: 1)
        let count = (await calls(since: start)).count
        check(quiet == .failure(.lost(loss)) && count == 1, "\(key): reported as lost after a second of silence, asked once")
    }
    start = (await claudeCalls()).count
    let began = Date()
    let patient = await Transcription.run(images: [small], model: "claude-sonnet-5-5", key: "pings", endpoint: claudeURL, waits: [], idle: 1)
    if case .success = patient {
        let count = (await calls(since: start)).count
        check(Date().timeIntervalSince(began) > 2 && count == 1, "longer than the silence allowed, but never silent that long: done")
    } else { check(false, "the timeout is the silence between pieces, not the whole answer (\(patient))") }

    // A cut-off answer: kept with a note; all of it thinking: a failure that says so.
    let long = await Transcription.run(images: [small], model: "claude-sonnet-5-5", key: "verbose", endpoint: claudeURL, waits: [])
    if case let .success(result) = long {
        check(result.text.hasSuffix("[Transkript abgeschnitten: die Antwort war zu lang. Eine niedrigere Stärke oder ein kleinerer Ausschnitt hilft.]"), "cut off: kept with a note")
    } else { check(false, "a cut-off transcript is kept") }
    let thinking = Transcription.read(await ClaudeAPI.request(Transcription.body(images: [small], model: "claude-sonnet-5-5", effort: "high", maxTokens: 8),
                                                              key: "good", endpoint: claudeURL, waits: []))
    check(thinking == .failure(.truncated), "8 tokens all go into thinking: reported as cut off, not as an empty answer")

    // Drive fails after the transcript was written: the transcript waits with the picture and is not asked for again.
    apiKey = secret
    start = (await claudeCalls()).count
    await post("/_fail", ["name": "aktuell.md", "times": 1])
    try uploader.enqueue(item(doc, page: 11, transcribe: true), pictures: pictures(main, transcript: [small]))
    do { _ = try await flush(uploader, drive); check(false, "the upload of aktuell.md fails") } catch { check(true, "the upload of aktuell.md fails") }
    let queue = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PenPDF/screenshot-queue")
    let kept = (try? FileManager.default.contentsOfDirectory(atPath: queue.path))?.filter { $0.hasSuffix(".transcript") } ?? []
    let askedOnce = (await calls(since: start)).count == 1
    check(uploader.pending.count == 1 && kept.count == 1 && askedOnce, "the picture waits, with its transcript beside it")
    outcome = try await ScreenshotUploader().flush(drive: drive, target: { _ in nil }, transcribe: { _, _ in
        check(false, "a transcript that waits is not asked for again")
        return .failed(.empty)
    })
    files = await dump()
    if case .some(.some(.done)) = outcome {} else { check(false, "the kept transcript is used") }
    check((await calls(since: start)).count == 1 && (live("aktuell.md", in: files).first?.text ?? "").contains("Unsichere Stellen: 2")
          && (live("aktuell.txt", in: files).first?.text ?? "").contains("seite: 11\n"), "after the retry: in Drive, Claude asked once")
    check(uploader.pending.isEmpty && ((try? FileManager.default.contentsOfDirectory(atPath: queue.path)) ?? []).isEmpty, "the transcript goes with the picture")
    // A failure that cost nothing (busy, no network) is tried again with the picture.
    start = (await claudeCalls()).count
    await post("/_fail", ["name": "aktuell.txt", "times": 1])
    apiKey = "down"
    try uploader.enqueue(item(doc, page: 12, transcribe: true), pictures: pictures(main, transcript: [small]))
    _ = try? await flush(uploader, drive)
    apiKey = secret
    outcome = try await flush(uploader, drive)
    if case .some(.some(.done)) = outcome { check((await calls(since: start)).count == 4, "busy, then the upload failed: asked again next time") } else { check(false, "busy, then a transcript") }

    // Transcription switched off: no request, no transcript.
    start = (await claudeCalls()).count
    try uploader.enqueue(item(doc, page: 6, transcribe: false), pictures: pictures(main))
    outcome = try await flush(uploader, drive)
    files = await dump()
    check((await claudeCalls()).count == start && live("aktuell.md", in: files).isEmpty && (live("aktuell.txt", in: files).first?.text ?? "").contains("transkript: nein (ausgeschaltet)\n"), "switched off: nothing sent")

    // Offline: nothing is sent to Claude, everything waits, then goes through.
    try uploader.enqueue(item(doc, page: 9, transcribe: true), pictures: pictures(main, halves: (upper, lower), transcript: [small1, small2]))
    do { _ = try await flush(uploader, dead); check(false, "offline throws") } catch { check(true, "offline throws") }
    check((await claudeCalls()).count == start && uploader.pending.count == 1, "offline: no request, the job waits")
    outcome = try await flush(ScreenshotUploader(), drive)   // after a restart
    asked = await calls(since: start); files = await dump()
    check(asked.count == 1 && asked.last?.sizes == [small1.count, small2.count], "after reconnecting the waiting pictures are transcribed")
    check(live("aktuell.md", in: files).count == 1 && (live("aktuell.txt", in: files).first?.text ?? "").contains("seite: 9\n") && live("aktuell_1.png", in: files).count == 1, "and everything is in Drive")

    // The API cannot be reached: asked again after the waits (nothing went out), then reported.
    let began2 = Date()
    let away = await Transcription.run(images: [small], model: "claude-sonnet-5-5", key: secret, endpoint: nowhere, waits: [0.2, 0.2])
    check(away == .failure(.network) && Date().timeIntervalSince(began2) >= 0.4, "unreachable: tried three times, then reported")

    // The key: only ever in the request header.
    let everything = await claudeCalls()
    check(everything.allSatisfy { !($0.system ?? "").contains(secret) && !$0.text.joined().contains(secret) }, "the key is not in any request body")
    check(files.allSatisfy { !($0.text ?? "").contains(secret) && !$0.name.contains(secret) }, "the key is in no Drive file")
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    var onDisk = false
    if let all = FileManager.default.enumerator(at: support, includingPropertiesForKeys: nil) {
        for case let url as URL in all { if let data = try? Data(contentsOf: url), data.range(of: Data(secret.utf8)) != nil { onDisk = true } }
    }
    check(!onDisk, "the key is in no file the uploader wrote")
    let leaky = "echo-" + secret
    if case let .failure(failure) = await Transcription.run(images: [small], model: "claude-sonnet-5-5", key: leaky, endpoint: claudeURL, waits: []) {
        check(!failure.message.contains(secret) && failure.message.contains("•••") && !failure.reason.contains(secret), "a key echoed by the API is cut out of the message")
    } else { check(false, "echo fails") }

    // The test button: judged by the API's first answer, cheap, at the lowest strength.
    start = (await claudeCalls()).count
    check(await Transcription.test(key: secret, model: "claude-haiku-5-5", endpoint: claudeURL) == nil, "test: key works")
    asked = await calls(since: start)
    check(asked.count == 1 && asked[0].model == "claude-haiku-5-5" && asked[0].images == 0 && asked[0].system == nil && asked[0].effort == "low"
          && asked[0].max_tokens == 1024 && asked[0].stream, "the test is a small request at the lowest strength")
    check(await Transcription.test(key: "overload", model: "claude-opus-5-5", endpoint: claudeURL) == nil, "test: a 200 is enough, whatever the answer then does")
    check(await Transcription.test(key: "bad", model: "claude-haiku-5-5", endpoint: claudeURL) == .invalidKey, "test: invalid key")
    check(await Transcription.test(key: "  ", model: "claude-haiku-5-5", endpoint: claudeURL) == .noKey, "test: no key")
    check(await Transcription.test(key: "down", model: "claude-haiku-5-5", endpoint: claudeURL) == .api(status: 529, message: "Overloaded"), "test: busy, not asked again")
    check(await Transcription.test(key: secret, model: "claude-sonnet-5-5", endpoint: nowhere) == .network, "unreachable API")
}

// MARK: Model and strength of both Claude calls
@MainActor
func phaseClaude() async throws {
    // As the API documentation lists them (platform.claude.com, November 2026).
    let levels = ["low", "medium", "high", "xhigh", "max"]
    check(ClaudeModels.all.map(\.id) == ["claude-fable-5-2", "claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"], "the four current models")
    check(ClaudeModels.all.allSatisfy { $0.efforts == levels }, "each takes all five strengths")
    check(ClaudeModels.all.filter(\.fallbacks).map(\.id) == ["claude-fable-5-2", "claude-opus-5-5", "claude-sonnet-5-5"], "server-side fallback for all but Haiku")
    check(levels.map { ClaudeModels.effortName($0) } == ["niedrig", "mittel", "hoch", "sehr hoch", "maximal"], "names of the strengths")
    check(levels.map { ClaudeUse.review.maxTokens($0) } == [32_000, 64_000, 64_000, 128_000, 128_000]
          && levels.map { ClaudeUse.transcription.maxTokens($0) } == [16_000, 32_000, 64_000, 128_000, 128_000]
          && ClaudeUse.review.maxTokens(nil) == 64_000 && ClaudeUse.transcription.maxTokens(nil) == 64_000,
          "max_tokens grows with the strength: at least 64k from high on, the models' 128k at xhigh and max")
    // A model with fewer strengths, and one with none.
    let three = ClaudeModel(id: "x", name: "X", efforts: ["low", "medium", "high"], fallbacks: false)
    check(three.effort("medium", otherwise: "low") == "medium" && three.effort("xhigh", otherwise: "low") == "high"
          && three.effort("max", otherwise: "low") == "high", "a strength the model lacks becomes the nearest it has")
    check(three.effort("ultra", otherwise: "low") == "low" && three.effort(nil, otherwise: "high") == "high"
          && three.effort("", otherwise: "max") == "high", "anything else becomes the default, or the nearest to it")
    check(ClaudeModel(id: "y", name: "Y", efforts: [], fallbacks: false).effort("high", otherwise: "high") == nil, "a model without strengths gets none")

    // A new installation.
    check(ClaudeUse.review.current == ClaudeChoice(model: "claude-opus-5-5", effort: "high"), "review by default: Opus 5.5, high")
    check(ClaudeUse.transcription.current == ClaudeChoice(model: "claude-sonnet-5-5", effort: "low"), "transcription by default: Sonnet 5.5, low")
    let blank = ConfigValues()
    check(blank.reviewModel == "claude-opus-5-5" && blank.reviewEffort == "high" && blank.transcriptionModel == "claude-sonnet-5-5"
          && blank.transcriptionEffort == "low", "the same defaults in the configuration")
    let jpeg = Data([0xFF, 0xD8, 0xFF] + Array(repeating: 9, count: 60))
    let plain = ClaudeClient.body(images: [jpeg], wholeDocument: false, fallbacks: true)
    let plainOutput = plain["output_config"] as? [String: Any] ?? [:]
    check(plain["model"] as? String == "claude-opus-5-5" && plainOutput["effort"] as? String == "high" && plain["max_tokens"] as? Int == 64_000
          && (plainOutput["format"] as? [String: Any])?["type"] as? String == "json_schema" && plain["fallbacks"] as? String == "default"
          && plain["stream"] as? Bool == true && plain["temperature"] == nil, "review body by default")
    let bare = ClaudeClient.body(images: [jpeg], wholeDocument: false, model: "claude-haiku-5-5", effort: nil, fallbacks: false)
    let bareOutput = bare["output_config"] as? [String: Any] ?? [:]
    check(bare["model"] as? String == "claude-haiku-5-5" && bareOutput["effort"] == nil && (bareOutput["format"] as? [String: Any])?["type"] as? String == "json_schema"
          && bare["fallbacks"] == nil && bare["max_tokens"] as? Int == 64_000, "without a strength the answer format stays")

    /// A review against the stand-in API, with the settings' choice unless one is given.
    func review(key: String, images: [Data]? = nil, choice: ClaudeChoice? = nil, endpoint: URL = claudeURL, waits: [TimeInterval] = [0.05, 0.1],
                idle: TimeInterval = 10) async -> Result<ReviewResult, Error> {
        let images = images ?? [jpeg]
        do {
            guard let choice else {
                return .success(try await ClaudeClient.review(images: images, wholeDocument: false, apiKey: key, endpoint: endpoint,
                                                              waits: waits, idle: idle))
            }
            return .success(try await ClaudeClient.review(images: images, wholeDocument: false, apiKey: key, choice: choice,
                                                          endpoint: endpoint, waits: waits, idle: idle))
        } catch {
            return .failure(error)
        }
    }
    func reviewed(_ outcome: Result<ReviewResult, Error>, _ what: String) -> ReviewResult? {
        switch outcome {
        case let .success(result): return result
        case let .failure(error): check(false, "\(what): \(error)"); return nil
        }
    }
    func refusal(_ outcome: Result<ReviewResult, Error>) -> String {
        if case let .failure(error) = outcome { return (error as? ClaudeClient.ReviewError)?.errorDescription ?? "\(error)" }
        return "kein Fehler"
    }

    // The review asks with what the settings hold.
    defaults.set("claude-sonnet-5-5", forKey: ConfigStore.Key.reviewModel)
    defaults.set("medium", forKey: ConfigStore.Key.reviewEffort)
    var start = (await claudeCalls()).count
    let sonnet = reviewed(await review(key: "good"), "review")
    var asked = await calls(since: start)
    check(asked.count == 1 && asked[0].model == "claude-sonnet-5-5" && asked[0].effort == "medium" && asked[0].format == "json_schema"
          && asked[0].max_tokens == 64_000 && asked[0].version == "2026-10-21" && asked[0].images == 1 && asked[0].media == ["image/jpeg"]
          && asked[0].stream && asked[0].sampling.isEmpty, "review request with the model and strength of the settings, streamed")
    check(asked.first?.fallbacks == "default" && asked.first?.beta == "server-side-fallback-2026-07-01", "with the fallback option")
    check(sonnet?.model == "claude-sonnet-5-5" && sonnet?.feedback == "Aufgabe 2: Vorzeichenfehler in Zeile 3."
          && sonnet?.marks == [ReviewMark(image: 0, x: 120, y: 340, width: 400, height: 60, kind: "error", text: "-3 statt 3")], "the answer, and the model that gave it")
    // The other model takes over in the middle of the answer: the JSON in two text blocks, the model from the stream.
    let fallen = reviewed(await review(key: "fellback"), "fallback")
    check(fallen?.model == "claude-opus-4-8" && fallen?.marks.count == 1 && fallen?.feedback == "Aufgabe 2: Vorzeichenfehler in Zeile 3.",
          "after a server-side fallback in the middle of the answer: the whole answer, and the model that answered")

    // Haiku takes every strength (no fallback option for it); more room at xhigh.
    defaults.set("claude-haiku-5-5", forKey: ConfigStore.Key.reviewModel)
    defaults.set("xhigh", forKey: ConfigStore.Key.reviewEffort)
    start = (await claudeCalls()).count
    let haiku = reviewed(await review(key: "good", images: [jpeg, jpeg]), "Haiku")
    asked = await calls(since: start)
    check(asked.count == 1 && asked[0].effort == "xhigh" && asked[0].max_tokens == 128_000 && asked[0].model == "claude-haiku-5-5"
          && asked[0].format == "json_schema" && asked[0].images == 2, "Haiku at xhigh: one request with the strength")
    check(asked.allSatisfy { $0.fallbacks == nil && $0.beta == nil }, "no fallback option for Haiku")
    check(haiku?.model == "claude-haiku-5-5" && haiku?.marks.count == 1, "and the answer arrives")

    // The fallback option turned down, then the strength (made-up keys): three requests, each a little plainer.
    start = (await claudeCalls()).count
    let fable = reviewed(await review(key: "nofallback+noeffort", choice: ClaudeChoice(model: "claude-fable-5-2", effort: "max")), "Fable")
    asked = await calls(since: start)
    check(asked.map(\.fallbacks) == ["default", nil, nil] && asked.map(\.effort) == ["max", "max", nil] && asked.map(\.beta) == [ClaudeClient.fallbackBeta, nil, nil]
          && asked.allSatisfy { $0.model == "claude-fable-5-2" && $0.format == "json_schema" }, "fallback option, then strength dropped")
    check(fable?.model == "claude-fable-5-2", "Fable answers")

    // Any other 400 is not asked again, and a key the API echoes is cut out of the error.
    let secret = "sk-ant-geheim-4711"
    start = (await claudeCalls()).count
    let echoed = refusal(await review(key: "echo-" + secret))
    check(echoed.hasPrefix("Claude-API-Fehler 400") && !echoed.contains(secret) && echoed.contains("•••"), "a key echoed by the API is cut out of the error")
    check((await claudeCalls()).count == start + 1, "any other 400: one request")

    // Busy: asked again; after the request went out: never.
    let opus = ClaudeChoice(model: "claude-opus-5-5", effort: "high")
    for (key, requests, words) in [("down", 3, "überlastet"), ("overload", 1, "überlastet und hat die Antwort abgebrochen"),
                                   ("drop", 1, "während der Antwort abgerissen"), ("refuse", 1, "abgelehnt"),
                                   ("verbose", 1, "niedrigere Review-Stärke")] {
        start = (await claudeCalls()).count
        let failed = refusal(await review(key: key, choice: opus))
        let count = (await calls(since: start)).count
        check(count == requests && failed.contains(words), "\(key): \(requests) request(s) (\(count)), says „\(words)“ (\(failed))")
    }
    check(ClaudeClient.ReviewError.truncated.errorDescription?.contains("weniger Seiten") == true, "cut off: fewer pages help, too")
    start = (await claudeCalls()).count
    let quiet = refusal(await review(key: "silent", choice: opus, waits: [0.05], idle: 1))
    let silentCalls = (await calls(since: start)).count
    check(quiet.contains("zu lange nichts") && silentCalls == 1, "silent after the start: lost, asked once")
    start = (await claudeCalls()).count
    let waited = reviewed(await review(key: "busy", choice: opus, waits: [0.05]), "rate limit")
    asked = await calls(since: start)
    check(waited != nil && asked.count == 2 && asked[1].at - asked[0].at >= 0.95, "429 with retry-after: waited, then answered")
    let capped = refusal(await review(key: "spendcap", choice: opus))
    let cappedCalls = (await calls(since: start + 2)).count
    check(capped.contains("Guthaben") && cappedCalls == 1, "spend limit reached: not asked again (\(capped))")
    let offline = refusal(await review(key: "good", choice: opus, endpoint: nowhere, waits: [0.05]))
    check(offline.contains("nicht erreichbar"), "unreachable, said in words")

    // The transcription: model and strength from the settings go with the queued picture.
    defaults.set("claude-fable-5-2", forKey: ConfigStore.Key.transcriptionModel)
    defaults.set("high", forKey: ConfigStore.Key.transcriptionEffort)
    let chosen = ClaudeUse.transcription.current
    check(chosen == ClaudeChoice(model: "claude-fable-5-2", effort: "high"), "transcription choice from the settings")
    let doc = addDoc("Physik Blatt 2", fileID: "PHYSIK", page: 0, zoom: nil)
    check(item(doc, page: 1, transcribe: true, model: "claude-opus-5-5").choice == ClaudeChoice(model: "claude-opus-5-5", effort: "low")
          && item(doc, page: 1, transcribe: true, model: "claude-2").choice == ClaudeChoice(model: "claude-sonnet-5-5", effort: "low"),
          "a picture queued before the choice: default strength; an unknown model: the default one")
    let uploader = ScreenshotUploader()
    @MainActor func flushTranscribing(key: String) async throws {
        _ = try await uploader.flush(drive: drive, target: { _ in nil }, transcribe: { item, pictures in
            // As the app does it (Sync.swift).
            switch await Transcription.run(images: pictures, model: item.choice.model, effort: item.choice.effort, key: key,
                                           endpoint: claudeURL, waits: []) {
            case let .success(result): return .done(result)
            case let .failure(failure): return .failed(failure)
            }
        })
    }
    func named(_ model: String) async -> Bool {
        let files = await dump()
        return (live("aktuell.md", in: files).first?.text ?? "").contains("\nmodell: \(model)\n")
            && (live("aktuell.txt", in: files).first?.text ?? "").contains("\nmodell: \(model)\n")
    }
    var job = item(doc, page: 2, transcribe: true, model: chosen.model)
    job.effort = chosen.effort
    let small = Data([0x89, 0x50] + Array(repeating: 8, count: 80))
    try uploader.enqueue(job, pictures: pictures(Data([0x89, 0x50] + Array(repeating: 6, count: 300)), transcript: [small]))
    check(ScreenshotUploader().pending.last?.choice == chosen, "the strength waits with the picture, also across a restart")
    start = (await claudeCalls()).count
    try await flushTranscribing(key: "good")
    asked = await calls(since: start)
    check(asked.count == 1 && asked[0].model == "claude-fable-5-2" && asked[0].effort == "high" && asked[0].max_tokens == 64_000
          && asked[0].format == nil, "transcription request with the chosen model and strength, more room at high")
    check(await named("claude-fable-5-2"), "both files name the model")
    job = item(doc, page: 3, transcribe: true, model: chosen.model)
    job.effort = chosen.effort
    try uploader.enqueue(job, pictures: pictures(Data([0x89, 0x50, 3]), transcript: [small]))
    try await flushTranscribing(key: "fellback")
    check(await named("claude-opus-4-8"), "another model answered: both files name that one")
    start = (await claudeCalls()).count
    let haikuMax = await Transcription.run(images: [small], model: "claude-haiku-5-5", effort: "max", key: "good", endpoint: claudeURL, waits: [])
    asked = await calls(since: start)
    if case .success = haikuMax {
        check(asked.map(\.effort) == ["max"] && asked.allSatisfy { $0.max_tokens == 128_000 }, "transcription with Haiku at max: one request")
    } else { check(false, "transcript at max") }

    // The configuration file: written under its keys, read back the same; anything unknown falls back.
    var values = ConfigValues()
    values.reviewModel = "claude-fable-5-2"; values.reviewEffort = "max"
    values.transcriptionModel = "claude-haiku-5-5"; values.transcriptionEffort = "medium"
    let composed = ConfigLogic.compose(raw: [:], values: values, updatedAt: Date(), appVersion: Config.appVersion)
    let written = composed["settings"] as? [String: Any] ?? [:]
    check(written["review_model"] as? String == "claude-fable-5-2" && written["review_effort"] as? String == "max"
          && written["transcription_model"] as? String == "claude-haiku-5-5" && written["transcription_effort"] as? String == "medium", "written under their keys")
    let back = ConfigLogic.encode(composed).flatMap(ConfigLogic.parse).map { ConfigLogic.values(from: $0) }
    check(back?.reviewModel == values.reviewModel && back?.reviewEffort == values.reviewEffort && back?.transcriptionModel == values.transcriptionModel
          && back?.transcriptionEffort == values.transcriptionEffort, "encoded and parsed: the same four values")
    func read(_ settings: [String: Any]) -> ConfigValues { ConfigLogic.values(from: ["settings": settings]) }
    let junk = read(["review_model": "gpt-4o", "review_effort": "ultra", "transcription_model": 42, "transcription_effort": ""])
    check(junk.reviewModel == "claude-opus-5-5" && junk.reviewEffort == "high" && junk.transcriptionModel == "claude-sonnet-5-5"
          && junk.transcriptionEffort == "low", "unknown models and strengths fall back to the defaults")
    let mixed = read(["review_model": "claude-3-opus-20240229", "review_effort": "low", "transcription_model": "claude-opus-5-5", "transcription_effort": ["high"]])
    check(mixed.reviewModel == "claude-opus-5-5" && mixed.reviewEffort == "low" && mixed.transcriptionModel == "claude-opus-5-5"
          && mixed.transcriptionEffort == "low", "each value on its own")
    let older = read(["transcription_model": "claude-haiku-5-5"])
    check(older.transcriptionModel == "claude-haiku-5-5" && older.transcriptionEffort == "low" && older.reviewModel == "claude-opus-5-5"
          && older.reviewEffort == "high", "a file from before the choice: the default strengths")

    // The store: the settings go into its file, a newer file in Drive brings them back (made valid), a change here goes up.
    defaults.set("claude-opus-5-5", forKey: ConfigStore.Key.reviewModel)
    defaults.set("low", forKey: ConfigStore.Key.reviewEffort)
    let store = ConfigStore(library: library)
    store.collect()
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PenPDF")
    let local = (try? Data(contentsOf: support.appendingPathComponent(ConfigLogic.fileName))).flatMap(ConfigLogic.parse).map { ConfigLogic.values(from: $0) }
    check(local?.reviewModel == "claude-opus-5-5" && local?.reviewEffort == "low" && local?.transcriptionModel == "claude-fable-5-2"
          && local?.transcriptionEffort == "high", "the store writes model and strength into its file")
    let original = await remoteConfig()   // what lay in Drive before; put back at the end
    store.drive = { drive }
    await store.reconcile()
    guard let mine = await remoteConfig() else { check(false, "config in Drive"); return }
    var newer = mine.json
    newer["updated_at"] = ConfigLogic.isoString(Date().addingTimeInterval(3600))
    var settings = newer["settings"] as? [String: Any] ?? [:]
    settings["review_model"] = "claude-sonnet-5-5"; settings["review_effort"] = "ultra"
    settings["transcription_model"] = "claude-haiku-5-5"; settings["transcription_effort"] = "xhigh"
    newer["settings"] = settings
    await put(["id": mine.file.id, "text": String(decoding: ConfigLogic.encode(newer)!, as: UTF8.self)])
    let next = ConfigStore(library: library)   // the next start of the app
    next.drive = { drive }
    await next.reconcile()
    check(ClaudeUse.review.current == ClaudeChoice(model: "claude-sonnet-5-5", effort: "high")
          && ClaudeUse.transcription.current == ClaudeChoice(model: "claude-haiku-5-5", effort: "xhigh"), "a newer file in Drive sets model and strength")
    check(defaults.string(forKey: ConfigStore.Key.reviewEffort) == "high", "an unknown strength arrives as the default")
    defaults.set("max", forKey: ConfigStore.Key.transcriptionEffort)
    next.collect(); await next.push()
    let up = ConfigLogic.values(from: (await remoteConfig())?.json ?? [:])
    check(up.transcriptionEffort == "max" && up.transcriptionModel == "claude-haiku-5-5" && up.reviewModel == "claude-sonnet-5-5", "a change here goes up to Drive")
    if let original { await put(["id": original.file.id, "text": original.file.text ?? ""]) } else { await put(["id": mine.file.id, "trashed": true]) }
}

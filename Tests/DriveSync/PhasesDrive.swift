import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  The screenshots in Drive, the configuration file and the copies of the notes.
//  Each phase is a function of its own, called from main.swift (one phase per process).

// MARK: Screenshots (acceptance 1, 2, 4)
@MainActor
func phaseScreenshots() async throws {
    let uploader = ScreenshotUploader()
    let doc = addDoc("Mechanik 1 Übung", fileID: "PDF-A", page: 5, zoom: nil)
    let png6 = Data([0x89, 0x50, 0x4E, 0x47] + Array("seite sechs".utf8))
    let png7 = Data([0x89, 0x50, 0x4E, 0x47] + Array("seite sieben".utf8))

    // 1. Page 6, button pressed.
    try uploader.enqueue(item(doc, page: 6), pictures: pictures(png6))
    _ = try await flush(uploader, drive)
    var files = await dump()
    let folder = files.first { $0.name == "_aktuell" }
    let app = files.first { $0.name == "PenPDF" }
    check(app?.parents == ["root"] && folder?.parents == [app?.id ?? ""], "_aktuell lies in PenPDF")
    var picture = live("aktuell.png", in: files), info = live("aktuell.txt", in: files)
    check(picture.count == 1 && picture[0].parents == [folder?.id ?? ""], "one aktuell.png in _aktuell")
    check(picture.first?.b64.flatMap { Data(base64Encoded: $0) } == png6, "picture bytes arrive unchanged")
    check(picture.first?.mimeType == "image/png" && info.first?.mimeType == "text/plain", "MIME types")
    let text = info.first?.text ?? ""
    check(info.count == 1 && text.contains("pdf_name: Mechanik 1 Übung.pdf\n") && text.contains("pdf_drive_file_id: PDF-A\n")
          && text.contains("seite: 6\n") && text.contains("seiten_gesamt: 12\n") && text.contains("app_version: \(Config.appVersion)\n"),
          "aktuell.txt names document and page 6")
    check(text.range(of: #"zeitpunkt: \d{4}-\d\d-\d\dT\d\d:\d\d:\d\d([+-]\d\d:\d\d|Z)\n"#, options: .regularExpression) != nil, "ISO time with zone")
    check(uploader.pending.isEmpty, "nothing left waiting")
    let pictureID = picture.first?.id, infoID = info.first?.id

    // 2. Pressed again: still one of each, the same files.
    try uploader.enqueue(item(doc, page: 7), pictures: pictures(png7))
    _ = try await flush(uploader, drive)
    files = await dump()
    picture = live("aktuell.png", in: files); info = live("aktuell.txt", in: files)
    check(files.filter { $0.name == "aktuell.png" }.count == 1 && files.filter { $0.name == "aktuell.txt" }.count == 1, "second press: no duplicates")
    check(picture.first?.id == pictureID && info.first?.id == infoID, "file IDs stay")
    check(picture.first?.b64.flatMap { Data(base64Encoded: $0) } == png7 && (info.first?.text ?? "").contains("seite: 7\n"), "content replaced")

    // The remembered IDs are lost (settings wiped): the files are found by name, not doubled.
    defaults.removeObject(forKey: ScreenshotUploader.pictureIDKey)
    defaults.removeObject(forKey: ScreenshotUploader.infoIDKey)
    try uploader.enqueue(item(doc, page: 8), pictures: pictures(png6))
    _ = try await flush(uploader, drive)
    files = await dump()
    check(files.filter { $0.name == "aktuell.png" }.count == 1 && live("aktuell.png", in: files).first?.id == pictureID, "found by name without remembered ID")

    // 4. Offline: kept, then uploaded.
    try uploader.enqueue(item(doc, page: 9), pictures: pictures(png6))
    try uploader.enqueue(item(doc, page: 10), pictures: pictures(png7))
    check(uploader.pending.map(\.page) == [10], "only the newest waits when no history is kept")
    var offline = false
    do { _ = try await flush(uploader, dead) } catch DriveError.network { offline = true } catch { print("  unexpected: \(error)") }
    check(offline, "offline is reported as a network error")
    check(uploader.pending.map(\.page) == [10], "offline: the picture keeps waiting")
    check(ScreenshotUploader().pending.map(\.page) == [10], "the queue survives a restart")
    _ = try await flush(uploader, drive)
    files = await dump()
    check(uploader.pending.isEmpty && (live("aktuell.txt", in: files).first?.text ?? "").contains("seite: 10\n"), "after reconnecting it is in Drive")

    // A pasted PDF gets its Drive ID only with the first upload: the text names the ID it has by then.
    var pasted = Doc(name: "Eingefügt", driveFileID: "local-1", driveParentID: nil)
    pasted.originalPending = true
    library.add(pasted)
    try uploader.enqueue(item(pasted, page: 1), pictures: pictures(png6))
    library.update(pasted.id) { $0.driveFileID = "PDF-NEU"; $0.originalPending = nil }
    _ = try await flush(uploader, drive)
    check((live("aktuell.txt", in: await dump()).first?.text ?? "").contains("pdf_drive_file_id: PDF-NEU\n"), "ID of a pasted PDF as it is at upload time")

    // History: a copy each, the newest ten stay.
    let start = Date(timeIntervalSince1970: 1_795_000_000)
    for n in 1...32 { try uploader.enqueue(item(doc, page: n, history: true, at: start.addingTimeInterval(Double(n))), pictures: pictures(Data([UInt8(n)]))) }
    check(uploader.pending.count == 32, "with history every picture waits")
    _ = try await flush(uploader, drive)
    files = await dump()
    let historyFolder = files.first { $0.name == "verlauf" }
    check(historyFolder?.parents == [folder?.id ?? ""], "verlauf lies in _aktuell")
    let history = files.filter { $0.parents == [historyFolder?.id ?? ""] }
    check(history.count == 32 && history.filter { !$0.trashed }.count == 10, "10 history pictures stay, 22 in the trash")
    check(Set(history.filter { !$0.trashed }.compactMap { name in (23...32).first { name.name.contains("_S\($0)_") } }) == Set(23...32), "the newest ten are the ones that stay")
    check(history.allSatisfy { $0.name.hasPrefix("Mechanik 1 Übung_S") && $0.name.hasSuffix(".png") }, "history names")
    check(files.filter { $0.name == "aktuell.png" }.count == 1 && (live("aktuell.txt", in: files).first?.text ?? "").contains("seite: 32\n"), "aktuell is the newest, still single")

    // aktuell.png deleted in Drive: a new one, exactly one live.
    await put(["id": pictureID ?? "", "trashed": true])
    try uploader.enqueue(item(doc, page: 3), pictures: pictures(png6))
    _ = try await flush(uploader, drive)
    files = await dump()
    check(live("aktuell.png", in: files).count == 1 && live("aktuell.png", in: files).first?.id != pictureID, "trashed picture is replaced by one new file")
    check(files.filter { $0.name == "aktuell.txt" }.count == 1, "the text file is untouched by that")
}

// MARK: Configuration, first installation
@MainActor
func phaseConfigFirst() async throws {
    // Two PDFs in Drive, opened in the app.
    let a = await put(["name": "Mathe.pdf", "mimeType": "application/pdf", "parents": ["root"], "text": "%PDF-a"])
    let b = await put(["name": "Mechanik.pdf", "mimeType": "application/pdf", "parents": ["root"], "text": "%PDF-b"])
    let docA = addDoc("Mathe", fileID: a.id, page: 5, zoom: 1.75)
    let docB = addDoc("Mechanik", fileID: b.id, page: 0, zoom: nil)
    library.openTab(docB.id); library.openTab(docA.id)

    let store = ConfigStore(library: library)
    store.drive = { drive }
    check(defaults.string(forKey: ConfigStore.Key.screenshotTarget) == "both", "default target is both")
    check(defaults.string(forKey: ConfigStore.Key.screenshotCrop) == "screen" && defaults.bool(forKey: ConfigStore.Key.transcription)
          && defaults.string(forKey: ConfigStore.Key.transcriptionModel) == "claude-sonnet-5-5", "defaults: screen, transcription on, Sonnet")
    let oldCrop = ConfigLogic.migrate(["schema_version": 1, "settings": ["screenshot_crop": "handwriting"]])
    check(ConfigLogic.values(from: oldCrop).screenshotCrop == "screen" && oldCrop["schema_version"] as? Int == 2,
          "old default cut becomes the visible area")
    check(ConfigLogic.values(from: ConfigLogic.migrate(["schema_version": 2, "settings": ["screenshot_crop": "handwriting"]])).screenshotCrop == "handwriting"
          && ConfigLogic.values(from: ConfigLogic.migrate(["schema_version": 1, "settings": ["screenshot_crop": "page"]])).screenshotCrop == "page",
          "a chosen cut stays")
    await store.reconcile()
    guard let first = await remoteConfig() else { check(false, "config file created"); return }
    let appFolder = (await dump()).first { $0.name == "PenPDF" }
    check(first.file.parents == [appFolder?.id ?? ""], "penpdf-config.json lies in PenPDF")
    check(first.json["schema_version"] as? Int == 2 && ConfigLogic.updatedAt(first.json) != nil, "schema_version and updated_at")
    var values = ConfigLogic.values(from: first.json)
    check(values.screenshotTarget == "both" && !values.screenshotHistory && values.showToolPicker, "defaults written")
    check(values.documents.map(\.driveFileID).sorted() == [a.id, b.id].sorted(), "both documents listed")
    check(values.documents.first { $0.driveFileID == a.id }?.page == 5 && values.documents.first { $0.driveFileID == a.id }?.zoom == 1.75, "page and zoom per document")
    check(values.openTabs == [b.id, a.id], "open tabs in order")
    let raw = first.file.text ?? ""
    check(!raw.contains(MemoryTokens.secret) && !raw.contains("geheimes-refresh") && !raw.lowercased().contains("token"), "no tokens in the file")

    // A change: same file, newer time stamp.
    try await Task.sleep(nanoseconds: 20_000_000)
    defaults.set("drive", forKey: ConfigStore.Key.screenshotTarget)
    defaults.set(true, forKey: ConfigStore.Key.screenshotHistory)
    defaults.set(Data(#"{"kind":"ink","ink":"com.apple.ink.pen","rgba":[0,0,1,1],"v":1,"width":3}"#.utf8), forKey: ConfigStore.Key.toolState)
    ReviewPresets.save([ReviewPreset(id: "p1", text: "Nur Hinweise")])
    library.update(docA.id) { $0.lastPage = 8; $0.reviewPresets = ["p1"]; $0.reviewPrompt = "Blatt 4" }
    store.collect()
    await store.push()
    guard let second = await remoteConfig() else { check(false, "config still there"); return }
    let configFiles = (await dump()).filter { $0.name == ConfigLogic.fileName }
    check(second.file.id == first.file.id && configFiles.count == 1, "same Drive file, no duplicate")
    check((ConfigLogic.updatedAt(second.json) ?? .distantPast) > (ConfigLogic.updatedAt(first.json) ?? .distantFuture), "updated_at moves forward")
    values = ConfigLogic.values(from: second.json)
    check(values.screenshotTarget == "drive" && values.screenshotHistory, "changed settings uploaded")
    check((second.json["tool"] as? [String: Any])?["width"] as? Int == 3, "tool state as JSON")
    check(values.reviewPrompts == [ConfigPrompt(id: "p1", text: "Nur Hinweise")], "own prompts")
    let entry = values.documents.first { $0.driveFileID == a.id }
    check(entry?.page == 8 && entry?.reviewPrompts == ["p1"] && entry?.reviewPrompt == "Blatt 4", "document state")

    // No change, no upload.
    let before = second.file.text
    store.collect(); await store.push()
    check((await remoteConfig())?.file.text == before, "nothing changed, nothing rewritten")

    // Another device wrote a newer file with a key this version does not know.
    var foreign = second.json
    foreign["updated_at"] = ConfigLogic.isoString(Date().addingTimeInterval(3600))
    foreign["zukunft"] = ["wert": 42]
    var settings = foreign["settings"] as? [String: Any] ?? [:]
    settings["screenshot_target"] = "clipboard"
    settings["noch_unbekannt"] = "bleibt"
    foreign["settings"] = settings
    await put(["id": second.file.id, "text": String(decoding: ConfigLogic.encode(foreign)!, as: UTF8.self)])
    let later = ConfigStore(library: library)   // the next start of the app
    later.drive = { drive }
    await later.reconcile()
    check(defaults.string(forKey: ConfigStore.Key.screenshotTarget) == "clipboard", "the newer Drive version wins")
    check(defaults.bool(forKey: ConfigStore.Key.screenshotHistory), "its other values are kept")
    defaults.set(false, forKey: ConfigStore.Key.screenshotHistory)
    later.collect(); await later.push()
    guard let third = await remoteConfig() else { check(false, "config still there"); return }
    check((third.json["zukunft"] as? [String: Any])?["wert"] as? Int == 42, "unknown key survives a later save")
    check((third.json["settings"] as? [String: Any])?["noch_unbekannt"] as? String == "bleibt", "unknown setting survives")
    check(ConfigLogic.values(from: third.json).screenshotHistory == false && third.file.id == first.file.id, "local change after that goes up, same file")

    // An older Drive version loses against a local change.
    var stale = third.json
    stale["updated_at"] = ConfigLogic.isoString(Date().addingTimeInterval(-86400))
    (stale["settings"] as? [String: Any]).map { var s = $0; s["screenshot_target"] = "both"; stale["settings"] = s }
    await put(["id": third.file.id, "text": String(decoding: ConfigLogic.encode(stale)!, as: UTF8.self)])
    let again = ConfigStore(library: library)
    again.drive = { drive }
    await again.reconcile()
    check(defaults.string(forKey: ConfigStore.Key.screenshotTarget) == "clipboard", "an older Drive version does not win")
    let replaced = await remoteConfig()
    check(ConfigLogic.values(from: replaced?.json ?? [:]).screenshotTarget == "clipboard", "and is replaced by the local one")

    // Leave a known state for the next phases.
    defaults.set("drive", forKey: ConfigStore.Key.screenshotTarget)
    defaults.set(true, forKey: ConfigStore.Key.screenshotHistory)
    defaults.set("page", forKey: ConfigStore.Key.screenshotCrop)
    defaults.set("#204080", forKey: ConfigStore.Key.chromeTint)
    defaults.set(false, forKey: ConfigStore.Key.transcription)
    defaults.set("claude-opus-5-5", forKey: ConfigStore.Key.transcriptionModel)
    again.collect(); await again.push()
    let final = await remoteConfig()
    check(!(final?.file.text ?? "sk-ant").contains("sk-ant") && !(final?.file.text ?? "api_key").lowercased().contains("api_key"), "no API key field in the configuration")
}

// MARK: Configuration after a new installation (acceptance 3)
@MainActor
func phaseConfigReinstall() async throws {
    check(library.docs.isEmpty && defaults.object(forKey: ConfigStore.Key.screenshotHistory) == nil, "a new installation: nothing there")
    check(install("config-first"), "the first installation ran")
    guard let before = await remoteConfig() else { check(false, "config from the first installation"); return }
    let expected = ConfigLogic.values(from: before.json)
    let store = ConfigStore(library: library)
    store.drive = { drive }
    var restored: [String] = []
    store.restore = { document in
        // What the app does: fetch the file and take it into the library.
        guard (try? await drive.metadata(fileID: document.driveFileID)) != nil else { return false }
        restored.append(document.driveFileID)
        let doc = addDoc(document.name, fileID: document.driveFileID, page: 0, zoom: nil)
        library.applyState(document, to: doc.id)
        return true
    }
    await store.reconcile()
    check(defaults.string(forKey: ConfigStore.Key.screenshotTarget) == "drive" && defaults.bool(forKey: ConfigStore.Key.screenshotHistory), "settings come back from Drive")
    check(ReviewPresets.all == [ReviewPreset(id: "p1", text: "Nur Hinweise")], "own prompts come back")
    check(defaults.string(forKey: ConfigStore.Key.chromeTint) == "#204080", "the colour of the bars comes back")
    check(defaults.string(forKey: ConfigStore.Key.screenshotCrop) == "page" && defaults.object(forKey: ConfigStore.Key.transcription) as? Bool == false
          && defaults.string(forKey: ConfigStore.Key.transcriptionModel) == "claude-opus-5-5", "crop, transcription and model come back")
    check(defaults.data(forKey: ConfigStore.Key.toolState).flatMap { String(data: $0, encoding: .utf8) }?.contains("\"width\":3") == true, "tool state comes back")
    check(restored.sorted() == expected.documents.map(\.driveFileID).sorted(), "every listed document is fetched again")
    let mathe = library.docs.first { $0.name == "Mathe" }
    check(mathe?.lastPage == 8 && mathe?.zoom == 1.75 && mathe?.reviewPrompt == "Blatt 4" && mathe?.reviewPresets ?? [] == ["p1"], "page, zoom and prompts per document")
    check(library.tabs.compactMap { library.doc($0)?.driveFileID } == expected.openTabs, "open tabs come back")
    store.collect(); await store.push()
    guard let after = await remoteConfig() else { check(false, "config still there"); return }
    check(after.file.id == before.file.id, "still the same Drive file")
    check(ConfigLogic.values(from: after.json).documents.map(\.driveFileID).sorted() == expected.documents.map(\.driveFileID).sorted(), "the list in Drive is not emptied by the new installation")
    check((after.json["zukunft"] as? [String: Any])?["wert"] as? Int == 42, "unknown key still there")
}

// MARK: A setting touched before signing in must not wipe what lies in Drive
@MainActor
func phaseConfigClobber() async throws {
    check(install("config-first"), "the first installation ran")
    guard let before = await remoteConfig() else { check(false, "config from before"); return }
    let store = ConfigStore(library: library)
    store.drive = { nil }                                  // not signed in yet
    defaults.set("clipboard", forKey: ConfigStore.Key.screenshotTarget)
    store.collect(); await store.push()
    check((await remoteConfig())?.file.text == before.file.text, "nothing goes up before Drive has been asked")
    var failedRestore = 0
    store.restore = { _ in failedRestore += 1; throw DriveError.network(URLError(.notConnectedToInternet)) }
    store.drive = { drive }
    await store.reconcile()
    check(defaults.string(forKey: ConfigStore.Key.screenshotTarget) == "drive", "Drive wins over defaults of a new installation")
    check(failedRestore == 1, "restoring stops at the first failure")
    store.collect(); await store.push()
    let afterFile = await remoteConfig()
    let after = ConfigLogic.values(from: afterFile?.json ?? [:])
    check(after.documents.count == ConfigLogic.values(from: before.json).documents.count, "documents not yet fetched keep their entry")
    // The user removes nothing; a document that is gone from Drive is dropped from the list.
    store.restore = { document in document.name == "Mathe" }
    await store.restoreDocuments()
    store.collect(); await store.push()
    check(defaults.stringArray(forKey: ConfigStore.Key.pendingRestore)?.isEmpty ?? true, "nothing left to restore")
}

// MARK: Unreadable files
@MainActor
func phaseConfigCorrupt() async throws {
    // Local file broken.
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PenPDF")
    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    try Data("{ kaputt".utf8).write(to: support.appendingPathComponent(ConfigLogic.fileName))
    let local = ConfigStore(library: library)
    check((try? Data(contentsOf: support.appendingPathComponent(ConfigLogic.backupName))) == Data("{ kaputt".utf8), "broken local file is kept as backup")
    check(defaults.string(forKey: ConfigStore.Key.screenshotTarget) == "both", "and the app starts with defaults")

    // File in Drive broken.
    check(install("config-first"), "an installation before wrote the file in Drive")
    guard let file = live(ConfigLogic.fileName, in: await dump()).first else { check(false, "config in Drive"); return }
    await put(["id": file.id, "text": "das ist kein JSON <<<"])
    local.drive = { drive }
    await local.reconcile()
    let files = await dump()
    check(live(ConfigLogic.backupName, in: files).first?.text == "das ist kein JSON <<<", "broken Drive file is kept as penpdf-config.backup.json")
    guard let fixed = await remoteConfig() else { check(false, "config readable again"); return }
    check(fixed.file.id == file.id && files.filter { $0.name == ConfigLogic.fileName }.count == 1, "written anew into the same file")
    check(ConfigLogic.values(from: fixed.json).screenshotTarget == "both" && fixed.json["schema_version"] as? Int == 2, "with default values")
    // A second broken file: the backup is overwritten, not doubled.
    await put(["id": file.id, "text": "[1, 2, 3]"])
    let next = ConfigStore(library: library)
    next.drive = { drive }
    await next.reconcile()
    let backups = (await dump()).filter { $0.name == ConfigLogic.backupName }
    check(backups.count == 1 && backups.first?.text == "[1, 2, 3]", "one backup file, overwritten")
    // A file without updated_at counts as unreadable, too; a time stamp from the future is taken as it is.
    check(ConfigLogic.updatedAt(["updated_at": 5]) == nil, "wrong type of updated_at")
}

// MARK: The first start after an update must not make the local file newer than Drive's
@MainActor
func phaseConfigUpdate() async throws {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PenPDF")
    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    let localFile = support.appendingPathComponent(ConfigLogic.fileName)
    let twoHoursAgo = Date().addingTimeInterval(-7200), hourAgo = Date().addingTimeInterval(-3600)
    // The file as an older version wrote it: without the keys this version added (the palm, the timers, the
    // strengths and the review model, the tool bar).
    func older(tint: String, at date: Date) -> [String: Any] {
        var values = ConfigValues()
        values.chromeTint = tint
        var raw = ConfigLogic.compose(raw: [:], values: values, updatedAt: date, appVersion: "0.5.2")
        var settings = raw["settings"] as? [String: Any] ?? [:]
        var written = [String: Any]()
        TimerSettings().write(to: &written)
        for key in Array(written.keys) + ["palm_rejection", "review_model", "review_effort", "transcription_effort"] { settings[key] = nil }
        raw["settings"] = settings
        raw["tool_bar"] = nil
        return raw
    }
    func local() -> [String: Any] { (try? Data(contentsOf: localFile)).flatMap(ConfigLogic.parse) ?? [:] }
    func tint(_ raw: [String: Any]?) -> String? { (raw?["settings"] as? [String: Any])?["chrome_tint"] as? String }
    check(ConfigLogic.values(from: ["settings": ["chrome_tint": "#20408080"]]).chromeTint == "#20408080"
          && ConfigLogic.values(from: ["settings": ["chrome_tint": "#2040808"]]).chromeTint == ""
          && ConfigLogic.values(from: ["settings": ["chrome_tint": "#204080"]]).chromeTint == "#204080",
          "the colour of the bars with or without its opacity; nothing in between")

    // On this iPad the older version left its file and its settings; another iPad changed the colour of the bars later.
    try ConfigLogic.encode(older(tint: "#111111", at: twoHoursAgo))!.write(to: localFile)
    defaults.set("#111111", forKey: ConfigStore.Key.chromeTint)
    let folder = try await drive.ensureFolder(named: Config.appFolderName)
    let theirs = String(decoding: ConfigLogic.encode(older(tint: "#AA0000", at: hourAgo))!, as: UTF8.self)
    let remote = await put(["name": ConfigLogic.fileName, "mimeType": "application/json", "parents": [folder.id], "text": theirs])
    let updated = ConfigStore(library: library)   // the first start of the new version
    updated.collect()
    check(ConfigLogic.updatedAt(local()) == ConfigLogic.date(ConfigLogic.isoString(twoHoursAgo)), "the keys the update added do not make the local file newer")
    updated.drive = { drive }
    await updated.reconcile()
    check(defaults.string(forKey: ConfigStore.Key.chromeTint) == "#AA0000", "the newer colour from Drive wins")
    check((await remoteConfig())?.file.text == theirs, "and Drive is not overwritten")
    check(tint(local()) == "#AA0000" && ConfigLogic.values(from: local()).timer == TimerSettings() && local()["tool_bar"] == nil
          && ((local()["settings"] as? [String: Any])?["palm_rejection"] as? Bool) == true, "the local file takes Drive's values, the new keys with their defaults")
    // A real change after that goes up.
    defaults.set("#00FF00", forKey: ConfigStore.Key.chromeTint)
    updated.collect(); await updated.push()
    check(tint((await remoteConfig())?.json) == "#00FF00", "a change made afterwards goes up")
    updated.drive = { nil }
    try await Task.sleep(nanoseconds: 600_000_000)   // the store's own delayed look at the settings has passed

    // A real change made on this iPad after the update, before Drive was asked: it is newer, and it wins.
    try ConfigLogic.encode(older(tint: "#111111", at: twoHoursAgo))!.write(to: localFile)
    defaults.set("#111111", forKey: ConfigStore.Key.chromeTint)
    await put(["id": remote.id, "text": theirs])
    let changed = ConfigStore(library: library)
    defaults.set("#0000FF", forKey: ConfigStore.Key.chromeTint)
    changed.drive = { drive }
    await changed.reconcile()
    let pushed = tint((await remoteConfig())?.json)
    check(defaults.string(forKey: ConfigStore.Key.chromeTint) == "#0000FF" && pushed == "#0000FF",
          "a value changed here after the update is newer than Drive's file and goes up")
    changed.drive = { nil }
}

// MARK: Copies of the notes on the device
@MainActor
func phaseBackups() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("backup-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    func write(strokes: Int, ink: String, review: String? = nil) {
        try! Data(ink.utf8).write(to: dir.appendingPathComponent("ink.drawing"))
        try! Data("{\"version\":1,\"sheets\":[],\"strokeCount\":\(strokes)}".utf8).write(to: dir.appendingPathComponent("layout.json"))
        let url = dir.appendingPathComponent("review.json")
        if let review { try! Data(review.utf8).write(to: url) } else { try? FileManager.default.removeItem(at: url) }
    }
    func ink() -> String { String(decoding: (try? Data(contentsOf: dir.appendingPathComponent("ink.drawing"))) ?? Data(), as: UTF8.self) }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    check(!NotesBackup.keep(in: dir, now: start), "nothing to keep before there are notes")
    write(strokes: 10, ink: "ten")
    check(NotesBackup.keep(in: dir, now: start), "the first state is kept")
    check(!NotesBackup.keep(in: dir, now: start.addingTimeInterval(1000)), "the same state is not kept twice")
    write(strokes: 40, ink: "forty")
    check(NotesBackup.keep(in: dir, now: start.addingTimeInterval(60)), "a grown state a minute later is kept")
    check(NotesBackup.entries(in: dir).map(\.strokes) == [40], "… in place of the copy before it")
    write(strokes: 400, ink: "an hour of writing", review: "marks")
    check(NotesBackup.keep(in: dir, now: start.addingTimeInterval(3600)), "an hour later")
    check(NotesBackup.entries(in: dir).map(\.strokes) == [40, 400], "… as a copy of its own")
    // The loss: the notes fall back to an old state and that one goes up, several times in a row.
    write(strokes: 40, ink: "forty")
    check(NotesBackup.keep(in: dir, now: start.addingTimeInterval(3660)), "a state that lost strokes is kept")
    check(NotesBackup.entries(in: dir).map(\.strokes) == [40, 400, 40], "… and the fuller one before it stays")
    write(strokes: 41, ink: "forty-one")
    NotesBackup.keep(in: dir, now: start.addingTimeInterval(3700))
    write(strokes: 42, ink: "forty-two")
    NotesBackup.keep(in: dir, now: start.addingTimeInterval(3760))
    check(NotesBackup.entries(in: dir).map(\.strokes) == [40, 400, 42], "uploads in quick succession do not push the full state out")
    let full = NotesBackup.entries(in: dir)[1]
    check((try? NotesBackup.restore(full, in: dir, now: start.addingTimeInterval(3800))) != nil, "the full state can be put back")
    check(ink() == "an hour of writing", "… with its ink")
    check((try? String(contentsOf: dir.appendingPathComponent("review.json"), encoding: .utf8)) == "marks", "… and its corrections")
    check(NotesBackup.entries(in: dir).map(\.strokes) == [40, 400, 42], "what was there before stays as a copy (it already was one)")
    write(strokes: 43, ink: "forty-three")
    try? NotesBackup.restore(full, in: dir, now: start.addingTimeInterval(3810))
    check(NotesBackup.entries(in: dir).map(\.strokes) == [40, 400, 42, 43], "an unsaved state is kept before a copy is put back")
    check(!FileManager.default.fileExists(atPath: NotesBackup.entries(in: dir)[3].url.appendingPathComponent("review.json").path),
          "a state without corrections is kept without them")
    for step in 1...15 {
        write(strokes: 400 + step, ink: "step \(step)")
        NotesBackup.keep(in: dir, now: start.addingTimeInterval(4000 + Double(step) * 600))
    }
    let kept = NotesBackup.entries(in: dir)
    check(kept.count == 10, "the last ten are kept")
    check(kept.map(\.strokes) == (6...15).map { 400 + $0 }, "… the newest ones, oldest first")
    let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: NotesBackup.folder(in: dir).path))?.filter { $0.hasPrefix(".") } ?? []
    check(leftovers.isEmpty, "no half-written copies are left behind")
}

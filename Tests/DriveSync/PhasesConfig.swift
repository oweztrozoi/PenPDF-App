import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  The configuration file from other devices (ConfigStore.swift): a file of an older version that lacks this
//  version's keys, own templates never sent, folders and documents from a file older than what was done here.
//  Each phase is a function of its own, called from main.swift.

/// The settings keys of 0.7 that a file written by 0.6.0 does not have.
let keysAfter060 = ["scribble_erase", "max_zoom_out", "free_move", "paper_tint", "dark_paper", "reader_view", "reader_background", "reader_background_color",
                    "reader_background_dim", "template_model", "template_effort", "sorting_model", "sorting_effort", "auto_sort",
                    "drive_original_copies", "sticker_model", "sticker_effort", "sticker_size", "accent_color", "correction_answer"]

/// A configuration file as 0.6.0 writes it: this version's keys taken out.
func file060(_ values: ConfigValues, at date: Date) -> [String: Any] {
    var raw = ConfigLogic.compose(raw: [:], values: values, updatedAt: date, appVersion: "0.6.0")
    var settings = raw["settings"] as? [String: Any] ?? [:]
    for key in keysAfter060 { settings[key] = nil }
    raw["settings"] = settings
    for key in ["templates", "folders", "folders_removed"] { raw[key] = nil }
    raw["files"] = (raw["files"] as? [[String: Any]] ?? []).map { entry in
        entry.filter { !["folder", "original_copy_id", "folder_changed"].contains($0.key) }
    }
    return raw
}

// MARK: A file of an older version, templates never sent, a stale file's folders
@MainActor
func phaseConfigKeys() async throws {
    let lib = Library(root: scratch("config-keys").appendingPathComponent("PenPDF"), defaults: suite("config-keys"))
    let templates = TemplateStore.shared
    // This iPad's own choices, among them settings a 0.6.0 file knows nothing of.
    defaults.set(false, forKey: ConfigStore.Key.autoSort)
    defaults.set(false, forKey: ConfigStore.Key.driveOriginalCopies)
    defaults.set(false, forKey: ConfigStore.Key.scribbleErase)
    defaults.set(true, forKey: ConfigStore.Key.freeMove)
    defaults.set(0.6, forKey: PaperTint.key)
    defaults.set("claude-opus-5-5", forKey: ConfigStore.Key.sortingModel)
    defaults.set("high", forKey: ConfigStore.Key.sortingEffort)
    defaults.set("claude-opus-5-5", forKey: ConfigStore.Key.templateModel)
    defaults.set("clipboard", forKey: ConfigStore.Key.screenshotTarget)
    defaults.set("mode", forKey: ConfigStore.Key.correctionAnswer)
    var sent = TemplateOptions.builtIn(.lines).spec
    sent.name = "Gesendet"
    let synced = try templates.save(sent)
    let first = ConfigStore(library: lib)
    first.drive = { drive }
    await first.reconcile()
    guard let mine = await remoteConfig() else { check(false, "this iPad's file in Drive"); return }
    check((mine.json["templates"] as? [[String: Any]])?.contains { $0["id"] as? String == synced.id } == true, "the template went up with the file")

    // An iPad still on 0.6.0 writes a newer file: what it names wins, what it does not know stays as chosen here.
    var old = ConfigValues()
    old.screenshotTarget = "drive"
    old.transcription = false
    await put(["id": mine.file.id, "text": String(decoding: ConfigLogic.encode(file060(old, at: Date().addingTimeInterval(60)))!, as: UTF8.self)])
    var later = TemplateOptions.builtIn(.dots).spec
    later.name = "Noch nie gesendet"
    let fresh = try templates.save(later)
    let second = ConfigStore(library: lib)
    second.drive = { drive }
    await second.reconcile()
    check(defaults.string(forKey: ConfigStore.Key.screenshotTarget) == "drive" && defaults.object(forKey: ConfigStore.Key.transcription) as? Bool == false,
          "the keys the 0.6.0 file has are taken")
    check(defaults.object(forKey: ConfigStore.Key.autoSort) as? Bool == false && defaults.object(forKey: ConfigStore.Key.driveOriginalCopies) as? Bool == false,
          "automatic filing and the copies of the originals stay off, as chosen here")
    check(defaults.object(forKey: ConfigStore.Key.scribbleErase) as? Bool == false && defaults.bool(forKey: ConfigStore.Key.freeMove)
          && defaults.double(forKey: PaperTint.key) == 0.6, "scribbling, free movement and the paper tint stay")
    check(ClaudeUse.sorting.current == ClaudeChoice(model: "claude-opus-5-5", effort: "high") && ClaudeUse.template.current.model == "claude-opus-5-5",
          "the model choices stay")
    check(CorrectionAnswerMode.current == .mode, "\"Antwort der KI\" stays as chosen here")
    check(templates.entry(synced.id) != nil && templates.entry(fresh.id) != nil, "a file without templates leaves them all")
    second.collect()
    await second.push()
    let merged = (await remoteConfig())?.json["settings"] as? [String: Any] ?? [:]
    check(merged["auto_sort"] as? Bool == false && merged["screenshot_target"] as? String == "drive", "the next file has both: \(merged["auto_sort"] ?? "–")")

    // Another 0.7 iPad's newer file: a template deleted there goes here only if this iPad had sent or taken it.
    guard var theirs = await remoteConfig() else { check(false, "the file again"); return }
    theirs.json["templates"] = []
    theirs.json["updated_at"] = ConfigLogic.isoString(Date().addingTimeInterval(120))
    await put(["id": theirs.file.id, "text": String(decoding: ConfigLogic.encode(theirs.json)!, as: UTF8.self)])
    var newest = TemplateOptions.builtIn(.grid).spec
    newest.name = "Gerade gemacht"
    let justMade = try templates.save(newest)
    let third = ConfigStore(library: lib)
    third.drive = { drive }
    await third.reconcile()
    check(templates.entry(synced.id) == nil && templates.entry(fresh.id) == nil,
          "templates sent before and no longer in the newer file were deleted elsewhere: they go")
    check(templates.entry(justMade.id) != nil, "one made here and never sent stays")

    // Folders and documents from a file older than what was done here.
    let t0 = Date()
    func add(_ name: String, folder: [String]) -> Doc {
        var doc = Doc(name: name, driveFileID: "CFG-\(name)", driveParentID: nil)
        doc.folder = folder
        return lib.add(doc)
    }
    let moved = add("Hier verschoben", folder: ["Start"])
    let untouched = add("Nie bewegt", folder: ["Start"])
    let movedThereLater = add("Dort später", folder: ["Start"])
    lib.moveDocuments([moved.id, movedThereLater.id], to: ["Hier"])
    try lib.createFolder(named: "Leer", in: [])
    try lib.createFolder(named: "Weg", in: [])
    check(lib.doc(moved.id)?.folderChanged != nil && lib.doc(untouched.id)?.folderChanged == nil, "a move by the user is noted with its time")
    guard var stale = await remoteConfig() else { check(false, "the file once more"); return }
    var values = ConfigLogic.values(from: stale.json)
    values.folders = [["Start"], ["Dort"]]
    values.foldersRemoved = [FolderTombstone(path: ["Weg"], date: t0)]
    values.documents = [
        // Moved there before it was moved here: stays here.
        ConfigDocument(driveFileID: moved.driveFileID, name: moved.name, folder: ["Start"], folderChanged: t0.addingTimeInterval(-3600)),
        // Never moved here: the file's folder.
        ConfigDocument(driveFileID: untouched.driveFileID, name: untouched.name, folder: ["Dort"]),
        // Moved there after it was moved here: the file's folder.
        ConfigDocument(driveFileID: movedThereLater.driveFileID, name: movedThereLater.name, folder: ["Dort"], folderChanged: Date().addingTimeInterval(30)),
    ]
    stale.json = ConfigLogic.compose(raw: stale.json, values: values, updatedAt: Date().addingTimeInterval(180), appVersion: "0.7")
    await put(["id": stale.file.id, "text": String(decoding: ConfigLogic.encode(stale.json)!, as: UTF8.self)])
    let fourth = ConfigStore(library: lib)
    fourth.drive = { drive }
    await fourth.reconcile()
    check(lib.doc(moved.id)?.folder == ["Hier"], "a document moved here after the file's device moved it stays where it is")
    check(lib.doc(untouched.id)?.folder == ["Dort"] && lib.doc(movedThereLater.id)?.folder == ["Dort"], "the others take the file's folder")
    let names = Set(lib.folders.map { $0.joined(separator: "/") })
    check(names.contains("Leer") && !names.contains("Weg"), "an empty folder the file does not list stays; one removed there goes: \(names.sorted())")
    check(lib.removedFolders.contains { $0.path == ["Weg"] }, "… and its removal is told on")
    // The file's documents from an older version (no time of the move): taken unless moved here after the file.
    lib.moveDocuments([untouched.id], to: ["Hier"])
    let olderDoc = ConfigDocument(driveFileID: untouched.driveFileID, name: untouched.name, folder: ["Start"])
    check(!Library.takesFolder(olderDoc, over: lib.doc(untouched.id)!, fileDate: Date().addingTimeInterval(-60))
          && Library.takesFolder(olderDoc, over: lib.doc(untouched.id)!, fileDate: Date().addingTimeInterval(60)), "a file without times: its date decides")

    // A folder removed here is told on, made again it is no longer removed.
    lib.deleteFolder(["Leer"])
    check(lib.removedFolders.contains { $0.path == ["Leer"] }, "a folder deleted here is noted as removed")
    try lib.createFolder(named: "Leer", in: [])
    check(!lib.removedFolders.contains { $0.path == ["Leer"] }, "… made again, it is not")
    let composed = ConfigLogic.values(from: ConfigLogic.compose(raw: [:], values: { var v = ConfigValues(); v.foldersRemoved = lib.removedFolders; return v }(),
                                                                 updatedAt: Date(), appVersion: "t"))
    check(composed.foldersRemoved == lib.removedFolders, "the folders removed go through the file and back")

    // What the file holds is read like anything from outside: pages, zoom, folders deep or many.
    let hostile: [String: Any] = ["files": [["drive_file_id": "X", "name": "X", "page": Int.min, "zoom": 1e300]],
                                  "folders": [Array(repeating: "tief", count: 40)] + (0..<3000).map { ["F\($0)"] }]
    let read = ConfigLogic.values(from: hostile)
    check(read.documents.first?.page == 0 && read.documents.first?.zoom == nil, "a page or zoom out of range: the defaults, no crash")
    check(read.folders?.count == ConfigLogic.maxFolders && read.folders?.allSatisfy { $0.count <= ConfigLogic.maxFolderDepth } == true,
          "at most \(ConfigLogic.maxFolders) folders, none deeper than \(ConfigLogic.maxFolderDepth)")
}

// MARK: Saving the library off the main thread: in order, nothing lost, the index before kept, page texts apart
@MainActor
func phaseLibrarySave() async throws {
    let root = scratch("library-save").appendingPathComponent("PenPDF")
    let lib = Library(root: root, defaults: suite("library-save"))
    var docs: [Doc] = []
    for n in 0..<30 {
        var doc = Doc(name: "D\(n)", driveFileID: "S\(n)", driveParentID: nil)
        doc.firstPageText = String(repeating: "Seitentext \(n) ", count: 40)
        write(fakePDF(500, seed: UInt64(n + 1)), to: lib.files(for: doc.id).original)
        docs.append(lib.add(doc))
    }
    let index = try Data(contentsOf: lib.store.indexURL)
    check(!String(decoding: index, as: UTF8.self).contains("Seitentext"), "the index holds no texts of page 1")
    check(lib.store.readPageTexts().count == 30, "… they lie apart")

    // Many changes in a row, as while writing: all on disk in the end, none lost.
    for i in 0..<200 { lib.update(docs[i % 30].id) { $0.changeCounter += 1 } }
    lib.saveNow()
    let reopened = Library(root: root, defaults: suite("library-save-2"))
    check(reopened.docs.map(\.changeCounter).reduce(0, +) == 200, "every change on disk (\(reopened.docs.map(\.changeCounter).reduce(0, +)))")
    check(reopened.docs.allSatisfy { $0.firstPageText?.hasPrefix("Seitentext") == true }, "the texts of page 1 come back with the documents")
    let previous = try Data(contentsOf: lib.store.previousURL)
    let current = try Data(contentsOf: lib.store.indexURL)
    check(LibraryStore.decodeIndex(previous) != nil && previous != current, "the index before stays as library.previous.json")

    // A save while writing goes off the main thread; flush waits for it.
    lib.update(docs[0].id) { $0.lastPage = 7 }
    try await Task.sleep(nanoseconds: 1_300_000_000)
    lib.flush()
    let meta = (try? Data(contentsOf: lib.files(for: docs[0].id).meta)).flatMap(LibraryStore.decodeDoc)
    check(meta?.lastPage == 7 && meta?.firstPageText == nil, "a save while writing reaches meta.json (without the text of page 1)")

    // Deleting for good writes the index itself; the saves after follow it.
    lib.moveToTrash(docs[1].id)
    lib.deleteForGood([docs[1].id])
    lib.update(docs[2].id) { $0.lastPage = 3 }
    lib.saveNow()
    let after = LibraryStore.decodeIndex(try Data(contentsOf: lib.store.indexURL)) ?? []
    check(after.count == 29 && !after.contains { $0.id == docs[1].id } && after.first { $0.id == docs[2].id }?.lastPage == 3,
          "after a deletion for good the index is right")
}

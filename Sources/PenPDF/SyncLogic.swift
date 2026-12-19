import Foundation

//  Pure logic of the two things the app keeps in its Drive folder besides the PDFs: the picture of the
//  current page with its description, and the configuration file. Foundation only, so it can be
//  checked off the device.

// MARK: - Screenshot of the current page

enum ScreenshotLogic {
    static let folderName = "_aktuell"
    static let historyFolderName = "verlauf"
    static let pictureName = "aktuell.png"
    static let infoName = "aktuell.txt"
    static let transcriptName = "aktuell.md"
    static let upperName = "aktuell_1.png"
    static let lowerName = "aktuell_2.png"
    static let historyLimit = 10

    static func isoString(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = timeZone
        return formatter.string(from: date)
    }

    /// The text beside the picture: one `key: value` per line. `rows` is the part of the page the
    /// picture shows, as shares of its height; `transcript` is nil when there is one, else why not.
    static func info(pdfName: String, pdfDriveFileID: String, page: Int, pages: Int, date: Date,
                     appVersion: String, pictures: Int = 1, rows: ClosedRange<Double> = 0...1,
                     transcript: String? = "ausgeschaltet", model: String = "", timeZone: TimeZone = .current) -> String {
        func oneLine(_ text: String) -> String { text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ") }
        func percent(_ share: Double) -> Int { Int((min(max(share, 0), 1) * 100).rounded()) }
        return """
        pdf_name: \(oneLine(pdfName))
        pdf_drive_file_id: \(oneLine(pdfDriveFileID))
        seite: \(page)
        seiten_gesamt: \(pages)
        zeitpunkt: \(isoString(date, timeZone: timeZone))
        app_version: \(appVersion)
        bilder: \(pictures)
        ausschnitt: \(percent(rows.lowerBound))–\(percent(rows.upperBound))
        transkript: \(transcript.map { "nein (\(oneLine($0)))" } ?? "ja")
        modell: \(oneLine(model.isEmpty ? "–" : model))

        """
    }

    /// Whether a part of a sheet is higher than wide. `aspect` is the sheet's width over its height.
    static func isTall(_ rows: ClosedRange<Double>, aspect: Double) -> Bool {
        aspect > 0 && (rows.upperBound - rows.lowerBound) > aspect
    }

    /// The upper and the lower half of `rows`, overlapping by a tenth of its height.
    static func halves(of rows: ClosedRange<Double>) -> (upper: ClosedRange<Double>, lower: ClosedRange<Double>) {
        let height = rows.upperBound - rows.lowerBound
        return (rows.lowerBound...(rows.lowerBound + height * 0.55), (rows.lowerBound + height * 0.45)...rows.upperBound)
    }

    /// `<pdf_name>_S<seite>_<zeitstempel>.png`, safe as a file name.
    static func historyName(pdfName: String, page: Int, date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r")
        let safe = String(pdfName.unicodeScalars.map { forbidden.contains($0) ? "-" : Character($0) })
        return "\(safe)_S\(page)_\(formatter.string(from: date)).png"
    }

    /// Of files listed oldest first, the ones beyond the newest `limit`.
    static func surplus<T>(_ oldestFirst: [T], limit: Int = historyLimit) -> [T] {
        oldestFirst.count > limit ? Array(oldestFirst.prefix(oldestFirst.count - limit)) : []
    }
}

// MARK: - Configuration file

struct ConfigPrompt: Equatable {
    var id: String
    var text: String
}

/// What the configuration says about one document.
struct ConfigDocument: Equatable {
    var driveFileID: String
    var name: String
    var notesFileID: String?
    /// 0-based sheet last shown.
    var page = 0
    var zoom: Double?
    var lastOpened: Date?
    var reviewPrompts: [String] = []
    var reviewPrompt: String?
    /// Its own folder in the library ([] the top); nil when the file names none (written by an older version).
    var folder: [String]?
    /// The app's own copy of the original in its Drive folder (DriveTree.swift), when it has one.
    var originalCopyID: String?
    /// When the device that wrote the file last moved the document; nil when not known (an older version).
    var folderChanged: Date?
    /// When the user last brought it into a library by hand (imported, made, taken back from the trash): a deletion
    /// before that no longer counts (DocumentTombstone). Nil for one only brought back by the sync.
    var revived: Date? = nil
}

/// A document the user deleted in some library (put into its trash, or deleted for good there), by its Drive file ID:
/// another library, a new one above all, does not take it in again, neither from a list that still names it nor from
/// its files left in the app's Drive folder (DriveRecovery). Only keeps documents out; never takes one out of a
/// library that has it.
struct DocumentTombstone: Equatable, Sendable {
    var driveFileID: String
    var date: Date
}

enum DocumentTombstones {
    /// How long a deletion is remembered: a year, longer than anything sits in the trash (30 days), since the app's own
    /// original of a PDF from outside Drive stays in its Drive folder after the document is deleted for good.
    static let lifetime: TimeInterval = 365 * 86_400
    /// At most this many, the newest (about 80 bytes each in the file).
    static let maxCount = 500

    /// `lists` as one: one per document (the latest deletion), none older than `lifetime`, none for a document brought
    /// back by hand at or after its deletion (`revived`, by Drive file ID), the newest `maxCount`; newest first.
    static func merged(_ lists: [[DocumentTombstone]], revived: [String: Date], now: Date) -> [DocumentTombstone] {
        var latest: [String: Date] = [:]
        for stone in lists.joined() where !stone.driveFileID.isEmpty && now.timeIntervalSince(stone.date) < lifetime {
            if let known = latest[stone.driveFileID], known >= stone.date { continue }
            latest[stone.driveFileID] = stone.date
        }
        return Array(latest.filter { id, date in revived[id].map { $0 < date } ?? true }
            .map { DocumentTombstone(driveFileID: $0.key, date: $0.value) }
            .sorted { ($0.date, $0.driveFileID) > ($1.date, $1.driveFileID) }
            .prefix(maxCount))
    }

    /// When each document of `entries` was last brought back by hand (by Drive file ID).
    static func revived(_ entries: [ConfigDocument]) -> [String: Date] {
        var dates: [String: Date] = [:]
        for entry in entries {
            guard let date = entry.revived else { continue }
            dates[entry.driveFileID] = max(dates[entry.driveFileID] ?? date, date)
        }
        return dates
    }

    /// "files_removed" of the file; nil when it has none. Entries that are not valid are left out.
    static func list(from value: Any?) -> [DocumentTombstone]? {
        guard let list = value as? [Any] else { return nil }
        return Array(list.prefix(maxCount * 2).compactMap { item -> DocumentTombstone? in
            guard let entry = item as? [String: Any], let id = entry["drive_file_id"] as? String, !id.isEmpty, id.count <= 200,
                  let date = ConfigLogic.date(entry["at"]) else { return nil }
            return DocumentTombstone(driveFileID: id, date: date)
        }.prefix(maxCount))
    }

    static func json(_ list: [DocumentTombstone]) -> [[String: Any]] {
        list.map { ["drive_file_id": $0.driveFileID, "at": ConfigLogic.isoString($0.date)] }
    }
}

/// Everything of the configuration this version of the app knows, with its defaults.
struct ConfigValues: Equatable {
    var screenshotTarget = "both"
    var screenshotHistory = false
    var copyLinkOnSync = false
    var fingerDraws = false
    /// A resting or brushing hand does not move the document ("Handballen ignorieren").
    var palmRejection = true
    /// A quick scribble over ink erases it ("Kritzeln zum Löschen"; ScribbleErase.swift).
    var scribbleErase = true
    /// How readily a scribble erases: "gentle", "normal", "aggressive" (ScribbleErase.Sensitivity).
    var scribbleSensitivity = ScribbleErase.Sensitivity.normal.rawValue
    /// A stroke held still at its end becomes a clean shape ("Halten für Formen"; InkShape.swift).
    var shapeHold = true
    /// Sheets in the screen's height at the smallest zoom, and the column moved freely (ReaderNavigation.swift).
    var maxZoomOut = ReaderZoomOut.standard
    var freeMove = false
    /// How much warmer the paper is shown in the reader, 0…1 ("Papierfarbe wärmer"; PaperTint.swift).
    var paperTint = 0.0
    /// "Dunkles Blatt im Dunkelmodus" (ReaderInvertLogic.swift), off by default.
    var darkPaper = false
    /// The view documents without a choice of their own open in: "scroll" or "book" (ReaderBookLogic.swift).
    var readerView = ReaderViewMode.scroll.rawValue
    /// The reader's background ("Hintergrund"; ReaderBackgroundLogic.swift): kind, colour, dimming. The picture
    /// itself stays on the device.
    var background = ReaderBackground.Settings()
    var showToolPicker = true
    /// "screen": what is visible; "handwriting": only the part of the page that is written on;
    /// "page": the whole page.
    var screenshotCrop = "screen"
    var transcription = true
    /// Colour of the floating bars, "#RRGGBB"; empty for the usual dark glass.
    var chromeTint = ""
    /// The accent colour of buttons and marks, "#RRGGBB"; empty for the system's blue (AccentTint).
    var accentTint = ""
    /// The language of the app (AppLanguage): "system", "de", "en" or "own:…".
    var language = AppLanguage.system
    /// What a double tap with two and with three fingers does in a document.
    var twoFingerTap = "undo"
    var threeFingerTap = "redo"
    var transcriptionModel = "claude-sonnet-5-5"
    /// Strength ("effort") of the transcription; empty when its model takes none.
    var transcriptionEffort = Transcription.defaultEffort
    /// Model and strength of the review with the Claude button.
    var reviewModel = ClaudeClient.defaultModel
    var reviewEffort = ClaudeClient.defaultEffort
    /// Model and strength of "Vorlage mit KI erstellen".
    var templateModel = TemplateAI.defaultModel
    var templateEffort = TemplateAI.defaultEffort
    /// The own page templates (TemplateLibrary.swift; PDF templates stay on the device); nil when the file has none.
    var templates: [ConfigTemplate]?
    /// Model and strength of "Sticker mit KI erstellen", and the share of a sheet's area a new sticker takes.
    var stickerModel = StickerAI.defaultModel
    var stickerEffort = StickerAI.defaultEffort
    var stickerSize = ReaderStickerGeometry.defaultShare
    /// Model and strength of the sorting of the library (LibrarySorting.swift).
    var sortingModel = LibrarySorting.defaultModel
    var sortingEffort = LibrarySorting.defaultEffort
    /// New PDFs are filed into a folder by Claude ("Neue PDFs automatisch einsortieren").
    var autoSort = true
    /// Every document gets an own copy of its original in the app's Drive folder (DriveTree.swift).
    var driveOriginalCopies = false
    /// "Antworten aus der Zwischenablage automatisch übernehmen" (ClipboardAnswer.swift).
    var clipboardAuto = true
    /// "Chat-Anfragen" (ChatRequestStyle): settings.chat_requests, with settings.chat_sends_history beside it.
    var chatRequests = ChatRequestStyle.full
    /// "Animierte Sticker abspielen" (StickerAnimation.swift).
    var animatedStickers = true
    /// "Antwort der KI" of the correction mode.
    var correctionAnswer = CorrectionAnswerMode.both
    /// Where the reader's pen bar sits and which ways to the AI are offered (ReaderBarLogic.swift).
    var penBarPlacement = PenBarPlacement.floating
    var aiRoutes = AIRoutes.both
    /// What lies in the reader's bar, in "Mehr" and hidden ("Leisten anpassen"); nil while never changed here and not
    /// in the file.
    var readerBar: ReaderBarArrangement?
    /// The sticker picker's favourites ("pack/<hex>.png") and folded packs (StickerPicks.swift); nil: the file has none.
    var stickerFavorites: [String]?
    var stickerCollapsed: [String]?
    /// The sticker packs in Drive and the deleted ones (StickerCloud.swift); nil: the file has none.
    var stickerPacks: [StickerCloudEntry]?
    var stickerPacksDeleted: [String: Date]?
    var reviewPrompts: [ConfigPrompt] = []
    /// The reader's pen and tool state as it hands it out (JSON).
    var tool: Data?
    /// The app's tool panel: its tools' colours and widths and the six colours offered (JSON).
    var toolBar: Data?
    /// The exam timer's display and notices and the Pomodoro's phases (flat keys in `settings`).
    var timer = TimerSettings()
    var documents: [ConfigDocument] = []
    /// The library's own folders (LibraryFolders.swift), empty ones included; nil when the file has none.
    var folders: [[String]]?
    /// Folders removed on a device (renamed, moved or merged away, deleted): the others let them go too, once
    /// empty. Nil when the file has none.
    var foldersRemoved: [FolderTombstone]?
    /// Documents the user deleted in some library (DocumentTombstone); nil when the file has none.
    var documentsRemoved: [DocumentTombstone]?
    /// Drive file IDs of the documents kept open as tabs, in order.
    var openTabs: [String] = []
    var currentPictureID: String?
    var currentInfoID: String?
}

enum ConfigLogic {
    static let fileName = "penpdf-config.json"
    static let backupName = "penpdf-config.backup.json"
    static let schemaVersion = 2
    static let screenshotTargets = ["clipboard", "drive", "both"]
    static let screenshotCrops = ["screen", "handwriting", "page"]
    static let tapActions = ["none", "undo", "redo", "eraser", "ruler", "screenshot", "toolbar"]

    static func isoString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    /// The file's content as a dictionary; nil when it is not a JSON object.
    static func parse(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func updatedAt(_ raw: [String: Any]) -> Date? { date(raw["updated_at"]) }

    /// Brings a file of an older schema to the current one. Files of a newer schema stay as they are:
    /// the keys this version knows are read, the rest is carried along.
    static func migrate(_ raw: [String: Any]) -> [String: Any] {
        var raw = raw
        let version = (raw["schema_version"] as? Int) ?? 0
        if version < 1 {
            // Before version 1 there was no schema; nothing to move.
            raw["schema_version"] = 1
        }
        if version < 2 {
            // Version 2 brought the visible area as a cut and made it the default; "handwriting" was
            // the default before and is taken for one that was never chosen.
            if var settings = raw["settings"] as? [String: Any], settings["screenshot_crop"] as? String == "handwriting" {
                settings["screenshot_crop"] = "screen"
                raw["settings"] = settings
            }
            raw["schema_version"] = 2
        }
        return raw
    }

    private static func bool(_ value: Any?, _ fallback: Bool) -> Bool {
        // JSONSerialization hands out numbers for 0/1, too; only real booleans count.
        if let number = value as? NSNumber, CFGetTypeIDCompat.isBool(number) { return number.boolValue }
        return fallback
    }

    private static func string(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return text
    }

    /// The most folders and the deepest folder taken from a file: the file is read like anything from outside (the
    /// folders in Drive follow it, a request each).
    static let maxFolders = 1000
    static let maxFolderDepth = 16
    static let maxTombstones = 300

    /// A folder path as the file holds it: a list of valid folder names ([] the top), at most `maxFolderDepth`
    /// deep; nil for anything else.
    static func folderPath(_ value: Any?) -> [String]? {
        guard let names = value as? [Any], names.count <= maxFolderDepth else { return nil }
        var path: [String] = []
        for name in names {
            guard let name = name as? String, FolderName.isValid(name) else { return nil }
            path.append(name)
        }
        return path
    }

    /// The known values in `raw`; everything missing or of the wrong kind gets its default.
    static func values(from raw: [String: Any]) -> ConfigValues {
        var values = ConfigValues()
        let settings = raw["settings"] as? [String: Any] ?? [:]
        values.timer = TimerSettings(settings: settings)
        if let target = settings["screenshot_target"] as? String, screenshotTargets.contains(target) { values.screenshotTarget = target }
        values.screenshotHistory = bool(settings["screenshot_history"], values.screenshotHistory)
        values.copyLinkOnSync = bool(settings["copy_drive_link_on_sync"], values.copyLinkOnSync)
        values.fingerDraws = bool(settings["finger_draws"], values.fingerDraws)
        values.palmRejection = bool(settings["palm_rejection"], values.palmRejection)
        values.scribbleErase = bool(settings["scribble_erase"], values.scribbleErase)
        if let level = (settings["scribble_sensitivity"] as? String).flatMap(ScribbleErase.Sensitivity.init(rawValue:)) {
            values.scribbleSensitivity = level.rawValue
        }
        values.shapeHold = bool(settings["shape_hold"], values.shapeHold)
        values.maxZoomOut = ReaderZoomOut.pages(from: settings["max_zoom_out"])
        values.freeMove = bool(settings["free_move"], values.freeMove)
        values.paperTint = PaperTint.strength(from: settings["paper_tint"])
        values.darkPaper = bool(settings["dark_paper"], values.darkPaper)
        values.readerView = ReaderViewMode.mode(from: settings["reader_view"]).rawValue
        values.background = ReaderBackground.Settings(kind: ReaderBackground.kind(from: settings["reader_background"]),
                                                      color: ReaderBackground.color(from: settings["reader_background_color"]),
                                                      dim: ReaderBackground.dim(from: settings["reader_background_dim"]))
        values.showToolPicker = bool(settings["show_tool_picker"], values.showToolPicker)
        if let crop = settings["screenshot_crop"] as? String, screenshotCrops.contains(crop) { values.screenshotCrop = crop }
        values.transcription = bool(settings["transcription"], values.transcription)
        if let action = settings["two_finger_double_tap"] as? String, tapActions.contains(action) { values.twoFingerTap = action }
        if let action = settings["three_finger_double_tap"] as? String, tapActions.contains(action) { values.threeFingerTap = action }
        if let tint = settings["chrome_tint"] as? String, tint.isEmpty || tint.range(of: "^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$", options: .regularExpression) != nil { values.chromeTint = tint }
        if settings["accent_color"] != nil { values.accentTint = AccentTint.valid(settings["accent_color"]) }
        values.language = AppLanguage.valid(settings["app_language"] as? String)
        // Model and strength of each Claude call; what this version does not offer falls back to the defaults.
        let transcription = ClaudeUse.transcription.valid(model: settings["transcription_model"], effort: settings["transcription_effort"])
        values.transcriptionModel = transcription.model
        values.transcriptionEffort = transcription.effort ?? ""
        let review = ClaudeUse.review.valid(model: settings["review_model"], effort: settings["review_effort"])
        values.reviewModel = review.model
        values.reviewEffort = review.effort ?? ""
        let template = ClaudeUse.template.valid(model: settings["template_model"], effort: settings["template_effort"])
        values.templateModel = template.model
        values.templateEffort = template.effort ?? ""
        values.templates = ConfigTemplate.list(from: raw["templates"])
        if raw["sticker_packs"] != nil { values.stickerPacks = StickerCloud.entries(from: raw["sticker_packs"]) }
        if raw["sticker_packs_deleted"] != nil { values.stickerPacksDeleted = StickerCloud.tombstones(from: raw["sticker_packs_deleted"]) }
        let sticker = ClaudeUse.sticker.valid(model: settings["sticker_model"], effort: settings["sticker_effort"])
        values.stickerModel = sticker.model
        values.stickerEffort = sticker.effort ?? ""
        if settings["sticker_size"] != nil { values.stickerSize = ReaderStickerGeometry.clampShare(settings["sticker_size"]) }
        let sorting = ClaudeUse.sorting.valid(model: settings["sorting_model"], effort: settings["sorting_effort"])
        values.sortingModel = sorting.model
        values.sortingEffort = sorting.effort ?? ""
        values.autoSort = bool(settings["auto_sort"], values.autoSort)
        values.driveOriginalCopies = bool(settings["drive_original_copies"], values.driveOriginalCopies)
        values.clipboardAuto = bool(settings["clipboard_auto"], values.clipboardAuto)
        if settings["chat_requests"] != nil || settings["chat_sends_history"] != nil {
            values.chatRequests = ChatRequestStyle.fromConfig(settings["chat_requests"], legacy: settings["chat_sends_history"])
        }
        values.animatedStickers = bool(settings["animated_stickers"], values.animatedStickers)
        values.correctionAnswer = (settings["correction_answer"] as? String).flatMap(CorrectionAnswerMode.init(rawValue:)) ?? .both
        values.penBarPlacement = PenBarPlacement.stored(settings["pen_bar_placement"])
        values.aiRoutes = AIRoutes.stored(settings["ai_routes"])
        // Unreadable: as if there were none (this iPad's arrangement stays).
        if settings["reader_bar"] != nil { values.readerBar = ReaderBarArrangement.from(object: settings["reader_bar"]) }
        if settings["sticker_favorites"] != nil { values.stickerFavorites = StickerPicks.favorites(settings["sticker_favorites"]) }
        if settings["sticker_collapsed"] != nil { values.stickerCollapsed = StickerPicks.collapsed(settings["sticker_collapsed"]) }
        for entry in settings["review_prompts"] as? [[String: Any]] ?? [] {
            if let id = string(entry["id"]), let text = string(entry["text"]) { values.reviewPrompts.append(ConfigPrompt(id: id, text: text)) }
        }
        if let tool = raw["tool"] as? [String: Any], JSONSerialization.isValidJSONObject(tool) {
            values.tool = try? JSONSerialization.data(withJSONObject: tool, options: [.sortedKeys])
        }
        if let bar = raw["tool_bar"] as? [String: Any], JSONSerialization.isValidJSONObject(bar) {
            values.toolBar = try? JSONSerialization.data(withJSONObject: bar, options: [.sortedKeys])
        }
        for entry in raw["files"] as? [[String: Any]] ?? [] {
            guard let id = string(entry["drive_file_id"]), let name = string(entry["name"]) else { continue }
            var document = ConfigDocument(driveFileID: id, name: name)
            document.notesFileID = string(entry["notes_file_id"])
            // 1-based in the file; a number out of range (the file is read like anything from outside) is the first page.
            if let page = entry["page"] as? Int, page > 0, page <= 100_000 { document.page = page - 1 }
            if let zoom = entry["zoom"] as? Double, zoom.isFinite, zoom > 0, zoom <= 100 { document.zoom = zoom }
            document.lastOpened = date(entry["last_opened"])
            document.reviewPrompts = (entry["review_prompts"] as? [String]) ?? []
            document.reviewPrompt = string(entry["review_prompt"])
            document.folder = folderPath(entry["folder"])
            document.originalCopyID = string(entry["original_copy_id"])
            document.folderChanged = date(entry["folder_changed"])
            document.revived = date(entry["revived"])
            if !values.documents.contains(where: { $0.driveFileID == id }) { values.documents.append(document) }
        }
        if let list = raw["folders"] as? [Any] {
            // Paths that are no valid folder paths are left out; the top is no folder.
            values.folders = Array(list.prefix(maxFolders * 2).compactMap(folderPath).filter { !$0.isEmpty }.prefix(maxFolders))
        }
        if let list = raw["folders_removed"] as? [Any] {
            values.foldersRemoved = Array(list.prefix(maxTombstones * 2).compactMap { item -> FolderTombstone? in
                guard let entry = item as? [String: Any], let path = folderPath(entry["path"]), !path.isEmpty,
                      let at = date(entry["at"]) else { return nil }
                return FolderTombstone(path: path, date: at)
            }.prefix(maxTombstones))
        }
        values.documentsRemoved = DocumentTombstones.list(from: raw["files_removed"])
        values.openTabs = (raw["open_tabs"] as? [String]) ?? []
        let drive = raw["drive"] as? [String: Any] ?? [:]
        values.currentPictureID = string(drive["current_png_id"])
        values.currentInfoID = string(drive["current_txt_id"])
        return values
    }

    /// The values of a file taken over this iPad's own (`base`): a setting the file has no key for (one written by
    /// an older version, which did not know it) keeps this iPad's value instead of falling back to the default; so
    /// do the tools and the open tabs. What the file names, it decides.
    static func values(from raw: [String: Any], over base: ConfigValues) -> ConfigValues {
        let mine = compose(raw: [:], values: base, updatedAt: Date(timeIntervalSince1970: 0), appVersion: "")["settings"] as? [String: Any] ?? [:]
        var merged = raw
        merged["settings"] = mine.merging(raw["settings"] as? [String: Any] ?? [:]) { _, file in file }
        var values = values(from: merged)
        if raw["tool"] == nil { values.tool = base.tool }
        if raw["tool_bar"] == nil { values.toolBar = base.toolBar }
        if raw["open_tabs"] == nil { values.openTabs = base.openTabs }
        return values
    }

    /// `raw` with the known values written into it. Keys this version does not know stay, also inside
    /// `settings` and `drive`.
    static func compose(raw: [String: Any], values: ConfigValues, updatedAt: Date, appVersion: String) -> [String: Any] {
        var result = migrate(raw)
        result["schema_version"] = max(schemaVersion, (result["schema_version"] as? Int) ?? schemaVersion)
        result["updated_at"] = isoString(updatedAt)
        result["app_version"] = appVersion

        var settings = result["settings"] as? [String: Any] ?? [:]
        values.timer.write(to: &settings)
        settings["screenshot_target"] = values.screenshotTarget
        settings["screenshot_history"] = values.screenshotHistory
        settings["copy_drive_link_on_sync"] = values.copyLinkOnSync
        settings["finger_draws"] = values.fingerDraws
        settings["palm_rejection"] = values.palmRejection
        settings["scribble_erase"] = values.scribbleErase
        settings["scribble_sensitivity"] = ScribbleErase.Sensitivity.from(values.scribbleSensitivity).rawValue
        settings["shape_hold"] = values.shapeHold
        settings["max_zoom_out"] = ReaderZoomOut.pages(from: values.maxZoomOut)
        settings["free_move"] = values.freeMove
        settings["paper_tint"] = PaperTint.clamp(values.paperTint)
        settings["dark_paper"] = values.darkPaper
        settings["reader_view"] = ReaderViewMode.mode(from: values.readerView).rawValue
        settings["reader_background"] = values.background.kind.rawValue
        settings["reader_background_color"] = ReaderBackground.color(from: values.background.color)
        settings["reader_background_dim"] = ReaderBackground.dim(from: values.background.dim)
        settings["show_tool_picker"] = values.showToolPicker
        settings["screenshot_crop"] = values.screenshotCrop
        settings["transcription"] = values.transcription
        settings["chrome_tint"] = values.chromeTint
        settings["accent_color"] = AccentTint.valid(values.accentTint)
        settings["app_language"] = AppLanguage.valid(values.language)
        settings["two_finger_double_tap"] = values.twoFingerTap
        settings["three_finger_double_tap"] = values.threeFingerTap
        settings["transcription_model"] = values.transcriptionModel
        settings["transcription_effort"] = values.transcriptionEffort
        settings["review_model"] = values.reviewModel
        settings["review_effort"] = values.reviewEffort
        settings["template_model"] = values.templateModel
        settings["template_effort"] = values.templateEffort
        settings["sticker_model"] = values.stickerModel
        settings["sticker_effort"] = values.stickerEffort
        settings["sticker_size"] = ReaderStickerGeometry.clampShare(values.stickerSize)
        settings["sorting_model"] = values.sortingModel
        settings["sorting_effort"] = values.sortingEffort
        settings["auto_sort"] = values.autoSort
        settings["drive_original_copies"] = values.driveOriginalCopies
        settings["clipboard_auto"] = values.clipboardAuto
        settings["chat_requests"] = values.chatRequests.rawValue
        settings["chat_sends_history"] = values.chatRequests.sendsHistory
        settings["animated_stickers"] = values.animatedStickers
        settings["correction_answer"] = values.correctionAnswer.rawValue
        settings["pen_bar_placement"] = values.penBarPlacement.rawValue
        settings["ai_routes"] = values.aiRoutes.rawValue
        if let bar = values.readerBar { settings["reader_bar"] = bar.object }
        if let list = values.stickerFavorites { settings["sticker_favorites"] = StickerPicks.favorites(list) }
        if let list = values.stickerCollapsed { settings["sticker_collapsed"] = StickerPicks.collapsed(list) }
        settings["review_prompts"] = values.reviewPrompts.map { ["id": $0.id, "text": $0.text] }
        result["settings"] = settings

        if let tool = values.tool, let object = (try? JSONSerialization.jsonObject(with: tool)) as? [String: Any] {
            result["tool"] = object
        } else if values.tool == nil {
            result["tool"] = nil
        }

        if let bar = values.toolBar, let object = (try? JSONSerialization.jsonObject(with: bar)) as? [String: Any] {
            result["tool_bar"] = object
        }

        result["files"] = values.documents.map { document -> [String: Any] in
            var entry: [String: Any] = ["drive_file_id": document.driveFileID, "name": document.name, "page": document.page + 1]
            if let notes = document.notesFileID { entry["notes_file_id"] = notes }
            if let zoom = document.zoom { entry["zoom"] = (zoom * 1000).rounded() / 1000 }
            if let opened = document.lastOpened { entry["last_opened"] = isoString(opened) }
            if !document.reviewPrompts.isEmpty { entry["review_prompts"] = document.reviewPrompts }
            if let prompt = document.reviewPrompt { entry["review_prompt"] = prompt }
            if let folder = document.folder { entry["folder"] = folder }
            if let copy = document.originalCopyID { entry["original_copy_id"] = copy }
            if let changed = document.folderChanged { entry["folder_changed"] = isoString(changed) }
            if let revived = document.revived { entry["revived"] = isoString(revived) }
            return entry
        }
        if let folders = values.folders { result["folders"] = folders }
        if let removed = values.foldersRemoved {
            result["folders_removed"] = removed.map { ["path": $0.path, "at": isoString($0.date)] as [String: Any] }
        }
        if let removed = values.documentsRemoved { result["files_removed"] = DocumentTombstones.json(removed) }
        if let templates = values.templates { result["templates"] = templates.map(\.configEntry) }
        if let packs = values.stickerPacks { result["sticker_packs"] = StickerCloud.json(packs) }
        if let deleted = values.stickerPacksDeleted { result["sticker_packs_deleted"] = StickerCloud.json(deleted) }
        result["open_tabs"] = values.openTabs

        var drive = result["drive"] as? [String: Any] ?? [:]
        drive["current_png_id"] = values.currentPictureID
        drive["current_txt_id"] = values.currentInfoID
        result["drive"] = drive
        return result
    }

    /// The bytes of the file.
    static func encode(_ raw: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(raw) else { return nil }
        return try? JSONSerialization.data(withJSONObject: raw, options: [.prettyPrinted, .sortedKeys])
    }

    /// The fingerprint of `raw` as this version writes it from the values in it: keys the file lacks are there
    /// with their defaults, so that an older version's file is unchanged until a value really changes.
    static func baseline(_ raw: [String: Any]) -> Data {
        fingerprint(compose(raw: raw, values: values(from: raw), updatedAt: Date(timeIntervalSince1970: 0), appVersion: ""))
    }

    /// The same for a file from before the own folders, which this version has worked out for itself from where the
    /// originals lie: `folders` and each document's folder (by Drive file ID) count as already in the file, so that
    /// the first start after the update is no change of its own. A file that has the folders keeps its own.
    /// The documents deleted by this library (`removed`, worked out by `removedDocuments`) count as in the file too when it
    /// has none: the first start after the update that brought them is no change of its own either.
    static func baseline(_ raw: [String: Any], folders: [[String]], documentFolders: [String: [String]],
                         removed: [DocumentTombstone] = []) -> Data {
        var values = values(from: raw)
        if values.folders == nil {
            values.folders = folders
            for index in values.documents.indices where values.documents[index].folder == nil {
                values.documents[index].folder = documentFolders[values.documents[index].driveFileID]
            }
        }
        if values.documentsRemoved == nil, !removed.isEmpty { values.documentsRemoved = removed }
        return fingerprint(compose(raw: raw, values: values, updatedAt: Date(timeIntervalSince1970: 0), appVersion: ""))
    }

    /// The documents deleted by the user as the configuration files `files` (raw) and this library (`local`: its trash
    /// and what it deleted for good) tell them, without those brought back by hand since: by `revived` (this library's
    /// documents) or by an entry of any of the files. A file that never knew a document keeps the others' word for it.
    static func removedDocuments(in files: [[String: Any]], local: [DocumentTombstone], revived: [String: Date], now: Date) -> [DocumentTombstone] {
        removedDocuments(in: files.map { values(from: migrate($0)) }, local: local, revived: revived, now: now)
    }

    static func removedDocuments(in all: [ConfigValues], local: [DocumentTombstone], revived: [String: Date], now: Date) -> [DocumentTombstone] {
        let named = DocumentTombstones.revived(all.flatMap(\.documents))
        return DocumentTombstones.merged(all.map { $0.documentsRemoved ?? [] } + [local],
                                         revived: named.merging(revived) { max($0, $1) }, now: now)
    }

    /// The content that counts as a change: everything but the time stamp, the version and the library that wrote it
    /// (those go along with the next real change; ConfigStore.stamp).
    static func fingerprint(_ raw: [String: Any]) -> Data {
        var raw = raw
        raw["updated_at"] = nil
        raw["app_version"] = nil
        raw["written_by"] = nil
        raw["libraries"] = nil
        return (try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys])) ?? Data()
    }
}

/// Tells a JSON boolean from a number, on Apple platforms and on Linux alike.
enum CFGetTypeIDCompat {
    static func isBool(_ number: NSNumber) -> Bool {
        let type = String(cString: number.objCType)
        return type == "c" || type == "B"
    }
}

/// "Akzentfarbe" (Einstellungen › Darstellung): "#RRGGBB" in upper case, or empty for the system's blue. Synced as
/// settings.accent_color.
enum AccentTint {
    static let key = "accentTint"

    /// The value as kept: a valid colour, else empty.
    static func valid(_ value: Any?) -> String {
        guard let text = value as? String, text.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil else { return "" }
        return text.uppercased()
    }
}

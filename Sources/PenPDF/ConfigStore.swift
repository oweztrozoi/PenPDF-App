#if canImport(Combine)
import Combine
#endif
import Foundation

/// Keeps the settings and the state of the app in one file, `penpdf-config.json`, locally and in the
/// app's Drive folder, so that they survive a new installation.
///
/// The settings themselves live where they always did (UserDefaults, the library). This class mirrors
/// them into the file whenever they change and writes them back when the file in Drive is the newer
/// one. No passwords, tokens or keys go into the file.
@MainActor
final class ConfigStore {
    enum Key {
        static let screenshotTarget = "screenshotTarget"
        static let screenshotHistory = "screenshotHistory"
        static let copyLinkOnSync = "copyLinkOnSync"
        static let screenshotCrop = "screenshotCrop"
        static let chromeTint = "chromeTint"
        static let twoFingerTap = "twoFingerDoubleTap"
        static let threeFingerTap = "threeFingerDoubleTap"
        static let transcription = "transcription"
        static let transcriptionModel = "transcriptionModel"
        static let transcriptionEffort = "transcriptionEffort"
        static let reviewModel = "reviewModel"
        static let reviewEffort = "reviewEffort"
        /// Model and strength of "Vorlage mit KI erstellen" (TemplateAI.swift).
        static let templateModel = "templateModel"
        static let templateEffort = "templateEffort"
        /// Model and strength of "Sticker mit KI erstellen" (StickerAI.swift).
        static let stickerModel = "stickerModel"
        static let stickerEffort = "stickerEffort"
        static let sortingModel = "sortingModel"
        static let sortingEffort = "sortingEffort"
        /// "Antwort der KI" of the correction mode (CorrectionAnswerMode).
        static let correctionAnswer = CorrectionAnswerMode.key
        /// "Neue PDFs automatisch einsortieren" (LibrarySorting.swift), on unless switched off.
        static let autoSort = "autoSort"
        /// "Eigene Kopie der Originale in Drive anlegen" (DriveTree.swift), on unless switched off.
        static let driveOriginalCopies = "driveOriginalCopies"
        /// "Kopien auch über Mobilfunk": the copies of the originals go up over mobile data too; off unless switched
        /// on. A matter of this iPad (its connection), so not in the configuration file.
        static let copiesOverCellular = "driveCopiesOverCellular"
        static let fingerDraws = "fingerDraws"
        /// "Handballen ignorieren" (ReaderPalm.swift), on unless switched off.
        static let palmRejection = "palmRejection"
        /// "Kritzeln zum Löschen" (ScribbleErase.swift), on unless switched off.
        static let scribbleErase = "scribbleErase"
        /// "Empfindlichkeit" of it (ScribbleErase.Sensitivity), "normal" unless set.
        static let scribbleSensitivity = ScribbleErase.sensitivityKey
        /// "Halten für Formen" (InkShape.swift), on unless switched off.
        static let shapeHold = "shapeHold"
        /// "Weitestes Herauszoomen" and "Frei bewegen" (ReaderNavigation.swift).
        static let maxZoomOut = "maxZoomOut"
        static let freeMove = "freeMove"
        static let toolPickerVisible = "toolPickerVisible"
        static let toolState = "toolState"
        static let toolBar = "toolBarState"
        static let fileID = "configFileID"
        static let backupFileID = "configBackupFileID"
        static let pendingRestore = "configPendingRestore"
        static let pendingTabs = "configPendingTabs"
        static let syncedTemplates = "configTemplateIDs"
        /// Another library wrote the file last and listed documents this one lacked: its ID, how many, when seen.
        static let otherLibrary = "configOtherLibrary"
    }

    private let library: Library
    private let localURL: URL
    private let localBackupURL: URL
    private let defaults = UserDefaults.standard

    private var raw: [String: Any] = [:]
    private var fingerprint = Data()
    private var updatedAt = Date(timeIntervalSince1970: 0)
    /// No local file yet (new installation): until Drive has been asked, local values are only defaults
    /// and must not count as newer than what lies there.
    private var fresh = true
    private(set) var reconciled = false
    private var dirty = false
    private var applying = false
    private var collectTask: Task<Void, Never>?
    private var pushTask: Task<Void, Never>?
#if canImport(Combine)
    private var observers: [AnyCancellable] = []
#endif
    private var restoring = false
    private var reconciling = false
    /// This library's ID (library-id in its root), written into the file as the one that wrote it.
    private lazy var identity = library.store.identity()

    /// The Drive client, when signed in.
    var drive: () -> DriveClient? = { nil }
    /// Brings a document named in the configuration back into the library. False when it is gone for good.
    var restore: ((ConfigDocument) async throws -> Bool)?

    /// Documents the configuration names that are not in the library yet (Drive file IDs).
    private var pendingRestore: [String] {
        get { defaults.stringArray(forKey: Key.pendingRestore) ?? [] }
        set { defaults.set(newValue, forKey: Key.pendingRestore) }
    }

    /// The own templates this iPad last sent in the file or took from it: of these, one a newer file no longer names
    /// was deleted elsewhere and goes here too. Empty until known.
    private var syncedTemplates: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.syncedTemplates) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Key.syncedTemplates) }
    }

    init(library: Library) {
        self.library = library
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PenPDF", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        localURL = base.appendingPathComponent(ConfigLogic.fileName)
        localBackupURL = base.appendingPathComponent(ConfigLogic.backupName)
        defaults.register(defaults: [Key.screenshotTarget: "both", Key.toolPickerVisible: true, Key.screenshotCrop: "screen",
                                     Key.transcription: true, Key.transcriptionModel: "claude-sonnet-5-5",
                                     Key.twoFingerTap: "undo", Key.threeFingerTap: "redo"])
        defaults.register(defaults: [Key.palmRejection: true])
        defaults.register(defaults: [Key.scribbleErase: true, Key.shapeHold: true])
        defaults.register(defaults: [Key.maxZoomOut: ReaderZoomOut.standard, Key.freeMove: false])
        defaults.register(defaults: [Key.autoSort: true, Key.driveOriginalCopies: false])
        // Own copies of the originals were the default up to 0.9.2 and are off from 1.0 on: once, the switch goes
        // off on a device that had them (the copies in Drive stay); switched on again, it stays on.
        if !defaults.bool(forKey: "driveOriginalCopiesOffDefault") {
            defaults.set(false, forKey: Key.driveOriginalCopies)
            defaults.set(true, forKey: "driveOriginalCopiesOffDefault")
        }
        // The cut to the handwriting was the default up to 0.5.0; the visible area took its place.
        if !defaults.bool(forKey: "screenshotCropScreenDefault") {
            if defaults.string(forKey: Key.screenshotCrop) == "handwriting" { defaults.removeObject(forKey: Key.screenshotCrop) }
            defaults.set(true, forKey: "screenshotCropScreenDefault")
        }
        loadLocal()

#if canImport(Combine)
        observers.append(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.scheduleCollect() } })
        observers.append(NotificationCenter.default.publisher(for: TemplateStore.didChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.scheduleCollect() } })
        observers.append(library.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.scheduleCollect() } })
#endif
        scheduleCollect()
    }

    // MARK: Local file

    private func loadLocal() {
        guard let data = try? Data(contentsOf: localURL) else { return }
        guard let parsed = ConfigLogic.parse(data) else {
            // Unreadable: kept aside, the app starts with what it has.
            try? data.write(to: localBackupURL, options: .atomic)
            return
        }
        raw = ConfigLogic.migrate(parsed)
        updatedAt = ConfigLogic.updatedAt(raw) ?? updatedAt
        // Written by an older version, the file lacks the keys this one added; with their defaults they are no
        // change, or the first start after an update would count as newer than any file in Drive. The own folders,
        // worked out here from where the originals lie, count as in the file too.
        var documentFolders: [String: [String]] = [:]
        for doc in library.docs { if let folder = doc.folder { documentFolders[doc.driveFileID] = folder } }
        fingerprint = ConfigLogic.baseline(raw, folders: library.folders, documentFolders: documentFolders, removed: removedDocuments())
        fresh = false
    }

    private func saveLocal() {
        guard let data = ConfigLogic.encode(raw) else { return }
        try? data.write(to: localURL, options: .atomic)
    }

    // MARK: Mirror

    /// The values as the app holds them now.
    private func current() -> ConfigValues {
        var values = ConfigValues()
        values.timer = TimerSettings.load(from: defaults)
        let target = defaults.string(forKey: Key.screenshotTarget) ?? "both"
        values.screenshotTarget = ConfigLogic.screenshotTargets.contains(target) ? target : "both"
        values.screenshotHistory = defaults.bool(forKey: Key.screenshotHistory)
        values.copyLinkOnSync = defaults.bool(forKey: Key.copyLinkOnSync)
        values.fingerDraws = defaults.bool(forKey: Key.fingerDraws)
        values.palmRejection = defaults.object(forKey: Key.palmRejection) as? Bool ?? true
        values.scribbleErase = defaults.object(forKey: Key.scribbleErase) as? Bool ?? true
        values.scribbleSensitivity = ScribbleErase.Sensitivity.from(defaults.object(forKey: Key.scribbleSensitivity)).rawValue
        values.shapeHold = defaults.object(forKey: Key.shapeHold) as? Bool ?? true
        values.maxZoomOut = ReaderZoomOut.pages(from: defaults.object(forKey: Key.maxZoomOut))
        values.freeMove = defaults.bool(forKey: Key.freeMove)
        values.paperTint = PaperTint.strength(from: defaults.object(forKey: PaperTint.key))
        values.darkPaper = ReaderInvert.setting(from: defaults.object(forKey: ReaderInvert.key))
        values.readerView = ReaderViewMode.mode(from: defaults.object(forKey: ReaderViewMode.key)).rawValue
        values.background = ReaderBackground.Settings.load(from: defaults)
        values.showToolPicker = defaults.object(forKey: Key.toolPickerVisible) as? Bool ?? true
        let crop = defaults.string(forKey: Key.screenshotCrop) ?? "screen"
        values.screenshotCrop = ConfigLogic.screenshotCrops.contains(crop) ? crop : "screen"
        values.transcription = defaults.object(forKey: Key.transcription) as? Bool ?? true
        let transcription = ClaudeUse.transcription.current, review = ClaudeUse.review.current
        values.transcriptionModel = transcription.model
        values.transcriptionEffort = transcription.effort ?? ""
        values.reviewModel = review.model
        values.reviewEffort = review.effort ?? ""
        let template = ClaudeUse.template.current
        values.templateModel = template.model
        values.templateEffort = template.effort ?? ""
        // The own templates; none while there are none and the file names none (no change for an older file).
        let templates = ownTemplates()
        values.templates = templates.isEmpty && raw["templates"] == nil ? nil : templates
        let sticker = ClaudeUse.sticker.current
        values.stickerModel = sticker.model
        values.stickerEffort = sticker.effort ?? ""
        values.stickerSize = ReaderStickerGeometry.clampShare(defaults.object(forKey: ReaderStickerGeometry.sizeKey))
        let sorting = ClaudeUse.sorting.current
        values.sortingModel = sorting.model
        values.sortingEffort = sorting.effort ?? ""
        values.autoSort = defaults.object(forKey: Key.autoSort) as? Bool ?? true
        values.driveOriginalCopies = defaults.object(forKey: Key.driveOriginalCopies) as? Bool ?? false
        values.clipboardAuto = defaults.object(forKey: ClipboardAnswer.autoKey) as? Bool ?? true
        values.chatRequests = ChatRequestStyle.current(defaults)
        values.animatedStickers = defaults.object(forKey: StickerAnimation.enabledKey) as? Bool ?? true
        values.correctionAnswer = defaults.string(forKey: Key.correctionAnswer).flatMap(CorrectionAnswerMode.init(rawValue:)) ?? .both
        values.penBarPlacement = PenBarPlacement.stored(defaults.object(forKey: PenBarPlacement.key))
        values.aiRoutes = AIRoutes.stored(defaults.object(forKey: AIRoutes.key))
        // Only once it was changed here (an empty value is the standard nobody chose).
        if let bar = defaults.data(forKey: ReaderBarArrangement.key), !bar.isEmpty { values.readerBar = ReaderBarArrangement.load(bar) }
        // Lists are only written once they hold something (or the file already has them): an empty list a file
        // of an older version lacks is no change, or the first start after an update would beat a newer file.
        let fileSettings = raw["settings"] as? [String: Any] ?? [:]
        let favorites = StickerPicks.favorites(defaults.array(forKey: StickerPicks.favoritesKey))
        values.stickerFavorites = favorites.isEmpty && fileSettings["sticker_favorites"] == nil ? nil : favorites
        let collapsed = StickerPicks.collapsed(defaults.array(forKey: StickerPicks.collapsedKey))
        values.stickerCollapsed = collapsed.isEmpty && fileSettings["sticker_collapsed"] == nil ? nil : collapsed
        let stickerCloud = StickerCloud.load(defaults)
        values.stickerPacks = stickerCloud.list.isEmpty && raw["sticker_packs"] == nil ? nil : stickerCloud.list
        values.stickerPacksDeleted = stickerCloud.deleted.isEmpty && raw["sticker_packs_deleted"] == nil ? nil : stickerCloud.deleted
        values.chromeTint = defaults.string(forKey: Key.chromeTint) ?? ""
        values.accentTint = AccentTint.valid(defaults.string(forKey: AccentTint.key))
        values.language = AppLanguage.valid(defaults.string(forKey: AppLanguage.key))
        values.twoFingerTap = defaults.string(forKey: Key.twoFingerTap) ?? "undo"
        values.threeFingerTap = defaults.string(forKey: Key.threeFingerTap) ?? "redo"
        values.reviewPrompts = ReviewPresets.all.map { ConfigPrompt(id: $0.id, text: $0.text) }
        values.tool = defaults.data(forKey: Key.toolState)
        values.toolBar = defaults.data(forKey: Key.toolBar)
        values.currentPictureID = defaults.string(forKey: ScreenshotUploader.pictureIDKey)
        values.currentInfoID = defaults.string(forKey: ScreenshotUploader.infoIDKey)

        // A pasted or imported PDF is listed as soon as it has a place in Drive (not before its first upload); a
        // document in the trash is not listed (a new installation does not fetch it again; library.docs holds none).
        let docs = library.docs.filter { !$0.driveFileID.hasPrefix("local-") }
        values.documents = docs.sorted { $0.lastOpened > $1.lastOpened }.map { doc in
            ConfigDocument(driveFileID: doc.driveFileID, name: doc.name, notesFileID: doc.annotatedFileID,
                           page: doc.lastPage, zoom: doc.zoom, lastOpened: doc.lastOpened,
                           reviewPrompts: doc.reviewPresets ?? [], reviewPrompt: doc.reviewPrompt, folder: doc.folder,
                           originalCopyID: doc.originalCopyID, folderChanged: doc.folderChanged, revived: doc.revivedAt)
        }
        values.folders = library.folders
        // The folders removed lately; none while there are none and the file names none (no change for an older file).
        values.foldersRemoved = library.removedFolders.isEmpty && raw["folders_removed"] == nil ? nil : library.removedFolders
        // The documents deleted by the user, here and in the other libraries whose word the file carries: kept in the
        // file whatever this library ever knew of them, so that no library that writes it drops them (DocumentTombstone).
        // None while there are none and the file names none (no change for an older file).
        let file = ConfigLogic.values(from: raw)
        let removed = ConfigLogic.removedDocuments(in: [file], local: library.removedDocuments, revived: library.revivedDocuments, now: Date())
        values.documentsRemoved = removed.isEmpty && raw["files_removed"] == nil ? nil : removed
        let gone = Set(removed.map(\.driveFileID))
        // Documents still to be brought back keep their entry, unless deleted meanwhile.
        let waiting = Set(pendingRestore)
        let known = Set(values.documents.map(\.driveFileID))
        values.documents += file.documents.filter { waiting.contains($0.driveFileID) && !known.contains($0.driveFileID) && !gone.contains($0.driveFileID) }
        values.openTabs = library.tabs.compactMap { id in docs.first { $0.id == id }?.driveFileID }
        // While documents are still being brought back, the tabs are the ones the file named.
        if !waiting.isEmpty, let tabs = defaults.stringArray(forKey: Key.pendingTabs) {
            let present = Set(values.documents.map(\.driveFileID))
            let wanted = tabs.filter(present.contains)
            values.openTabs = wanted + values.openTabs.filter { !wanted.contains($0) }
        }
        return values
    }

    /// The own templates for the file, read anew only after the store changed (not every time the library does,
    /// which is with every stroke while writing).
    private var templateCache: (generation: Int, list: [ConfigTemplate])?

    private func ownTemplates() -> [ConfigTemplate] {
        let generation = TemplateStore.shared.generation
        if let cache = templateCache, cache.generation == generation { return cache.list }
        let list = TemplateStore.shared.synced()
        templateCache = (generation, list)
        return list
    }

    private func scheduleCollect() {
        guard collectTask == nil else { return }
        collectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            self?.collectTask = nil
            self?.collect()
        }
    }

    /// Takes over what changed in the app: saved locally at once, to Drive two seconds after the last change.
    func collect() {
        guard !applying else { return }
        let print = ConfigLogic.fingerprint(composed())
        guard print != fingerprint else { return }
        fingerprint = print
        if !fresh || reconciled { updatedAt = Date() }
        raw = composed()
        saveLocal()
        dirty = true
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.push()
        }
    }

    /// The file as the app holds it now, with this library as the one that wrote it.
    private func composed() -> [String: Any] {
        var result = ConfigLogic.compose(raw: raw, values: current(), updatedAt: updatedAt, appVersion: Config.appVersion)
        stamp(&result)
        return result
    }

    /// "written_by" and this library's entry in "libraries" (ID → last seen, documents, begun): which installation
    /// wrote the file, for the settings (another data container shows here). Not a change of its own (ConfigLogic.
    /// fingerprint): it goes along with the next real one, so it costs no upload; ten entries at most.
    private func stamp(_ raw: inout [String: Any]) {
        raw["written_by"] = identity.id
        var libraries = raw["libraries"] as? [String: Any] ?? [:]
        let today = String(ConfigLogic.isoString(Date()).prefix(10))
        let old = libraries[identity.id] as? [String: Any]
        let count = library.docs.count
        let seen = old?["seen"] as? String
        let recent = seen.map { Self.days(from: $0, to: today) < 7 } ?? false
        if !(recent && (old?["documents"] as? Int) == count) {
            libraries[identity.id] = ["seen": today, "documents": count, "created": ConfigLogic.isoString(identity.created)]
        }
        if libraries.count > 10 {
            let order = libraries.sorted { (($0.value as? [String: Any])?["seen"] as? String ?? "") > (($1.value as? [String: Any])?["seen"] as? String ?? "") }
            libraries = Dictionary(uniqueKeysWithValues: order.prefix(10).map { ($0.key, $0.value) })
        }
        raw["libraries"] = libraries
    }

    private static func days(from a: String, to b: String) -> Int {
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd"
        format.locale = Locale(identifier: "en_US_POSIX")
        guard let start = format.date(from: a), let end = format.date(from: b) else { return .max }
        return Int(end.timeIntervalSince(start) / 86_400)
    }

    /// This library: its ID, when it began, how many documents it holds; and another library that wrote the file
    /// last with documents this one lacked (shown for a week), for Einstellungen › Ablage › Speicher.
    var libraryIdentity: LibraryIdentity { identity }

    var otherLibrary: (id: String, missing: Int, date: Date)? {
        guard let entry = defaults.dictionary(forKey: Key.otherLibrary), let id = entry["id"] as? String,
              let missing = entry["missing"] as? Int, let date = entry["date"] as? Date,
              Date().timeIntervalSince(date) < 7 * 86_400 else { return nil }
        return (id, missing, date)
    }

    /// The documents the file names (those still to be brought back too).
    var listedDocuments: [ConfigDocument] { ConfigLogic.values(from: raw).documents }

    /// The documents the user deleted in some library (in its trash, or deleted for good there), as the file (`raw`,
    /// and `others`) and this library know them: none of them is brought back into this library, neither from a list
    /// nor from Drive (DriveRecovery). A document this library has stays, whatever they say.
    private func removedDocuments(also others: [[String: Any]] = []) -> [DocumentTombstone] {
        ConfigLogic.removedDocuments(in: [raw] + others, local: library.removedDocuments, revived: library.revivedDocuments, now: Date())
    }

    /// Their Drive file IDs (for the look into Drive, DriveRecovery).
    var removedDocumentIDs: Set<String> { Set(removedDocuments().map(\.driveFileID)) }

    /// Documents named in the file are being brought back just now.
    var isRestoring: Bool { restoring }

    /// `raw` naming `removed` (worked out from it, the other files and this library) as the documents deleted by the
    /// user: a file written by a library that never heard of a deletion does not undo it.
    private static func withRemoved(_ removed: [DocumentTombstone], in raw: [String: Any]) -> [String: Any] {
        var raw = raw
        if !removed.isEmpty || raw["files_removed"] != nil { raw["files_removed"] = DocumentTombstones.json(removed) }
        return raw
    }

    /// `raw` with `documents` added to its list (those it does not name yet), nothing else changed.
    private static func adding(_ documents: [ConfigDocument], to raw: [String: Any]) -> [String: Any] {
        var values = ConfigLogic.values(from: raw)
        let named = Set(values.documents.map(\.driveFileID))
        var extra: [ConfigDocument] = []
        for document in documents where !named.contains(document.driveFileID) && !extra.contains(where: { $0.driveFileID == document.driveFileID }) {
            extra.append(document)
        }
        guard !extra.isEmpty else { return raw }
        values.documents += extra
        var result = ConfigLogic.compose(raw: raw, values: values, updatedAt: ConfigLogic.updatedAt(raw) ?? Date(timeIntervalSince1970: 0),
                                         appVersion: raw["app_version"] as? String ?? Config.appVersion)
        for key in ["written_by", "libraries"] { result[key] = raw[key] }
        return result
    }

    /// The documents of the file `remote` this library lacks: not here by any of their files, not in the trash here,
    /// not deleted here, nor deleted by the user in another library (by this file's word or an earlier one's).
    private func missing(in remote: [String: Any]) -> [ConfigDocument] {
        let gone = Set(removedDocuments(also: [remote]).map(\.driveFileID))
        return ConfigLogic.values(from: ConfigLogic.migrate(remote)).documents.filter {
            library.doc(anyFileID: $0.driveFileID) == nil && !library.isGone(driveFileID: $0.driveFileID) && !gone.contains($0.driveFileID)
        }
    }

    /// Notes which library wrote `remote` last: another one, with documents this one lacked, is told in the settings.
    private func noteWriter(of remote: [String: Any], missing: Int) {
        guard let writer = remote["written_by"] as? String, writer != identity.id, missing > 0 else { return }
        defaults.set(["id": writer, "missing": missing, "date": Date()], forKey: Key.otherLibrary)
    }

    /// Writes values from the file into the app. Only what the file has a key for: a file of an older version (an
    /// iPad still on 0.6) leaves the settings it does not know as they are here.
    private func apply(_ remote: [String: Any], date: Date) {
        applying = true
        defer { applying = false }
        let mine = current()
        // Documents still to be brought back that the file does not name (found in Drive, named by an earlier file)
        // stay waiting.
        let waiting = Set(pendingRestore)
        let before = ConfigLogic.values(from: raw)
        // The deletions this library knew of stay, also when the file's library never heard of them.
        let removed = ConfigLogic.removedDocuments(in: [before, ConfigLogic.values(from: ConfigLogic.migrate(remote))], local: library.removedDocuments,
                                                   revived: library.revivedDocuments, now: Date())
        let gone = Set(removed.map(\.driveFileID))
        let carried = before.documents.filter { waiting.contains($0.driveFileID) && !gone.contains($0.driveFileID) }
        raw = Self.withRemoved(removed, in: Self.adding(carried, to: ConfigLogic.migrate(remote)))
        let values = ConfigLogic.values(from: raw, over: mine)
        values.timer.save(to: defaults)
        defaults.set(values.screenshotTarget, forKey: Key.screenshotTarget)
        defaults.set(values.screenshotHistory, forKey: Key.screenshotHistory)
        defaults.set(values.copyLinkOnSync, forKey: Key.copyLinkOnSync)
        defaults.set(values.fingerDraws, forKey: Key.fingerDraws)
        defaults.set(values.palmRejection, forKey: Key.palmRejection)
        defaults.set(values.scribbleErase, forKey: Key.scribbleErase)
        defaults.set(ScribbleErase.Sensitivity.from(values.scribbleSensitivity).rawValue, forKey: Key.scribbleSensitivity)
        defaults.set(values.shapeHold, forKey: Key.shapeHold)
        defaults.set(values.maxZoomOut, forKey: Key.maxZoomOut)
        defaults.set(values.freeMove, forKey: Key.freeMove)
        defaults.set(values.paperTint, forKey: PaperTint.key)
        defaults.set(values.darkPaper, forKey: ReaderInvert.key)
        defaults.set(ReaderViewMode.mode(from: values.readerView).rawValue, forKey: ReaderViewMode.key)
        defaults.set(values.background.kind.rawValue, forKey: ReaderBackground.Key.kind)
        defaults.set(values.background.color, forKey: ReaderBackground.Key.color)
        defaults.set(values.background.dim, forKey: ReaderBackground.Key.dim)
        defaults.set(values.showToolPicker, forKey: Key.toolPickerVisible)
        defaults.set(values.screenshotCrop, forKey: Key.screenshotCrop)
        defaults.set(values.chromeTint, forKey: Key.chromeTint)
        defaults.set(values.accentTint, forKey: AccentTint.key)
        AppLanguage.choose(values.language, in: defaults)
        defaults.set(values.twoFingerTap, forKey: Key.twoFingerTap)
        defaults.set(values.threeFingerTap, forKey: Key.threeFingerTap)
        defaults.set(values.transcription, forKey: Key.transcription)
        defaults.set(values.transcriptionModel, forKey: Key.transcriptionModel)
        defaults.set(values.transcriptionEffort, forKey: Key.transcriptionEffort)
        defaults.set(values.reviewModel, forKey: Key.reviewModel)
        defaults.set(values.reviewEffort, forKey: Key.reviewEffort)
        defaults.set(values.templateModel, forKey: Key.templateModel)
        defaults.set(values.templateEffort, forKey: Key.templateEffort)
        // A file that names no templates leaves this iPad's as they are. Of those it does not name, only the ones this
        // iPad sent or took before go (they were deleted elsewhere); one never sent (just made, too large, past the
        // first 50) stays.
        if let templates = values.templates {
            TemplateStore.shared.adopt(templates, removable: syncedTemplates)
            syncedTemplates = Set(templates.map(\.id))
        }
        defaults.set(values.stickerModel, forKey: Key.stickerModel)
        defaults.set(values.stickerEffort, forKey: Key.stickerEffort)
        defaults.set(values.stickerSize, forKey: ReaderStickerGeometry.sizeKey)
        defaults.set(values.sortingModel, forKey: Key.sortingModel)
        defaults.set(values.sortingEffort, forKey: Key.sortingEffort)
        defaults.set(values.autoSort, forKey: Key.autoSort)
        defaults.set(values.driveOriginalCopies, forKey: Key.driveOriginalCopies)
        defaults.set(values.clipboardAuto, forKey: ClipboardAnswer.autoKey)
        defaults.set(values.chatRequests.rawValue, forKey: ChatRequestStyle.key)
        defaults.set(values.animatedStickers, forKey: StickerAnimation.enabledKey)
        defaults.set(values.correctionAnswer.rawValue, forKey: Key.correctionAnswer)
        defaults.set(values.penBarPlacement.rawValue, forKey: PenBarPlacement.key)
        defaults.set(values.aiRoutes.rawValue, forKey: AIRoutes.key)
        if let bar = values.readerBar { defaults.set(bar.data, forKey: ReaderBarArrangement.key) }
        if let list = values.stickerFavorites { defaults.set(list, forKey: StickerPicks.favoritesKey) }
        if let list = values.stickerCollapsed { defaults.set(list, forKey: StickerPicks.collapsedKey) }
        if values.stickerPacks != nil || values.stickerPacksDeleted != nil {
            StickerCloud.adopt(list: values.stickerPacks ?? [], deleted: values.stickerPacksDeleted ?? [:], defaults: defaults)
        }
        ReviewPresets.save(values.reviewPrompts.map { ReviewPreset(id: $0.id, text: $0.text) })
        if let tool = values.tool { defaults.set(tool, forKey: Key.toolState) }
        if let bar = values.toolBar { defaults.set(bar, forKey: Key.toolBar) }
        if let id = values.currentPictureID { defaults.set(id, forKey: ScreenshotUploader.pictureIDKey) }
        if let id = values.currentInfoID { defaults.set(id, forKey: ScreenshotUploader.infoIDKey) }

        // The own folders: the file's list, the folders removed on the other devices, and the folder of each document
        // it names, unless the document was moved here after the file's device moved it (LibraryFolders.swift).
        var documentFolders: [UUID: [String]] = [:]
        var stamps: [UUID: Date] = [:]
        for document in values.documents {
            guard let folder = document.folder, let doc = library.doc(driveFileID: document.driveFileID),
                  Library.takesFolder(document, over: doc, fileDate: date) else { continue }
            documentFolders[doc.id] = folder
            stamps[doc.id] = document.folderChanged ?? date
        }
        library.adoptFolders(values.folders, documents: documentFolders, stamps: stamps, removed: values.foldersRemoved ?? [])

        // A document another device still lists is not fetched again when it lies in the trash here or was deleted
        // here, nor when the user deleted it in another library; one this iPad has that the file does not list, or
        // that another library deleted, stays as it is.
        var missing: [String] = []
        for document in values.documents {
            if let doc = library.doc(driveFileID: document.driveFileID) {
                var state = document
                state.folder = nil
                library.applyState(state, to: doc.id)
            } else if !library.isGone(driveFileID: document.driveFileID) && !gone.contains(document.driveFileID) {
                missing.append(document.driveFileID)
            }
        }
        for document in carried where !missing.contains(document.driveFileID) && library.doc(anyFileID: document.driveFileID) == nil {
            missing.append(document.driveFileID)
        }
        pendingRestore = missing
        defaults.set(missing.isEmpty ? nil : values.openTabs, forKey: Key.pendingTabs)
        library.setTabs(values.openTabs.compactMap { library.doc(driveFileID: $0)?.id })

        updatedAt = date
        raw = composed()
        fingerprint = ConfigLogic.fingerprint(raw)
        saveLocal()
    }

    // MARK: Drive

    /// At the start (and after signing in): fetches the file from Drive; the newer of the two wins.
    func reconcile() async {
        guard !reconciled, !reconciling, let drive = drive() else { return }
        reconciling = true
        defer { reconciling = false }
        collect()
        do {
            let folder = try await drive.ensureFolder(named: Config.appFolderName)
            if let file = try await drive.findFile(named: ConfigLogic.fileName, inFolder: folder.id) {
                defaults.set(file.id, forKey: Key.fileID)
                let data = try await drive.data(fileID: file.id)
                if let remote = ConfigLogic.parse(data), let date = ConfigLogic.updatedAt(remote) {
                    // The documents are a union, whichever file is newer: what the other file lists and this library
                    // lacks is brought back (unless in the trash or deleted here, or deleted by the user in another
                    // library: DocumentTombstone), and what only this library has stays and goes into the file. Only
                    // the trash and deleting for good remove a document, and only from the library they happen in.
                    let lacking = missing(in: remote)
                    noteWriter(of: remote, missing: lacking.count)
                    if date > updatedAt {
                        let named = Set(ConfigLogic.values(from: ConfigLogic.migrate(remote)).documents.map(\.driveFileID))
                        apply(remote, date: date)
                        if library.docs.contains(where: { !$0.driveFileID.hasPrefix("local-") && !named.contains($0.driveFileID) }) {
                            updatedAt = Date()
                            dirty = true
                        }
                    } else {
                        if date < updatedAt { dirty = true }
                        raw = Self.withRemoved(removedDocuments(also: [remote]), in: Self.adding(lacking, to: raw))
                        if let theirs = remote["libraries"] as? [String: Any] {
                            var libraries = raw["libraries"] as? [String: Any] ?? [:]
                            for (id, entry) in theirs where libraries[id] == nil { libraries[id] = entry }
                            raw["libraries"] = libraries
                        }
                        var waiting = pendingRestore
                        for document in lacking where !waiting.contains(document.driveFileID) { waiting.append(document.driveFileID) }
                        pendingRestore = waiting
                        if !lacking.isEmpty { dirty = true }
                    }
                    // Deletions the file in Drive lacks (written by a library that never heard of them, or by an older
                    // version), or one it still names that was undone: up now, not only with the next change.
                    let theirs = Set((DocumentTombstones.list(from: remote["files_removed"]) ?? []).map(\.driveFileID))
                    if Set(removedDocuments().map(\.driveFileID)) != theirs {
                        updatedAt = max(updatedAt, Date())
                        dirty = true
                    }
                } else {
                    // Not readable: a copy is kept in Drive, then the file is written anew.
                    let backup = try await drive.putFile(name: ConfigLogic.backupName, mimeType: "application/json", data: data,
                                                         folderID: folder.id, knownID: defaults.string(forKey: Key.backupFileID))
                    defaults.set(backup.id, forKey: Key.backupFileID)
                    updatedAt = Date()
                    dirty = true
                }
            } else {
                if fresh { updatedAt = Date() }
                dirty = true
            }
        } catch {
            return
        }
        reconciled = true
        fresh = false
        if dirty {
            raw = composed()
            fingerprint = ConfigLogic.fingerprint(raw)
            saveLocal()
        }
        await push()
        await restoreDocuments()
    }

    /// Asks Drive again at the next sync (after signing in with another account, say).
    func forget() { reconciled = false }

    /// Uploads the file if it changed since the last upload. Always the same file in Drive.
    func push() async {
        guard reconciled, dirty, let drive = drive(), let data = ConfigLogic.encode(raw) else { return }
        dirty = false
        let sent = Set(ConfigTemplate.list(from: raw["templates"])?.map(\.id) ?? [])
        do {
            let folder = try await drive.ensureFolder(named: Config.appFolderName)
            let file = try await drive.putFile(name: ConfigLogic.fileName, mimeType: "application/json", data: data,
                                               folderID: folder.id, knownID: defaults.string(forKey: Key.fileID))
            defaults.set(file.id, forKey: Key.fileID)
            syncedTemplates = sent
        } catch {
            dirty = true
        }
    }

    /// A document's original has just gone up (its first Drive ID): into the file and to Drive now, not two seconds
    /// later, so that the file names it as soon as its original is in Drive.
    func originalUploaded() async {
        collect()
        await push()
    }

    /// Documents found in the app's Drive folder (DriveRecovery) that the library lacks: named in the file and brought
    /// back like those another iPad names, one after the other, resumable. Returns how many came back now.
    @discardableResult
    func enqueueRestore(_ documents: [ConfigDocument]) async -> Int {
        let gone = removedDocumentIDs
        let wanted = documents.filter {
            library.doc(anyFileID: $0.driveFileID) == nil && !library.isGone(driveFileID: $0.driveFileID) && !gone.contains($0.driveFileID)
        }
        guard !wanted.isEmpty else { return 0 }
        raw = Self.adding(wanted, to: raw)
        var waiting = pendingRestore
        for document in wanted where !waiting.contains(document.driveFileID) { waiting.append(document.driveFileID) }
        pendingRestore = waiting
        saveLocal()
        return await restoreDocuments()
    }

    /// Downloads the documents the configuration names that are missing here, one after the other. Returns how many
    /// came back.
    @discardableResult
    func restoreDocuments() async -> Int {
        guard !restoring, let restore else { return 0 }
        restoring = true
        defer { restoring = false }
        var restored = 0
        let documents = ConfigLogic.values(from: raw).documents
        // Deleted by the user in some library meanwhile: not fetched, the wait dropped.
        let gone = removedDocumentIDs
        for id in pendingRestore {
            guard library.doc(driveFileID: id) == nil, !library.isGone(driveFileID: id), !gone.contains(id),
                  let document = documents.first(where: { $0.driveFileID == id }) else {
                pendingRestore.removeAll { $0 == id }
                continue
            }
            do {
                if try await restore(document) { restored += 1 }
                pendingRestore.removeAll { $0 == id }
            } catch {
                // Offline or signed out: tried again with the next sync.
                break
            }
        }
        if let wanted = defaults.stringArray(forKey: Key.pendingTabs) {
            // The tabs as the file named them, then whatever was opened in the meantime.
            let tabs = wanted.compactMap { library.doc(driveFileID: $0)?.id }
            library.setTabs(tabs + library.tabs.filter { !tabs.contains($0) })
            if pendingRestore.isEmpty { defaults.removeObject(forKey: Key.pendingTabs) }
        }
        scheduleCollect()
        return restored
    }
}

import Foundation
import PDFKit
import SwiftUI
import UIKit

/// Everything the views share: the library, the Google account and the upload of annotated copies.
@MainActor
final class AppModel: ObservableObject {
    let library = Library()
    let screenshots = ScreenshotUploader()
    private(set) var config: ConfigStore!

    @Published private(set) var signedIn = false
    @Published private(set) var email: String?
    @Published private(set) var syncing = false
    @Published private(set) var lastSync: Date?
    /// Shown in the library; cleared by the next successful run.
    @Published var syncError: String?
    /// Stickers taken in from another app (StickerViews.swift), shown in the library until closed.
    @Published var stickerNotice: String?
    @Published var clientID: String
    /// A document brought in from outside (another app, the Files app, a drop) that the library should open.
    @Published var openRequest: UUID?

    private var stickerSyncing = false
    private var stickerTask: Task<Void, Never>?
    private var stickerObserver: NSObjectProtocol?
    private(set) var auth: GoogleAuth?
    private(set) var drive: DriveClient?
    /// `drive` on a connection that waits for Wi-Fi (the copies of the originals).
    private var unmetered: DriveClient?
    private let presenter = GoogleSignInPresenter()
    private var timer: Timer?
    /// The library as the Files app shows it (FilesMirror.swift).
    let mirror: FilesMirror
    private var mirrorTask: Task<Void, Never>?
    private var locating = false
    /// The library's folders in the app's Drive folder (DriveTree.swift).
    let driveTree: DriveTreeSync
    /// Documents brought back from the app's own files in Drive (LibraryRecover.swift).
    let recovery: DriveRecovery
    /// "3 Dokumente aus Google Drive wiederhergestellt", shown in the library until closed.
    @Published var recoveryNotice: String?
    /// A document whose notes met another device's in Drive at the last upload (NotesSync.swift), shown in the library.
    @Published var notesConflictNotice: UUID?
    /// A PDF from outside Drive that is only on this iPad for now (not signed in, offline), shown in the library.
    @Published var importNotice: String?
    @Published private(set) var recoveryRunning = false
    /// A sync asked for while one ran (a fresh import): run once more right after.
    private var syncAgain = false
    private var treeTask: Task<Void, Never>?
    @Published private(set) var treeRunning = false
    /// New documents filed by Claude (LibrarySorting.swift).
    private(set) var autoFiler: AutoFiler!
    /// Where the document filed last went, told for a moment with "Ändern".
    @Published var autoFiled: AutoFiled?
    /// The last sorting of the library, to undo once.
    @Published private(set) var sortingUndo: LibrarySorting.Undo?
    /// The open reader registers this, so ink still in the canvas reaches the disk before an export.
    var flushOpenDocument: (() -> Void)?
    /// The document that registered it; a reader that closes late must not unregister its successor.
    var flushOwner: UUID?

    private static let clientIDKey = "googleClientID"

    init() {
        let stored = UserDefaults.standard.string(forKey: Self.clientIDKey) ?? ""
        clientID = Config.googleClientID.isEmpty ? stored : Config.googleClientID
        mirror = FilesMirror(documents: FilesMirror.defaultDocuments,
                             manifestURL: LibraryStore.defaultRoot.appendingPathComponent("mirror.json"))
        driveTree = DriveTreeSync(url: LibraryStore.defaultRoot.appendingPathComponent("drive-tree.json"))
        recovery = DriveRecovery(url: LibraryStore.defaultRoot.appendingPathComponent("drive-recovery.json"))
        configure()
        config = ConfigStore(library: library)
        config.drive = { [weak self] in self?.signedIn == true ? self?.drive : nil }
        config.restore = { [weak self] document in
            guard let self else { return false }
            return try await self.restore(document)
        }
        // The Files app's view, as the library is now; right after the update from 0.6 (no places known yet) only
        // once the first sync has looked them up, so that the files do not first land at the top.
        if !signedIn || library.docs.allSatisfy({ $0.location != nil || $0.driveFileID.hasPrefix("local-") }) { scheduleMirror() }
        library.foldersDidChange = { [weak self] change in self?.foldersDidChange(change) }
        stickerObserver = NotificationCenter.default.addObserver(forName: StickerStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stickersChanged() }
        }
        autoFiler = AutoFiler(library: library)
        autoFiler.enabled = { UserDefaults.standard.object(forKey: ConfigStore.Key.autoSort) as? Bool ?? true }
        autoFiler.key = { ClaudeKey.load() }
        autoFiler.readText = { [weak self] id in await self?.readPageTexts([id]) }
        autoFiler.locate = { [weak self] id in await self?.locate(id) }
        autoFiler.filed = { [weak self] id, path, others in self?.showFiled(id, in: path, others: others) }
        library.documentAdded = { [weak self] doc, origin in self?.autoFiler.added(doc, origin: origin) }
        if let data = UserDefaults.standard.data(forKey: Self.sortingUndoKey) {
            sortingUndo = try? JSONDecoder().decode(LibrarySorting.Undo.self, from: data)
        }
        // Which library this start saw (LaunchJournal.swift): LiveContainer may start the app in another data container.
        let docs = library.docs
        LaunchJournal.append(LaunchJournal.line(.init(
            date: launched, libraryID: library.store.identity().id, home: NSHomeDirectory(), bundle: Bundle.main.bundlePath,
            environment: ProcessInfo.processInfo.environment, signedIn: signedIn, documents: docs.count,
            localOnly: docs.filter(\.onlyOnThisDevice).count, trash: library.trash.count, orphans: library.orphans.count,
            report: library.report)), in: library.store.root)
        // A conflict of notes not yet seen (NotesSync.swift) is told again.
        notesConflictNotice = docs.first { $0.notesConflict.map { $0.seen != true } ?? false }?.id
    }

    /// When this start began (LaunchJournal).
    let launched = Date()

    /// Brings a document named in the configuration file back from Drive, with its notes and its place: from its
    /// original, or from the app's own copy of it when the original is gone or can no longer be read
    /// (DriveTreeSync.restoreSource). False when neither is there.
    private func restore(_ document: ConfigDocument) async throws -> Bool {
        guard let drive else { throw DriveError.notSignedIn }
        // An import waiting for its first upload may be this very document: taken first, never fetched a second time.
        if library.docs.contains(where: { $0.originalPending == true }) {
            await adoptPendingOriginals()
            if library.doc(anyFileID: document.driveFileID) != nil { return false }
        }
        guard let source = try await DriveTreeSync.restoreSource(document, drive: drive) else {
            // The original and the app's copy of it are gone: the copy with notes, read as an ordinary PDF (notes burned
            // in), rather than nothing.
            guard let notes = document.notesFileID, let file = try? await drive.metadata(fileID: notes) else { return false }
            _ = try await importFile(file, progress: { _ in })
            return true
        }
        let doc = try await importFile(source.file, progress: { _ in }, restoring: document)
        library.applyState(document, to: doc.id)
        return true
    }

    var hasClientID: Bool { !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func setClientID(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != clientID else { return }
        clientID = trimmed
        UserDefaults.standard.set(trimmed, forKey: Self.clientIDKey)
        configure()
    }

    private func configure() {
        guard hasClientID else {
            auth = nil; drive = nil; signedIn = false; email = nil
            return
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PenPDF", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let storage = KeychainTokenStorage(fallbackFile: base.appendingPathComponent("google-tokens.json"))
        let auth = GoogleAuth(clientID: clientID, storage: storage)
        self.auth = auth
        drive = DriveClient(auth: auth)
        signedIn = auth.isSignedIn
        email = UserDefaults.standard.string(forKey: "googleEmail")
    }

    // MARK: Account

    func signIn() async {
        guard let auth, let drive else { return }
        do {
            try await presenter.signIn(auth: auth)
            signedIn = true
            syncError = nil
            config.forget()
            if let mail = try? await drive.accountEmail() {
                email = mail
                UserDefaults.standard.set(mail, forKey: "googleEmail")
            }
            await syncAll(discover: true)
        } catch DriveError.cancelled {
        } catch {
            syncError = error.localizedDescription
        }
    }

    func signOut() async {
        await auth?.signOut()
        signedIn = false
        email = nil
        UserDefaults.standard.removeObject(forKey: "googleEmail")
    }

    // MARK: Import

    /// Downloads a PDF from Drive into the library. Returns the document, also when it was already there.
    ///
    /// Notes written earlier come back editable: an uploaded copy carries its ink and layout, so
    /// picking either the original or its "(Notizen)" copy continues where the notes left off.
    ///
    /// `restoring`: the document as the configuration file names it, brought back on a new installation or another
    /// iPad (`file` may be the app's own copy of its original); it keeps its identity, and it is not filed anew.
    func importFile(_ file: DriveFile, progress: @escaping @Sendable (Double) -> Void, restoring: ConfigDocument? = nil) async throws -> Doc {
        if let existing = library.doc(driveFileID: restoring?.driveFileID ?? file.id) { return existing }
        // Any of a document's files (its copy with notes, the app's copy of its original) is that document; one in the
        // trash comes back with its notes instead of being fetched anew.
        if let known = library.doc(anyFileID: file.id) {
            guard known.inTrash else { return known.doc }
            restoreFromTrash(known.doc)
            if let doc = library.doc(known.doc.id) { return doc }
        }
        guard let drive else { throw DriveError.notSignedIn }
        let id = UUID()
        let files = try library.prepareFiles(for: id)
        do {
            try await drive.download(fileID: file.id, to: files.original, progress: progress)

            var original = file
            var copyID: String?
            var copyInApp = false
            var ownCopy: String?
            if let restoring, restoring.driveFileID != file.id {
                // Fetched from the app's own copy: the document stays the one its original was.
                original = DriveFile(id: restoring.driveFileID, name: file.name, mimeType: file.mimeType, parents: nil)
                ownCopy = file.id
            } else if file.id == restoring?.originalCopyID {
                ownCopy = file.id
            }
            var payload = PDFPayload.read(from: files.original)
            /// Drive's md5 of the copy with notes the notes come from (NotesSync.swift: what this library has seen).
            var copyMD5: String?
            if let carried = payload {
                // The picked file is a copy with notes: fetch the PDF they were written on.
                if let existing = library.doc(driveFileID: carried.originalFileID) {
                    try? FileManager.default.removeItem(at: files.dir)
                    return existing
                }
                if let trashed = library.trashed(driveFileID: carried.originalFileID) {
                    try? FileManager.default.removeItem(at: files.dir)
                    restoreFromTrash(trashed)
                    if let doc = library.doc(trashed.id) { return doc }
                }
                copyMD5 = try? ImportLogic.md5(of: files.original)
                // A copy with notes picked in the app's folder (or one of its folders) is sorted by the tree from now on.
                copyInApp = file.parents?.first.map(driveTree.isAppFolder) ?? false
                if let source = try? await drive.metadata(fileID: carried.originalFileID),
                   (try? await drive.download(fileID: source.id, to: files.original, progress: nil)) != nil {
                    original = source
                    copyID = file.id
                } else if let own = try? await drive.treeCopies(of: carried.originalFileID).first(where: \.own),
                          (try? await drive.download(fileID: own.id, to: files.original, progress: nil)) != nil {
                    // The original is gone, the app's own copy of it is there: the notes go on it, as on the original.
                    original = DriveFile(id: carried.originalFileID, name: own.name, mimeType: DriveFile.pdfMimeType, parents: nil)
                    ownCopy = own.id
                    copyID = file.id
                } else {
                    // The original is gone: the copy is read as an ordinary PDF, notes burned in.
                    try await drive.download(fileID: file.id, to: files.original, progress: nil)
                    payload = nil
                }
            } else {
                // The picked file is an original: look for its copy with notes, told by its payload (PDFPayload), never
                // by the name alone (a PDF imported again and again leaves several of one name): the one the
                // configuration names first, then every copy of the name in the app's folder, beside the original
                // (copies made by earlier versions) and anywhere in My Drive (sorted into a folder of the app's
                // folder), the newest first. One in the app's folder is sorted by the tree's next run.
                let temp = files.dir.appendingPathComponent("copy.pdf")
                defer { try? FileManager.default.removeItem(at: temp) }
                let name = Config.annotatedName(for: Self.baseName(restoring?.name ?? file.name))
                let appFolder = try? await drive.treeAppFolder()
                var found: [(file: DriveFile, inApp: Bool)] = []
                if let appFolder, let copies = try? await drive.findPDFs(named: name, inFolder: appFolder) { found += copies.map { ($0, true) } }
                if let parent = file.parents?.first, parent != appFolder, let copies = try? await drive.findPDFs(named: name, inFolder: parent) {
                    found += copies.map { ($0, false) }
                }
                if let copies = try? await drive.findPDFs(named: name) { found += copies.map { ($0, false) } }
                found.sort { ($0.file.modifiedTime ?? .distantPast, $0.file.id) > ($1.file.modifiedTime ?? .distantPast, $1.file.id) }
                let candidates: [(id: String, inApp: Bool)] = (restoring?.notesFileID.map { [($0, true)] } ?? []) + found.map { ($0.file.id, $0.inApp) }
                var tried = Set<String>()
                // Never one another document has already (two documents on one file would overwrite each other).
                for candidate in candidates where tried.count < 8 && library.doc(anyFileID: candidate.id) == nil && tried.insert(candidate.id).inserted {
                    if (try? await drive.download(fileID: candidate.id, to: temp, progress: nil)) != nil,
                       let carried = PDFPayload.read(from: temp), carried.originalFileID == original.id {
                        payload = carried
                        copyID = candidate.id
                        copyInApp = candidate.inApp
                        copyMD5 = try? ImportLogic.md5(of: temp)
                        break
                    }
                }
            }

            var doc = Doc(name: restoring?.name ?? Self.baseName(original.name), driveFileID: original.id, driveParentID: original.parents?.first)
            doc.id = id
            doc.originalCopyID = ownCopy
            if let payload, await Self.restore(payload, into: files) {
                doc.annotatedFileID = copyID
                doc.notesMD5 = copyID == nil ? nil : copyMD5
                doc.copyInAppFolder = copyInApp ? true : nil
                doc.reviewPresets = payload.reviewPresets
                doc.reviewPrompt = payload.reviewPrompt
                doc.lastChanged = Date()
            }
            let added = library.add(doc, origin: restoring == nil ? .imported : .restored)
            refreshThumbnail(for: id)
            // Its place in Drive: its origin, and its first folder in the library.
            Task { await refreshLocations() }
            return added
        } catch {
            try? FileManager.default.removeItem(at: files.dir)
            throw error
        }
    }

    /// Writes the notes carried in a copy next to the original they were written on.
    private static func restore(_ payload: PDFPayload, into files: DocFiles) async -> Bool {
        await restore(payload, original: files.original, into: files.dir)
    }

    private static func restore(_ payload: PDFPayload, original source: URL, into dir: URL) async -> Bool {
        await Task.detached {
            let snapshot = ReaderSnapshot(layout: payload.layout, ink: payload.ink, review: payload.review)
            // The sticker pictures first: the layout that names them may be read as soon as it is there.
            ReaderStickerFiles.restore(payload.stickers, into: dir)
            guard (try? PDFExport.restore(snapshot, original: source, into: dir)) != nil else { return false }
            // The table of contents, unless the document has one of its own already.
            OutlineStore.restore(payload.outline, into: dir)
            if let feedback = payload.feedback {
                try? feedback.write(to: ReviewHistory.file(in: dir), options: .atomic)
            }
            return true
        }.value
    }

    /// Takes a PDF pasted from the clipboard into the library. It is uploaded once as it is, into
    /// the app's folder in My Drive; from then on it behaves like any imported document.
    ///
    /// A pasted copy with notes is not a new document: its notes come back editable on the
    /// original it names, as when the copy is picked in Drive.
    func importPasted(_ data: Data, suggestedName: String?) async throws -> Doc {
        guard data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil else { throw PasteError.notAPDF }
        let folder = library.store.incomingURL
        let staged = try await Task.detached(priority: .userInitiated) { () throws -> URL in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(UUID().uuidString + ".pdf")
            try data.write(to: url, options: .atomic)
            return url
        }.value
        let name = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await importStaged(staged, name: name?.isEmpty == false ? name : nil,
                                      fallback: tr("Eingefügt \(ImportLogic.stamp(Date()))"))
    }

    enum PasteError: LocalizedError {
        case notAPDF
        var errorDescription: String? { tr("In der Zwischenablage liegt kein PDF.") }
    }

    /// Where every PDF from outside Drive ends (the clipboard, the Files app, other apps, a drop; ImportEntry.swift):
    /// checked off the main thread (a PDF, not empty, opens, has pages, no password); a copy with notes from
    /// PenPDF brings its notes back on the original it names; the same PDF already in the library opens instead
    /// (out of the trash if it lay there); else a new document, uploaded once into the app's Drive folder.
    func importStaged(_ staged: URL, name: String?, fallback: String, origin: Library.AddOrigin = .imported) async throws -> Doc {
        let prepared = try await Task.detached(priority: .userInitiated) {
            try ImportLogic.prepare(staged: staged, name: name, validate: { Self.validatePDF($0, name: name) })
        }.value
        if let original = prepared.notesOf, let doc = try await adoptNotesCopy(prepared, original: original) {
            return doc
        }
        let known = library.knownOriginals()
        let found = await Task.detached(priority: .userInitiated) { ImportLogic.duplicate(of: prepared.content, among: known) }.value
        library.remember(found.learned)
        let result = try library.adopt(prepared, duplicate: found.id, fallback: fallback, origin: origin)
        let kind: String
        switch result {
        case .added: kind = "neu"
        case .existing: kind = "schon da"
        case .restored: kind = "aus dem Papierkorb"
        }
        LaunchJournal.append(LaunchJournal.eventLine("Import von außen (\(kind)), Ablage \(library.store.identity().short), \(library.docs.count) Dokumente, "
                                                     + (signedIn ? "angemeldet" : "nicht angemeldet"),
                                                     date: Date(), sinceStart: Date().timeIntervalSince(launched)), in: library.store.root)
        if case let .added(doc) = result {
            refreshThumbnail(for: doc.id)
            // Until its original is in Drive the document lives only here: said, when that will take a while.
            if !signedIn {
                importNotice = tr("„\(doc.name)“ liegt nur auf diesem iPad, bis du dich bei Google anmeldest (Einstellungen).")
            }
            Task {
                await syncAll()
                if signedIn, let now = library.doc(doc.id), now.originalPending == true, now.lastError != nil {
                    importNotice = tr("„\(doc.name)“ liegt noch nur auf diesem iPad: Google Drive war nicht erreichbar. Es wird beim nächsten Abgleich hochgeladen.")
                }
            }
        }
        scheduleMirror()
        return result.doc
    }

    /// Opens it the way the reader does (PDFKit): a password or no pages is said in words.
    nonisolated static func validatePDF(_ url: URL, name: String?) -> ImportProblem? {
        let shown = name ?? tr("Das PDF")
        guard let document = PDFDocument(url: url) else { return .damaged(shown) }
        if document.isLocked { return .locked(shown) }
        return document.pageCount > 0 ? nil : .damaged(shown)
    }

    /// A copy with notes from PenPDF came in from outside Drive: the document it was written on opens (out of the
    /// trash if it lay there), or that original is fetched from Drive and the notes are put on it. Nil when that
    /// cannot be: then the copy is taken as an ordinary PDF, its notes burned in.
    private func adoptNotesCopy(_ prepared: ImportLogic.Prepared, original: String) async throws -> Doc? {
        if let existing = library.doc(driveFileID: original) {
            try? FileManager.default.removeItem(at: prepared.staged)
            return existing
        }
        if let trashed = library.trashed(driveFileID: original) {
            try? FileManager.default.removeItem(at: prepared.staged)
            restoreFromTrash(trashed)
            return library.doc(trashed.id)
        }
        guard let drive, let payload = PDFPayload.read(from: prepared.staged),
              let source = try? await drive.metadata(fileID: original) else { return nil }
        let id = UUID()
        let files = try library.prepareFiles(for: id)
        guard (try? await drive.download(fileID: source.id, to: files.original, progress: nil)) != nil,
              await Self.restore(payload, into: files) else {
            try? FileManager.default.removeItem(at: files.dir)
            return nil
        }
        // What these notes were last in: the copy in Drive is continued only while it holds the same (NotesSync.swift).
        let stagedMD5 = try? ImportLogic.md5(of: prepared.staged)
        try? FileManager.default.removeItem(at: prepared.staged)
        var doc = Doc(name: Self.baseName(source.name), driveFileID: source.id, driveParentID: source.parents?.first)
        doc.id = id
        doc.reviewPresets = payload.reviewPresets
        doc.reviewPrompt = payload.reviewPrompt
        doc.lastChanged = Date()
        // The copy already in the app's folder is continued instead of a second one being made: only one that carries
        // the notes of this very original, and that no other document has.
        if let copy = await drive.notesCopy(named: Config.annotatedName(for: doc.name), of: source.id, scratch: files.dir),
           library.doc(anyFileID: copy.id) == nil {
            doc.annotatedFileID = copy.id
            doc.notesMD5 = stagedMD5
            doc.copyInAppFolder = true
        } else {
            doc.changeCounter = 1
        }
        let added = library.add(doc)
        refreshThumbnail(for: id)
        Task { await refreshLocations() }
        return added
    }

    /// Deleted, trashed, or no longer readable for the user (a refusal for want of permission; not a rate limit).
    private static func unreadable(_ error: Error) -> Bool {
        if case DriveError.notFound = error { return true }
        return DriveError.isPermission(error)
    }

    private static func baseName(_ name: String) -> String {
        name.lowercased().hasSuffix(".pdf") ? String(name.dropLast(4)) : name
    }

    // MARK: Trash

    /// Into the trash: nothing changes in Drive, the document is no longer uploaded, its tab closes.
    func moveToTrash(_ doc: Doc) {
        library.moveToTrash(doc.id)
        scheduleMirror()
    }

    func restoreFromTrash(_ doc: Doc) {
        library.restoreFromTrash(doc.id)
        scheduleMirror()
    }

    /// Deletes documents in the trash for good. With `alsoDriveCopy` the app's own files of each go to the Drive
    /// trash first, the copy with notes and the own copy of the original (Library.deleteForGood, DriveTree.swift);
    /// one whose files cannot be removed stays in the trash. The original in Drive is never touched.
    func deleteForGood(_ docs: [Doc], alsoDriveCopy: Bool) async {
        let remote = signedIn ? drive : nil
        if let failure = await library.deleteForGood(docs.map(\.id), alsoDrive: alsoDriveCopy && remote != nil, tree: driveTree, remote: remote) {
            syncError = failure
        }
    }

    /// The notes of a document whose files were lost could not be fetched from its copy in Drive: the document is not
    /// opened (an empty reader would upload an empty state over them).
    struct NotesUnavailable: LocalizedError {
        var reason: String
        var errorDescription: String? { tr("Die Notizen konnten nicht geladen werden. \(reason)") }
    }

    /// Fetches the original of a document whose files were lost (LibraryStore.Report.recreated) from Drive again,
    /// with the notes of its copy in Drive when there are none here. When it has such a copy and its notes cannot be
    /// put back (offline, the copy gone or unreadable), nothing is kept and `NotesUnavailable` is thrown: the original
    /// stays missing, so the document is not opened empty. `withoutNotes` (the user's choice after that) takes the
    /// original alone and lets go of the copy in Drive, which stays untouched: new notes go into a copy of their own.
    func refetchOriginal(_ id: UUID, withoutNotes: Bool = false) async throws {
        guard let doc = library.doc(id), !doc.driveFileID.hasPrefix("local-") else { return }
        guard let drive else { throw DriveError.notSignedIn }
        let files = try library.prepareFiles(for: id)
        // Into place only once the notes are back (or not needed): a missing original keeps the document closed.
        let staged = files.dir.appendingPathComponent(".penpdf-refetch-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: staged) }
        do {
            try await drive.download(fileID: doc.driveFileID, to: staged, progress: nil)
        } catch let error where Self.unreadable(error) {
            // The original is gone or can no longer be read: the app's own copy of it.
            guard let copy = doc.originalCopyID, copy != doc.driveFileID else { throw error }
            try await drive.download(fileID: copy, to: staged, progress: nil)
        }
        let layoutMissing = !FileManager.default.fileExists(atPath: ReaderStorage.layoutURL(in: files.dir).path)
        var seen: String?
        if layoutMissing, let copy = doc.annotatedFileID, !withoutNotes {
            let temp = files.dir.appendingPathComponent("copy.pdf")
            defer { try? FileManager.default.removeItem(at: temp) }
            do {
                try await drive.download(fileID: copy, to: temp, progress: nil)
            } catch DriveError.notFound {
                throw NotesUnavailable(reason: tr("Die Kopie mit Notizen ist in Google Drive nicht mehr da (gelöscht oder im Papierkorb)."))
            } catch {
                throw NotesUnavailable(reason: tr("Google Drive ist gerade nicht erreichbar (\(error.localizedDescription))."))
            }
            guard let payload = PDFPayload.read(from: temp), payload.originalFileID == doc.driveFileID else {
                throw NotesUnavailable(reason: tr("Die Kopie mit Notizen in Google Drive enthält keine bearbeitbaren Notizen zu diesem Original."))
            }
            guard await Self.restore(payload, original: staged, into: files.dir) else {
                throw NotesUnavailable(reason: tr("Die Notizen aus Google Drive ließen sich auf dem iPad nicht ablegen."))
            }
            seen = try? ImportLogic.md5(of: temp)
        }
        guard rename(staged.path, files.original.path) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: files.original.path])
        }
        library.update(id) {
            if let seen { $0.notesMD5 = seen }
            if withoutNotes, layoutMissing, $0.annotatedFileID != nil {
                // The copy in Drive stays as it is; whatever is written now goes into a new one.
                $0.annotatedFileID = nil
                $0.notesMD5 = nil
                $0.copyInAppFolder = nil
            }
        }
        library.saveNow()
        refreshThumbnail(for: id)
        scheduleMirror()
    }

    /// Takes a directory nobody knew back as a document (Library.recover); notes kept only in its last copy with notes
    /// (annotated.pdf) are put back from there, then they go up with the next sync.
    @discardableResult
    func recover(_ orphan: LibraryStore.Orphan) async -> Doc? {
        guard let doc = library.recover(orphan) else { return nil }
        let files = library.files(for: doc.id)
        if NotesSync.incompleteNotes(in: files.dir), let payload = PDFPayload.read(from: files.annotated),
           !FileManager.default.fileExists(atPath: ReaderStorage.layoutURL(in: files.dir).path) {
            // Ink without its layout is kept aside first (PDFExport.restore never overwrites notes).
            let ink = files.dir.appendingPathComponent("ink.drawing")
            if FileManager.default.fileExists(atPath: ink.path) {
                try? FileManager.default.moveItem(at: ink, to: files.dir.appendingPathComponent("ink.kept-\(UUID().uuidString.prefix(8)).drawing"))
            }
            if await Self.restore(payload, into: files), !NotesSync.incompleteNotes(in: files.dir) {
                library.update(doc.id) {
                    $0.changeCounter = max($0.changeCounter, $0.syncedCounter + 1)
                    $0.reviewPresets = $0.reviewPresets ?? payload.reviewPresets
                    $0.reviewPrompt = $0.reviewPrompt ?? payload.reviewPrompt
                }
            }
        }
        refreshThumbnail(for: doc.id)
        scheduleMirror()
        return library.doc(doc.id)
    }

    // MARK: Folders and the Files app

    /// Looks up where the originals lie in Drive (DriveFolders.swift): what was asked for less than a day ago is
    /// not asked again; `force` asks for everything once (the library pulled down).
    func refreshLocations(force: Bool = false) async {
        guard signedIn, let drive, !locating else { return }
        locating = true
        defer { locating = false }
        let url = library.store.root.appendingPathComponent("folders.json")
        let resolver = DriveFolderResolver(cache: DriveFolderCache.load(from: url), source: drive, now: Date(), force: force,
                                           budget: force ? 400 : 80)
        if case DriveError.authExpired? = await library.refreshLocations(with: resolver) { signedIn = false }
        resolver.cache.save(to: url)
        scheduleMirror()
    }

    /// The one place told of every change to the library's own folders (LibraryFolders.swift): a document moved or
    /// given its first folder (from Drive), a folder made, renamed, moved or deleted — by the user, worked out from
    /// Drive, or taken from another iPad's configuration (`change.cause`). Changes the start itself worked out
    /// (LibraryStore.open: first folders of documents whose place was known) are not told; whoever hangs on here
    /// should compare the whole library once at its first run.
    func foldersDidChange(_ change: FolderChange) {
        // The Files app follows the own folders.
        scheduleMirror()
        // So do the app's own files in Drive (DriveTree.swift): a folder renamed, moved or deleted here is noted now
        // and done in one step (one from another iPad's configuration is that iPad's to do in Drive); the run a moment
        // after the last change works out the rest (and, at its first run, the whole library: what the start worked
        // out is not told here).
        driveTree.note(change)
        scheduleDriveTree()
    }

    /// Makes the app's folder in Drive match the library's folders a moment after the last change.
    func scheduleDriveTree(after seconds: Double = 4) {
        treeTask?.cancel()
        treeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            await self.syncDriveTree()
        }
    }

    /// The app's folder in Drive brought in line with the library's folders (DriveTree.swift); with `copies` a few
    /// own copies of originals go up as well, after the notes: with room to spare in Drive, and over Wi-Fi only unless
    /// "Kopien auch über Mobilfunk" is on. `check` looks at the whole tree now ("Drive-Ordner jetzt abgleichen").
    /// What went wrong stays in `driveTree.state.lastError`, shown in the settings.
    func syncDriveTree(copies: Bool = false, check: Bool = false) async {
        guard signedIn, let drive else { return }
        if driveTree.running {
            scheduleDriveTree()
            return
        }
        let defaults = UserDefaults.standard
        let ownCopies = defaults.object(forKey: ConfigStore.Key.driveOriginalCopies) as? Bool ?? true
        var options = DriveTreeSync.Options()
        options.check = check
        options.copies = copies && ownCopies ? 3 : 0
        options.uploads = defaults.bool(forKey: ConfigStore.Key.copiesOverCellular) ? drive : unmeteredDrive(drive)
        if check { options.budget = 2000 }
        treeRunning = true
        let failure = await driveTree.run(library.driveTreePlan(ownCopies: ownCopies), remote: drive, library: library, options: options)
        treeRunning = false
        if case DriveError.authExpired? = failure { signedIn = false }
        // Stopped at the requests' limit (a large library's first run): on a while later, gently.
        if driveTree.state.unfinished == true { scheduleDriveTree(after: 30) }
    }

    /// The Drive client on a connection that never uses mobile data, for the copies of the originals; one per client.
    private func unmeteredDrive(_ drive: DriveClient) -> DriveClient {
        if let known = unmetered, known.auth === drive.auth { return known }
        let made = drive.unmetered()
        unmetered = made
        return made
    }

    /// Brings the Files app's view in line, a moment after the last change.
    func scheduleMirror() {
        mirrorTask?.cancel()
        mirrorTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.syncMirror()
        }
    }

    @discardableResult
    func syncMirror() async -> FilesMirror.Report {
        let sources = library.mirrorSources(), mirror = mirror
        return await Task.detached(priority: .utility) { mirror.sync(sources) }.value
    }

    /// Draws the library's pictures anew (after they were removed to free space), one after the other.
    func redrawThumbnails() {
        let jobs = library.docs.map { library.files(for: $0.id) }
        let scale = UIScreen.main.scale
        Task.detached(priority: .utility) {
            for files in jobs where !FileManager.default.fileExists(atPath: files.thumbnail.path) {
                let image = PDFExport.thumbnail(original: files.original, directory: files.dir,
                                                maxSize: CGSize(width: 240, height: 320), scale: scale)
                if let data = image?.pngData() { try? data.write(to: files.thumbnail, options: .atomic) }
            }
            await MainActor.run { self.objectWillChange.send() }
        }
    }

    // MARK: Sorting the library (LibrarySorting.swift)

    struct AutoFiled: Equatable {
        var id: UUID
        var path: [String]
        /// More documents filed with it (a burst).
        var others = 0
        /// The first filing on this iPad: the line says what went to Claude, and stays until closed.
        var firstTime = false
    }

    private static let sortingUndoKey = "sortingUndo"
    private static let pasteSnapshotKey = "sortingPasteSnapshot"
    private static let autoFiledToldKey = "autoFiledTold"

    private func showFiled(_ id: UUID, in path: [String], others: Int) {
        let first = !UserDefaults.standard.bool(forKey: Self.autoFiledToldKey)
        UserDefaults.standard.set(true, forKey: Self.autoFiledToldKey)
        autoFiled = AutoFiled(id: id, path: path, others: others, firstTime: first)
        guard !first else { return }
        Task {
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            if autoFiled?.id == id { autoFiled = nil }
        }
    }

    /// Reads the start of page 1 of documents that have not had it read yet (PDFKit, off the main thread); kept on
    /// the document, so each is read once.
    func readPageTexts(_ ids: [UUID]) async {
        let jobs = ids.compactMap { id -> (UUID, URL)? in
            guard let doc = library.doc(id), doc.firstPageText == nil, library.hasOriginal(id) else { return nil }
            return (id, library.files(for: id).original)
        }
        guard !jobs.isEmpty else { return }
        let texts = await Task.detached(priority: .userInitiated) { () -> [(UUID, String)] in
            jobs.map { id, url in
                // One PDF at a time out of memory again: a whole library is read here.
                autoreleasepool {
                    (id, LibrarySorting.collapse(PDFDocument(url: url)?.page(at: 0)?.string ?? "", limit: LibrarySorting.keptTextLength))
                }
            }
        }.value
        for (id, text) in texts { library.update(id) { $0.firstPageText = text } }
    }

    /// Looks up where a document's original lies (its origin, and its first folder by the default rule), waiting for a
    /// lookup already under way (the import starts one), at most twice its own.
    private func locate(_ id: UUID) async {
        var asked = 0
        for _ in 0..<40 where library.doc(id)?.location == nil {
            if locating {
                try? await Task.sleep(nanoseconds: 250_000_000)
                continue
            }
            guard asked < 2 else { return }
            asked += 1
            await refreshLocations()
        }
    }

    /// The library as Claude is asked about it: the documents by number, their texts read first.
    func sortingSnapshot() async -> LibrarySorting.Snapshot {
        await readPageTexts(library.docs.map(\.id))
        return LibrarySorting.snapshot(of: library.docs, folders: library.folders)
    }

    /// The library in blocks with the model and strength of the settings; Apple Intelligence needs no key.
    func proposeSorting(_ snapshot: LibrarySorting.Snapshot, progress: @escaping (Int, Int) -> Void) async -> Result<LibrarySorting.Proposal, LibrarySorting.Failure> {
        let choice = ClaudeUse.sorting.current
        let key = ClaudeKey.load()
        if key == nil, choice.provider == .claude { return .failure(.noKey) }
        return await LibrarySorting.propose(snapshot, key: key ?? "", choice: choice, progress: progress)
    }

    /// The moves chosen in the preview, as one change; undone with `undoSorting`, once.
    func applySorting(_ moves: [LibrarySorting.Move]) {
        guard let undo = library.applySorting(moves) else { return }
        sortingUndo = undo
        UserDefaults.standard.set(try? JSONEncoder().encode(undo), forKey: Self.sortingUndoKey)
    }

    func undoSorting() {
        guard let undo = sortingUndo else { return }
        library.undoSorting(undo)
        sortingUndo = nil
        UserDefaults.standard.removeObject(forKey: Self.sortingUndoKey)
    }

    /// The list sent with "Sortieren per Copy-and-paste", kept until the answer comes back (the app may be gone
    /// meanwhile, while the chat answers).
    var pasteSnapshot: LibrarySorting.Snapshot? {
        get { UserDefaults.standard.data(forKey: Self.pasteSnapshotKey).flatMap { try? JSONDecoder().decode(LibrarySorting.Snapshot.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.pasteSnapshotKey) }
    }

    // MARK: Copies of the notes on the device

    /// Keeps the notes of a document as they are on disk now (see `NotesBackup`).
    func keepBackup(of id: UUID) {
        let dir = library.files(for: id).dir
        Task.detached(priority: .utility) { NotesBackup.keep(in: dir) }
    }

    func backups(of id: UUID) -> [NotesBackup.Entry] {
        NotesBackup.entries(in: library.files(for: id).dir)
    }

    /// Puts an earlier state back; the present one is kept as a copy first. The document must not be
    /// open in the reader. The restored state goes to Drive with the next sync.
    func restoreBackup(_ entry: NotesBackup.Entry, of id: UUID) -> Bool {
        guard flushOwner != id else { return false }
        do {
            try NotesBackup.restore(entry, in: library.files(for: id).dir)
        } catch {
            return false
        }
        markChanged(id)
        library.saveNow()
        refreshThumbnail(for: id)
        return true
    }

    func refreshThumbnail(for id: UUID) {
        let files = library.files(for: id)
        let scale = UIScreen.main.scale
        Task.detached(priority: .utility) {
            let image = PDFExport.thumbnail(original: files.original, directory: files.dir,
                                            maxSize: CGSize(width: 240, height: 320), scale: scale)
            if let data = image?.pngData() {
                try? data.write(to: files.thumbnail, options: .atomic)
            }
            await MainActor.run { self.objectWillChange.send() }
        }
    }

    // MARK: Sync

    /// Where the copy with notes can be opened in Drive, once it has been uploaded.
    func driveLink(for id: UUID) -> URL? {
        guard let file = library.doc(id)?.annotatedFileID else { return nil }
        return URL(string: "https://drive.google.com/file/d/\(file)/view")
    }

    /// Called for every ink change.
    func markChanged(_ id: UUID) {
        library.update(id) {
            $0.changeCounter += 1
            $0.lastChanged = Date()
        }
    }

    func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Config.syncInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.syncAll() }
        }
    }

    func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    /// Going to the background: the system grants a short while to finish the upload.
    func syncInBackground() {
        flushOpenDocument?()
        library.saveNow()
        guard signedIn, library.docs.contains(where: \.needsSync) else { return }
        var task = UIBackgroundTaskIdentifier.invalid
        task = UIApplication.shared.beginBackgroundTask(withName: "sync") {
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        Task {
            await syncAll()
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        }
    }

    /// Everything that goes to Drive: the configuration, the changed documents, waiting screenshots. `discover` looks
    /// into the app's Drive folder for missing documents now (signing in, "Jetzt synchronisieren", the library pulled
    /// down); otherwise that happens at most once a day.
    func syncAll(discover: Bool = false) async {
        // A library that could not be read is not compared with Drive: an empty list would go up as this iPad's.
        guard signedIn, drive != nil, !library.readOnly else { return }
        // A PDF imported here that another data container (or installation) already put into Drive is taken as that
        // document before the configuration brings it back as a second one.
        await adoptPendingOriginals()
        await config.reconcile()
        await syncDocuments()
        _ = await flushScreenshots()
        await syncStickerPacks()
        await config.push()
        await config.restoreDocuments()
        await discoverFromDrive(force: discover)
        await refreshLocations()
        // Last: the folders in Drive and a few own copies of originals, never ahead of the notes.
        await syncDriveTree(copies: true)
    }

    /// The sticker packs to and from Drive (StickerCloud.swift); after the configuration was asked, before it goes up,
    /// so that it names the files. Nothing asked of Drive when nothing changed; a failure waits for the next sync.
    func syncStickerPacks() async {
        guard signedIn, let drive, config.reconciled, !stickerSyncing else { return }
        stickerSyncing = true
        defer { stickerSyncing = false }
        _ = try? await StickerCloud.sync(drive: drive)
        config.collect()
    }

    /// A pack changed: up with the next quiet moment (a pack imported or a sticker made comes in a burst of changes).
    func stickersChanged() {
        stickerTask?.cancel()
        stickerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.syncStickerPacks()
            await self.config.push()
        }
    }

    /// Uploads waiting screenshots. The error when Drive failed; else what became of the transcript
    /// of the newest one (nil when nothing was waiting or another run is under way).
    private func flushScreenshots() async -> (error: Error?, transcript: ScreenshotUploader.Transcript?) {
        guard signedIn, let drive else { return (DriveError.notSignedIn, nil) }
        do {
            let outcome = try await screenshots.flush(drive: drive, target: { [library] id in
                // The file with the notes as it lies in Drive; before there is one, the original.
                guard let doc = library.doc(id), doc.originalPending != true else { return nil }
                if let copy = doc.annotatedFileID {
                    return ScreenshotUploader.Target(name: Config.annotatedName(for: doc.name), fileID: copy)
                }
                return ScreenshotUploader.Target(name: "\(doc.name).pdf", fileID: doc.driveFileID)
            }, transcribe: { item, pictures in
                // The key stays on the device: read from the Keychain here, sent only to the Claude API.
                guard let key = ClaudeKey.load() else { return .failed(.noKey) }
                switch await Transcription.run(images: pictures, model: item.choice.model, effort: item.choice.effort, key: key) {
                case let .success(result): return .done(result)
                case let .failure(failure): return .failed(failure)
                }
            })
            guard let outcome else { return (DriveError.cancelled, nil) }
            return (nil, outcome)
        } catch DriveError.authExpired {
            signedIn = false
            return (DriveError.authExpired, nil)
        } catch {
            return (error, nil)
        }
    }

    enum ScreenshotOutcome {
        case uploaded(ScreenshotUploader.Transcript)
        /// Kept on disk; goes up with a later sync.
        case waiting(String)
        case failed(String)
    }

    /// Puts the picture of a page into Drive as `_aktuell/aktuell.png`, with the document synced first so
    /// that the PDF there matches the picture, and has the handwriting transcribed when that is switched on.
    func uploadScreenshot(_ pictures: ScreenshotUploader.Pictures, rows: ClosedRange<Double>, docID: UUID,
                          page: Int, pages: Int) async -> ScreenshotOutcome {
        guard let doc = library.doc(docID) else { return .failed(tr("Dokument nicht gefunden")) }
        let choice = ClaudeUse.transcription.current
        let item = ScreenshotUploader.Item(docID: docID, pdfName: doc.name, pdfDriveFileID: doc.driveFileID, page: page, pages: pages,
                                           date: Date(), appVersion: Config.appVersion,
                                           keepHistory: true,
                                           rowsFrom: rows.lowerBound, rowsTo: rows.upperBound,
                                           transcribe: Self.transcriptionOn,
                                           model: choice.model, effort: choice.effort)
        do {
            try screenshots.enqueue(item, pictures: pictures)
        } catch {
            return .failed(tr("Der Screenshot konnte nicht gespeichert werden: \(error.localizedDescription)"))
        }
        guard signedIn else { return .waiting(tr("Nicht bei Google angemeldet")) }
        await syncDocuments()
        let result = await flushScreenshots()
        guard screenshots.isPending(item.id) else { return .uploaded(result.transcript ?? .off) }
        switch result.error {
        case DriveError.network?: return .waiting(tr("Keine Verbindung"))
        case DriveError.authExpired?, DriveError.notSignedIn?: return .waiting(tr("Google-Anmeldung abgelaufen"))
        case DriveError.cancelled?, nil: return .waiting(tr("Ein Upload läuft schon"))
        case let error?: return .failed(error.localizedDescription)
        }
    }

    static var transcriptionOn: Bool { UserDefaults.standard.object(forKey: ConfigStore.Key.transcription) as? Bool ?? true }

    /// Looks into the app's Drive folder for documents the library lacks (DriveRecovery) and brings them back through the
    /// configuration's queue. How many came back; nil when it did not look (not due, signed out, Drive failed).
    @discardableResult
    func discoverFromDrive(force: Bool) async -> Int? {
        // Not while the documents the configuration names are still being brought back (another sync is at it): those
        // not back yet would look lacking, and with a copy with notes not read yet a document's original would be taken
        // for one without notes. The look waits for the next sync.
        guard signedIn, let drive, !config.isRestoring, recovery.due(force: force) else { return nil }
        recoveryRunning = true
        defer { recoveryRunning = false }
        do {
            let found = try await recovery.scan(drive: drive, library: library, listed: config.listedDocuments,
                                                removed: config.removedDocumentIDs)
            let restored = found.isEmpty ? 0 : await config.enqueueRestore(found)
            recovery.noteRestored(restored)
            if restored > 0 {
                recoveryNotice = restored == 1 ? tr("1 Dokument aus Google Drive wiederhergestellt") : tr("\(restored) Dokumente aus Google Drive wiederhergestellt")
                scheduleMirror()
            }
            return restored
        } catch DriveError.authExpired {
            signedIn = false
            return nil
        } catch {
            return nil
        }
    }

    /// Puts the files of a group of duplicates that may go (DuplicateGroup.trashable) into the Drive trash, checked
    /// once more against the library and the configuration. The error, if one stopped it.
    /// `chosen`: copies with notes of their own (DuplicateFile.choosable) the user picked one by one.
    func trashDuplicates(_ group: DuplicateGroup, chosen: Set<String> = []) async -> String? {
        guard signedIn, let drive else { return tr("Nicht bei Google angemeldet.") }
        let listed = config.listedDocuments
        var done = Set<String>()
        defer { recovery.forget(done) }
        let files = group.trashable + group.choosable.filter { chosen.contains($0.id) }
        for file in files where library.doc(anyFileID: file.id) == nil
            && !listed.contains(where: { [$0.driveFileID, $0.notesFileID, $0.originalCopyID].contains(file.id) }) {
            do {
                try await drive.trash(fileID: file.id)
                done.insert(file.id)
            } catch {
                return tr("„\(file.name)“: \(error.localizedDescription)")
            }
        }
        return nil
    }

    /// Uploads the annotated copy of every document that changed since its last upload.
    private func syncDocuments() async {
        guard signedIn, let drive else { return }
        guard !syncing else {
            syncAgain = true
            return
        }
        flushOpenDocument?()
        let pending = library.docs.filter(\.needsSync)
        guard !pending.isEmpty else {
            lastSync = Date()
            return
        }
        syncing = true
        defer { syncing = false }
        var failure: String?
        for doc in pending {
            do {
                // Up, but not whole (pictures that did not fit): shown as a failed upload, never as backed up.
                let warning = try await upload(doc, drive: drive)
                library.update(doc.id) { $0.lastError = warning }
                if let warning { failure = "\(doc.name): \(warning)" }
            } catch DriveError.authExpired, DriveError.notSignedIn {
                signedIn = false
                failure = tr("Die Anmeldung bei Google ist abgelaufen. Bitte neu anmelden.")
                break
            } catch DriveError.cancelled {
                break
            } catch {
                let text = error.localizedDescription
                library.update(doc.id) { $0.lastError = text }
                failure = "\(doc.name): \(text)"
            }
        }
        library.saveNow()
        syncError = failure
        if failure == nil { lastSync = Date() }
        // The copies with notes just made go into the Files app, too.
        scheduleMirror()
        if syncAgain {
            syncAgain = false
            Task { await syncDocuments() }
        }
    }

    /// Nil when all went up; else what of the notes stayed out of the copy in Drive.
    private func upload(_ doc: Doc, drive: DriveClient) async throws -> String? {
        var doc = doc
        let files = library.files(for: doc.id)
        if doc.originalPending == true {
            // The same PDF the app uploaded before (imported again) is taken instead of a second upload. Else a pasted
            // or imported PDF goes up once as it is, into the app's own folder (the document's folder in it, when the
            // app knows that one already): it is the document's own copy of its original.
            if await !adoptFromDrive(doc, files: files, drive: drive) {
                let folder = try await drive.ensureFolder(named: Config.appFolderName)
                let (original, place) = try await create("\(doc.name).pdf", from: files.original, in: LibraryTree.folder(of: doc),
                                                         root: folder.id, drive: drive)
                driveTree.noteCreated(original.id, in: place)
                library.update(doc.id) {
                    $0.driveFileID = original.id
                    $0.driveParentID = place
                    $0.originalCopyID = original.id
                    $0.originalPending = nil
                    $0.lastSynced = Date()
                }
            }
            library.saveNow()
            // Into the configuration file at once: it names the document as soon as its original is in Drive.
            await config.originalUploaded()
            guard let updated = library.doc(doc.id) else { return nil }
            doc = updated
            if doc.changeCounter == doc.syncedCounter { return nil }
        }
        let counter = doc.changeCounter
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("\(doc.id.uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: output) }

        let digests = try await Task.detached(priority: .utility) { () throws -> (export: String, previous: String?, warning: String?) in
            // Notes that the export would read as none (no layout.json beside ink or copies of the notes) never go up:
            // an empty state would replace the real notes in Drive.
            guard !NotesSync.incompleteNotes(in: files.dir) else { throw NotesSync.IncompleteNotes() }
            // What goes up is kept on the device too, so an earlier state can be fetched again.
            NotesBackup.keep(in: files.dir)
            let snapshot = try PDFExport.writeAnnotatedPDF(original: files.original, directory: files.dir, to: output)
            let pictures = ReaderStickerFiles.payloadReport(layout: snapshot.layout, directory: files.dir)
            // The editable state travels inside the PDF, so the notes can be continued after a new import.
            try PDFPayload(originalFileID: doc.driveFileID, originalName: doc.name,
                           layout: snapshot.layout, ink: snapshot.ink, review: snapshot.review,
                           feedback: ReviewHistory.data(in: files.dir),
                           reviewPresets: doc.reviewPresets, reviewPrompt: doc.reviewPrompt,
                           stickers: pictures.files,
                           outline: OutlineStore.data(in: files.dir)).append(to: output)
            return (try ImportLogic.md5(of: output), try? ImportLogic.md5(of: files.annotated), pictures.warning)
        }.value

        // Every copy with notes lives in the app's own folder, whatever folder the original is in.
        let folder = try await drive.ensureFolder(named: Config.appFolderName)
        var uploaded: DriveFile?
        var inFolder = doc.copyInAppFolder == true
        var vanished = false
        var conflict: DriveFile?
        if let id = doc.annotatedFileID {
            // Never over notes someone else wrote since (another iPad, another data container): NotesSync.swift.
            switch try await NotesSync.push(output, to: id, export: digests.export, known: doc.notesMD5, previousExport: digests.previous,
                                            reference: doc.lastSynced ?? doc.added, drive: drive) {
            case let .updated(file), let .unchanged(file):
                uploaded = file
                if !inFolder {
                    // A copy from an earlier version still lies beside its original: into the app's folder (the
                    // document's folder in it, when the app knows that one; one gone in Drive is forgotten).
                    let path = LibraryTree.folder(of: doc)
                    let place = driveTree.knownFolderID(for: path) ?? folder.id
                    inFolder = (try? await drive.move(fileID: id, to: place)) != nil
                    if !inFolder, place != folder.id {
                        driveTree.forgetFolder(path)
                        inFolder = (try? await drive.move(fileID: id, to: folder.id)) != nil
                    }
                }
            case let .conflict(remote):
                // Left exactly as it is; these notes go into a copy of their own below.
                conflict = remote
            case .vanished:
                // Deleted on Drive in the meantime (or trashed with its folder there): a new one is created below, and
                // the folders in Drive are checked at the next run of the tree.
                vanished = true
            case .notWritable:
                // A copy the app did not create itself (e.g. one duplicated in Drive) cannot be
                // written to: it stays as it is and the app continues in a copy of its own.
                break
            }
        }
        if uploaded == nil {
            // Into the document's folder in the app's folder when the app knows that one, else (and after one went
            // missing: its folder may be in the trash) the app's folder; the next run of the tree puts it in place.
            if vanished { driveTree.requestCheck() }
            let name = conflict == nil ? Config.annotatedName(for: doc.name)
                : NotesSync.conflictName(for: doc.name, tag: library.store.identity().short)
            let (made, place) = try await create(name, from: output, in: vanished ? [] : LibraryTree.folder(of: doc), root: folder.id, drive: drive)
            uploaded = made
            driveTree.noteCreated(made.id, in: place)
            inFolder = true
        }
        // Kept beside the notes as it went up (a clone): the Files app shows it as "Name (Notizen).pdf".
        _ = try? LibraryStore.placeCopy(of: output, at: files.annotated)
        let fileID = uploaded?.id
        let md5 = uploaded?.md5Checksum ?? digests.export
        let ownName = uploaded?.name ?? Config.annotatedName(for: doc.name)
        library.update(doc.id) {
            $0.annotatedFileID = fileID
            $0.notesMD5 = md5
            $0.copyInAppFolder = inFolder
            $0.syncedCounter = counter
            $0.lastSynced = Date()
            if let conflict {
                $0.notesConflict = NotesConflict(otherFileID: conflict.id, otherName: conflict.name, ownName: ownName, date: Date())
            }
        }
        if conflict != nil {
            library.saveNow()
            notesConflictNotice = doc.id
        }
        refreshThumbnail(for: doc.id)
        return digests.warning
    }

    /// Every document waiting for its first upload that is already in Drive (`adoptFromDrive`) takes that file.
    private func adoptPendingOriginals() async {
        guard signedIn, let drive else { return }
        for doc in library.docs where doc.originalPending == true {
            guard let current = library.doc(doc.id), current.originalPending == true else { continue }
            if await adoptFromDrive(current, files: library.files(for: doc.id), drive: drive) { library.saveNow() }
        }
    }

    /// The same PDF already uploaded by the app (same name, size and md5; imported again, perhaps in another data
    /// container): taken as this document's original instead of a second upload, with the newest notes written on it
    /// when there are none here yet (notes here are never overwritten). False when there is none.
    private func adoptFromDrive(_ doc: Doc, files: DocFiles, drive: DriveClient) async -> Bool {
        let original = files.original
        guard let size = LibraryStore.fileSize(original),
              let md5 = try? await Task.detached(priority: .utility, operation: { try ImportLogic.md5(of: original) }).value else { return false }
        library.update(doc.id) { $0.originalMD5 = md5 }
        guard let found = try? await DriveRecovery.existing(name: doc.name, size: size, md5: md5, drive: drive, scratch: files.dir) else { return false }
        defer { if let payload = found.payload { try? FileManager.default.removeItem(at: payload) } }
        // Never one another document has already (two documents on one file would overwrite each other).
        guard library.doc(anyFileID: found.driveFileID) == nil, library.doc(anyFileID: found.originalCopyID) == nil else { return false }
        library.update(doc.id) {
            $0.driveFileID = found.driveFileID
            $0.originalCopyID = found.originalCopyID
            $0.driveParentID = found.parent
            $0.originalPending = nil
            $0.lastSynced = Date()
        }
        // Notes only under a document nobody writes in: as it is now (the user may have written while Drive was asked),
        // and not open in the reader.
        let current = library.doc(doc.id) ?? doc
        let blank = current.changeCounter == 0 && flushOwner != doc.id
            && !FileManager.default.fileExists(atPath: ReaderStorage.layoutURL(in: files.dir).path)
        if blank, let notes = found.notes, let url = found.payload, let payload = PDFPayload.read(from: url),
           library.doc(anyFileID: notes.id) == nil, await Self.restore(payload, into: files) {
            let seen = try? ImportLogic.md5(of: url)
            library.update(doc.id) {
                $0.annotatedFileID = notes.id
                $0.notesMD5 = seen
                $0.copyInAppFolder = true
                $0.reviewPresets = payload.reviewPresets
                $0.reviewPrompt = payload.reviewPrompt
                $0.lastChanged = Date()
            }
            refreshThumbnail(for: doc.id)
        }
        return true
    }

    /// A new PDF in the library folder `path` in the app's folder when the app knows its folder in Drive, else in the
    /// app's folder `root` itself. A folder the app knew that is gone in Drive (deleted there: 404) is forgotten, the
    /// tree checked at its next run, and the PDF goes into the app's folder; the tree puts it in place later.
    private func create(_ name: String, from file: URL, in path: [String], root: String, drive: DriveClient) async throws -> (DriveFile, String) {
        let place = path.isEmpty ? root : driveTree.knownFolderID(for: path) ?? root
        do {
            return (try await drive.createPDF(name: name, parentID: place, from: file), place)
        } catch DriveError.notFound where place != root {
            driveTree.forgetFolder(path)
            return (try await drive.createPDF(name: name, parentID: root, from: file), root)
        }
    }
}

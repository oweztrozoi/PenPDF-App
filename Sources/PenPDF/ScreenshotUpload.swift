import Foundation

/// Puts the picture of the current page into the Drive folder "PenPDF/_aktuell", with a transcript of
/// the handwriting and a description: `aktuell.png` (and its halves), `aktuell.md`, `aktuell.txt` are
/// always the same files, overwritten each time. What cannot be uploaded right away waits on disk and
/// goes up with the next sync.
@MainActor
final class ScreenshotUploader {
    struct Item: Codable {
        var id = UUID()
        var docID: UUID
        /// The document's name without ending, for the history file.
        var pdfName: String
        var pdfDriveFileID: String
        /// 1-based.
        var page: Int
        var pages: Int
        var date: Date
        var appVersion: String
        var keepHistory: Bool
        /// The part of the page the picture shows, as shares of its height.
        var rowsFrom: Double?
        var rowsTo: Double?
        /// The picture also exists as an upper and a lower half.
        var split: Bool?
        var transcribe: Bool?
        var model: String?
        /// Strength of the transcription; nil in pictures queued before there was a choice.
        var effort: String?

        /// Model and strength the transcript is asked with.
        var choice: ClaudeChoice { ClaudeUse.transcription.valid(model: model, effort: effort) }

        var rows: ClosedRange<Double> {
            let from = min(max(rowsFrom ?? 0, 0), 1), to = min(max(rowsTo ?? 1, 0), 1)
            return from <= to ? from...to : 0...1
        }
    }

    /// The pictures of one press of the button.
    struct Pictures {
        var main: Data
        /// Upper and lower half, when the part shown is higher than wide.
        var halves: (upper: Data, lower: Data)?
        /// What goes to Claude for the transcript, top to bottom; empty when none is wanted.
        var forTranscript: [Data] = []
    }

    enum Transcript: Equatable, Codable {
        case done(Transcription.Result)
        case off
        case failed(Transcription.Failure)

        /// Written by Claude (or turned down after it was asked): kept with the picture until it is up, so that
        /// a failed upload does not have it asked for, and paid for, once more.
        var keep: Bool {
            switch self {
            case .done: return true
            case .off: return false
            case let .failed(failure): return failure.mayHaveCost
            }
        }

        /// Why there is no transcript; nil when there is one.
        var missing: String? {
            switch self {
            case .done: return nil
            case .off: return "ausgeschaltet"
            case let .failed(failure): return failure.reason
            }
        }
    }

    /// Which file in Drive a picture belongs to.
    struct Target {
        var name: String
        var fileID: String
    }

    static let pictureIDKey = "currentPictureFileID"
    static let infoIDKey = "currentInfoFileID"
    static let transcriptIDKey = "currentTranscriptFileID"
    static let upperIDKey = "currentUpperFileID"
    static let lowerIDKey = "currentLowerFileID"

    private let directory: URL
    private var busy = false

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        directory = base.appendingPathComponent("PenPDF/screenshot-queue", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func itemURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).json") }
    private func transcriptURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).transcript") }
    private func fileURL(_ id: UUID, _ part: String) -> URL { directory.appendingPathComponent("\(id.uuidString)\(part).png") }

    /// Waiting pictures, oldest first.
    var pending: [Item] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return names.filter { $0.hasSuffix(".json") }
            .compactMap { try? decoder.decode(Item.self, from: Data(contentsOf: directory.appendingPathComponent($0))) }
            .filter { FileManager.default.fileExists(atPath: fileURL($0.id, "").path) }
            .sorted { $0.date < $1.date }
    }

    func isPending(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: itemURL(id).path) }

    /// Stores the pictures until they are uploaded. Older waiting ones that would only be overwritten
    /// (no history wanted) make way.
    func enqueue(_ item: Item, pictures: Pictures) throws {
        for old in pending where !old.keepHistory { remove(old.id) }
        var item = item
        item.split = pictures.halves != nil
        try pictures.main.write(to: fileURL(item.id, ""), options: .atomic)
        if let halves = pictures.halves {
            try halves.upper.write(to: fileURL(item.id, "-1"), options: .atomic)
            try halves.lower.write(to: fileURL(item.id, "-2"), options: .atomic)
        }
        for (index, picture) in pictures.forTranscript.enumerated() {
            try picture.write(to: fileURL(item.id, "-t\(index)"), options: .atomic)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(item).write(to: itemURL(item.id), options: .atomic)
    }

    private func remove(_ id: UUID) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix(id.uuidString) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// The transcript kept with a waiting picture, if there is one.
    private func keptTranscript(_ id: UUID) -> Transcript? {
        guard let data = try? Data(contentsOf: transcriptURL(id)) else { return nil }
        return try? JSONDecoder().decode(Transcript.self, from: data)
    }

    private func keepTranscript(_ transcript: Transcript, for id: UUID) {
        guard transcript.keep, let data = try? JSONEncoder().encode(transcript) else { return }
        try? data.write(to: transcriptURL(id), options: .atomic)
    }

    private func transcriptPictures(_ id: UUID) -> [Data] {
        var pictures: [Data] = []
        while let data = try? Data(contentsOf: fileURL(id, "-t\(pictures.count)")) { pictures.append(data) }
        return pictures
    }

    /// Moves every file called `name` in the folder to the trash, so that nothing outdated lies around.
    private func discard(_ name: String, in folderID: String, key: String, drive: DriveClient) async throws {
        for file in try await drive.files(inFolder: folderID) where file.name == name {
            do {
                try await drive.trash(fileID: file.id)
            } catch DriveError.notFound {
            } catch let error as DriveError where error.isPermission {
                // Not the app's own file: it stays.
            }
        }
        UserDefaults.standard.removeObject(forKey: key)
    }

    private func put(_ name: String, _ mimeType: String, _ data: Data, in folderID: String, key: String, drive: DriveClient) async throws {
        let defaults = UserDefaults.standard
        let file = try await drive.putFile(name: name, mimeType: mimeType, data: data, folderID: folderID, knownID: defaults.string(forKey: key))
        defaults.set(file.id, forKey: key)
    }

    /// Uploads everything waiting, oldest first; the newest becomes the current picture: first the
    /// picture(s), then the transcript, last `aktuell.txt`, so that the text always points at a complete
    /// state. Throws at the first failure of Drive; what was not uploaded keeps waiting, with the transcript
    /// Claude has written for it (see `Transcript.keep`). A transcript that fails is no failure of the upload:
    /// the picture stays, the text says why, an old transcript is removed.
    ///
    /// `target` names the file with the notes as it is in Drive now; `transcribe` gets the pictures for
    /// Claude. Returns nil when another run is already under way, else what became of the newest
    /// picture's transcript (nil inside when nothing was waiting).
    func flush(drive: DriveClient, target: (UUID) -> Target?,
               transcribe: (Item, [Data]) async -> Transcript) async throws -> Transcript?? {
        guard !busy else { return nil }
        busy = true
        defer { busy = false }
        let items = pending
        guard !items.isEmpty else { return .some(nil) }

        let root = try await drive.ensureFolder(named: Config.appFolderName)
        let folder = try await drive.ensureFolder(named: ScreenshotLogic.folderName, in: root.id)
        var historyFolder: DriveFile?
        var last: Transcript?

        for (index, item) in items.enumerated() {
            let main = try Data(contentsOf: fileURL(item.id, ""))
            if item.keepHistory {
                if historyFolder == nil {
                    historyFolder = try await drive.ensureFolder(named: ScreenshotLogic.historyFolderName, in: folder.id)
                }
                if let history = historyFolder {
                    let name = ScreenshotLogic.historyName(pdfName: item.pdfName, page: item.page, date: item.date)
                    // A retry after a half-finished run must not leave the same picture twice.
                    if try await drive.findFile(named: name, inFolder: history.id) == nil {
                        _ = try await drive.createFile(name: name, mimeType: "image/png", parentID: history.id, data: main)
                    }
                }
            }
            if index == items.count - 1 {
                // 1. The picture(s).
                try await put(ScreenshotLogic.pictureName, "image/png", main, in: folder.id, key: Self.pictureIDKey, drive: drive)
                let upper = try? Data(contentsOf: fileURL(item.id, "-1")), lower = try? Data(contentsOf: fileURL(item.id, "-2"))
                if item.split == true, let upper, let lower {
                    try await put(ScreenshotLogic.upperName, "image/png", upper, in: folder.id, key: Self.upperIDKey, drive: drive)
                    try await put(ScreenshotLogic.lowerName, "image/png", lower, in: folder.id, key: Self.lowerIDKey, drive: drive)
                } else {
                    try await discard(ScreenshotLogic.upperName, in: folder.id, key: Self.upperIDKey, drive: drive)
                    try await discard(ScreenshotLogic.lowerName, in: folder.id, key: Self.lowerIDKey, drive: drive)
                }
                let split = item.split == true && upper != nil && lower != nil

                // 2. The transcript.
                let place = target(item.docID) ?? Target(name: "\(item.pdfName).pdf", fileID: item.pdfDriveFileID)
                var model = item.choice.model
                var transcript = Transcript.off
                if item.transcribe == true {
                    if let kept = keptTranscript(item.id) {
                        // Written in a run whose upload failed: not asked for again.
                        transcript = kept
                    } else {
                        let pictures = transcriptPictures(item.id)
                        transcript = await transcribe(item, pictures.isEmpty ? [main] : pictures)
                        keepTranscript(transcript, for: item.id)
                    }
                }
                if case let .done(result) = transcript {
                    // The model that wrote it, as the API names it; both files say the same.
                    if !result.model.isEmpty { model = result.model }
                    let text = Transcription.document(pdfName: place.name, pdfDriveFileID: place.fileID, page: item.page, pages: item.pages,
                                                      date: item.date, model: model,
                                                      appVersion: item.appVersion, text: result.text)
                    try await put(ScreenshotLogic.transcriptName, "text/markdown", Data(text.utf8), in: folder.id, key: Self.transcriptIDKey, drive: drive)
                } else {
                    try await discard(ScreenshotLogic.transcriptName, in: folder.id, key: Self.transcriptIDKey, drive: drive)
                }

                // 3. Last, the description.
                let info = ScreenshotLogic.info(pdfName: place.name, pdfDriveFileID: place.fileID, page: item.page, pages: item.pages,
                                                date: item.date, appVersion: item.appVersion, pictures: split ? 2 : 1, rows: item.rows,
                                                transcript: transcript.missing, model: item.transcribe == true ? model : "")
                try await put(ScreenshotLogic.infoName, "text/plain", Data(info.utf8), in: folder.id, key: Self.infoIDKey, drive: drive)
                last = transcript
            }
            remove(item.id)
        }

        if let history = historyFolder {
            // Only the app's own pictures lie here; older ones than the newest ten go to the Drive trash.
            let pictures = try await drive.files(inFolder: history.id)
            for file in ScreenshotLogic.surplus(pictures) {
                try? await drive.trash(fileID: file.id)
            }
        }
        return .some(last)
    }
}

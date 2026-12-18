// DriveClient.swift
//
// Google Drive v3 REST client for PenPDF: browsing (My Drive, shared drives, shared with me, search, recent PDFs),
// metadata, streamed downloads and resumable uploads. Pure Foundation, so it builds on iOS and on Linux.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Models

/// A Drive file or folder. Shortcuts are resolved: `id` and `mimeType` are those of the target, `shortcutID` is the
/// shortcut's own ID (nil for ordinary items). `name`, `parents` and `modifiedTime` stay the shortcut's.
struct DriveFile: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var mimeType: String
    var parents: [String]?
    var modifiedTime: Date?
    var size: Int64? // Drive sends it as a string
    var driveId: String?
    var shortcutID: String? = nil
    /// The user's own (nil in shared drives, where Drive does not tell).
    var ownedByMe: Bool? = nil
    /// Drive's MD5 of the content (nil for folders and Google documents): tells whether a file changed since.
    var md5Checksum: String? = nil

    static let folderMimeType = "application/vnd.google-apps.folder"
    static let pdfMimeType = "application/pdf"
    static let shortcutMimeType = "application/vnd.google-apps.shortcut"

    var isFolder: Bool { mimeType == Self.folderMimeType }
    var isPDF: Bool { mimeType == Self.pdfMimeType }
}

/// A shared drive. Its `id` is also the folder ID of its root, usable with `DriveClient.list(folderID:)`.
struct SharedDrive: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
}

// Codable is written by hand (in an extension, so the memberwise initializer stays available) to read Drive's
// JSON directly: `size` is a string, `modifiedTime` is RFC 3339, shortcuts carry `shortcutDetails`. Encoding uses
// the same format and is lossless for millisecond timestamps, so persisted copies decode to equal values.
extension DriveFile {
    private enum CodingKeys: String, CodingKey {
        case id, name, mimeType, parents, modifiedTime, size, driveId, shortcutID, shortcutDetails, ownedByMe, md5Checksum
    }

    private struct ShortcutDetails: Decodable {
        var targetId: String?
        var targetMimeType: String?
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var id = try container.decode(String.self, forKey: .id)
        var mimeType = try container.decodeIfPresent(String.self, forKey: .mimeType) ?? ""
        var shortcutID = try container.decodeIfPresent(String.self, forKey: .shortcutID)
        if mimeType == Self.shortcutMimeType,
           let details = try? container.decodeIfPresent(ShortcutDetails.self, forKey: .shortcutDetails),
           let targetID = details.targetId, !targetID.isEmpty {
            shortcutID = id
            id = targetID
            mimeType = details.targetMimeType ?? mimeType
        }
        self.init(
            id: id,
            name: try container.decodeIfPresent(String.self, forKey: .name) ?? "",
            mimeType: mimeType,
            parents: try container.decodeIfPresent([String].self, forKey: .parents),
            modifiedTime: Self.decodeDate(container, forKey: .modifiedTime),
            size: Self.decodeInt64(container, forKey: .size),
            driveId: try container.decodeIfPresent(String.self, forKey: .driveId),
            shortcutID: shortcutID,
            ownedByMe: try? container.decodeIfPresent(Bool.self, forKey: .ownedByMe),
            md5Checksum: (try? container.decodeIfPresent(String.self, forKey: .md5Checksum)) ?? nil
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(mimeType, forKey: .mimeType)
        try container.encodeIfPresent(parents, forKey: .parents)
        try container.encodeIfPresent(modifiedTime.map(RFC3339.string(from:)), forKey: .modifiedTime)
        try container.encodeIfPresent(size.map { String($0) }, forKey: .size)
        try container.encodeIfPresent(driveId, forKey: .driveId)
        try container.encodeIfPresent(shortcutID, forKey: .shortcutID)
        try container.encodeIfPresent(ownedByMe, forKey: .ownedByMe)
        try container.encodeIfPresent(md5Checksum, forKey: .md5Checksum)
    }

    /// RFC 3339 string; for values written by other encoders also whatever the decoder's date strategy reads.
    private static func decodeDate(_ container: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> Date? {
        if let string = try? container.decodeIfPresent(String.self, forKey: key) {
            return RFC3339.date(from: string)
        }
        return try? container.decodeIfPresent(Date.self, forKey: key)
    }

    /// Accepts a decimal string (as Drive sends it) or a number.
    private static func decodeInt64(_ container: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> Int64? {
        if let string = try? container.decodeIfPresent(String.self, forKey: key) {
            return Int64(string)
        }
        return try? container.decodeIfPresent(Int64.self, forKey: key)
    }
}

extension DriveFile {
    /// RFC 3339 timestamps as used by Drive ("2024-01-15T10:30:45.123Z"). Hand-written so that parsing and formatting
    /// behave identically on every platform and round-trip exactly at millisecond precision.
    enum RFC3339 {
        static func date(from string: String) -> Date? {
            let b = Array(string.utf8)
            func digits(_ start: Int, _ count: Int) -> Int? {
                guard start >= 0, start + count <= b.count else { return nil }
                var value = 0
                for i in start..<(start + count) {
                    guard b[i] >= 48, b[i] <= 57 else { return nil }
                    value = value * 10 + Int(b[i] - 48)
                }
                return value
            }
            func byte(_ index: Int, _ allowed: String) -> Bool {
                index < b.count && allowed.utf8.contains(b[index])
            }
            guard let year = digits(0, 4), byte(4, "-"), let month = digits(5, 2), byte(7, "-"),
                  let day = digits(8, 2), byte(10, "Tt "), let hour = digits(11, 2), byte(13, ":"),
                  let minute = digits(14, 2), byte(16, ":"), let second = digits(17, 2),
                  (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second <= 60
            else { return nil }

            var index = 19
            var nanoseconds = 0
            if byte(index, ".") {
                index += 1
                var count = 0
                while index < b.count, b[index] >= 48, b[index] <= 57 {
                    if count < 9 {
                        nanoseconds = nanoseconds * 10 + Int(b[index] - 48)
                        count += 1
                    }
                    index += 1
                }
                guard count > 0 else { return nil }
                for _ in count..<9 { nanoseconds *= 10 }
            }

            var offset = 0
            if byte(index, "Zz") {
                index += 1
            } else if byte(index, "+-"), let offsetHours = digits(index + 1, 2), byte(index + 3, ":"),
                      let offsetMinutes = digits(index + 4, 2) {
                offset = (offsetHours * 60 + offsetMinutes) * 60 * (b[index] == UInt8(ascii: "-") ? -1 : 1)
                index += 6
            } else {
                return nil
            }
            guard index == b.count else { return nil }

            let seconds = daysFromCivil(year, month, day) * 86_400 + hour * 3_600 + minute * 60 + second - offset
            return Date(timeIntervalSince1970: Double(seconds) + Double(nanoseconds) / 1_000_000_000)
        }

        /// UTC with milliseconds, e.g. "2024-01-15T10:30:45.123Z".
        static func string(from date: Date) -> String {
            let milliseconds = Int64((date.timeIntervalSince1970 * 1000).rounded())
            var seconds = milliseconds / 1000
            var millis = milliseconds % 1000
            if millis < 0 {
                millis += 1000
                seconds -= 1
            }
            var days = seconds / 86_400
            var secondOfDay = seconds % 86_400
            if secondOfDay < 0 {
                secondOfDay += 86_400
                days -= 1
            }
            let (year, month, day) = civilFromDays(Int(days))
            func pad(_ value: Int64, _ width: Int) -> String {
                let text = String(value)
                return String(repeating: "0", count: max(0, width - text.count)) + text
            }
            return "\(pad(Int64(year), 4))-\(pad(Int64(month), 2))-\(pad(Int64(day), 2))T"
                + "\(pad(secondOfDay / 3600, 2)):\(pad(secondOfDay % 3600 / 60, 2)):\(pad(secondOfDay % 60, 2))"
                + ".\(pad(millis, 3))Z"
        }

        /// Days since 1970-01-01 in the proleptic Gregorian calendar (H. Hinnant's algorithm).
        private static func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
            let y = month <= 2 ? year - 1 : year
            let era = (y >= 0 ? y : y - 399) / 400
            let yearOfEra = y - era * 400
            let dayOfYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
            let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
            return era * 146_097 + dayOfEra - 719_468
        }

        private static func civilFromDays(_ days: Int) -> (Int, Int, Int) {
            let z = days + 719_468
            let era = (z >= 0 ? z : z - 146_096) / 146_097
            let dayOfEra = z - era * 146_097
            let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
            let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
            let mp = (5 * dayOfYear + 2) / 153
            let day = dayOfYear - (153 * mp + 2) / 5 + 1
            let month = mp < 10 ? mp + 3 : mp - 9
            let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
            return (year, month, day)
        }
    }
}

/// A resumable upload begun and not finished: Drive keeps its session URI for a week
/// (developers.google.com/workspace/drive/api/guides/manage-uploads), so a later run goes on where it broke off.
struct UploadSession: Codable, Equatable, Sendable {
    var url: URL
    var size: Int64
    var started: Date

    /// Used for less than Drive keeps it, so that it does not run out in the middle.
    static let lifetime: TimeInterval = 6 * 86_400
}

// MARK: - Client

/// Drive v3 client. Thread-safe; every call fetches a valid access token from `GoogleAuth`, refreshes once after a
/// 401, and retries 429/5xx and rate-limit 403 answers with exponential backoff.
final class DriveClient: @unchecked Sendable {
    /// Base URLs, injectable for tests against a mock server.
    struct Endpoints: Sendable {
        var api: URL
        var upload: URL

        static let production = Endpoints(
            api: URL(string: "https://www.googleapis.com/drive/v3")!,
            upload: URL(string: "https://www.googleapis.com/upload/drive/v3")!
        )
    }

    /// Backoff for 429, 5xx and rate-limit 403 answers (and interrupted uploads).
    struct RetryPolicy: Sendable {
        /// Total attempts per request, including the first.
        var maxAttempts: Int
        /// Delay before the first retry; doubled for every further one, plus up to `baseDelay` of jitter.
        var baseDelay: TimeInterval
        var maxDelay: TimeInterval

        static let `default` = RetryPolicy(maxAttempts: 5, baseDelay: 1, maxDelay: 32)
    }

    static let fileFields = "id,name,mimeType,parents,modifiedTime,size,driveId,trashed,ownedByMe,md5Checksum,shortcutDetails(targetId,targetMimeType)"
    /// Maximum number of results of `search(_:)`.
    static let searchLimit = 300

    let auth: GoogleAuth
    let session: URLSession
    let endpoints: Endpoints
    let retryPolicy: RetryPolicy

    private let lock = NSLock()
    /// Shared drives the user is a member of (from `sharedDrives()`).
    private var memberDrives: Set<String> = []
    /// Folder ID -> ID of the shared drive containing it, "" for My Drive (from listings), to pick `corpora`.
    private var folderDrives: [String: String] = [:]

    init(
        auth: GoogleAuth,
        session: URLSession = .shared,
        endpoints: Endpoints = .production,
        retryPolicy: RetryPolicy = .default
    ) {
        self.auth = auth
        self.session = session
        self.endpoints = endpoints
        self.retryPolicy = retryPolicy
    }

    // MARK: Browsing

    func accountEmail() async throws -> String {
        struct About: Decodable {
            struct User: Decodable { var emailAddress: String? }
            var user: User?
        }
        let about = try await getJSON(About.self, from: apiURL("about", query: [("fields", "user(emailAddress)")]))
        guard let email = about.user?.emailAddress, !email.isEmpty else { throw DriveError.invalidResponse }
        return email
    }

    /// Folders, PDFs and shortcuts to them in `folderID` ("root" for My Drive, or a shared drive's ID), all pages,
    /// folders first, then by name.
    func list(folderID: String) async throws -> [DriveFile] {
        let query = "'\(Self.escape(folderID))' in parents and trashed = false and \(Self.browsableTypes)"
        let files = try await listFiles(query: query, corpus: corpus(forFolder: folderID))
        remember(files)
        return Self.browsable(files)
    }

    /// Folders and PDFs (and shortcuts to them) that others shared with the user.
    func sharedWithMe() async throws -> [DriveFile] {
        let query = "sharedWithMe = true and trashed = false and \(Self.browsableTypes)"
        let files = try await listFiles(query: query, corpus: [("corpora", "user")])
        remember(files)
        return Self.browsable(files)
    }

    func sharedDrives() async throws -> [SharedDrive] {
        struct DriveList: Decodable {
            var nextPageToken: String?
            var drives: [SharedDrive]?
        }
        var drives: [SharedDrive] = []
        var pageToken: String?
        var seenTokens = Set<String>()
        repeat {
            var items = [("pageSize", "100"), ("fields", "nextPageToken,drives(id,name)")]
            if let pageToken { items.append(("pageToken", pageToken)) }
            let page = try await getJSON(DriveList.self, from: apiURL("drives", query: items))
            drives += page.drives ?? []
            pageToken = Self.nextToken(page.nextPageToken, seen: &seenTokens)
        } while pageToken != nil
        withLock { memberDrives.formUnion(drives.map(\.id)) }
        return drives.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The most recently viewed (then modified) PDFs, across My Drive, shared drives and shared files.
    func recentPDFs(limit: Int) async throws -> [DriveFile] {
        guard limit > 0 else { return [] }
        let query = "mimeType = '\(DriveFile.pdfMimeType)' and trashed = false"
        return try await listFiles(
            query: query,
            corpus: [("corpora", "allDrives")],
            orderBy: "viewedByMeTime desc,modifiedTime desc",
            pageSize: min(limit, 1000),
            limit: limit
        )
    }

    /// Folders and PDFs whose name contains `text` (at most `searchLimit`), folders first, then by name.
    func search(_ text: String) async throws -> [DriveFile] {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        let query = "name contains '\(Self.escape(needle))' and trashed = false and \(Self.browsableTypes)"
        let files = try await listFiles(
            query: query, corpus: [("corpora", "allDrives")], pageSize: 100, limit: Self.searchLimit
        )
        remember(files)
        return Self.browsable(files)
    }

    /// Throws `.notFound` on 404 and when the file is in the trash.
    func metadata(fileID: String) async throws -> DriveFile {
        let url = apiURL("files", fileID, query: [("fields", Self.fileFields), ("supportsAllDrives", "true")])
        let reply = try await perform { token in
            try await GoogleAuth.HTTP.data(for: self.authorizedRequest(url, token: token), session: self.session)
        }
        let file = try Self.liveFile(from: reply.data)
        remember([file])
        return file
    }

    /// Exact name match among the non-trashed PDFs of the user's own directly in `parentID` (the most recently
    /// modified one if there are several); used to re-adopt an existing annotated copy instead of creating duplicates.
    /// What others own (a classmate's copy with notes beside a shared original) is never taken.
    func findPDF(named name: String, inFolder parentID: String) async throws -> DriveFile? {
        try await findPDFs(named: name, inFolder: parentID).first
    }

    /// All of them, newest first: several files may carry one name (a PDF imported again and again), and which one is
    /// meant is for the caller to tell by content (PDFPayload, md5), never by the name alone.
    func findPDFs(named name: String, inFolder parentID: String) async throws -> [DriveFile] {
        let query = "'\(Self.escape(parentID))' in parents and name = '\(Self.escape(name))'"
            + " and mimeType = '\(DriveFile.pdfMimeType)' and trashed = false"
        let files = try await listFiles(
            query: query, corpus: corpus(forFolder: parentID), orderBy: "modifiedTime desc", pageSize: 100
        )
        return Self.newestFirst(files.filter { $0.name == name && $0.isPDF && $0.shortcutID == nil && $0.ownedByMe == true })
    }

    /// Newest first by modifiedTime, the ID breaking ties: the same order whatever order Drive answers in.
    static func newestFirst(_ files: [DriveFile]) -> [DriveFile] {
        files.sorted { ($0.modifiedTime ?? .distantPast, $0.id) > ($1.modifiedTime ?? .distantPast, $1.id) }
    }

    /// The non-trashed PDFs of exactly this name anywhere in My Drive that the user owns, newest first: a copy with
    /// notes the app sorted into a folder of its own (DriveTree.swift). Copies others shared with the user are left out.
    func findPDFs(named name: String) async throws -> [DriveFile] {
        let query = "name = '\(Self.escape(name))' and mimeType = '\(DriveFile.pdfMimeType)' and trashed = false"
        let files = try await listFiles(query: query, corpus: [("corpora", "user")], orderBy: "modifiedTime desc", pageSize: 100, limit: 100)
        return Self.newestFirst(files.filter { $0.name == name && $0.isPDF && $0.shortcutID == nil && $0.ownedByMe == true })
    }

    /// How much the user's Drive holds and may hold (bytes); `limit` nil for unlimited storage. Drive's `about`
    /// tells it as strings (developers.google.com/workspace/drive/api/reference/rest/v3/about).
    func storageQuota() async throws -> DriveQuota {
        struct About: Decodable {
            struct Quota: Decodable { var limit: String?; var usage: String? }
            var storageQuota: Quota?
        }
        let about = try await getJSON(About.self, from: apiURL("about", query: [("fields", "storageQuota(limit,usage)")]))
        guard let quota = about.storageQuota else { throw DriveError.invalidResponse }
        return DriveQuota(limit: quota.limit.flatMap { Int64($0) }, usage: quota.usage.flatMap { Int64($0) } ?? 0)
    }

    /// The same client on a connection of its own that never uses mobile data or Low Data Mode (the system then
    /// refuses with a network error, at once): for the large uploads that may wait for Wi-Fi.
    func unmetered() -> DriveClient {
#if os(iOS)
        let configuration = URLSessionConfiguration.default
        configuration.allowsExpensiveNetworkAccess = false
        configuration.allowsConstrainedNetworkAccess = false
        configuration.waitsForConnectivity = false
        return DriveClient(auth: auth, session: URLSession(configuration: configuration), endpoints: endpoints, retryPolicy: retryPolicy)
#else
        return self
#endif
    }

    /// Folders at the top of My Drive being looked up or made (`ensureFolder`), per account's endpoint and name: calls at
    /// once (the sync, the configuration, the stickers, the tree) share one lookup and never make the folder twice.
    /// Shared by every client (`unmetered()` makes another one).
    private static let folderLock = NSLock()
    private static var folderTasks: [String: Task<DriveFile, Error>] = [:]

    /// The folder with this name at the top of My Drive; created when there is none. One lookup at a time per name.
    func ensureFolder(named name: String) async throws -> DriveFile {
        let key = endpoints.api.absoluteString + "|" + name
        let (task, mine) = folderTask(key) { try await self.lookUpOrMakeFolder(named: name) }
        defer { if mine { Self.endFolderTask(key) } }
        return try await task.value
    }

    /// The lookup under way for `key`, else a new one (`mine`: this call removes it when done).
    private func folderTask(_ key: String, _ work: @escaping @Sendable () async throws -> DriveFile) -> (Task<DriveFile, Error>, Bool) {
        Self.folderLock.lock()
        defer { Self.folderLock.unlock() }
        if let running = Self.folderTasks[key] { return (running, false) }
        let task = Task { try await work() }
        Self.folderTasks[key] = task
        return (task, true)
    }

    private static func endFolderTask(_ key: String) {
        folderLock.lock()
        folderTasks[key] = nil
        folderLock.unlock()
    }

    private func lookUpOrMakeFolder(named name: String) async throws -> DriveFile {
        let query = "'root' in parents and name = '\(Self.escape(name))'"
            + " and mimeType = '\(DriveFile.folderMimeType)' and trashed = false"
        let found = try await listFiles(query: query, corpus: corpus(forFolder: "root"), orderBy: "createdTime", pageSize: 10)
        if let folder = found.first(where: { $0.name == name && $0.isFolder && $0.shortcutID == nil }) { return folder }

        struct NewFolder: Encodable { var name: String; var mimeType: String; var parents: [String] }
        let body = try JSONEncoder().encode(NewFolder(name: name, mimeType: DriveFile.folderMimeType, parents: ["root"]))
        let url = apiURL("files", query: [("supportsAllDrives", "true"), ("fields", Self.fileFields)])
        let reply = try await perform { token in
            var request = self.authorizedRequest(url, method: "POST", token: token)
            request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            return try await GoogleAuth.HTTP.data(for: request, session: self.session)
        }
        guard let folder = try? JSONDecoder().decode(DriveFile.self, from: reply.data) else { throw DriveError.invalidResponse }
        return folder
    }

    // MARK: Transfers

    /// Downloads the content (`alt=media`) to a temporary file next to `destination` and then atomically renames it
    /// into place, replacing an existing file. `progress` receives monotonic fractions 0...1 on an arbitrary
    /// thread; it only advances between 0 and 1 when the server announces the length.
    func download(fileID: String, to destination: URL, progress: (@Sendable (Double) -> Void)?) async throws {
        try GoogleAuth.HTTP.checkCancellation()
        let url = apiURL("files", fileID, query: [("alt", "media"), ("supportsAllDrives", "true")])
        let fileManager = FileManager.default
        let directory = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        // Same directory, so the final rename stays on one volume and is atomic.
        let staging = directory.appendingPathComponent(".drive-download-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: staging) }

        let relay = progress.map(ProgressRelay.init)
        relay?.report(0)
        // 1 is only reported once the file is in place. (Byte counters come from the URLSession task: Darwin updates
        // them during the transfer, swift-corelibs-foundation does not for download tasks, so Linux sees 0 and 1.)
        let byteProgress: (@Sendable (Int64, Int64) -> Void)? = relay.map { relay in
            { @Sendable received, expected in
                if expected > 0 { relay.report(min(Double(received) / Double(expected), 0.99)) }
            }
        }
        _ = try await perform { token in
            try await GoogleAuth.HTTP.download(
                for: self.authorizedRequest(url, token: token),
                session: self.session,
                movingTo: staging,
                progress: byteProgress
            )
        }
        try GoogleAuth.HTTP.checkCancellation()
        guard rename(staging.path, destination.path) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: destination.path])
        }
        relay?.report(1)
    }

    /// Creates a new PDF in `parentID` (My Drive's root when nil) with a resumable upload streamed from disk.
    func createPDF(name: String, parentID: String?, from fileURL: URL) async throws -> DriveFile {
        let metadata = UploadMetadata(name: name, mimeType: DriveFile.pdfMimeType, parents: parentID.map { [$0] })
        return try await resumableUpload(method: "POST", url: uploadURL("files", query: uploadQuery), metadata: metadata, from: fileURL)
    }

    /// Replaces the content of an existing file, keeping its ID (and thus its Drive link).
    /// Throws `.notFound` if the file is gone or in the trash.
    func updatePDF(fileID: String, from fileURL: URL) async throws -> DriveFile {
        // Drive would happily update a trashed file, so check first.
        _ = try await metadata(fileID: fileID)
        return try await resumableUpload(
            method: "PATCH", url: uploadURL("files", fileID, query: uploadQuery), metadata: UploadMetadata(), from: fileURL
        )
    }

    /// Moves a file to the Drive trash (recoverable there for 30 days). With the app's scopes Google only allows
    /// this for files the app created itself, so it cannot hit the user's own documents.
    func trash(fileID: String) async throws {
        let url = apiURL("files", fileID, query: [("supportsAllDrives", "true"), ("fields", "id")])
        _ = try await perform { token in
            var request = self.authorizedRequest(url, method: "PATCH", token: token)
            request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(#"{"trashed":true}"#.utf8)
            return try await GoogleAuth.HTTP.data(for: request, session: self.session)
        }
    }

    /// Moves a file into another folder. Like every write, Google allows it only for files the app created.
    func move(fileID: String, to folderID: String) async throws {
        let current = try await metadata(fileID: fileID).parents ?? []
        if current == [folderID] { return }
        var query = [("supportsAllDrives", "true"), ("fields", "id"), ("addParents", folderID)]
        let old = current.filter { $0 != folderID }
        if !old.isEmpty { query.append(("removeParents", old.joined(separator: ","))) }
        let url = apiURL("files", fileID, query: query)
        _ = try await perform { token in
            var request = self.authorizedRequest(url, method: "PATCH", token: token)
            request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("{}".utf8)
            return try await GoogleAuth.HTTP.data(for: request, session: self.session)
        }
    }

    // MARK: - Request machinery

    private func authorizedRequest(_ url: URL, method: String = "GET", token: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// Runs `exchange` with a valid access token. On 401: invalidate, refresh once, retry once (a second 401 means
    /// the grant is unusable: `.authExpired`). On 429, 5xx and rate-limit 403: exponential backoff. 404 becomes
    /// `.notFound`, other non-2xx answers `.http` with Google's message. Returns only 2xx replies.
    private func perform(
        _ exchange: (_ accessToken: String) async throws -> GoogleAuth.HTTP.Reply
    ) async throws -> GoogleAuth.HTTP.Reply {
        var attempt = 1
        var refreshedAfter401 = false
        while true {
            try GoogleAuth.HTTP.checkCancellation()
            let token = try await auth.validAccessToken()
            let reply = try await exchange(token)
            let status = reply.status
            if (200..<300).contains(status) { return reply }
            if status == 401 {
                guard !refreshedAfter401 else { throw DriveError.authExpired }
                refreshedAfter401 = true
                auth.invalidateAccessToken(token)
                continue
            }
            if status == 404 { throw DriveError.notFound }
            let info = GoogleAuth.HTTP.errorInfo(from: reply.data)
            if Self.isRetryable(status: status, info: info), attempt < retryPolicy.maxAttempts {
                try await backoff(attempt: attempt, reply: reply)
                attempt += 1
                continue
            }
            throw DriveError.http(status: status, message: info.message ?? "", reason: info.reasons.first ?? "")
        }
    }

    private static func isRetryable(status: Int, info: GoogleAuth.HTTP.ErrorInfo) -> Bool {
        if status == 429 || (500...599).contains(status) { return true }
        guard status == 403 else { return false }
        let rateLimitReasons: Set<String> = ["rateLimitExceeded", "userRateLimitExceeded", "RATE_LIMIT_EXCEEDED"]
        return info.reasons.contains { rateLimitReasons.contains($0) }
    }

    /// Sleeps before retry number `attempt` (1-based): baseDelay * 2^(attempt-1) plus jitter, capped at maxDelay,
    /// at least as long as a `Retry-After` header asks (also capped).
    private func backoff(attempt: Int, reply: GoogleAuth.HTTP.Reply?) async throws {
        let exponential = retryPolicy.baseDelay * Double(1 << min(max(attempt - 1, 0), 16))
        var delay = min(retryPolicy.maxDelay, exponential + Double.random(in: 0...max(retryPolicy.baseDelay, 0)))
        if let header = reply?.header("Retry-After"),
           let seconds = TimeInterval(header.trimmingCharacters(in: .whitespaces)) {
            delay = max(delay, min(seconds, retryPolicy.maxDelay))
        }
        do {
            try await Task.sleep(nanoseconds: UInt64(max(delay, 0) * 1_000_000_000))
        } catch {
            throw DriveError.cancelled
        }
    }

    private func getJSON<T: Decodable>(_ type: T.Type, from url: URL) async throws -> T {
        let reply = try await perform { token in
            try await GoogleAuth.HTTP.data(for: self.authorizedRequest(url, token: token), session: self.session)
        }
        do {
            return try JSONDecoder().decode(T.self, from: reply.data)
        } catch {
            throw DriveError.invalidResponse
        }
    }

    private func apiURL(_ path: String..., query: [(String, String)]) -> URL {
        var url = endpoints.api
        for component in path { url.appendPathComponent(component) }
        return GoogleAuth.HTTP.url(url, query: query)
    }

    private func uploadURL(_ path: String..., query: [(String, String)]) -> URL {
        var url = endpoints.upload
        for component in path { url.appendPathComponent(component) }
        return GoogleAuth.HTTP.url(url, query: query)
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: Listing helpers

    private static let browsableTypes = "(mimeType = '\(DriveFile.folderMimeType)' or mimeType = '\(DriveFile.pdfMimeType)'"
        + " or mimeType = '\(DriveFile.shortcutMimeType)')"

    /// Escapes a string literal for Drive's query language.
    static func escape(_ literal: String) -> String {
        literal.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
    }

    private func listFiles(
        query: String,
        corpus: [(String, String)],
        orderBy: String? = nil,
        pageSize: Int = 1000,
        limit: Int = .max
    ) async throws -> [DriveFile] {
        struct FileList: Decodable {
            var nextPageToken: String?
            var files: [DriveFile]?
        }
        var files: [DriveFile] = []
        var pageToken: String?
        var seenTokens = Set<String>()
        repeat {
            var items = [
                ("q", query),
                ("fields", "nextPageToken,files(\(Self.fileFields))"),
                ("pageSize", String(pageSize)),
                ("supportsAllDrives", "true"),
                ("includeItemsFromAllDrives", "true"),
            ] + corpus
            if let orderBy { items.append(("orderBy", orderBy)) }
            if let pageToken { items.append(("pageToken", pageToken)) }
            let page = try await getJSON(FileList.self, from: apiURL("files", query: items))
            files += page.files ?? []
            pageToken = Self.nextToken(page.nextPageToken, seen: &seenTokens)
        } while pageToken != nil && files.count < limit
        return files.count > limit ? Array(files.prefix(limit)) : files
    }

    /// `listFiles` for other answers than `DriveFile` (DriveTree.swift), with the fields asked for.
    private func listItems<T: Decodable>(_ type: T.Type, query: String, fields: String, corpus: [(String, String)],
                                         orderBy: String? = nil) async throws -> [T] {
        var items: [T] = []
        var pageToken: String?
        var seenTokens = Set<String>()
        repeat {
            var query = [("q", query), ("fields", "nextPageToken,files(\(fields))"), ("pageSize", "1000"),
                         ("supportsAllDrives", "true"), ("includeItemsFromAllDrives", "true")] + corpus
            if let orderBy { query.append(("orderBy", orderBy)) }
            if let pageToken { query.append(("pageToken", pageToken)) }
            let page = try await getJSON(DrivePage<T>.self, from: apiURL("files", query: query))
            items += page.files ?? []
            pageToken = Self.nextToken(page.nextPageToken, seen: &seenTokens)
        } while pageToken != nil
        return items
    }

    /// Sends a JSON body (POST, PATCH) and reads the answer.
    private func sendJSON<T: Decodable>(_ type: T.Type, to url: URL, method: String, body: Data) async throws -> T {
        let reply = try await perform { token in
            var request = self.authorizedRequest(url, method: method, token: token)
            request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            return try await GoogleAuth.HTTP.data(for: request, session: self.session)
        }
        guard let value = try? JSONDecoder().decode(T.self, from: reply.data) else { throw DriveError.invalidResponse }
        return value
    }

    /// The next page token, or nil at the end (or if the server repeats a token, to never loop forever).
    private static func nextToken(_ token: String?, seen: inout Set<String>) -> String? {
        guard let token, !token.isEmpty, seen.insert(token).inserted else { return nil }
        return token
    }

    /// `corpora` for listing a folder's children: "user" for My Drive, "drive" for a shared drive the user is a
    /// member of; otherwise (unknown folders, folders shared out of other people's shared drives) no corpora, so that
    /// Drive derives it from the parent filter.
    private func corpus(forFolder folderID: String) -> [(String, String)] {
        if folderID == "root" { return [("corpora", "user")] }
        let driveID: String? = withLock {
            if memberDrives.contains(folderID) { return folderID }
            guard let known = folderDrives[folderID] else { return nil }
            return known.isEmpty || memberDrives.contains(known) ? known : nil
        }
        switch driveID {
        case .none: return []
        case .some(""): return [("corpora", "user")]
        case .some(let driveID): return [("corpora", "drive"), ("driveId", driveID)]
        }
    }

    /// Remembers which drive folders live in, for `corpus(forFolder:)`. Shortcut targets are skipped: their drive is
    /// not known from the shortcut.
    private func remember(_ files: [DriveFile]) {
        withLock {
            for file in files where file.isFolder && file.shortcutID == nil {
                folderDrives[file.id] = file.driveId ?? ""
            }
        }
    }

    /// Only folders and PDFs (shortcuts resolved), each ID once (a real item wins over a shortcut to it),
    /// folders first, then by name (localized, case-insensitive).
    private static func browsable(_ files: [DriveFile]) -> [DriveFile] {
        var seen = Set<String>()
        let candidates = files.filter { $0.shortcutID == nil } + files.filter { $0.shortcutID != nil }
        let unique = candidates.filter { ($0.isFolder || $0.isPDF) && seen.insert($0.id).inserted }
        return unique.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            let order = a.name.localizedCaseInsensitiveCompare(b.name)
            if order != .orderedSame { return order == .orderedAscending }
            return a.id < b.id
        }
    }

    private struct TrashFlag: Decodable {
        var trashed: Bool?
    }

    /// Decodes a file resource and treats trashed files as missing.
    private static func liveFile(from data: Data) throws -> DriveFile {
        let decoder = JSONDecoder()
        guard let file = try? decoder.decode(DriveFile.self, from: data) else { throw DriveError.invalidResponse }
        if (try? decoder.decode(TrashFlag.self, from: data))?.trashed == true { throw DriveError.notFound }
        return file
    }

    // MARK: Resumable upload

    private struct UploadMetadata: Encodable {
        var name: String?
        var mimeType: String?
        var parents: [String]?
        /// Private to the app; marks a copy of an original with the original's ID (DriveTree.swift).
        var appProperties: [String: String]?
    }

    /// The upload session URI expired or was dropped (404/410): start a new session.
    private struct UploadSessionExpired: Error {}

    private var uploadQuery: [(String, String)] {
        [("uploadType", "resumable"), ("supportsAllDrives", "true"), ("fields", Self.fileFields)]
    }

    /// `resume`: a session begun earlier for this file (same size, less than `UploadSession.lifetime` old) is asked how
    /// far it got and goes on from there; `began` is told of every session begun, to keep it for a later run.
    private func resumableUpload(method: String, url: URL, metadata: UploadMetadata, from fileURL: URL,
                                 resume: UploadSession? = nil, began: (@Sendable (UploadSession) async -> Void)? = nil) async throws -> DriveFile {
        let size = try Self.fileSize(of: fileURL)
        let body = try JSONEncoder().encode(metadata)
        var restarts = 0
        var current = resume.flatMap { $0.size == size && Date().timeIntervalSince($0.started) < UploadSession.lifetime ? $0.url : nil }
        while true {
            let resuming = current != nil
            let sessionURL: URL
            if let current {
                sessionURL = current
            } else {
                sessionURL = try await startUploadSession(method: method, url: url, metadata: body, size: size)
                await began?(UploadSession(url: sessionURL, size: size, started: Date()))
            }
            do {
                return try await transfer(fileURL, size: size, to: sessionURL, askFirst: resuming)
            } catch is UploadSessionExpired {
                current = nil
                restarts += 1
                guard restarts <= 2 else {
                    throw DriveError.http(status: 410, message: "Die Upload-Sitzung ist abgelaufen.")
                }
            }
        }
    }

    /// Step 1: POST (create) or PATCH (update) the metadata; the session URI comes back in `Location`.
    private func startUploadSession(method: String, url: URL, metadata: Data, size: Int64) async throws -> URL {
        let reply = try await perform { token in
            var request = self.authorizedRequest(url, method: method, token: token)
            request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.setValue(DriveFile.pdfMimeType, forHTTPHeaderField: "X-Upload-Content-Type")
            request.setValue(String(size), forHTTPHeaderField: "X-Upload-Content-Length")
            request.httpBody = metadata
            return try await GoogleAuth.HTTP.data(for: request, session: self.session)
        }
        guard let location = reply.header("Location"), let sessionURL = URL(string: location) else {
            throw DriveError.invalidResponse
        }
        return sessionURL
    }

    /// Step 2: PUT the bytes to the session URI. After an interruption (network error, 5xx, 429) ask the server how
    /// much it has (`Content-Range: bytes */size` -> 308 with `Range`) and continue from there; `askFirst` for a
    /// session of an earlier run.
    private func transfer(_ fileURL: URL, size: Int64, to sessionURL: URL, askFirst: Bool = false) async throws -> DriveFile {
        var offset: Int64 = 0 // bytes the server has confirmed
        var needsStatus = askFirst // ask for the server's offset before sending more
        var failures = 0
        var refreshedAfter401 = false
        while true {
            try GoogleAuth.HTTP.checkCancellation()
            let token = try await auth.validAccessToken()
            let wasStatusQuery = needsStatus
            let reply: GoogleAuth.HTTP.Reply
            do {
                if wasStatusQuery {
                    reply = try await queryUploadStatus(sessionURL, size: size, token: token)
                } else {
                    reply = try await sendBytes(of: fileURL, from: offset, size: size, to: sessionURL, token: token)
                }
            } catch DriveError.network(let error) {
                failures += 1
                guard failures < retryPolicy.maxAttempts else { throw DriveError.network(error) }
                try await backoff(attempt: failures, reply: nil)
                needsStatus = true
                continue
            }

            switch reply.status {
            case 200, 201:
                return try Self.liveFile(from: reply.data)
            case 308:
                let confirmed = Self.confirmedBytes(reply)
                let madeProgress = confirmed > offset
                if madeProgress {
                    failures = 0
                    refreshedAfter401 = false
                }
                offset = confirmed // may also go back if the server lost data
                needsStatus = false
                if offset >= size || (!madeProgress && !wasStatusQuery) {
                    // All bytes there but not finalized, or bytes sent without progress: back off and ask (bounded).
                    failures += 1
                    guard failures < retryPolicy.maxAttempts else { throw DriveError.invalidResponse }
                    try await backoff(attempt: failures, reply: nil)
                    needsStatus = true
                }
            case 401:
                guard !refreshedAfter401 else { throw DriveError.authExpired }
                refreshedAfter401 = true
                auth.invalidateAccessToken(token)
                needsStatus = true
            case 404, 410:
                throw UploadSessionExpired()
            default:
                let info = GoogleAuth.HTTP.errorInfo(from: reply.data)
                failures += 1
                guard Self.isRetryable(status: reply.status, info: info), failures < retryPolicy.maxAttempts else {
                    throw DriveError.http(status: reply.status, message: info.message ?? "", reason: info.reasons.first ?? "")
                }
                try await backoff(attempt: failures, reply: reply)
                needsStatus = true
            }
        }
    }

    /// Sends bytes `offset..<size`. The whole file is streamed directly; a remainder is first copied to a temporary
    /// file (chunk by chunk), because URLSession can only stream whole files.
    private func sendBytes(of fileURL: URL, from offset: Int64, size: Int64, to sessionURL: URL, token: String) async throws -> GoogleAuth.HTTP.Reply {
        var request = authorizedRequest(sessionURL, method: "PUT", token: token)
        request.setValue(DriveFile.pdfMimeType, forHTTPHeaderField: "Content-Type")
        request.setValue(String(size - offset), forHTTPHeaderField: "Content-Length")
        guard offset > 0 else {
            return try await GoogleAuth.HTTP.upload(for: request, fromFile: fileURL, session: session)
        }
        request.setValue("bytes \(offset)-\(size - 1)/\(size)", forHTTPHeaderField: "Content-Range")
        let remainder = try Self.copyTail(of: fileURL, from: offset)
        defer { try? FileManager.default.removeItem(at: remainder) }
        return try await GoogleAuth.HTTP.upload(for: request, fromFile: remainder, session: session)
    }

    private func queryUploadStatus(_ sessionURL: URL, size: Int64, token: String) async throws -> GoogleAuth.HTTP.Reply {
        var request = authorizedRequest(sessionURL, method: "PUT", token: token)
        request.setValue("bytes */\(size)", forHTTPHeaderField: "Content-Range")
        request.setValue("0", forHTTPHeaderField: "Content-Length")
        request.httpBody = Data()
        return try await GoogleAuth.HTTP.data(for: request, session: session)
    }

    /// A 308's `Range: bytes=0-N` means the server has N+1 bytes; no header means none.
    private static func confirmedBytes(_ reply: GoogleAuth.HTTP.Reply) -> Int64 {
        guard let range = reply.header("Range"), let dash = range.lastIndex(of: "-"),
              let last = Int64(range[range.index(after: dash)...].trimmingCharacters(in: .whitespaces))
        else { return 0 }
        return last + 1
    }

    private static func copyTail(of fileURL: URL, from offset: Int64) throws -> URL {
        let fileManager = FileManager.default
        let tail = fileManager.temporaryDirectory.appendingPathComponent("drive-upload-\(UUID().uuidString).part")
        guard fileManager.createFile(atPath: tail.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: tail.path])
        }
        do {
            let input = try FileHandle(forReadingFrom: fileURL)
            defer { try? input.close() }
            let output = try FileHandle(forWritingTo: tail)
            defer { try? output.close() }
            try input.seek(toOffset: UInt64(offset))
            while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
                try output.write(contentsOf: chunk)
            }
        } catch {
            try? fileManager.removeItem(at: tail)
            throw error
        }
        return tail
    }

    private static func fileSize(of url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        switch attributes[.size] {
        case let size as NSNumber: return size.int64Value
        case let size as Int64: return size
        case let size as UInt64: return Int64(size)
        case let size as Int: return Int64(size)
        default: throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
    }

    // MARK: Progress

    /// Reports monotonic, clamped progress values; serialized so values never arrive out of order.
    private final class ProgressRelay: @unchecked Sendable {
        private let lock = NSLock()
        private let handler: @Sendable (Double) -> Void
        private var last = -1.0

        init(_ handler: @escaping @Sendable (Double) -> Void) {
            self.handler = handler
        }

        func report(_ fraction: Double) {
            let value = min(max(fraction, 0), 1)
            lock.lock()
            defer { lock.unlock() }
            guard value > last else { return }
            last = value
            handler(value)
        }
    }
}

// MARK: - Small files of the app's own (screenshots, configuration)

extension DriveClient {
    /// The folder `name` directly in `parentID`; created when there is none.
    func ensureFolder(named name: String, in parentID: String) async throws -> DriveFile {
        let query = "'\(Self.escape(parentID))' in parents and name = '\(Self.escape(name))'"
            + " and mimeType = '\(DriveFile.folderMimeType)' and trashed = false"
        let found = try await listFiles(query: query, corpus: corpus(forFolder: parentID), orderBy: "createdTime", pageSize: 10)
        if let folder = found.first(where: { $0.name == name && $0.isFolder && $0.shortcutID == nil }) { return folder }

        struct NewFolder: Encodable { var name: String; var mimeType: String; var parents: [String] }
        let body = try JSONEncoder().encode(NewFolder(name: name, mimeType: DriveFile.folderMimeType, parents: [parentID]))
        let url = apiURL("files", query: [("supportsAllDrives", "true"), ("fields", Self.fileFields)])
        let reply = try await perform { token in
            var request = self.authorizedRequest(url, method: "POST", token: token)
            request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            return try await GoogleAuth.HTTP.data(for: request, session: self.session)
        }
        guard let folder = try? JSONDecoder().decode(DriveFile.self, from: reply.data) else { throw DriveError.invalidResponse }
        return folder
    }

    /// Exact name match among the non-trashed files (no folders) directly in `parentID`; the oldest if
    /// there are several, so that the same file keeps being used.
    func findFile(named name: String, inFolder parentID: String) async throws -> DriveFile? {
        let query = "'\(Self.escape(parentID))' in parents and name = '\(Self.escape(name))'"
            + " and mimeType != '\(DriveFile.folderMimeType)' and trashed = false"
        let files = try await listFiles(query: query, corpus: corpus(forFolder: parentID), orderBy: "createdTime", pageSize: 100)
        return files.first { $0.name == name && !$0.isFolder && $0.shortcutID == nil }
    }

    /// The non-trashed files (no folders) directly in `parentID`, oldest first.
    func files(inFolder parentID: String) async throws -> [DriveFile] {
        let query = "'\(Self.escape(parentID))' in parents and mimeType != '\(DriveFile.folderMimeType)' and trashed = false"
        return try await listFiles(query: query, corpus: corpus(forFolder: parentID), orderBy: "createdTime")
    }

    /// The content of a small file.
    func data(fileID: String) async throws -> Data {
        let url = apiURL("files", fileID, query: [("alt", "media"), ("supportsAllDrives", "true")])
        return try await perform { token in
            try await GoogleAuth.HTTP.data(for: self.authorizedRequest(url, token: token), session: self.session)
        }.data
    }

    /// Creates a small file in one request (metadata and content together).
    func createFile(name: String, mimeType: String, parentID: String, data: Data) async throws -> DriveFile {
        struct Metadata: Encodable { var name: String; var mimeType: String; var parents: [String] }
        let boundary = "penpdf-\(UUID().uuidString)"
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(try JSONEncoder().encode(Metadata(name: name, mimeType: mimeType, parents: [parentID])))
        body.append(Data("\r\n--\(boundary)\r\nContent-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let url = uploadURL("files", query: [("uploadType", "multipart"), ("supportsAllDrives", "true"), ("fields", Self.fileFields)])
        let reply = try await perform { token in
            var request = self.authorizedRequest(url, method: "POST", token: token)
            request.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            return try await GoogleAuth.HTTP.data(for: request, session: self.session)
        }
        guard let file = try? JSONDecoder().decode(DriveFile.self, from: reply.data) else { throw DriveError.invalidResponse }
        return file
    }

    /// Replaces the content of an existing small file, keeping its ID. Throws `.notFound` if the file is
    /// gone or in the trash.
    func updateFile(fileID: String, mimeType: String, data: Data) async throws -> DriveFile {
        _ = try await metadata(fileID: fileID)
        let url = uploadURL("files", fileID, query: [("uploadType", "media"), ("supportsAllDrives", "true"), ("fields", Self.fileFields)])
        let reply = try await perform { token in
            var request = self.authorizedRequest(url, method: "PATCH", token: token)
            request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
            request.httpBody = data
            return try await GoogleAuth.HTTP.data(for: request, session: self.session)
        }
        guard let file = try? JSONDecoder().decode(DriveFile.self, from: reply.data) else { throw DriveError.invalidResponse }
        return file
    }

    /// The copy with notes called `name` that carries the notes written on `original` (its payload, PDFPayload, says so;
    /// each is downloaded into `scratch` to look and removed again): in the app's folder, else anywhere in My Drive (a
    /// folder of the app's folder). A file of that name that belongs to another original, or that the user does not own,
    /// is not it. Nil when there is none.
    func notesCopy(named name: String, of original: String, scratch: URL) async -> DriveFile? {
        var copies: [DriveFile] = []
        if let folder = try? await treeAppFolder(), let found = try? await findPDFs(named: name, inFolder: folder) { copies += found }
        if let found = try? await findPDFs(named: name) { copies += found.filter { file in !copies.contains { $0.id == file.id } } }
        // Several of the name (imported again and again): the newest that carries notes on this very original.
        for copy in Self.newestFirst(copies).prefix(8) {
            let temp = scratch.appendingPathComponent(".notes-\(UUID().uuidString).pdf")
            defer { try? FileManager.default.removeItem(at: temp) }
            if (try? await download(fileID: copy.id, to: temp, progress: nil)) != nil,
               PDFPayload.read(from: temp)?.originalFileID == original { return copy }
        }
        return nil
    }

    /// Writes `data` to the one file called `name` in `folderID`: the file with `knownID` if it still is
    /// there and writable, else the file of that name, else a new one. Never a second file of the name.
    func putFile(name: String, mimeType: String, data: Data, folderID: String, knownID: String?) async throws -> DriveFile {
        if let knownID {
            do {
                let file = try await updateFile(fileID: knownID, mimeType: mimeType, data: data)
                if file.parents?.contains(folderID) ?? true { return file }
            } catch DriveError.notFound {
            } catch let error as DriveError where error.isPermission {
            }
        }
        if let existing = try await findFile(named: name, inFolder: folderID), existing.id != knownID {
            do {
                return try await updateFile(fileID: existing.id, mimeType: mimeType, data: data)
            } catch DriveError.notFound {
            } catch let error as DriveError where error.isPermission {
                // A file of that name the app did not create: it stays, the app writes its own.
            }
        }
        return try await createFile(name: name, mimeType: mimeType, parentID: folderID, data: data)
    }
}

// MARK: - The library's folders in the app's folder (DriveTree.swift)

private struct DrivePage<T: Decodable>: Decodable {
    var nextPageToken: String?
    var files: [T]?
}

extension DriveTreeItem: Decodable {
    private enum CodingKeys: String, CodingKey {
        case id, name, mimeType, parents, trashed, explicitlyTrashed, isAppAuthorized, createdTime, size, appProperties, md5Checksum, modifiedTime
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let trashed = try container.decodeIfPresent(Bool.self, forKey: .trashed) ?? false
        let created = (try? container.decodeIfPresent(String.self, forKey: .createdTime)) ?? nil
        let size = (try? container.decodeIfPresent(String.self, forKey: .size)) ?? nil
        let properties = (try? container.decodeIfPresent([String: String].self, forKey: .appProperties)) ?? nil
        let modified = (try? container.decodeIfPresent(String.self, forKey: .modifiedTime)) ?? nil
        self.init(id: try container.decode(String.self, forKey: .id),
                  name: try container.decodeIfPresent(String.self, forKey: .name) ?? "",
                  mimeType: try container.decodeIfPresent(String.self, forKey: .mimeType) ?? "",
                  parents: try container.decodeIfPresent([String].self, forKey: .parents) ?? [],
                  trashed: trashed,
                  // Without the field a trashed item counts as trashed by the user: it is left there.
                  explicitlyTrashed: try container.decodeIfPresent(Bool.self, forKey: .explicitlyTrashed) ?? trashed,
                  own: try container.decodeIfPresent(Bool.self, forKey: .isAppAuthorized) ?? false,
                  created: created.flatMap(DriveFile.RFC3339.date(from:)),
                  size: size.flatMap { Int64($0) },
                  source: properties?[DriveClient.copySourceKey],
                  md5: (try? container.decodeIfPresent(String.self, forKey: .md5Checksum)) ?? nil,
                  modified: modified.flatMap(DriveFile.RFC3339.date(from:)))
    }
}

extension DriveClient: DriveTreeRemote {
    static let treeFields = "id,name,mimeType,parents,trashed,explicitlyTrashed,isAppAuthorized,createdTime,size,appProperties,md5Checksum,modifiedTime"
    /// The appProperties key that marks the app's copy of an original with the original's ID.
    static let copySourceKey = "penpdfSource"

    /// The app's folder "PenPDF" at the top of My Drive, not in the trash; nil when there is none (nothing made).
    func treeAppFolder() async throws -> String? {
        let query = "'root' in parents and name = '\(Self.escape(Config.appFolderName))'"
            + " and mimeType = '\(DriveFile.folderMimeType)' and trashed = false"
        let found = try await listFiles(query: query, corpus: corpus(forFolder: "root"), orderBy: "createdTime", pageSize: 10)
        return found.first { $0.name == Config.appFolderName && $0.isFolder && $0.shortcutID == nil }?.id
    }

    func treeQuota() async throws -> DriveQuota { try await storageQuota() }

    func treeChildren(of folderID: String) async throws -> [DriveTreeItem] {
        try await listItems(DriveTreeItem.self, query: "'\(Self.escape(folderID))' in parents and trashed = false",
                            fields: Self.treeFields, corpus: corpus(forFolder: folderID), orderBy: "createdTime")
    }

    func treeItem(_ id: String) async throws -> DriveTreeItem? {
        do {
            return try await getJSON(DriveTreeItem.self, from: apiURL("files", id, query: [("fields", Self.treeFields), ("supportsAllDrives", "true")]))
        } catch DriveError.notFound {
            return nil
        }
    }

    func treeCreateFolder(named name: String, in parentID: String) async throws -> DriveTreeItem {
        struct NewFolder: Encodable { var name: String; var mimeType: String; var parents: [String] }
        let body = try JSONEncoder().encode(NewFolder(name: name, mimeType: DriveFile.folderMimeType, parents: [parentID]))
        var folder = try await sendJSON(DriveTreeItem.self, to: apiURL("files", query: [("supportsAllDrives", "true"), ("fields", Self.treeFields)]),
                                        method: "POST", body: body)
        // Made just now by the app, whatever the answer leaves out.
        folder.own = true
        return folder
    }

    func treeUpdate(_ id: String, name: String?, addParent: String?, removeParents: [String], restore: Bool) async throws -> DriveTreeItem {
        var query = [("supportsAllDrives", "true"), ("fields", Self.treeFields)]
        if let addParent { query.append(("addParents", addParent)) }
        if !removeParents.isEmpty { query.append(("removeParents", removeParents.joined(separator: ","))) }
        var body: [String: Any] = [:]
        if let name { body["name"] = name }
        if restore { body["trashed"] = false }
        return try await sendJSON(DriveTreeItem.self, to: apiURL("files", id, query: query), method: "PATCH",
                                  body: try JSONSerialization.data(withJSONObject: body))
    }

    func treeTrash(_ id: String) async throws { try await trash(fileID: id) }

    func treeOwnPDFs(named name: String) async throws -> [DriveTreeItem] {
        let query = "name = '\(Self.escape(name))' and mimeType = '\(DriveFile.pdfMimeType)' and trashed = false"
        return try await listItems(DriveTreeItem.self, query: query, fields: Self.treeFields, corpus: [("corpora", "user")], orderBy: "createdTime")
            .filter { $0.name == name }
    }

    func treeDownload(_ id: String, to destination: URL) async throws { try await download(fileID: id, to: destination, progress: nil) }

    func treeCopies(of source: String) async throws -> [DriveTreeItem] {
        let query = "appProperties has { key='\(Self.copySourceKey)' and value='\(Self.escape(source))' } and trashed = false"
        return try await listItems(DriveTreeItem.self, query: query, fields: Self.treeFields, corpus: [("corpora", "user")], orderBy: "createdTime")
            .filter { $0.source == source }
    }

    func treeUpload(name: String, copyOf source: String, in parentID: String, from file: URL, resume: UploadSession?,
                    began: @escaping @Sendable (UploadSession) async -> Void) async throws -> DriveTreeItem {
        let metadata = UploadMetadata(name: name, mimeType: DriveFile.pdfMimeType, parents: [parentID], appProperties: [Self.copySourceKey: source])
        let file = try await resumableUpload(method: "POST", url: uploadURL("files", query: uploadQuery), metadata: metadata, from: file,
                                             resume: resume, began: began)
        return DriveTreeItem(id: file.id, name: file.name, mimeType: file.mimeType, parents: file.parents ?? [parentID], own: true,
                             created: nil, size: file.size, source: source)
    }
}

// MARK: - Folders of the library (DriveFolders.swift)

extension DriveClient: DriveFolderSource {
    /// Name, parents and drive of a folder or file; nil when the user may not see it (404, or a 403 that is no
    /// rate limit).
    func folderItem(id: String) async throws -> DriveItemInfo? {
        let url = apiURL("files", id, query: [("fields", "id,name,mimeType,parents,driveId,ownedByMe"), ("supportsAllDrives", "true")])
        do {
            let reply = try await perform { token in
                try await GoogleAuth.HTTP.data(for: self.authorizedRequest(url, token: token), session: self.session)
            }
            guard let info = try? JSONDecoder().decode(DriveItemInfo.self, from: reply.data) else { throw DriveError.invalidResponse }
            return info
        } catch DriveError.notFound {
            return nil
        } catch let error as DriveError where error.isPermission {
            return nil
        }
    }

    /// The name of a shared drive; nil when the user is no member.
    func sharedDriveName(id: String) async throws -> String? {
        struct SharedDriveName: Decodable { var name: String? }
        do {
            return try await getJSON(SharedDriveName.self, from: apiURL("drives", id, query: [("fields", "id,name")])).name
        } catch DriveError.notFound {
            return nil
        } catch let error as DriveError where error.isPermission {
            return nil
        }
    }

    func myDriveRootID() async throws -> String {
        struct Root: Decodable { var id: String }
        return try await getJSON(Root.self, from: apiURL("files", "root", query: [("fields", "id")])).id
    }

    func appFolderID() async throws -> String { try await ensureFolder(named: Config.appFolderName).id }
}

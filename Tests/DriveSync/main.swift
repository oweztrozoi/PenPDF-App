import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  The app's own code for the screenshot files, the configuration file, the timers, the Claude API and the library's
//  storage (with the trees of fixtures.swift), run against mock_drive.py. Each phase is started as its own process with
//  its own home directory (a separate installation) and works in a Drive and a Claude log of its own (the namespace,
//  by default the phase's name), so it passes alone as well as after the others. The phases are functions of their
//  own in Phases*.swift: one huge top-level body took the compiler 4.5 GB.

let phase = CommandLine.arguments[1]
let port = CommandLine.arguments[2]
let namespace = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : phase
let base = "http://127.0.0.1:\(port)/ns/\(namespace)"

var failures = 0
var checks = 0

// The app speaks German in the phases, whatever the computer does; English lies beside the code.
AppLanguage.preferred = ["de-AT"]
AppLanguage.englishURL = ProcessInfo.processInfo.environment["PENPDF_ENGLISH"].map { URL(fileURLWithPath: $0) }
func check(_ ok: Bool, _ what: String) {
    checks += 1
    if !ok { failures += 1; print("  FAIL: \(what)") }
}

final class MemoryTokens: TokenStorage, @unchecked Sendable {
    static let secret = "geheimes-zugriffstoken-123"
    func load() -> GoogleTokens? { GoogleTokens(accessToken: Self.secret, refreshToken: "geheimes-refresh-456", expiry: .distantFuture) }
    func save(_ tokens: GoogleTokens) {}
    func clear() {}
}

func client(port: String) -> DriveClient {
    let root = URL(string: "http://127.0.0.1:\(port)/ns/\(namespace)")!
    return DriveClient(auth: GoogleAuth(clientID: "test", storage: MemoryTokens()),
                       endpoints: .init(api: root.appendingPathComponent("drive/v3"), upload: root.appendingPathComponent("upload/drive/v3")),
                       retryPolicy: .init(maxAttempts: 1, baseDelay: 0.01, maxDelay: 0.01))
}

struct Remote: Decodable {
    /// `parents` is missing for a file whose folder the user may not see, as in Drive.
    var id: String; var name: String; var mimeType: String; var parents: [String]?; var trashed: Bool
    var size: String; var text: String?; var b64: String?; var md5Checksum: String?
}

func dump() async -> [Remote] {
    let (data, _) = try! await URLSession.shared.data(from: URL(string: base + "/_dump")!)
    return try! JSONDecoder().decode([Remote].self, from: data)
}

@discardableResult
func post(_ path: String, _ spec: [String: Any]) async -> Data {
    var request = URLRequest(url: URL(string: base + path)!)
    request.httpMethod = "POST"
    request.httpBody = try! JSONSerialization.data(withJSONObject: spec)
    return try! await URLSession.shared.data(for: request).0
}

@discardableResult
func put(_ spec: [String: Any]) async -> Remote {
    try! JSONDecoder().decode(Remote.self, from: await post("/_put", spec))
}

/// The live (not trashed) files called `name`.
func live(_ name: String, in files: [Remote]) -> [Remote] { files.filter { $0.name == name && !$0.trashed } }

let drive = client(port: port)
let dead = client(port: "9")   // nothing listens there: every request fails like without a network
let defaults = UserDefaults.standard
let library = Library()

@MainActor
func addDoc(_ name: String, fileID: String, page: Int, zoom: Double?) -> Doc {
    var doc = Doc(name: name, driveFileID: fileID, driveParentID: nil)
    doc.lastPage = page
    doc.zoom = zoom
    library.add(doc)
    return doc
}

@MainActor
func item(_ doc: Doc, page: Int, history: Bool = false, at date: Date = Date(), rows: ClosedRange<Double> = 0...1,
          transcribe: Bool = false, model: String = Transcription.defaultModel) -> ScreenshotUploader.Item {
    ScreenshotUploader.Item(docID: doc.id, pdfName: doc.name, pdfDriveFileID: doc.driveFileID, page: page, pages: 12,
                            date: date, appVersion: Config.appVersion, keepHistory: history,
                            rowsFrom: rows.lowerBound, rowsTo: rows.upperBound, transcribe: transcribe, model: model)
}

func remoteConfig() async -> (file: Remote, json: [String: Any])? {
    guard let file = live(ConfigLogic.fileName, in: await dump()).first, let text = file.text,
          let json = ConfigLogic.parse(Data(text.utf8)) else { return nil }
    return (file, json)
}

/// What the stand-in API was sent.
struct ClaudeCall: Decodable {
    struct Thinking: Decodable, Equatable { var type: String; var display: String? }
    var key: String; var version: String?; var model: String?; var max_tokens: Int?; var sampling: [String]; var effort: String?
    var system: String?; var images: Int; var sizes: [Int]; var media: [String]; var text: [String]
    var format: String?; var fallbacks: String?; var beta: String?; var stream: Bool; var thinking: Thinking?; var at: Double
}

func claudeCalls() async -> [ClaudeCall] {
    let (data, _) = try! await URLSession.shared.data(from: URL(string: base + "/_claude")!)
    return try! JSONDecoder().decode([ClaudeCall].self, from: data)
}

/// The requests from number `start` on: each check looks only at what it caused.
func calls(since start: Int) async -> [ClaudeCall] { Array(await claudeCalls().dropFirst(start)) }

let claudeURL = URL(string: base + "/v1/messages")!
let nowhere = URL(string: "http://127.0.0.1:9/v1/messages")!
/// The key the stand-in API is asked with; nil means none is stored.
var apiKey: String? = "good"

/// What the app does around the uploader: the notes file as target, the transcript from the API.
@MainActor
func flush(_ uploader: ScreenshotUploader, _ client: DriveClient, idle: TimeInterval = 10) async throws -> ScreenshotUploader.Transcript?? {
    try await uploader.flush(drive: client, target: { id in
        guard let doc = library.doc(id), doc.originalPending != true else { return nil }
        if let copy = doc.annotatedFileID { return .init(name: Config.annotatedName(for: doc.name), fileID: copy) }
        return .init(name: "\(doc.name).pdf", fileID: doc.driveFileID)
    }, transcribe: { item, pictures in
        guard let key = apiKey else { return .failed(.noKey) }
        switch await Transcription.run(images: pictures, model: item.model ?? Transcription.defaultModel, effort: item.choice.effort, key: key,
                                       endpoint: claudeURL, waits: [0.05, 0.1], idle: idle) {
        case let .success(result): return .done(result)
        case let .failure(failure): return .failed(failure)
        }
    })
}

func pictures(_ main: Data, halves: (Data, Data)? = nil, transcript: [Data] = []) -> ScreenshotUploader.Pictures {
    ScreenshotUploader.Pictures(main: main, halves: halves.map { (upper: $0.0, lower: $0.1) }, forTranscript: transcript)
}

/// Runs phase `other` as an installation of its own (its own home) in this phase's namespace: what it leaves in
/// Drive is what this phase starts from. False if it failed.
func install(_ other: String) -> Bool {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(other)-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    process.arguments = [other, port, namespace]
    var environment = ProcessInfo.processInfo.environment
    environment["HOME"] = home.path
    environment["XDG_DATA_HOME"] = home.appendingPathComponent("data").path
    environment["XDG_CONFIG_HOME"] = home.appendingPathComponent("config").path
    process.environment = environment
    fflush(stdout)
    do { try process.run() } catch { return false }
    process.waitUntilExit()
    return process.terminationStatus == 0
}

/// A clock the tests move by hand.
final class TestClock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
    func advance(minutes: Double) { now = now.addingTimeInterval(minutes * 60) }
}

print(namespace == phase ? "== \(phase)" : "   (\(phase), as the installation before)")
switch phase {
case "timer": try await phaseTimer()
case "pomodoro": try await phasePomodoro()
case "timer-config": try await phaseTimerConfig()
case "widths": try await phaseWidths()
case "transcription": try await phaseTranscription()
case "claude": try await phaseClaude()
case "screenshots": try await phaseScreenshots()
case "config-first": try await phaseConfigFirst()
case "config-reinstall": try await phaseConfigReinstall()
case "config-clobber": try await phaseConfigClobber()
case "config-corrupt": try await phaseConfigCorrupt()
case "backups": try await phaseBackups()
case "palm": try await phasePalm()
case "paper": try await phasePaper()
case "background": try await phaseBackground()
case "theme": try await phaseTheme()
case "stream": try await phaseStream()
case "examtimer": try await phaseExamtimer()
case "config-update": try await phaseConfigUpdate()
case "store-migrate": try await phaseStoreMigrate()
case "store-crash": try await phaseStoreCrash()
case "store-rebuild": try await phaseStoreRebuild()
case "trash": try await phaseTrash()
case "trash-config": try await phaseTrashConfig()
case "trash-config-new": try await phaseTrashConfigNew()
case "paths": try await phasePaths()
case "tree": try await phaseTree()
case "mirror": try await phaseMirror()
case "import": try await phaseImport()
case "storage": try await phaseStorage()
case "library": try await phaseLibrary()
case "scribble": try await phaseScribble()
case "zoomout": try await phaseZoomOut()
case "freemove": try await phaseFreeMove()
case "reorder": try await phaseReorder()
case "pagenames": try await phasePageNames()
case "templates": try await phaseTemplates()
case "template-ai": try await phaseTemplateAI()
case "drive-tree": try await phaseDriveTree()
case "drive-tree-crash": try await phaseDriveTreeCrash()
case "drive-tree-two": try await phaseDriveTreeTwo()
case "drive-copies": try await phaseDriveCopies()
case "language": try await phaseLanguage()
case "language-ai": try await phaseLanguageAI()
case "prompts": try await phasePrompts()
case "sorting": try await phaseSorting()
case "sorting-claude": try await phaseSortingClaude()
case "sorting-blocks": try await phaseSortingBlocks()
case "apple-model": try await phaseAppleModel()
case "config-keys": try await phaseConfigKeys()
case "drive-user": try await phaseDriveUser()
case "drive-quota": try await phaseDriveQuota()
case "library-save": try await phaseLibrarySave()
case "stickers": try await phaseStickers()
case "sticker-ai": try await phaseStickerAI()
case "tool-alpha": try await phaseToolAlpha()
case "recover": try await phaseRecover()
case "recover-fresh": try await phaseRecoverFresh()
case "recover-union": try await phaseRecoverUnion()
case "recover-dups": try await phaseRecoverDups()
case "correction": try await phaseCorrection()
case "correction-flow": try await phaseCorrectionFlow()
case "chat-history": try await phaseChatHistory()
case "correction-math": try await phaseCorrectionMath()
case "correction-mode": try await phaseCorrectionMode()
case "clipboard": try await phaseClipboard()
case "sticker-picks": try await phaseStickerPicks()
case "sticker-animation": try await phaseStickerAnimation()
case "sticker-cloud": try await phaseStickerCloud()
case "correction-sketch": try await phaseCorrectionSketch()
case "notes-conflict": try await phaseNotesConflict()
case "launch-journal": try await phaseLaunchJournal()
case "library-safety": try await phaseLibrarySafety()
case "sticker-vanish": try await phaseStickerVanish()
case "correction-chat": try await phaseCorrectionChat()
case "correction-paste": try await phaseCorrectionPaste()
case "tombstones": try await phaseTombstones()
case "tombstones-b": try await phaseTombstonesFresh("B", expect: ["Chemie", "Mathe", "Physik"], rewrite: true, blind: true)
case "tombstones-c": try await phaseTombstonesFresh("C", expect: ["Chemie", "Mathe", "Physik"])
case "tombstones-d": try await phaseTombstonesFresh("D", expect: ["Chemie", "Mathe", "Physik", tombstoneDeleted])
case "tombstones-e": try await phaseTombstonesFresh("E", expect: ["Chemie", "Mathe", tombstoneDeleted])
case "tile-status": try await phaseTileStatus()
case "selftest": try await phaseSelfTest()
case "library-home": try await phaseLibraryHome()
case "outline": try await phaseOutline()
case "export-logic": try await phaseExportLogic()
case "reader-bar": try await phaseReaderBar()
case "ai-routes": try await phaseAIRoutes()
case "ink-shapes": try await phaseInkShapes()
case "ruler": try await phaseRuler()
case "sticker-sizes": try await phaseStickerSizes()
case "scan-filter": phaseScanFilter()
case "scan-pages": phaseScanPages()
case "rewrite-format": phaseRewriteFormat()
case "rewrite-pages": phaseRewritePages()
case "dark-paper": try await phaseDarkPaper()
case "book-view": try await phaseBookView()
case "large-docs": try await phaseLargeDocs()
default:
    print("unknown phase")
    failures += 1
}

print(failures == 0 ? "   \(checks) checks ok" : "   \(failures) of \(checks) FAILED")
exit(failures == 0 ? 0 : 1)

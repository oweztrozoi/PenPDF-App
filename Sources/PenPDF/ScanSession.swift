import Foundation
import SwiftUI
import UIKit
import VisionKit

//  One scan session: its pages in a folder of their own under the temporary directory (pictures on disk, small
//  previews in a cache that may forget them), the choices for all pages, the pages being set anew, and what is waited
//  for from a chat. The folder goes when the session ends (saved or cancelled); one left by a session cut short is
//  removed when the next one starts.

@MainActor
final class ScanSession: ObservableObject {
    nonisolated static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("PenPDF-Scan", isDirectory: true) }

    let folder: URL
    @Published var pages: [ScanPage] = []
    /// What is being done, shown over the grid ("3 von 12 …"); nil: nothing.
    @Published var working: String?
    @Published var problem: String?
    /// "Dokument zuschneiden": the documents found in photos are cut out and straightened.
    @Published var crop = true { didSet { previewGeneration += 1 } }
    @Published var format: ScanPageFormat = .image
    @Published var placement: RewritePlacement = .after
    /// Into an open document: the pictures onto the sheet one is on ("Auf dieses Blatt") instead of as sheets of their own.
    var onSheet = false
    /// Pages Claude is setting anew right now.
    @Published var rewriting: Set<String> = []
    /// The pages a chat's answer is waited for (in the order of the pictures copied).
    @Published var chatWaiting: [String]?
    /// Bumped when every preview has to be made again.
    @Published var previewGeneration = 0

    private let previews = NSCache<NSString, UIImage>()
    private var clipboardToken: UUID?

    init() {
        Self.removeLeftovers()
        folder = Self.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        previews.totalCostLimit = 48 * 1024 * 1024
    }

    /// Folders of sessions that ended without cleaning up (the app was closed), older than an hour.
    nonisolated static func removeLeftovers(now: Date = Date()) {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for entry in entries {
            let changed = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if now.timeIntervalSince(changed) > 3600 { try? fileManager.removeItem(at: entry) }
        }
    }

    /// The session ends: its folder goes, nothing is waited for any more.
    func discard() {
        detachClipboard()
        if chatWaiting != nil { ClipboardAnswer.clear(RewriteFormat.clipboardKind) }
        chatWaiting = nil
        previews.removeAllObjects()
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Taking pages in

    func add(scan: VNDocumentCameraScan) async {
        let count = scan.pageCount
        guard count > 0 else { return }
        let folder = self.folder
        for index in 0..<count {
            working = tr("Seite \(index + 1) von \(count) wird übernommen …")
            // One page at a time; the camera's own picture is let go before the next.
            let image = scan.imageOfPage(at: index)
            let stored = await Task.detached(priority: .userInitiated) { () -> Result<(file: String, width: Int, height: Int), Error> in
                Result { try autoreleasepool { try ScanImaging.ingest(image, into: folder) } }
            }.value
            switch stored {
            case let .success(file):
                pages.append(ScanPage(file: file.file, source: .camera, pixelWidth: file.width, pixelHeight: file.height, mode: defaultMode))
            case let .failure(error):
                problem = error.localizedDescription
            }
        }
        working = nil
    }

    func add(photos providers: [NSItemProvider]) async {
        var failed = 0
        for (index, provider) in providers.enumerated() {
            working = tr("Foto \(index + 1) von \(providers.count) wird übernommen …")
            do {
                let file = try await PhotoImport.ingest(provider, into: folder)
                await append(photo: file)
            } catch {
                failed += 1
            }
        }
        working = nil
        if failed > 0 { problem = failed == 1 ? tr("Ein Foto ließ sich nicht lesen.") : tr("\(failed) Fotos ließen sich nicht lesen.") }
    }

    func add(files urls: [URL]) async {
        var failed: [String] = []
        let folder = self.folder
        for (index, url) in urls.enumerated() {
            working = tr("Bild \(index + 1) von \(urls.count) wird übernommen …")
            let stored = await Task.detached(priority: .userInitiated) { () -> Result<(file: String, width: Int, height: Int), Error> in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return Result { try autoreleasepool { try ScanImaging.ingest(fileAt: url, into: folder) } }
            }.value
            switch stored {
            case let .success(file): await append(photo: file)
            case .failure: failed.append(url.lastPathComponent)
            }
        }
        working = nil
        if !failed.isEmpty { problem = tr("Nicht lesbar: \(failed.joined(separator: ", "))") }
    }

    /// A photo with the document in it found (used while "Dokument zuschneiden" is on).
    private func append(photo file: (file: String, width: Int, height: Int)) async {
        let url = folder.appendingPathComponent(file.file)
        let quad = await Task.detached(priority: .userInitiated) { () -> ScanQuad? in
            autoreleasepool { ScanImaging.load(url).flatMap(ScanImaging.detectDocument) }
        }.value
        pages.append(ScanPage(file: file.file, source: .photo, pixelWidth: file.width, pixelHeight: file.height, mode: defaultMode, quad: quad))
    }

    /// New pages take the mode the pages have when they all have the same.
    private var defaultMode: ScanMode {
        let modes = Set(pages.map(\.mode))
        return modes.count == 1 ? modes.first! : .color
    }

    // MARK: Changing pages

    func index(of id: String) -> Int? { pages.firstIndex { $0.id == id } }

    func remove(_ id: String) {
        guard let index = index(of: id) else { return }
        let file = pages[index].file
        pages.remove(at: index)
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(file))
    }

    func turn(_ id: String, by quarters: Int) {
        guard let index = index(of: id) else { return }
        pages[index].turns = ((pages[index].turns + quarters) % 4 + 4) % 4
    }

    /// The mode of one page, or of all (`id` nil).
    func setMode(_ mode: ScanMode, for id: String?) {
        for index in pages.indices where id == nil || pages[index].id == id { pages[index].mode = mode }
    }

    func move(_ id: String, onto target: String) { pages = ScanPageList.moving(pages, id, onto: target) }

    func shift(_ id: String, by step: Int) { pages = ScanPageList.shifting(pages, id, by: step) }

    func dropRewrite(_ id: String) {
        guard let index = index(of: id) else { return }
        pages[index].rewrite = nil
    }

    // MARK: Previews

    func previewKey(_ page: ScanPage, edge: Int) -> String {
        "\(page.id)-\(page.turns)-\(page.mode.rawValue)-\(crop && page.quad != nil)-\(edge)"
    }

    func cachedPreview(_ page: ScanPage, edge: Int = ScanGeometry.previewEdge) -> UIImage? {
        previews.object(forKey: previewKey(page, edge: edge) as NSString)
    }

    func preview(_ page: ScanPage, edge: Int = ScanGeometry.previewEdge) async -> UIImage? {
        let key = previewKey(page, edge: edge) as NSString
        if let image = previews.object(forKey: key) { return image }
        let folder = self.folder, crop = self.crop
        let image = await Task.detached(priority: .utility) { ScanImaging.preview(page, folder: folder, crop: crop, edge: edge) }.value
        if let image, let cg = image.cgImage { previews.setObject(image, forKey: key, cost: cg.bytesPerRow * cg.height) }
        return image
    }

    // MARK: Setting anew

    /// The pages without a page set anew, or all of them when every one has one.
    var pagesToRewrite: [String] {
        let open = pages.filter { $0.rewrite == nil }.map(\.id)
        return open.isEmpty ? pages.map(\.id) : open
    }

    /// The pages `ids` set anew by Claude through the API, one after the other. Stops at the first failure that is
    /// not about one page (no key, no credit, no connection); a page whose answer cannot be read keeps its photo.
    func rewriteWithAPI(_ ids: [String]) async {
        guard let key = ClaudeKey.load()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            problem = tr("Kein Claude-API-Key eingestellt (Einstellungen › Claude). Du kannst die Seite stattdessen über einen Chat neu setzen lassen.")
            return
        }
        let folder = self.folder, crop = self.crop
        var problems: [String] = []
        loop: for (number, id) in ids.enumerated() {
            guard let page = pages.first(where: { $0.id == id }) else { continue }
            if ids.count > 1 { working = tr("Seite \(number + 1) von \(ids.count) wird neu gesetzt …") }
            rewriting.insert(id)
            defer { rewriting.remove(id) }
            guard let picture = await Task.detached(priority: .userInitiated, operation: { RewriteAI.picture(page, folder: folder, crop: crop) }).value else {
                problems.append(RewriteAI.Failure.picture.localizedDescription)
                continue
            }
            switch await RewriteAI.run(picture: picture, key: key) {
            case let .success(blocks):
                if let index = index(of: id) { pages[index].rewrite = blocks }
            case let .failure(failure):
                let position = (index(of: id) ?? 0) + 1
                problems.append(ids.count > 1 ? tr("Seite \(position): \(failure.localizedDescription)") : failure.localizedDescription)
                // No key, no credit, no connection: every further page would fail the same way.
                if case let .request(request) = failure, !request.mayHaveCost { break loop }
            }
        }
        working = nil
        if !problems.isEmpty { problem = problems.joined(separator: "\n") }
    }

    /// Pictures and prompt for a chat (at most RewriteFormat.chatPictureLimit pages); the answer is taken when it comes.
    func copyChatRequest(_ ids: [String]) async {
        let chosen = Array(ids.prefix(RewriteFormat.chatPictureLimit))
        let folder = self.folder, crop = self.crop
        let chosenPages = chosen.compactMap { id in pages.first { $0.id == id } }
        working = tr("Bilder werden vorbereitet …")
        let pictures = await Task.detached(priority: .userInitiated) { chosenPages.compactMap { RewriteAI.picture($0, folder: folder, crop: crop) } }.value
        working = nil
        guard pictures.count == chosenPages.count, !pictures.isEmpty else {
            problem = RewriteAI.Failure.picture.localizedDescription
            return
        }
        _ = RewriteAI.copyChatRequest(pictures: pictures)
        chatWaiting = chosenPages.map(\.id)
        attachClipboard()
        let note = ids.count > chosen.count ? tr(" (die ersten \(chosen.count) von \(ids.count) Seiten; danach die nächsten)") : ""
        working = nil
        notice = pictures.count == 1
            ? tr("Bild und Prompt kopiert – in einen Chat einfügen, die Antwort kopieren und hierher zurückkommen\(note).")
            : tr("\(pictures.count) Bilder und Prompt kopiert – in einen Chat einfügen, die Antwort kopieren und hierher zurückkommen\(note).")
    }

    /// A short message under the grid.
    @Published var notice: String?

    /// A chat's answer for the waiting pages. True when it was taken.
    @discardableResult
    func takeChatAnswer(_ text: String) -> Bool {
        guard let waiting = chatWaiting, !waiting.isEmpty else { return false }
        switch RewriteFormat.parse(text, expected: waiting.count) {
        case let .success(found):
            for (id, blocks) in zip(waiting, found) where !blocks.isEmpty {
                if let index = index(of: id) { pages[index].rewrite = blocks }
            }
            chatWaiting = nil
            notice = waiting.count == 1 ? tr("Seite neu gesetzt.") : tr("\(waiting.count) Seiten neu gesetzt.")
            ClipboardAnswer.clear(RewriteFormat.clipboardKind)
            return true
        case let .failure(problem):
            self.problem = problem.localizedDescription
            return false
        }
    }

    func attachClipboard() {
        detachClipboard()
        clipboardToken = ClipboardAnswer.attach(RewriteFormat.clipboardKind) { [weak self] text in self?.takeChatAnswer(text) ?? false }
    }

    func detachClipboard() {
        ClipboardAnswer.detach(RewriteFormat.clipboardKind, token: clipboardToken)
        clipboardToken = nil
    }
}

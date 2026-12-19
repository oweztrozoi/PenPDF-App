import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VisionKit

//  The screen after scanning or picking photos: the pages as a grid (drag to reorder; tap for a page's own screen;
//  hold for its menu), more pages from the camera, the photo library or the Files app, the mode for one page or for
//  all (Farbe, Graustufen, aufgehellt, Schwarz-Weiß), "Dokument zuschneiden" for photos, the page format, "Sauber neu
//  setzen" by Claude or a chat. Then one PDF into the library (a new document) or the pages as sheets into the open
//  document. Nothing is written before that; cancelled, the session's folder goes (ScanSession.swift).

enum ScanStart: String, Identifiable {
    case camera, photos, files
    var id: String { rawValue }
}

/// What the screen is for.
enum ScanPurpose {
    /// A new document in this folder of the library.
    case newDocument(folder: [String])
    /// Sheets after the current one in the open document.
    case insert
}

struct ScanEditorView: View {
    @Environment(\.appLanguage) private var appLanguage
    let purpose: ScanPurpose
    let start: ScanStart
    /// Does the work with the finished session (writes the PDF or the sheets). Throws: the screen stays, nothing lost.
    let finish: (ScanSession, _ name: String) async throws -> Void
    let close: () -> Void

    @StateObject private var session = ScanSession()
    @State private var name = tr("Scan \(ImportLogic.stamp(Date()))")
    @State private var showCamera = false
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var started = false
    @State private var confirmCancel = false
    @State private var saving = false
    @State private var detail: ScanPageDetailItem?
    @State private var dropTarget: String?

    private var isNew: Bool { if case .newDocument = purpose { return true }; return false }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(session.pages.isEmpty ? (isNew ? tr("Scannen") : tr("Seiten einfügen"))
                                 : session.pages.count == 1 ? tr("1 Seite") : tr("\(session.pages.count) Seiten"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
        }
        .interactiveDismissDisabled(!session.pages.isEmpty)
        .onAppear(perform: begin)
        .onDisappear { session.detachClipboard() }
        .fullScreenCover(isPresented: $showCamera) {
            DocumentCameraView { result in
                showCamera = false
                cameraFinished(result)
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showPhotos) {
            PhotoPickerView { providers in
                showPhotos = false
                if providers.isEmpty { closeIfEmpty() } else { Task { await session.add(photos: providers) } }
            }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            switch result {
            case let .success(urls) where !urls.isEmpty: Task { await session.add(files: urls) }
            case .success: closeIfEmpty()
            case let .failure(error): session.problem = error.localizedDescription
            }
        }
        .sheet(item: $detail) { item in
            ScanPageDetail(session: session, id: item.id)
        }
        .alert(tr("Hinweis"), isPresented: Binding(get: { session.problem != nil }, set: { if !$0 { session.problem = nil } })) {
            Button("OK") { closeIfEmpty() }
        } message: {
            Text(session.problem ?? "")
        }
        .confirmationDialog(tr("Verwerfen?"), isPresented: $confirmCancel, titleVisibility: .visible) {
            Button(session.pages.count == 1 ? tr("Seite verwerfen") : tr("\(session.pages.count) Seiten verwerfen"), role: .destructive) { end() }
            Button(tr("Weiter bearbeiten"), role: .cancel) {}
        } message: {
            Text(tr("Die aufgenommenen Seiten sind noch nicht gesichert."))
        }
    }

    @ViewBuilder
    private var content: some View {
        if session.pages.isEmpty {
            VStack(spacing: 18) {
                if let working = session.working {
                    ProgressView(working)
                } else {
                    ContentUnavailableView(tr("Noch keine Seiten"), systemImage: "doc.viewfinder",
                                           description: Text(tr("Scanne Seiten mit der Kamera oder nimm Fotos oder Bilder aus der Dateien-App.")))
                    addButtons.buttonStyle(.bordered)
                }
            }
            .padding()
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    options
                    grid
                    if let notice = session.notice {
                        Text(notice).font(.footnote).foregroundStyle(.secondary)
                    }
                    if session.chatWaiting != nil { chatAnswer }
                }
                .padding(20)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .overlay {
                if let working = session.working ?? (saving ? tr("Wird gesichert …") : nil) {
                    ProgressView(working)
                        .padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .safeAreaInset(edge: .bottom) { bottomBar }
        }
    }

    /// Scannen, Fotos, Dateien: one line each, symbols only when the row is tight (never "Scan-nen").
    private var addButtons: some View {
        FittingRow { compact in addButtons(compact: compact) }
    }

    private func addButtons(compact: Bool) -> some View {
        HStack(spacing: 12) {
            Button { openCamera() } label: { sourceLabel(tr("Scannen"), "doc.viewfinder", compact) }
            Button { showPhotos = true } label: { sourceLabel(tr("Fotos"), "photo.on.rectangle", compact) }
            Button { showFiles = true } label: { sourceLabel(tr("Dateien"), "folder", compact) }
        }
    }

    @ViewBuilder
    private func sourceLabel(_ title: String, _ symbol: String, _ compact: Bool) -> some View {
        if compact {
            Label(title, systemImage: symbol).labelStyle(.iconOnly).help(title)
        } else {
            Label(title, systemImage: symbol).lineLimit(1)
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isNew {
                TextField(tr("Name"), text: $name)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3)
            }
            // Full words on one line while they fit, else two rows; never a word broken.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { optionButtons }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 10) { optionButtons }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 10) { optionButtons.labelStyle(.iconOnly) }
            }
            .buttonStyle(.bordered)
        }
    }

    @ViewBuilder
    private var optionButtons: some View {
        Menu {
            ForEach(ScanMode.allCases, id: \.self) { mode in
                Button { session.setMode(mode, for: nil) } label: { Label(mode.title, systemImage: mode.symbol) }
            }
        } label: {
            Label(allModeTitle, systemImage: "camera.filters").lineLimit(1)
        }
        Menu {
            Picker(tr("Seitenformat"), selection: $session.format) {
                ForEach(ScanPageFormat.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        } label: {
            Label(session.format.title, systemImage: "doc").lineLimit(1)
        }
        if session.pages.contains(where: { $0.source == .photo }) {
            Toggle(isOn: $session.crop) { Label(tr("Dokument zuschneiden"), systemImage: "crop").lineLimit(1) }
                .toggleStyle(.button)
        }
    }

    private var allModeTitle: String {
        let modes = Set(session.pages.map(\.mode))
        return modes.count == 1 ? tr("Alle: \(modes.first!.title)") : tr("Modus für alle …")
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 190), spacing: 16)], spacing: 18) {
            ForEach(Array(session.pages.enumerated()), id: \.element.id) { index, page in
                Button { detail = ScanPageDetailItem(id: page.id) } label: {
                    ScanPageCell(session: session, page: page, number: index + 1, dropTarget: dropTarget == page.id)
                }
                .buttonStyle(.plain)
                .draggable(page.id)
                .dropDestination(for: String.self) { items, _ in
                    guard let moved = items.first, session.index(of: moved) != nil else { return false }
                    withAnimation { session.move(moved, onto: page.id) }
                    dropTarget = nil
                    return true
                } isTargeted: { over in
                    if over { dropTarget = page.id } else if dropTarget == page.id { dropTarget = nil }
                }
                .contextMenu { ScanPageMenu(session: session, id: page.id) }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: session.pages.map(\.id))
    }

    private var chatAnswer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("Antwort des Chats")).font(.headline)
            Text(tr("Kopiere die ganze Antwort des Chats und komm hierher zurück – sie wird von selbst übernommen. Sonst hier einsetzen."))
                .font(.footnote).foregroundStyle(.secondary)
            HStack {
                PasteButton(payloadType: String.self) { strings in
                    let text = strings.joined(separator: "\n")
                    Task { @MainActor in session.takeChatAnswer(text) }
                }
                Button(tr("Nicht mehr warten"), role: .cancel) {
                    session.chatWaiting = nil
                    ClipboardAnswer.clear(RewriteFormat.clipboardKind)
                    session.detachClipboard()
                }
                .buttonStyle(.bordered)
                .lineLimit(1)
                .fixedSize()
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private var bottomBar: some View {
        // The whole row decides: full words while they fit, then the sources as symbols, then everything as symbols.
        ViewThatFits(in: .horizontal) {
            bottomRow(sources: false, rewrite: false)
            bottomRow(sources: true, rewrite: false)
            bottomRow(sources: true, rewrite: true)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func bottomRow(sources: Bool, rewrite compactRewrite: Bool) -> some View {
        HStack(spacing: 12) {
            addButtons(compact: sources).buttonStyle(.bordered)
            Spacer(minLength: 12)
            Menu {
                Section(session.pagesToRewrite.count == session.pages.count ? tr("Alle Seiten sauber neu setzen")
                        : tr("\(session.pagesToRewrite.count) noch nicht neu gesetzte Seiten")) {
                    ForEach(RewriteAI.offeredWays()) { way in
                        Button { rewrite(session.pagesToRewrite, way: way) } label: { Label(way.title, systemImage: way.symbol) }
                    }
                }
                Section(tr("Neu gesetzte Seiten")) {
                    Picker(tr("Ergebnis"), selection: $session.placement) {
                        ForEach(RewritePlacement.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
            } label: {
                if compactRewrite {
                    Label(tr("Sauber neu setzen"), systemImage: "text.badge.star").labelStyle(.iconOnly)
                } else {
                    Label(tr("Sauber neu setzen"), systemImage: "text.badge.star").lineLimit(1)
                }
            }
            .buttonStyle(.bordered)
            .disabled(session.working != nil || saving)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(tr("Abbrechen")) {
                if session.pages.isEmpty { end() } else { confirmCancel = true }
            }
            .disabled(saving)
        }
        ToolbarItem(placement: .confirmationAction) {
            Group {
                if isNew {
                    Button(tr("Sichern")) { save() }
                } else {
                    // Into the open document: onto the sheet one is on (to write over, move, resize) or as sheets.
                    Menu(tr("Einfügen")) {
                        Button { save(onSheet: true) } label: {
                            Label(session.pages.count == 1 ? tr("Auf dieses Blatt") : tr("Alle auf dieses Blatt"), systemImage: "photo.badge.plus")
                        }
                        Button { save(onSheet: false) } label: {
                            Label(session.pages.count == 1 ? tr("Als neue Seite") : tr("Als neue Seiten"), systemImage: "doc.badge.plus")
                        }
                    }
                    .menuStyle(.button)
                    .fontWeight(.semibold)
                }
            }
            .disabled(session.pages.isEmpty || session.working != nil || saving || !session.rewriting.isEmpty)
        }
    }

    // MARK: Actions

    private func begin() {
        guard !started else { return }
        started = true
        switch start {
        case .camera: openCamera()
        case .photos: showPhotos = true
        case .files: showFiles = true
        }
    }

    private func openCamera() {
        if let problem = ScanCamera.problem() {
            session.problem = problem
            return
        }
        // Presented by UIKit (full width, the window's traits); SwiftUI's cover only when that cannot be done.
        if !DocumentCamera.present({ cameraFinished($0) }) { showCamera = true }
    }

    private func cameraFinished(_ result: Result<VNDocumentCameraScan?, Error>) {
        switch result {
        case let .success(scan?): Task { await session.add(scan: scan) }
        case .success(nil): closeIfEmpty()
        case let .failure(error):
            session.problem = tr("Die Kamera hat abgebrochen: \(error.localizedDescription)")
        }
    }

    /// Back from a source with nothing: the screen goes when no page came at all.
    private func closeIfEmpty() {
        guard session.pages.isEmpty, session.working == nil, session.problem == nil else { return }
        end()
    }

    private func end() {
        session.discard()
        close()
    }

    private func rewrite(_ ids: [String], way: RewriteAI.Way) {
        Task {
            switch way {
            case .api: await session.rewriteWithAPI(ids)
            case .chat: await session.copyChatRequest(ids)
            }
        }
    }

    private func save(onSheet: Bool = false) {
        session.onSheet = onSheet
        saving = true
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                try await finish(session, title.isEmpty ? tr("Scan \(ImportLogic.stamp(Date()))") : title)
                saving = false
                end()
            } catch {
                saving = false
                session.working = nil
                session.problem = error.localizedDescription
            }
        }
    }
}

struct ScanPageDetailItem: Identifiable {
    let id: String
}

/// A page in the grid: its preview as it will come out, its number, its mode, and whether it is set anew.
struct ScanPageCell: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var session: ScanSession
    let page: ScanPage
    let number: Int
    let dropTarget: Bool
    @State private var image: UIImage?

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color(uiColor: .tertiarySystemFill))
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    ProgressView()
                }
                if session.rewriting.contains(page.id) {
                    Color.black.opacity(0.25)
                    ProgressView().tint(.white)
                }
            }
            .frame(height: 190)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(dropTarget ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: dropTarget ? 3 : 1))
            .overlay(alignment: .topTrailing) {
                if page.rewrite != nil {
                    Image(systemName: "text.badge.star")
                        .font(.caption.bold())
                        .padding(5)
                        .background(.thinMaterial, in: Circle())
                        .padding(5)
                        .accessibilityLabel(tr("Neu gesetzt"))
                }
            }
            HStack(spacing: 4) {
                Text("\(number)").font(.footnote.monospacedDigit().bold())
                Text(page.mode.short).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .task(id: session.previewKey(page, edge: ScanGeometry.previewEdge) + "\(session.previewGeneration)") {
            image = session.cachedPreview(page)
            if image == nil { image = await session.preview(page) }
        }
    }
}

/// A page's actions, in its context menu and on its own screen.
struct ScanPageMenu: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var session: ScanSession
    let id: String

    var body: some View {
        if let index = session.index(of: id) {
            let page = session.pages[index]
            Section {
                Button { session.turn(id, by: -1) } label: { Label(tr("Nach links drehen"), systemImage: "rotate.left") }
                Button { session.turn(id, by: 1) } label: { Label(tr("Nach rechts drehen"), systemImage: "rotate.right") }
            }
            Section(tr("Modus")) {
                ForEach(ScanMode.allCases, id: \.self) { mode in
                    Button { session.setMode(mode, for: id) } label: {
                        Label(mode.title, systemImage: page.mode == mode ? "checkmark" : mode.symbol)
                    }
                }
            }
            Section(tr("Sauber neu setzen")) {
                ForEach(RewriteAI.offeredWays()) { way in
                    Button {
                        Task {
                            switch way {
                            case .api: await session.rewriteWithAPI([id])
                            case .chat: await session.copyChatRequest([id])
                            }
                        }
                    } label: { Label(way.title, systemImage: way.symbol) }
                }
                if page.rewrite != nil {
                    Button(role: .destructive) { session.dropRewrite(id) } label: { Label(tr("Neu gesetzte Seite entfernen"), systemImage: "xmark.circle") }
                }
            }
            Section {
                if index > 0 { Button { session.shift(id, by: -1) } label: { Label(tr("Nach vorn"), systemImage: "arrow.left") } }
                if index < session.pages.count - 1 { Button { session.shift(id, by: 1) } label: { Label(tr("Nach hinten"), systemImage: "arrow.right") } }
                Button(role: .destructive) { session.remove(id) } label: { Label(tr("Seite löschen"), systemImage: "trash") }
            }
        }
    }
}

/// A page on a screen of its own: large, with its actions and the page set anew from it.
struct ScanPageDetail: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var session: ScanSession
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var rewritten: [UIImage] = []
    @State private var showRewrite = false

    var body: some View {
        NavigationStack {
            Group {
                if let index = session.index(of: id) {
                    let page = session.pages[index]
                    ScrollView {
                        VStack(spacing: 16) {
                            Picker(tr("Ansicht"), selection: $showRewrite) {
                                Text(tr("Foto")).tag(false)
                                Text(tr("Neu gesetzt")).tag(true)
                            }
                            .pickerStyle(.segmented)
                            .disabled(page.rewrite == nil)
                            if showRewrite, page.rewrite != nil {
                                ForEach(rewritten.indices, id: \.self) { number in
                                    Image(uiImage: rewritten[number]).resizable().scaledToFit()
                                        .background(Color.white)
                                        .shadow(radius: 2)
                                }
                                if rewritten.isEmpty { ProgressView() }
                            } else if let image {
                                Image(uiImage: image).resizable().scaledToFit().shadow(radius: 2)
                            } else {
                                ProgressView().frame(height: 300)
                            }
                            if session.rewriting.contains(id) { ProgressView(tr("Wird neu gesetzt …")) }
                        }
                        .padding(20)
                    }
                    .navigationTitle(tr("Seite \(index + 1)"))
                    .task(id: session.previewKey(page, edge: 1200) + "\(session.previewGeneration)") {
                        image = await session.preview(page, edge: 1200)
                    }
                    .task(id: page.rewrite) {
                        guard let blocks = page.rewrite else { rewritten = []; return }
                        rewritten = RewriteRender.images(blocks, scale: 1.4).map { UIImage(cgImage: $0) }
                        if !rewritten.isEmpty { showRewrite = true }
                    }
                } else {
                    ContentUnavailableView(tr("Seite gelöscht"), systemImage: "trash")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu { ScanPageMenu(session: session, id: id) } label: { Label(tr("Aktionen"), systemImage: "ellipsis.circle") }
                }
                ToolbarItem(placement: .confirmationAction) { Button(tr("Fertig")) { dismiss() } }
            }
        }
    }
}

// MARK: - Ways in

/// The new document from a session: one PDF written into the library's incoming folder and taken in like any
/// imported PDF (AppModel.importStaged: Drive, the index, "nur auf diesem iPad"), then put into `folder`.
@MainActor
enum ScanFinish {
    static func newDocument(_ session: ScanSession, name: String, folder: [String], model: AppModel, library: Library) async throws -> Doc {
        let incoming = library.store.incomingURL
        let pages = session.pages, source = session.folder, crop = session.crop, format = session.format, placement = session.placement
        session.working = tr("PDF wird geschrieben …")
        let staged = try await Task.detached(priority: .userInitiated) { () throws -> URL in
            try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
            let url = incoming.appendingPathComponent(UUID().uuidString + ".pdf")
            try ScanExport.writePDF(pages, folder: source, crop: crop, format: format, placement: placement, title: name, to: url) { done, total in
                Task { @MainActor in session.working = tr("Seite \(done) von \(total) wird geschrieben …") }
            }
            return url
        }.value
        session.working = tr("Wird übernommen …")
        defer { session.working = nil }
        let doc = try await model.importStaged(staged, name: TemplateNewDocument.fileName(for: name), fallback: tr("Scan"), origin: .created)
        if !folder.isEmpty { library.moveDocuments([doc.id], to: folder) }
        return doc
    }

    /// The pages as sheets after the current one in the open document, or (`session.onSheet`) their pictures onto the
    /// current sheet. Throws when none could be laid in.
    static func insert(_ session: ScanSession, controller: ReaderController) async throws {
        if session.onSheet {
            try await placeOnSheet(session, controller: controller)
            return
        }
        let pages = session.pages, source = session.folder, crop = session.crop, format = session.format, placement = session.placement
        let out = session.folder.appendingPathComponent("sheets", isDirectory: true)
        session.working = tr("Seiten werden vorbereitet …")
        defer {
            session.working = nil
            try? FileManager.default.removeItem(at: out)
        }
        let sheets = try await Task.detached(priority: .userInitiated) {
            try ScanExport.sheets(pages, folder: source, crop: crop, format: format, placement: placement, into: out) { done, total in
                Task { @MainActor in session.working = tr("Seite \(done) von \(total) wird vorbereitet …") }
            }
        }.value
        // All or nothing: the session (and its pages) stays unless every sheet went in.
        let inserted = controller.insertPictureSheets(sheets.map { ($0.png, $0.size, $0.picture) }, after: nil)
        guard !sheets.isEmpty, inserted == sheets.count else { throw ScanInsertProblem.notInserted }
    }

    /// The pages' pictures (in their modes, cut out, turned; pages set anew are not laid) onto the sheet one is on,
    /// as stickers. Throws when they could not be laid.
    static func placeOnSheet(_ session: ScanSession, controller: ReaderController) async throws {
        let pages = session.pages, source = session.folder, crop = session.crop
        let out = session.folder.appendingPathComponent("on-sheet", isDirectory: true)
        session.working = tr("Bilder werden vorbereitet …")
        defer {
            session.working = nil
            try? FileManager.default.removeItem(at: out)
        }
        let urls = try await Task.detached(priority: .userInitiated) {
            try ScanExport.pictures(pages, folder: source, crop: crop, into: out) { done, total in
                Task { @MainActor in session.working = tr("Bild \(done) von \(total) wird vorbereitet …") }
            }
        }.value
        let placed = controller.placePictures(urls)
        guard !urls.isEmpty, placed == urls.count else { throw ScanInsertProblem.notPlaced }
    }
}

enum ScanInsertProblem: LocalizedError {
    case notInserted
    case notPlaced

    var errorDescription: String? {
        switch self {
        case .notInserted:
            return tr("Die Seiten konnten nicht eingefügt werden (das Dokument ist schreibgeschützt, noch nicht geladen oder ein Seitenbild ließ sich nicht speichern). Der Scan bleibt erhalten.")
        case .notPlaced:
            return tr("Die Bilder konnten nicht aufs Blatt gelegt werden (das Dokument ist schreibgeschützt, noch nicht geladen, das Blatt trägt schon zu viele Bilder oder ein Bild ließ sich nicht speichern). Der Scan bleibt erhalten.")
        }
    }
}

/// "Seite(n) scannen" and "Seite(n) aus Fotos" in the reader's menu.
struct ScanReaderMenuItems: View {
    @Environment(\.appLanguage) private var appLanguage
    let open: (ScanStart) -> Void

    var body: some View {
        Button { open(.camera) } label: { Label(tr("Seite(n) scannen …"), systemImage: "doc.viewfinder") }
        Button { open(.photos) } label: { Label(tr("Seite(n) aus Fotos …"), systemImage: "photo.on.rectangle") }
    }
}

extension View {
    /// The scan screen over the reader, inserting into its document.
    func scanInsertSheet(_ start: Binding<ScanStart?>, controller: ReaderController) -> some View {
        sheet(item: start) { item in
            ScanEditorView(purpose: .insert, start: item, finish: { session, _ in
                try await ScanFinish.insert(session, controller: controller)
            }, close: { start.wrappedValue = nil })
        }
    }
}

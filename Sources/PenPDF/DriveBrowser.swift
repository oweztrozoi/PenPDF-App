import SwiftUI

/// Where a list of Drive entries comes from.
enum DrivePlace: Hashable {
    case folder(id: String, name: String)
    case sharedWithMe
    case sharedDrives

    var title: String {
        switch self {
        case .folder(_, let name): return name
        case .sharedWithMe: return tr("Für mich freigegeben")
        case .sharedDrives: return tr("Geteilte Ablagen")
        }
    }
}

/// Sheet for picking a PDF from Google Drive. One tap on a PDF downloads and opens it.
struct DriveBrowser: View {
    @Environment(\.appLanguage) private var appLanguage
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let onImported: (Doc) -> Void

    @State private var path: [DrivePlace] = []
    @State private var search = ""
    @State private var results: [DriveFile]?
    @State private var recent: [DriveFile]?
    @State private var searchError: String?
    @StateObject private var importer = Importer()

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let results {
                    Section(tr("Treffer")) {
                        if results.isEmpty { Text(tr("Nichts gefunden")).foregroundStyle(.secondary) }
                        ForEach(results) { file in row(file) }
                    }
                } else if !search.isEmpty {
                    if let searchError {
                        Text(searchError).foregroundStyle(.orange)
                    } else {
                        HStack { ProgressView(); Text(tr("Suche …")).foregroundStyle(.secondary) }
                    }
                } else {
                    Section(tr("Orte")) {
                        NavigationLink(value: DrivePlace.folder(id: "root", name: tr("Meine Ablage"))) {
                            Label(tr("Meine Ablage"), systemImage: "externaldrive")
                        }
                        NavigationLink(value: DrivePlace.sharedWithMe) {
                            Label(tr("Für mich freigegeben"), systemImage: "person.2")
                        }
                        NavigationLink(value: DrivePlace.sharedDrives) {
                            Label(tr("Geteilte Ablagen"), systemImage: "externaldrive.connected.to.line.below")
                        }
                    }
                    Section(tr("Zuletzt verwendete PDFs")) {
                        if let recent {
                            if recent.isEmpty { Text(tr("Keine PDFs gefunden")).foregroundStyle(.secondary) }
                            ForEach(recent) { file in row(file) }
                        } else {
                            HStack { ProgressView(); Text(tr("Lädt …")).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            .navigationTitle(tr("Google Drive"))
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: DrivePlace.self) { place in
                DriveFolderView(place: place, importer: importer)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Abbrechen")) { dismiss() } }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: tr("In Drive suchen"))
            .task(id: search) { await runSearch() }
            .task {
                if recent == nil { recent = (try? await model.drive?.recentPDFs(limit: 25)) ?? [] }
            }
        }
        .overlay { ImportOverlay(importer: importer) }
        .onAppear {
            importer.model = model
            importer.onImported = onImported
        }
        .interactiveDismissDisabled(importer.current != nil)
    }

    private func row(_ file: DriveFile) -> some View {
        DriveRow(file: file, importer: importer) { path.append(.folder(id: file.id, name: file.name)) }
    }

    private func runSearch() async {
        let q = search.trimmingCharacters(in: .whitespaces)
        results = nil
        searchError = nil
        guard !q.isEmpty else { return }
        // Wait for a pause in typing; a newer keystroke cancels this task.
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard !Task.isCancelled, let drive = model.drive else { return }
        do {
            let found = try await drive.search(q)
            if !Task.isCancelled { results = found }
        } catch DriveError.cancelled {
        } catch {
            if !Task.isCancelled { searchError = error.localizedDescription }
        }
    }
}

/// Runs the download and tells every list what is going on.
@MainActor
final class Importer: ObservableObject {
    @Published var current: DriveFile?
    @Published var progress: Double = 0
    @Published var error: String?
    weak var model: AppModel?
    var onImported: ((Doc) -> Void)?
    private var task: Task<Void, Never>?

    func start(_ file: DriveFile) {
        guard current == nil, let model else { return }
        current = file
        progress = 0
        error = nil
        task = Task {
            do {
                let doc = try await model.importFile(file) { value in
                    Task { @MainActor [weak self] in self?.progress = value }
                }
                current = nil
                onImported?(doc)
            } catch DriveError.cancelled {
                current = nil
            } catch {
                current = nil
                self.error = error.localizedDescription
            }
        }
    }

    func cancel() {
        task?.cancel()
    }
}

private struct ImportOverlay: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var importer: Importer

    var body: some View {
        if let file = importer.current {
            ZStack {
                Color.black.opacity(0.25).ignoresSafeArea()
                VStack(spacing: 14) {
                    Text(tr("Lade „\(file.name)“")).font(.headline).multilineTextAlignment(.center).lineLimit(3)
                    if importer.progress > 0 {
                        ProgressView(value: importer.progress)
                    } else {
                        ProgressView()
                    }
                    Button(tr("Abbrechen")) { importer.cancel() }
                }
                .padding(24)
                .frame(maxWidth: 340)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
        } else if let error = importer.error {
            VStack {
                Spacer()
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).font(.footnote)
                    Spacer()
                    Button("OK") { importer.error = nil }
                }
                .padding(14)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                .padding()
            }
        }
    }
}

private struct DriveRow: View {
    @Environment(\.appLanguage) private var appLanguage
    @EnvironmentObject private var library: Library
    let file: DriveFile
    @ObservedObject var importer: Importer
    let openFolder: () -> Void

    var body: some View {
        Button {
            if file.isFolder { openFolder() } else { importer.start(file) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: file.isFolder ? "folder.fill" : "doc.richtext.fill")
                    .foregroundStyle(file.isFolder ? Color.blue : Color.red)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name).foregroundStyle(.primary).lineLimit(2)
                    if !file.isFolder, let detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if file.isFolder {
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                } else if library.doc(driveFileID: file.id) != nil {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Image(systemName: "arrow.down.circle").foregroundStyle(.blue)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var detail: String? {
        var parts: [String] = []
        if let date = file.modifiedTime {
            parts.append(date.formatted(date: .abbreviated, time: .omitted))
        }
        if let size = file.size {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private struct DriveFolderView: View {
    @Environment(\.appLanguage) private var appLanguage
    @EnvironmentObject private var model: AppModel
    let place: DrivePlace
    @ObservedObject var importer: Importer

    @State private var files: [DriveFile]?
    @State private var drives: [SharedDrive]?
    @State private var error: String?

    var body: some View {
        List {
            if let error {
                Section {
                    Text(error).foregroundStyle(.orange)
                    Button(tr("Erneut versuchen")) { Task { await load() } }
                }
            } else if let drives {
                if drives.isEmpty { Text(tr("Keine geteilten Ablagen")).foregroundStyle(.secondary) }
                ForEach(drives) { drive in
                    NavigationLink(value: DrivePlace.folder(id: drive.id, name: drive.name)) {
                        Label(drive.name, systemImage: "externaldrive")
                    }
                }
            } else if let files {
                if files.isEmpty { Text(tr("Keine Ordner oder PDFs hier")).foregroundStyle(.secondary) }
                ForEach(files) { file in
                    if file.isFolder {
                        NavigationLink(value: DrivePlace.folder(id: file.id, name: file.name)) {
                            Label(file.name, systemImage: "folder.fill")
                        }
                    } else {
                        DriveRow(file: file, importer: importer) {}
                    }
                }
            } else {
                HStack { ProgressView(); Text(tr("Lädt …")).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(place.title)
        .refreshable { await load() }
        .task { if files == nil && drives == nil { await load() } }
    }

    private func load() async {
        guard let drive = model.drive else { return }
        error = nil
        do {
            switch place {
            case .folder(let id, _): files = try await drive.list(folderID: id)
            case .sharedWithMe: files = try await drive.sharedWithMe()
            case .sharedDrives: drives = try await drive.sharedDrives()
            }
        } catch DriveError.cancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

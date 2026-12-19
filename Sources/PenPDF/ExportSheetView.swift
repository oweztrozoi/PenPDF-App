import SwiftUI

//  "Exportieren …": one sheet for the reader (its bar or "Mehr", the page overview's chosen sheets) and the library
//  (a document's menu, several chosen documents). What: the whole document, sheets from–to, the chosen sheets. As what:
//  PDF with notes, without notes, only the notes, pictures, with switches for stickers, the AI's marks, paper colours
//  and templates, the table of contents as bookmarks, and the file name. Where: share, Files, Photos (pictures),
//  print. The work: ExportSheetJob.swift; the choices as data: ExportSheetLogic.swift.

struct ExportSheetView: View {
    @Environment(\.appLanguage) private var appLanguage
    /// One document (the reader, a document's menu) or several (the library's selection: each whole).
    let sources: [ExportSource]
    /// The chosen sheets of the overview, when it came from there.
    var selection: [String] = []
    /// Called before the files are read (the reader writes what is on screen).
    var prepare: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    private enum What: Hashable { case all, range, selection }
    private enum Target { case share, files, photos, print }

    @State private var what: What = .all
    @State private var from = "1"
    @State private var to = "1"
    @State private var settings = ExportSettings.load(UserDefaults.standard.data(forKey: ExportSettings.key))
    @State private var fileName = ""
    @State private var nameEdited = false
    @State private var count = 0
    @State private var running: ExportProgress?
    @State private var fraction: Double = 0
    @State private var problem: String?
    @State private var notice: String?

    private var single: ExportSource? { sources.count == 1 ? sources.first : nil }

    var body: some View {
        NavigationStack {
            Form {
                if single != nil { whatSection }
                formatSection
                optionsSection
                if single != nil {
                    Section(tr("Dateiname")) {
                        TextField(tr("Dateiname"), text: Binding(get: { fileName }, set: { fileName = $0; nameEdited = true }))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Text(settings.format.isPDF ? ".pdf" : (count > 1 || what != .all ? tr("Ein Bild je Seite, nummeriert (.\(settings.imageType.fileExtension))") : ".\(settings.imageType.fileExtension)"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        Text(tr("\(sources.count) Dokumente, jedes ganz und als eigene Datei.")).foregroundStyle(.secondary)
                    }
                }
                targetSection
            }
            .disabled(running != nil)
            .navigationTitle(sources.count > 1 ? tr("\(sources.count) Dokumente exportieren") : tr("Exportieren"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("Schließen")) { running?.cancel(); dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if running != nil {
                    VStack(spacing: 8) {
                        ProgressView(value: fraction) { Text(tr("Wird exportiert …")) }
                        Button(tr("Abbrechen"), role: .destructive) { running?.cancel() }
                    }
                    .padding(16)
                    .background(.bar)
                }
            }
            .alert(tr("Export nicht möglich"), isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(problem ?? "") }
            .alert(tr("Gesichert"), isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(notice ?? "") }
        }
        .interactiveDismissDisabled(running != nil)
        .task { await setUp() }
        .onChange(of: settings) { _, new in
            UserDefaults.standard.set(new.data, forKey: ExportSettings.key)
            proposeName()
        }
        .onChange(of: what) { _, _ in proposeName() }
        .onChange(of: from) { _, _ in proposeName() }
        .onChange(of: to) { _, _ in proposeName() }
    }

    // MARK: Sections

    private var whatSection: some View {
        Section(tr("Was")) {
            Picker(tr("Umfang"), selection: $what) {
                Text(tr("Ganzes Dokument")).tag(What.all)
                Text(tr("Seiten von–bis")).tag(What.range)
                if !selection.isEmpty { Text(tr("Ausgewählte (\(selection.count))")).tag(What.selection) }
            }
            .pickerStyle(.segmented)
            if what == .range {
                HStack {
                    Text(tr("Von"))
                    TextField("1", text: $from).keyboardType(.numberPad).multilineTextAlignment(.center).frame(width: 60)
                        .textFieldStyle(.roundedBorder)
                    Text(tr("bis"))
                    TextField("\(max(count, 1))", text: $to).keyboardType(.numberPad).multilineTextAlignment(.center).frame(width: 60)
                        .textFieldStyle(.roundedBorder)
                    Spacer()
                    if let current = single?.currentSheet {
                        Button(tr("Aktuelle Seite")) {
                            from = "\(current + 1)"
                            to = "\(current + 1)"
                        }
                        .buttonStyle(.bordered)
                        .lineLimit(1)
                        .fixedSize()
                    }
                }
                if count > 0 {
                    Text(rangeText).font(.footnote).foregroundStyle(scope == nil ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
                }
            }
        }
    }

    private var rangeText: String {
        guard let range = ExportRangeLogic.range(from: from, to: to, count: count) else { return tr("Seitenzahlen von 1 bis \(count) eingeben.") }
        return range.count == 1 ? tr("Seite \(range.lowerBound) von \(count)") : tr("Seiten \(range.lowerBound)–\(range.upperBound) von \(count)")
    }

    private var formatSection: some View {
        Section {
            Picker(tr("Format"), selection: $settings.format) {
                ForEach(ExportFormat.allCases, id: \.self) { format in Text(format.title).tag(format) }
            }
            .pickerStyle(.menu)
            if settings.format == .notesOnly {
                Picker(tr("Hintergrund"), selection: $settings.whiteBackground) {
                    Text(tr("Weiß")).tag(true)
                    Text(tr("Durchsichtig")).tag(false)
                }
                .pickerStyle(.segmented)
            }
            if settings.format == .images {
                Picker(tr("Bildformat"), selection: $settings.imageType) {
                    ForEach(ExportImageType.allCases, id: \.self) { type in Text(type.title).tag(type) }
                }
                .pickerStyle(.segmented)
                Picker(tr("Auflösung"), selection: $settings.resolution) {
                    Text(tr("Bildschirm (72 dpi)")).tag(72)
                    Text(tr("Mittel (150 dpi)")).tag(150)
                    Text(tr("Druck (300 dpi)")).tag(300)
                }
            }
        } header: {
            Text(tr("Wie"))
        } footer: {
            Text(settings.format.detail)
        }
    }

    private var optionsSection: some View {
        Section(tr("Optionen")) {
            if settings.offersStickers { Toggle(tr("Sticker"), isOn: $settings.stickers) }
            if settings.offersReviewMarks { Toggle(tr("Markierungen der KI-Korrektur"), isOn: $settings.reviewMarks) }
            if settings.offersPaper { Toggle(tr("Papierfarbe und Vorlagen"), isOn: $settings.paper) }
            if settings.offersBookmarks { Toggle(tr("Inhaltsverzeichnis als Lesezeichen"), isOn: $settings.bookmarks) }
        }
    }

    private var targetSection: some View {
        Section(tr("Wohin")) {
            Button { start(.share) } label: { Label(tr("Teilen …"), systemImage: "square.and.arrow.up") }
            Button { start(.files) } label: { Label(tr("In Dateien sichern …"), systemImage: "folder") }
            if settings.format == .images {
                Button { start(.photos) } label: { Label(tr("In Fotos sichern"), systemImage: "photo.on.rectangle") }
            }
            if ExportDelivery.canPrint {
                Button { start(.print) } label: { Label(tr("Drucken …"), systemImage: "printer") }
            }
        }
        .disabled(single != nil && scope == nil)
    }

    // MARK: Work

    /// What the choices say; nil for a range that cannot be.
    private var scope: ExportScope? {
        switch what {
        case .all: return .all
        case .selection: return selection.isEmpty ? .all : .selection(selection)
        case .range:
            guard count > 0, let range = ExportRangeLogic.range(from: from, to: to, count: count) else { return count > 0 ? nil : .all }
            return .range(range)
        }
    }

    private func setUp() async {
        ExportJob.cleanUp()
        if !selection.isEmpty { what = .selection }
        guard let single else { return }
        var known = single.sheetCount
        if known <= 0 {
            known = await Task.detached(priority: .userInitiated) {
                ExportJob.sheetCount(original: single.original, directory: single.directory)
            }.value
        }
        count = known
        let current = (single.currentSheet ?? 0) + 1
        from = "\(min(max(current, 1), max(known, 1)))"
        to = from
        proposeName()
    }

    private func proposeName() {
        guard let single, !nameEdited else { return }
        var numbers: [Int]?
        switch scope {
        case let .range(range)?: numbers = Array(range)
        case let .selection(ids)?:
            numbers = ExportRangeLogic.positions(.selection(ids), count: single.sheetIDs.count, ids: single.sheetIDs)?.map { $0 + 1 }
        default: numbers = nil
        }
        fileName = ExportNaming.suggested(document: single.name, numbers: numbers, total: max(count, 1), format: settings.format)
    }

    private func start(_ target: Target) {
        guard running == nil, let chosenScope = single == nil ? Optional(ExportScope.all) : scope else { return }
        prepare()
        let progress = ExportProgress()
        running = progress
        fraction = 0
        let sources = self.sources, settings = self.settings
        let typed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name: String? = single == nil || typed.isEmpty ? nil : typed
        let poll = Task { @MainActor in
            while !Task.isCancelled {
                fraction = progress.fraction
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<[URL], Error> in
                Result { try ExportJob.run(sources, scope: chosenScope, settings: settings, fileName: name, progress: progress) }
            }.value
            poll.cancel()
            running = nil
            switch result {
            case let .failure(error):
                if case PDFExport.ExportError.cancelled = error { return }
                problem = error.localizedDescription
            case let .success(files):
                guard !files.isEmpty else {
                    problem = tr("Es gab nichts zu exportieren.")
                    return
                }
                deliver(files, to: target)
            }
        }
    }

    private func deliver(_ files: [URL], to target: Target) {
        switch target {
        case .share:
            ExportDelivery.share(files) { ExportJob.remove(files) }
        case .files:
            ExportDelivery.saveToFiles(files) { _ in ExportJob.remove(files) }
        case .photos:
            ExportDelivery.saveToPhotos(files) { failure in
                ExportJob.remove(files)
                if let failure { problem = failure } else { notice = files.count == 1 ? tr("Das Bild ist in Fotos.") : tr("\(files.count) Bilder sind in Fotos.") }
            }
        case .print:
            ExportDelivery.print(files, jobName: single?.name ?? "PenPDF") { ExportJob.remove(files) }
        }
    }
}

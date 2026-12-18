import SwiftUI
import UIKit

//  Plain lists for the trash and the storage of the library, reached from the settings ("Ablage"). The library
//  screen may show them differently later; what they do lives in Library, LibraryStore and AppModel.

/// The documents in the trash: back into the library, or deleted for good.
struct TrashView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @State private var deleting: [Doc] = []

    private var shown: [Doc] { library.trash.sorted { ($0.trashedAt ?? .distantPast) > ($1.trashedAt ?? .distantPast) } }

    var body: some View {
        List {
            Section {
                if library.trash.isEmpty {
                    Text("Der Papierkorb ist leer.").foregroundStyle(.secondary)
                }
                ForEach(shown) { doc in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(doc.name).lineLimit(2)
                            Text(days(doc)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Wiederherstellen") { model.restoreFromTrash(doc) }
                            .buttonStyle(.borderless)
                    }
                    .swipeActions {
                        Button("Löschen", role: .destructive) { deleting = [doc] }
                    }
                    .contextMenu {
                        Button { model.restoreFromTrash(doc) } label: { Label("Wiederherstellen", systemImage: "arrow.uturn.backward") }
                        Button(role: .destructive) { deleting = [doc] } label: { Label("Endgültig löschen", systemImage: "trash") }
                    }
                }
            } footer: {
                Text("Dokumente im Papierkorb werden nicht hochgeladen und nach 30 Tagen endgültig vom iPad gelöscht. In Google Drive ändert sich dabei nichts: Das Original und die Kopien im Ordner „PenPDF“ bleiben dort. Der Papierkorb gilt nur für dieses iPad: Andere iPads behalten das Dokument, eine neue Ablage (etwa nach einer Neuinstallation) holt gelöschte Dokumente aber nicht wieder aus Drive. Holst du eines aus dem Papierkorb zurück, bekommen neue Ablagen es wieder.")
            }
        }
        .navigationTitle("Papierkorb")
        .toolbar {
            if !library.trash.isEmpty {
                Button("Leeren", role: .destructive) { deleting = library.trash }
            }
        }
        .confirmationDialog(deleting.count == 1 ? "Endgültig löschen?" : "\(deleting.count) Dokumente endgültig löschen?",
                            isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } }),
                            titleVisibility: .visible) {
            let chosen = deleting
            Button("Nur vom iPad löschen", role: .destructive) {
                Task { await model.deleteForGood(chosen, alsoDriveCopy: false) }
            }
            if model.signedIn, chosen.contains(where: { doc in doc.annotatedFileID != nil || (doc.originalCopyID != nil && doc.originalCopyID != doc.driveFileID) }) {
                Button("Löschen und Kopien in Drive löschen", role: .destructive) {
                    Task { await model.deleteForGood(chosen, alsoDriveCopy: true) }
                }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            if let unsynced = deleting.first(where: \.needsSync) {
                Text("„\(unsynced.name)“ hat Notizen, die noch nicht hochgeladen sind. Sie gehen verloren.")
            } else {
                Text("Das Original in Google Drive bleibt immer erhalten. Die Kopie mit deinen Notizen und die eigene Kopie des Originals im Ordner „PenPDF“ bleiben ebenfalls, außer du löschst sie mit; sie liegen dann 30 Tage im Drive-Papierkorb. Die eigene Kopie bleibt aber in jedem Fall, wenn das Original in Drive nicht mehr da ist – dann ist sie die einzige. Ein eingefügtes PDF, dessen einziges Original im Ordner „PenPDF“ liegt, bleibt dort.")
            }
        }
    }

    private func days(_ doc: Doc) -> String {
        let left = library.daysLeft(doc)
        return left <= 1 ? "Wird heute oder morgen endgültig gelöscht" : "Noch \(left) Tage im Papierkorb"
    }
}

/// What the library takes on the iPad, and the ways to free space or put things right.
struct StorageView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @State private var report: LibraryStore.StorageReport?
    @State private var busy = false
    @State private var result: String?
    /// Files the Files app's copy left out (FilesMirror: no clone possible).
    @State private var mirrorSkipped: (files: Int, bytes: Int64) = (0, 0)

    var body: some View {
        List {
            identity
            Section("Belegt") {
                if let report {
                    row("Originale", report.library.original)
                    row("Notizen", report.library.notes)
                    row("Sicherungen der Notizen", report.library.backups)
                    row("Notizen-PDFs (zuletzt hochgeladen)", report.library.export)
                    row("Vorschaubilder", report.library.thumbnail)
                    row("Papierkorb", report.trash.total)
                    if report.orphans > 0 { row("Gefundene Daten", report.orphans) }
                    row("Sonstiges", report.library.other + report.index + report.leftovers)
                    row("Gesamt", report.total).fontWeight(.semibold)
                } else {
                    HStack { ProgressView(); Text("Wird berechnet …").foregroundStyle(.secondary) }
                }
            }
            if let report, !library.docs.isEmpty {
                Section("Dokumente") {
                    ForEach(library.docs.sorted { (report.documents[$0.id]?.total ?? 0) > (report.documents[$1.id]?.total ?? 0) }) { doc in
                        LabeledContent(doc.name, value: size(report.documents[doc.id]?.total ?? 0))
                    }
                }
            }
            Section {
                NavigationLink("Papierkorb (\(library.trash.count))") { TrashView().settingsDone() }
                Button("Vorschaubilder und Zwischenspeicher leeren") {
                    run { await library.removeThumbnailsAndCaches() } done: { freed in
                        model.redrawThumbnails()
                        return "\(size(freed)) frei. Die Vorschaubilder werden neu gezeichnet."
                    }
                }
                Button("Alte Sicherungen ausdünnen") {
                    run { await library.thinBackups() } done: { "\(size($0)) frei." }
                }
                if library.orphans.contains(where: { !$0.hasNotes && !$0.hasOriginal }) {
                    Button("Reste abgebrochener Importe entfernen") {
                        run { library.removeEmptyOrphans() } done: { "\(size($0)) frei." }
                    }
                }
            } header: {
                Text("Aufräumen")
            } footer: {
                Text("Vorschaubilder und Zwischenspeicher entstehen neu. Beim Ausdünnen behalten Dokumente, die seit 90 Tagen nicht geöffnet wurden und deren Notizen vollständig in Drive liegen, die drei neuesten Sicherungen und die mit den meisten Strichen; alle anderen Dokumente bleiben unberührt. Notizen selbst werden nie gelöscht.")
            }
            let found = library.orphans.filter { $0.hasNotes || $0.hasOriginal }
            if !found.isEmpty {
                Section {
                    ForEach(found) { orphan in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(orphan.name ?? (orphan.hasNotes ? "Notizen ohne Dokument" : "PDF ohne Dokument"))
                                Text([orphan.modified.map { $0.formatted(date: .abbreviated, time: .shortened) }, size(orphan.size)]
                                    .compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if orphan.hasOriginal {
                                Button("Wiederherstellen") {
                                    Task { await model.recover(orphan) }
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                } header: {
                    Text("Gefundene Daten")
                } footer: {
                    Text("Ordner mit Notizen oder einem PDF, die zu keinem Dokument gehören. Sie bleiben unverändert liegen, bis du sie wiederherstellst; ein wiederhergestelltes Dokument wird wie ein eingefügtes PDF einmal in den Drive-Ordner „PenPDF“ hochgeladen.")
                }
            }
            let missing = library.docs.filter { !library.hasOriginal($0.id) }
            if !missing.isEmpty {
                Section("Original fehlt") {
                    ForEach(missing) { doc in
                        HStack {
                            Text(doc.name)
                            Spacer()
                            if !doc.driveFileID.hasPrefix("local-") {
                                Button("Aus Drive laden") {
                                    // Not loaded without its notes (AppModel.NotesUnavailable): what went wrong is told.
                                    busy = true
                                    Task {
                                        do {
                                            try await model.refetchOriginal(doc.id)
                                            result = "„\(doc.name)“ geladen."
                                        } catch {
                                            result = "„\(doc.name)“: \(error.localizedDescription)"
                                        }
                                        busy = false
                                        await load()
                                    }
                                }
                                .buttonStyle(.borderless)
                                .disabled(!model.signedIn)
                            }
                        }
                    }
                }
            }
            Section {
                Button("Ablage prüfen und neu aufbauen") {
                    let report = library.rebuild()
                    model.scheduleMirror()
                    result = describe(report)
                    Task { await load() }
                }
            } footer: {
                Text("Prüft jeden Dokument-Ordner auf dem iPad gegen das Verzeichnis der Bibliothek, nimmt verlorene Einträge wieder auf und listet Ordner, die zu keinem Dokument gehören. Dabei wird nichts gelöscht. Das geschieht auch bei jedem Start.")
            }
            Section {
                Button("Jetzt abgleichen") {
                    run { await model.syncMirror(); return Int64(0) } done: { _ in "Die Dateien-App ist auf dem neuesten Stand." }
                }
                if mirrorSkipped.files > 0 {
                    Text("\(mirrorSkipped.files == 1 ? "1 Datei fehlt" : "\(mirrorSkipped.files) Dateien fehlen") dort: Das iPad konnte sie nicht als platzsparende Kopie ablegen, und eine volle Kopie hätte zusätzlich \(size(mirrorSkipped.bytes)) belegt.")
                        .font(.footnote).foregroundStyle(.orange)
                }
            } header: {
                Text("Dateien-App")
            } footer: {
                Text("In der Dateien-App liegen deine Dokumente unter „Auf meinem iPad › PenPDF“, in den Ordnern der Bibliothek: das Original und, sobald hochgeladen, „Name (Notizen).pdf“. Die Dateien sind Kopien, die keinen zusätzlichen Platz belegen; wo das nicht geht, lässt PenPDF die Datei dort weg. Was du dort änderst oder löschst, kommt in PenPDF nicht an; PDFs, die du dort ablegst, werden nicht importiert – dafür „+“ › „Aus Dateien importieren“.")
            }
        }
        .navigationTitle("Speicher")
        .disabled(busy)
        .overlay { if busy { ProgressView() } }
        .alert(result ?? "", isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) { Button("OK") {} }
        .task { await load() }
        .refreshable { await load() }
    }

    /// Which library this is (library-id): tells whether the data container changed (LiveContainer, a new installation).
    @ViewBuilder private var identity: some View {
        let me = model.config.libraryIdentity
        Section {
            LabeledContent("Ablage-ID", value: me.short)
            LabeledContent("Dokumente", value: "\(library.docs.count)")
            LabeledContent("Angelegt", value: me.created.formatted(date: .abbreviated, time: .shortened))
            NavigationLink("Startprotokoll") { LaunchJournalView(root: library.store.root).settingsDone() }
            if let other = model.config.otherLibrary {
                Text("Diese Installation hat eine andere Ablage als die, die zuvor synchronisiert hat (\(String(other.id.prefix(8)))). Beim ersten Abgleich fehlten hier \(other.missing == 1 ? "1 Dokument" : "\(other.missing) Dokumente"); was in Drive liegt, wird von dort geholt.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Diese Ablage")
        } footer: {
            Text("Die Ablage-ID entsteht einmal mit der Ablage auf diesem iPad. Ändert sie sich, ist es eine neue Ablage (etwa ein anderer App-Container).")
        }
    }

    private func load() async {
        report = await library.storageReport()
        let mirror = model.mirror
        mirrorSkipped = await Task.detached(priority: .utility) { mirror.notCloned() }.value
    }

    private func row(_ title: String, _ bytes: Int64) -> some View {
        LabeledContent(title, value: size(bytes))
    }

    private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    private func run(_ work: @escaping () async -> Int64, done: @escaping (Int64) -> String) {
        busy = true
        Task {
            let freed = await work()
            result = done(freed)
            busy = false
            await load()
        }
    }

    private func describe(_ report: LibraryStore.Report) -> String {
        var parts: [String] = []
        switch report.source {
        case .previous: parts.append("Das Verzeichnis war beschädigt und wurde aus der Fassung davor wiederhergestellt.")
        case .rebuilt: parts.append("Das Verzeichnis war beschädigt und wurde aus den Dokument-Ordnern neu aufgebaut.")
        case .index, .new: break
        }
        if !report.recovered.isEmpty { parts.append("\(report.recovered.count) Dokument(e) wieder aufgenommen.") }
        if !report.recreated.isEmpty { parts.append("Bei \(report.recreated.count) Dokument(en) fehlt der Ordner; das Original kann aus Drive geladen werden.") }
        if !library.orphans.isEmpty { parts.append("\(library.orphans.count) Ordner gehören zu keinem Dokument.") }
        return parts.isEmpty ? "Alles in Ordnung." : parts.joined(separator: " ")
    }
}

/// "Doppelte Dateien in PenPDF (Drive)": files in the app's Drive folder that are one PDF or bear one name, as the last
/// look into Drive found them (DriveRecovery). Only looks; per group, the files nothing uses go to the Drive trash after
/// a confirmation: never one the library or the configuration uses, never the newest notes or their original.
struct DuplicateFilesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var confirming: DuplicateGroup?
    @State private var busy = false
    @State private var result: String?
    @State private var generation = 0
    /// Copies with notes of their own the user picked for the trash (DuplicateFile.choosable); none by default.
    @State private var chosen: Set<String> = []

    var body: some View {
        List {
            let groups = model.recovery.state.groups
            if groups.isEmpty {
                Text(model.recovery.state.lastRun == nil ? "Noch nicht nachgesehen." : "Keine doppelten Dateien gefunden.")
                    .foregroundStyle(.secondary)
            }
            ForEach(groups) { group in
                Section {
                    ForEach(group.files) { file in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.name)
                            Text(Self.describe(file)).font(.caption).foregroundStyle(.secondary)
                            if file.choosable {
                                Toggle(isOn: Binding(get: { chosen.contains(file.id) },
                                                     set: { if $0 { chosen.insert(file.id) } else { chosen.remove(file.id) } })) {
                                    Text("Auch löschen – andere Notizen als die behaltene Kopie, vielleicht von einem anderen Gerät")
                                        .font(.caption).foregroundStyle(.orange)
                                }
                            }
                        }
                    }
                    if !group.trashable.isEmpty || group.choosable.contains(where: { chosen.contains($0.id) }) {
                        Button("Übrige in den Drive-Papierkorb", role: .destructive) { confirming = group }
                            .disabled(busy || !model.signedIn)
                    }
                } header: {
                    Text(group.name)
                }
            }
            Section {
                Button("Jetzt in Google Drive nachsehen") {
                    Task {
                        busy = true
                        await model.discoverFromDrive(force: true)
                        busy = false
                        generation += 1
                    }
                }
                .disabled(busy || !model.signedIn)
            } footer: {
                Text("Mehrere Dateien für dasselbe PDF entstehen, wenn ein PDF mehrmals importiert wird. Die Bibliothek erkennt sie am Inhalt, nicht am Namen. In den Drive-Papierkorb kommen nur Dateien, die die App selbst angelegt hat und die kein Dokument verwendet – nie die neuesten Notizen und ihr Original, und eine Notizen-Kopie mit anderen Notizen als die behaltene nur, wenn du sie einzeln auswählst. Drive behält sie dort 30 Tage.")
            }
        }
        .id(generation)
        .navigationTitle("Doppelte Dateien")
        .overlay { if busy { ProgressView() } }
        .confirmationDialog("In den Drive-Papierkorb?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible, presenting: confirming) { group in
            let count = group.trashable.count + group.choosable.filter { chosen.contains($0.id) }.count
            Button("\(count) \(count == 1 ? "Datei" : "Dateien") in den Papierkorb", role: .destructive) {
                let picked = chosen
                Task {
                    busy = true
                    result = await model.trashDuplicates(group, chosen: picked) ?? "In den Drive-Papierkorb gelegt."
                    busy = false
                    chosen = []
                    generation += 1
                }
            }
        } message: { group in
            let picked = group.choosable.filter { chosen.contains($0.id) }
            let lines = (group.trashable + picked).map { "• \($0.name) – \(Self.describe($0))" }.joined(separator: "\n")
            Text(picked.isEmpty ? lines : lines + "\n\nAchtung: Ausgewählte Notizen-Kopien enthalten andere Notizen als die behaltene. Sie liegen danach 30 Tage im Drive-Papierkorb.")
        }
        .alert(result ?? "", isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) { Button("OK") {} }
    }

    /// "Original · in Mathe · 12.11.2026 · verwendet": what it is, where, from when, whether the library uses it.
    static func describe(_ file: DuplicateFile) -> String {
        var parts: [String] = []
        switch file.kind {
        case .original: parts.append("Original")
        case .ownCopy: parts.append("Kopie des Originals")
        case .notes: parts.append(file.notes.map { $0 > 0 ? "Notizen (\(ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)))" : "ohne Notizen" } ?? "Notizen")
        }
        parts.append(file.folder.isEmpty ? "in PenPDF" : "in " + file.folder.joined(separator: " › "))
        if let date = file.modified ?? file.created { parts.append(date.formatted(date: .abbreviated, time: .shortened)) }
        if file.used { parts.append("von der Bibliothek verwendet") } else if file.keep { parts.append("bleibt") } else if !file.own { parts.append("nicht von der App angelegt") }
        else if file.choosable { parts.append("eigene Notizen, bleibt") }
        return parts.joined(separator: " · ")
    }
}

/// "Startprotokoll": a line per start of the app and per PDF taken in from outside (LaunchJournal.swift), newest at
/// the bottom, to copy into a message when documents went missing.
struct LaunchJournalView: View {
    let root: URL
    @State private var text = ""
    @State private var copied = false

    var body: some View {
        List {
            Section {
                if text.isEmpty {
                    Text("Noch keine Einträge.").foregroundStyle(.secondary)
                } else {
                    Text(text)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                }
            } footer: {
                Text("Je Start: Datum, Ablage-ID, Ordner der App und LiveContainer-Variablen, Anmeldung, Zahl der Dokumente (davon nur auf diesem iPad) und was die Prüfung der Ablage fand; dazu jeder Import von außen. Keine Namen, keine Inhalte, keine Zugangsdaten.")
            }
        }
        .navigationTitle("Startprotokoll")
        .toolbar {
            Button(copied ? "Kopiert" : "Kopieren") {
                UIPasteboard.general.string = text
                copied = true
            }
            .disabled(text.isEmpty)
        }
        .task { text = LaunchJournal.read(in: root) }
    }
}

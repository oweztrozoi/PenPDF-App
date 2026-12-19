import SwiftUI
import UIKit

//  Sorting the library with Claude (LibrarySorting.swift), as one sheet: what is sent and about what it costs, then
//  the request (or the way through an ordinary Claude chat by copy and paste), then the proposal to look through
//  before anything moves. Applied, it can be undone once from the sort menu ("Sortierung rückgängig").

/// "Mit KI sortieren" and "Sortieren per Copy-and-paste".
struct SortingSheet: View {
    @Environment(\.appLanguage) private var appLanguage
    enum Mode: String, Identifiable {
        case api, paste
        var id: String { rawValue }
    }

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State var mode: Mode

    private enum Step {
        case preparing
        case confirm(LibrarySorting.Snapshot)
        case asking(done: Int, total: Int)
        case paste(LibrarySorting.Snapshot)
        case proposal(LibrarySorting.Proposal)
        case failed(String)
    }

    @State private var step: Step = .preparing
    @State private var task: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(mode == .api ? tr("Mit KI sortieren") : tr("Sortieren per Copy-and-paste"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    // The proposal has buttons of its own.
                    if !showsProposal {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(tr("Abbrechen")) {
                                task?.cancel()
                                dismiss()
                            }
                        }
                    }
                }
        }
        // While Claude is asked, only "Abbrechen" ends it (the request stops there); gone some other way, it stops too.
        .interactiveDismissDisabled(isAsking)
        .onDisappear { task?.cancel() }
        .task { await prepare() }
    }

    private var isAsking: Bool {
        if case .asking = step { return true }
        return false
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .preparing:
            ProgressView(tr("Die Dokumente werden gelesen …"))
        case let .confirm(snapshot):
            confirm(snapshot)
        case let .asking(done, total):
            let who = ClaudeUse.sorting.current.provider == .apple ? tr("Apple Intelligence") : "Claude"
            VStack(spacing: 14) {
                if total > 1 {
                    ProgressView(value: Double(done - 1), total: Double(total)).frame(maxWidth: 280)
                    Text(tr("\(who) sortiert … Block \(done) von \(total)")).foregroundStyle(.secondary)
                } else {
                    ProgressView()
                    Text(tr("\(who) sortiert …")).foregroundStyle(.secondary)
                }
                Button(tr("Abbrechen"), role: .cancel) {
                    task?.cancel()
                    dismiss()
                }
                .buttonStyle(.bordered)
            }
        case let .paste(snapshot):
            PasteSortingView(snapshot: snapshot) { step = .proposal($0) }
        case let .proposal(proposal):
            SortingProposalView(proposal: proposal) { moves in
                model.applySorting(moves)
                dismiss()
            } discard: {
                dismiss()
            }
        case let .failed(message):
            ContentUnavailableView {
                Label(tr("Nicht sortiert"), systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                if AIRoutes.current.offersChat { Button(tr("Stattdessen per Copy-and-paste")) { Task { await switchToPaste() } } }
                Button(tr("Schließen")) { dismiss() }
            }
        }
    }

    private var showsProposal: Bool {
        if case .proposal = step { return true }
        return false
    }

    private func prepare() async {
        let snapshot = await model.sortingSnapshot()
        step = mode == .api ? .confirm(snapshot) : .paste(snapshot)
    }

    private func switchToPaste() async {
        mode = .paste
        step = .preparing
        await prepare()
    }

    private func confirm(_ snapshot: LibrarySorting.Snapshot) -> some View {
        let choice = ClaudeUse.sorting.current
        let onDevice = choice.provider == .apple
        let size = LibrarySorting.blockSize(for: choice)
        let estimate = LibrarySorting.estimate(snapshot, size: size)
        let hasKey = ClaudeKey.load() != nil
        let unavailable = onDevice ? AppleIntelligence.status.reason : nil
        let batches = LibrarySorting.batches(snapshot.entries, size: size).count
        return Form {
            Section {
                if onDevice {
                    LabeledContent(tr("Umfang"), value: tr("ca. \(estimate.documents) Dokumente"))
                } else {
                    LabeledContent(tr("Umfang"), value: tr("ca. \(estimate.documents) Dokumente, ~\(estimate.tokens.formatted(.number.locale(AppLanguage.locale))) Tokens"))
                }
                LabeledContent(tr("Modell"), value: SettingsSummary.choice(choice))
                if batches > 1 { LabeledContent(tr("Blöcke"), value: tr("\(batches) nacheinander, je höchstens \(size) Dokumente")) }
            } footer: {
                if onDevice {
                    Text(tr("Apple Intelligence sortiert auf dem iPad: Dateinamen, Ordnernamen und der Anfang der ersten Seite verlassen das Gerät nicht. Das Modell ist klein, daher kleinere Blöcke. Du siehst den Vorschlag, bevor etwas verschoben wird."))
                } else {
                    Text(tr("Gesendet werden Dateinamen, Ordnernamen und der Anfang der ersten Seite – E-Mail-Adressen, Links und lange IDs vorher entfernt. Keine Notizen, keine Dateien, keine Drive-IDs, kein Konto. Du siehst den Vorschlag, bevor etwas verschoben wird."))
                }
            }
            Section {
                Button {
                    send(snapshot)
                } label: {
                    Label(onDevice ? tr("Auf dem iPad sortieren") : tr("An Claude senden"), systemImage: onDevice ? "sparkles" : "paperplane")
                }
                .disabled((onDevice ? unavailable != nil : !hasKey) || snapshot.entries.isEmpty)
                if AIRoutes.current.offersChat {
                    Button {
                        Task { await switchToPaste() }
                    } label: {
                        Label(tr("Stattdessen per Copy-and-paste"), systemImage: "doc.on.clipboard")
                    }
                }
            } footer: {
                if let unavailable {
                    Text(unavailable + " " + tr("Wähle in den Einstellungen › Claude › Sortieren ein Claude-Modell oder sortiere per Copy-and-paste."))
                } else if !onDevice && !hasKey {
                    Text(tr("Ohne Claude-API-Key (Einstellungen › Claude) geht es per Copy-and-paste: Die Anfrage kommt in die Zwischenablage, du fügst sie in einen Claude-Chat ein und Claudes Antwort wieder hier."))
                }
            }
        }
    }

    private func send(_ snapshot: LibrarySorting.Snapshot) {
        step = .asking(done: 1, total: LibrarySorting.batches(snapshot.entries, size: LibrarySorting.blockSize(for: ClaudeUse.sorting.current)).count)
        task = Task {
            let result = await model.proposeSorting(snapshot) { done, total in
                Task { @MainActor in step = .asking(done: done, total: total) }
            }
            guard !Task.isCancelled else { return }
            switch result {
            case let .success(proposal): step = .proposal(proposal)
            case let .failure(failure): step = .failed(failure.message)
            }
        }
    }
}

/// Step 1: the request to the clipboard, for a Claude chat. Step 2: the chat's answer back, from the clipboard or
/// typed into the field, checked as the API's would be.
private struct PasteSortingView: View {
    @Environment(\.appLanguage) private var appLanguage
    @EnvironmentObject private var model: AppModel
    let snapshot: LibrarySorting.Snapshot
    let found: (LibrarySorting.Proposal) -> Void
    @State private var copied = false
    @State private var answer = ""
    @State private var problem: String?
    @State private var token: UUID?
    @State private var unconfirmed: String?

    var body: some View {
        let estimate = LibrarySorting.estimate(snapshot)
        Form {
            Section {
                Button {
                    // Each copy gets a code of its own: only the answer to this copy is taken.
                    var asked = snapshot
                    let code = LibrarySorting.newRequestID()
                    asked.requestID = code
                    model.pasteSnapshot = asked
                    ClipboardWatcher.copyRequest(LibrarySorting.chatPrompt(asked), kind: "sorting", code: code)
                    copied = true
                } label: {
                    Label(copied ? tr("Anfrage kopiert") : tr("Anfrage kopieren"), systemImage: copied ? "checkmark" : "doc.on.doc")
                }
            } header: {
                Text(tr("1. In einen Claude-Chat"))
            } footer: {
                Text(tr("Kopiert die ganze Aufgabe: ca. \(estimate.documents) Dokumente, ~\(estimate.tokens.formatted(.number.locale(AppLanguage.locale))) Tokens. Füge sie in einen Chat mit Claude ein. Darin stehen nur Dateinamen, Ordnernamen und der Anfang der ersten Seite, ohne E-Mail-Adressen, Links und IDs. Kein API-Key nötig."))
            }
            Section {
                // The system's paste button hands over the clipboard without the "allow paste" question.
                PasteButton(payloadType: String.self) { texts in
                    let text = texts.joined(separator: "\n")
                    Task { @MainActor in
                        answer = text
                        check(text)
                    }
                }
                TextEditor(text: $answer)
                    .frame(minHeight: 120)
                    .font(.footnote.monospaced())
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button(tr("Eingefügten Text prüfen")) { check(answer) }
                    .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let problem {
                    Text(problem).font(.footnote).foregroundStyle(.orange)
                }
            } header: {
                Text(tr("2. Antwort einfügen"))
            } footer: {
                Text(tr("Kopiere Claudes ganze Antwort und wechsle zurück in die App: Eine Antwort mit dem Code der zuletzt kopierten Anfrage wird von selbst übernommen. Sonst mit „Einsetzen“ oder ins Feld; Text um das JSON herum stört nicht."))
            }
        }
        .alert(tr("Antwort ohne Code übernehmen?"), isPresented: Binding(get: { unconfirmed != nil }, set: { if !$0 { unconfirmed = nil } })) {
            Button(tr("Übernehmen")) { if let text = unconfirmed { check(text, withoutCode: true) } }
            Button(tr("Abbrechen"), role: .cancel) {}
        } message: {
            Text(tr("Die Antwort enthält den Code der zuletzt kopierten Anfrage nicht – vielleicht gehört sie zu einer älteren."))
        }
        .onAppear { token = ClipboardAnswer.attach("sorting") { text in check(text, auto: true) } }
        .onDisappear { ClipboardAnswer.detach("sorting", token: token) }
    }

    /// `auto`: from the clipboard by itself (ClipboardWatcher), so nothing to ask. `withoutCode`: confirmed to go
    /// without the request's code.
    @discardableResult
    private func check(_ text: String, auto: Bool = false, withoutCode: Bool = false) -> Bool {
        // The list the answer belongs to: the one copied last (the app may have been gone meanwhile).
        guard var asked = model.pasteSnapshot else {
            problem = tr("Kopiere zuerst die Anfrage (Schritt 1) und gib sie Claude.")
            return false
        }
        if withoutCode { asked.requestID = nil }
        switch LibrarySorting.read(text, snapshot: asked, tolerant: true, merge: true) {
        case let .success(proposal):
            problem = nil
            if auto { answer = text }
            ClipboardAnswer.clear("sorting")
            found(proposal)
            return true
        case .failure(.missingRequest) where !auto:
            unconfirmed = text
            return false
        case let .failure(failure):
            problem = failure.message
            return false
        }
    }
}

/// The proposal before anything moves: the folders it fills (new ones marked) with how many documents go into each,
/// every move "Name: alt → neu", each folder and each move to leave out; what stays where it is, and why.
struct SortingProposalView: View {
    @Environment(\.appLanguage) private var appLanguage
    let proposal: LibrarySorting.Proposal
    let apply: ([LibrarySorting.Move]) -> Void
    let discard: () -> Void
    @State private var excluded: Set<UUID> = []

    private struct Target: Identifiable {
        var path: [String]
        var count: Int
        var isNew: Bool
        var id: String { FolderName.keys(path).joined(separator: "/") }
    }

    var body: some View {
        let targets = self.targets
        let chosen = proposal.moves.filter { !excluded.contains($0.id) }
        List {
            Section {
                Text(summary(chosen: chosen.count))
            }
            if !targets.isEmpty {
                Section(tr("Ordner")) {
                    ForEach(targets) { target in
                        Toggle(isOn: folderBinding(target.path)) {
                            HStack(spacing: 8) {
                                Image(systemName: "folder").foregroundStyle(AnyShapeStyle.accent())
                                Text(target.path.last ?? LibraryTree.topName).lineLimit(1)
                                if target.isNew {
                                    Text(tr("neu")).font(.caption2.weight(.semibold)).padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(AnyShapeStyle.accent(0.15), in: Capsule())
                                }
                                Spacer(minLength: 6)
                                Text("\(target.count)").foregroundStyle(.secondary).monospacedDigit()
                            }
                            .padding(.leading, CGFloat(max(target.path.count - 1, 0)) * 16)
                        }
                    }
                }
            }
            if !proposal.moves.isEmpty {
                Section(tr("Verschiebungen")) {
                    ForEach(proposal.moves) { move in
                        Toggle(isOn: Binding(get: { !excluded.contains(move.id) },
                                             set: { if $0 { excluded.remove(move.id) } else { excluded.insert(move.id) } })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(move.name).lineLimit(2)
                                Text("\(place(move.from)) → \(place(move.to))").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                    }
                }
            }
            if !proposal.kept.isEmpty || !proposal.unknown.isEmpty {
                Section {
                    ForEach(proposal.kept, id: \.id) { kept in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kept.name).lineLimit(2)
                            Text(kept.reason.text).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !proposal.unknown.isEmpty {
                        Text(tr("Nummern ohne Dokument übergangen: \(proposal.unknown.map(String.init).joined(separator: ", "))"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    Text(tr("Bleiben, wo sie sind"))
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(tr("Verwerfen"), action: discard) }
            ToolbarItem(placement: .confirmationAction) {
                Button(tr("Anwenden")) { apply(chosen) }.disabled(chosen.isEmpty)
            }
        }
    }

    private func summary(chosen: Int) -> String {
        // Blocks without an answer: their documents are listed below as not sorted.
        let failed = proposal.failedBlocks.count
        let notSorted = failed == 0 ? "" : " " + (failed == 1
            ? tr("Block \(proposal.failedBlocks[0]) von \(proposal.blocks) ohne Antwort: Diese Dokumente sind nicht sortiert.")
            : tr("\(failed) von \(proposal.blocks) Blöcken ohne Antwort: Diese Dokumente sind nicht sortiert."))
        if proposal.moves.isEmpty {
            return failed == 0 ? tr("Die KI schlägt keine Änderung vor: Alles liegt schon, wo es hingehört.") : tr("Keine Änderung vorgeschlagen.") + notSorted
        }
        let moving = chosen == 1 ? tr("1 Dokument wird verschoben") : tr("\(chosen) Dokumente werden verschoben")
        let staying = proposal.unchanged + proposal.kept.count + (proposal.moves.count - chosen)
        return tr("\(moving), \(staying) bleiben, wo sie sind.") + notSorted + " " + tr("Danach lässt es sich einmal rückgängig machen (Sortieren-Menü).")
    }

    /// The folders the moves go into, with the folders above them, parents first.
    private var targets: [Target] {
        var counts: [[String]: Int] = [:]
        var spelt: [[String]: [String]] = [:]
        for move in proposal.moves {
            for depth in 0..<move.to.count {
                let prefix = Array(move.to[...depth])
                let keys = FolderName.keys(prefix)
                counts[keys, default: 0] += 1
                if spelt[keys] == nil { spelt[keys] = prefix }
            }
        }
        let new = Set(proposal.newFolders.flatMap { path in path.indices.map { FolderName.keys(Array(path[...$0])) } })
        return spelt.map { keys, path in Target(path: path, count: counts[keys] ?? 0, isNew: new.contains(keys)) }
            .sorted { $0.path.joined(separator: "\u{1}").localizedStandardCompare($1.path.joined(separator: "\u{1}")) == .orderedAscending }
    }

    /// Every move into the folder (or below it) on or off at once.
    private func folderBinding(_ path: [String]) -> Binding<Bool> {
        let inside = proposal.moves.filter { OwnFolders.path($0.to, isIn: path) }.map(\.id)
        return Binding(get: { inside.contains { !excluded.contains($0) } },
                       set: { on in if on { excluded.subtract(inside) } else { excluded.formUnion(inside) } })
    }

    private func place(_ path: [String]) -> String { path.isEmpty ? LibraryTree.topName : path.joined(separator: " › ") }
}

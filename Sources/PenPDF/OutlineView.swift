import SwiftUI

//  The table of contents in the page overview ("Seiten | Inhalt", ReaderScreen.swift): the list of entries, indented,
//  with their pages; a tap jumps there. Entries are added ("+ Eintrag", or "Zum Inhaltsverzeichnis hinzufügen …" on a
//  sheet), renamed, deleted, indented and outdented, moved by dragging ("Bearbeiten"), and pointed at the current page.
//  The data: OutlineModel.swift; stored in outline.json beside the notes, which goes to Drive in the copy with notes.

/// The table of contents of the open document: read once (outline.json, else the PDF's own outline), written at every
/// change (and the document marked changed, so it goes up with the next sync).
@MainActor
final class OutlineEditor: ObservableObject {
    /// Nil until read, and when there is none.
    @Published private(set) var model: OutlineModel?
    @Published private(set) var loaded = false
    /// The PDF has an outline of its own ("Aus dem PDF neu laden").
    @Published private(set) var pdfHasOutline = false

    private var directory: URL?
    private var original: URL?
    private var onChange: () -> Void = {}
    private var pdfNodes: [OutlineModel.PDFNode] = []

    func load(directory: URL, original: URL, sheets: [OutlineSheetRef], onChange: @escaping () -> Void) async {
        self.onChange = onChange
        guard self.directory != directory else { return }
        self.directory = directory
        self.original = original
        let (stored, nodes) = await Task.detached(priority: .userInitiated) { () -> (OutlineModel?, [OutlineModel.PDFNode]) in
            (OutlineStore.load(in: directory), OutlinePDF.nodes(at: original))
        }.value
        pdfNodes = nodes
        pdfHasOutline = !nodes.isEmpty
        // The PDF's outline stands in as long as there is no table of contents of the user's: it is not written until
        // changed, so a new outline of the file (imported again) is taken.
        model = stored ?? OutlineModel.fromPDF(nodes, sheets: sheets)
        loaded = true
    }

    var entries: [OutlineEntry] { model?.entries ?? [] }

    func resolved(_ sheets: [OutlineSheetRef]) -> [OutlineModel.Resolved] { model?.resolved(in: sheets) ?? [] }

    func titles(_ sheets: [OutlineSheetRef]) -> [String: [String]] { model?.titlesBySheet(sheets) ?? [:] }

    /// Takes `new` as the user's table of contents, bound to the sheets as they are, and writes it.
    func apply(_ new: OutlineModel, sheets: [OutlineSheetRef]) {
        guard let directory else { return }
        var bound = new.rebound(to: sheets)
        bound.origin = .user
        guard bound != model || !FileManager.default.fileExists(atPath: OutlineStore.url(in: directory).path) else { return }
        model = bound
        if OutlineStore.save(bound, in: directory) { onChange() }
    }

    func change(_ sheets: [OutlineSheetRef], _ body: (OutlineModel) -> OutlineModel) {
        apply(body(model ?? OutlineModel(origin: .user, entries: [])), sheets: sheets)
    }

    @discardableResult
    func add(title: String, sheet: Int, sheets: [OutlineSheetRef]) -> String? {
        let result = (model ?? OutlineModel(origin: .user, entries: [])).adding(title: title, sheet: sheet, sheets: sheets)
        let id = result.model.entries.indices.contains(result.index) ? result.model.entries[result.index].id : nil
        apply(result.model, sheets: sheets)
        return id
    }

    /// The PDF's own outline again, in place of the user's.
    func reloadFromPDF(sheets: [OutlineSheetRef]) {
        guard let directory, let fresh = OutlineModel.fromPDF(pdfNodes, sheets: sheets) else { return }
        var model = fresh.rebound(to: sheets)
        model.origin = .pdf
        self.model = model
        if OutlineStore.save(model, in: directory) { onChange() }
    }
}

extension ReaderSheetInfo {
    var outlineRef: OutlineSheetRef { OutlineSheetRef(id: id, page: pdfPageIndex) }
}

/// The list of "Inhalt".
struct OutlineListView: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var editor: OutlineEditor
    @ObservedObject var controller: ReaderController
    /// Jumped to a sheet: the overview closes.
    var jumped: () -> Void
    /// "+ Eintrag" and the empty state's button: ask for a title (ReaderScreen's PageOverview).
    var add: () -> Void
    @Binding var editing: Bool
    @State private var renaming: OutlineEntry?
    @State private var newTitle = ""

    private var refs: [OutlineSheetRef] { controller.sheets.map(\.outlineRef) }

    var body: some View {
        let resolved = editor.resolved(refs)
        Group {
            if !editor.loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if resolved.isEmpty {
                ContentUnavailableView {
                    Label(tr("Noch kein Inhaltsverzeichnis"), systemImage: "list.bullet.indent")
                } description: {
                    Text(tr("Ein Inhaltsverzeichnis führt mit einem Tipp zu Kapiteln und Abschnitten. Einträge zeigen auf Seiten und bleiben dort, auch wenn Seiten verschoben oder eingefügt werden. Beim Export wird es zu Lesezeichen im PDF."))
                } actions: {
                    Button { add() } label: { Label(tr("Eintrag für die aktuelle Seite"), systemImage: "plus") }
                        .buttonStyle(.borderedProminent)
                    if editor.pdfHasOutline {
                        Button(tr("Aus dem PDF laden")) { editor.reloadFromPDF(sheets: refs) }
                    }
                }
            } else {
                List {
                    if editor.model?.origin == .pdf {
                        Section {
                            Label(tr("Aus dem PDF übernommen. Sobald du etwas änderst, ist es dein eigenes."), systemImage: "doc.text.magnifyingglass")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Section {
                        ForEach(resolved, id: \.entry.id) { item in
                            row(item)
                        }
                        .onMove { from, to in
                            guard let first = from.first else { return }
                            editor.change(refs) { $0.moving(from: first, to: to) }
                        }
                        .onDelete { offsets in
                            let ids = offsets.compactMap { resolved.indices.contains($0) ? resolved[$0].entry.id : nil }
                            editor.change(refs) { model in ids.reduce(model) { $0.deleting($1) } }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .environment(\.editMode, .constant(editing ? .active : .inactive))
            }
        }
        .alert(tr("Eintrag umbenennen"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
               presenting: renaming) { entry in
            TextField(tr("Titel"), text: $newTitle)
            Button(tr("Sichern")) { editor.change(refs) { $0.renaming(entry.id, to: newTitle) } }
            Button(tr("Abbrechen"), role: .cancel) {}
        }
    }

    private func row(_ item: OutlineModel.Resolved) -> some View {
        let entry = item.entry
        let model = editor.model
        return Button {
            guard let sheet = item.sheet, !editing else { return }
            controller.goToPage(sheet)
            jumped()
        } label: {
            HStack(spacing: 10) {
                Text(entry.title)
                    .font(entry.level == 0 ? .body.weight(.semibold) : .body)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                if item.missing {
                    Label(tr("Seite fehlt"), systemImage: "exclamationmark.triangle")
                        .labelStyle(.titleAndIcon)
                        .font(.caption).foregroundStyle(.orange)
                }
                if let sheet = item.sheet {
                    Text("\(sheet + 1)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                if editing {
                    Button { editor.change(refs) { $0.outdenting(entry.id) } } label: { Image(systemName: "decrease.indent") }
                        .buttonStyle(.borderless)
                        .disabled(!(model?.canOutdent(entry.id) ?? false))
                        .accessibilityLabel(tr("Ausrücken"))
                    Button { editor.change(refs) { $0.indenting(entry.id) } } label: { Image(systemName: "increase.indent") }
                        .buttonStyle(.borderless)
                        .disabled(!(model?.canIndent(entry.id) ?? false))
                        .accessibilityLabel(tr("Einrücken"))
                }
            }
            .padding(.leading, CGFloat(entry.level) * 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(item.missing ? tr("Die Seite dieses Eintrags gibt es nicht mehr.") : tr("Springt zur Seite."))
        .contextMenu {
            Button { newTitle = entry.title; renaming = entry } label: { Label(tr("Umbenennen"), systemImage: "pencil") }
            Button {
                editor.change(refs) { $0.retargeting(entry.id, to: controller.currentPage, sheets: refs) }
            } label: { Label(tr("Aktuelle Seite als Ziel (\(controller.currentPage + 1))"), systemImage: "scope") }
            Button { editor.change(refs) { $0.indenting(entry.id) } } label: { Label(tr("Einrücken"), systemImage: "increase.indent") }
                .disabled(!(model?.canIndent(entry.id) ?? false))
            Button { editor.change(refs) { $0.outdenting(entry.id) } } label: { Label(tr("Ausrücken"), systemImage: "decrease.indent") }
                .disabled(!(model?.canOutdent(entry.id) ?? false))
            Divider()
            Button(role: .destructive) { editor.change(refs) { $0.deleting(entry.id) } } label: { Label(tr("Löschen"), systemImage: "trash") }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { editor.change(refs) { $0.deleting(entry.id) } } label: { Label(tr("Löschen"), systemImage: "trash") }
        }
        .swipeActions(edge: .leading) {
            Button { editor.change(refs) { $0.indenting(entry.id) } } label: { Label(tr("Einrücken"), systemImage: "increase.indent") }
                .tint(.blue)
        }
    }
}

/// "+ Eintrag" / "Zum Inhaltsverzeichnis hinzufügen …": the title and the page (the current one proposed).
struct OutlineAddRequest: Identifiable {
    let id = UUID()
    var sheet: Int
}

extension View {
    /// The question for a new entry; `title` and `page` hold what is typed.
    func outlineAddAlert(request: Binding<OutlineAddRequest?>, title: Binding<String>, page: Binding<String>, count: Int,
                         add: @escaping (String, Int) -> Void) -> some View {
        alert(tr("Eintrag ins Inhaltsverzeichnis"), isPresented: Binding(get: { request.wrappedValue != nil },
                                                                     set: { if !$0 { request.wrappedValue = nil } }),
              presenting: request.wrappedValue) { asked in
            TextField(tr("Titel"), text: title)
            TextField(tr("Seite"), text: page).keyboardType(.numberPad)
            Button(tr("Hinzufügen")) {
                let number = Int(page.wrappedValue.trimmingCharacters(in: .whitespaces)) ?? (asked.sheet + 1)
                add(title.wrappedValue, min(max(number, 1), max(count, 1)) - 1)
            }
            Button(tr("Abbrechen"), role: .cancel) {}
        } message: { _ in
            Text(tr("Seite 1 bis \(count)"))
        }
    }
}

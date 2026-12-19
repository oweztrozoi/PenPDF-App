import SwiftUI
import UIKit

//  The pieces the library's pages are made of: a document as a tile (grid), as a row (list) and as a card
//  ("Weitermachen"), a folder as a chip, and around each the same button with its menu, its drag and its drop. They
//  get everything they show handed in (no file is read here: the pictures come through LibraryPictures).

// MARK: Status

/// The state of a document in a word or two, with its symbol: what TileStatus (LibraryGrid.swift) says; orange only
/// for what needs a look, the accent while an upload waits, grey otherwise.
struct DocStatus {
    let icon: String
    let style: AnyShapeStyle
    let text: String
    let isProblem: Bool

    init(_ doc: Doc) {
        let status = TileStatus(doc)
        text = status.text { $0.relativeText }
        let look: (String, AnyShapeStyle, Bool)
        switch status {
        case .conflict: look = ("exclamationmark.2", AnyShapeStyle(Color.orange), true)
        case .failed: look = ("exclamationmark.icloud", AnyShapeStyle(Color.orange), true)
        case .onlyHere: look = ("ipad", AnyShapeStyle(Color.orange), true)
        case .waiting: look = ("arrow.triangle.2.circlepath", AnyShapeStyle.accent(), false)
        case .uploaded, .notesInDrive: look = ("checkmark.icloud", AnyShapeStyle(.secondary), false)
        case .noNotes: look = ("doc", AnyShapeStyle(.secondary), false)
        }
        icon = look.0
        style = look.1
        isProblem = look.2
    }
}

/// Symbol and words of the state, small.
struct DocStatusLabel: View {
    @Environment(\.appLanguage) private var appLanguage
    let doc: Doc
    var iconOnly = false

    var body: some View {
        let status = DocStatus(doc)
        HStack(spacing: 4) {
            Image(systemName: status.icon).foregroundStyle(status.style)
            if !iconOnly { Text(status.text).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status.text)
    }
}

/// The circle of a document that can be chosen.
struct SelectionMark: View {
    @Environment(\.appLanguage) private var appLanguage
    let selected: Bool

    var body: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.title2)
            .symbolRenderingMode(.palette)
            .foregroundStyle(selected ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.secondary),
                             selected ? AnyShapeStyle.accent() : AnyShapeStyle(Color(uiColor: .systemBackground).opacity(0.85)))
            .background(Circle().fill(Color(uiColor: .systemBackground).opacity(selected ? 0 : 0.6)))
            .accessibilityHidden(true)
    }
}

/// Where a document or folder lies: the end of the path stays in view.
struct PlaceLine: View {
    @Environment(\.appLanguage) private var appLanguage
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "folder")
            Text(text).truncationMode(.head)
        }
        .foregroundStyle(.secondary)
    }
}

/// Text in a box exactly `lines` lines of `font` high and as wide as offered, whatever it holds: the height comes
/// from hidden lines of the same font, the content lies over them. A long name cannot make a tile taller.
struct TileLines<Content: View>: View {
    @Environment(\.appLanguage) private var appLanguage
    let lines: Int
    let font: Font
    @ViewBuilder let content: Content

    var body: some View {
        Text(verbatim: Array(repeating: "Ag", count: lines).joined(separator: "\n"))
            .font(font)
            .lineLimit(lines)
            .hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topLeading) {
                content
                    .font(font)
                    .lineLimit(lines)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
    }
}

/// A heading of a part of the page, with what goes with it on the right.
struct SectionHeading<Trailing: View>: View {
    @Environment(\.appLanguage) private var appLanguage
    let title: String
    var detail: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.top, 18)
        .padding(.bottom, 10)
    }
}

extension SectionHeading where Trailing == EmptyView {
    init(title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
        trailing = EmptyView()
    }
}

// MARK: A document

/// A document's button wherever it shows: opens it (or, while choosing, chooses it); its menu holds what can be done
/// with it; it can be dragged onto a folder or a step of the path bar.
struct DocItem<Content: View>: View {
    @Environment(\.appLanguage) private var appLanguage
    let doc: Doc
    let actions: LibraryActions
    /// "Im Ordner anzeigen", where it makes sense (search, filters, "Weitermachen").
    var reveal: (() -> Void)? = nil
    /// "Auswählen" in the menu: choosing starts with this document.
    var select: (() -> Void)? = nil
    var selecting = false
    var selected = false
    var toggle: () -> Void = {}
    var label: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        Button {
            if selecting { toggle() } else { actions.open(doc) }
        } label: {
            content
        }
        .buttonStyle(.plain)
        .contextMenu { DocMenu(doc: doc, actions: actions, reveal: reveal, select: selecting ? nil : select) }
        .draggable(DocumentDrag.text(doc.id))
        .accessibilityElement(children: .ignore)
        // The folder by its name: "›" read aloud is noise.
        .accessibilityLabel(label ?? "\(doc.name), \(LibraryTree.folder(of: doc).last.map { tr("in \($0)") } ?? tr("in der Bibliothek")), \(DocStatus(doc).text)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(selecting ? tr("Wählt das Dokument aus oder ab.") : tr("Öffnet das Dokument."))
        .id(doc.id)
    }
}

/// What can be done with a document: its menu.
struct DocMenu: View {
    @Environment(\.appLanguage) private var appLanguage
    let doc: Doc
    let actions: LibraryActions
    var reveal: (() -> Void)?
    var select: (() -> Void)?

    var body: some View {
        if let reveal {
            Button(action: reveal) { Label(tr("Im Ordner anzeigen"), systemImage: "folder") }
        }
        if let select {
            Button(action: select) { Label(tr("Auswählen"), systemImage: "checkmark.circle") }
        }
        Button { actions.moveDocument(doc) } label: { Label(tr("Verschieben nach …"), systemImage: "arrowshape.turn.up.right") }
        Button { actions.rename(doc) } label: { Label(tr("Umbenennen"), systemImage: "pencil") }
        Button { actions.exportDocuments([doc]) } label: { Label(tr("Exportieren …"), systemImage: "square.and.arrow.up") }
        if doc.needsSync {
            Button(action: actions.syncNow) { Label(tr("Jetzt hochladen"), systemImage: "arrow.triangle.2.circlepath") }
        }
        Button { actions.backups(doc) } label: { Label(tr("Sicherungen"), systemImage: "clock.arrow.circlepath") }
        Button { actions.keepAsTemplate(doc) } label: { Label(tr("Als Vorlage sichern"), systemImage: "square.grid.3x3") }
        Divider()
        Button(role: .destructive) { actions.trash(doc) } label: { Label(tr("In den Papierkorb"), systemImage: "trash") }
        if let origin = doc.location?.pathText {
            // Where the original lies in Drive: told, nothing to do.
            Button {} label: { Label(tr("Herkunft: \(origin)"), systemImage: "externaldrive") }
                .disabled(true)
        }
    }
}

/// Picture (letterboxed in a fixed 3 : 4 box), name in two lines, where it lies (when asked), its state.
struct DocTile: View {
    @Environment(\.appLanguage) private var appLanguage
    let doc: Doc
    let files: DocFiles
    let grid: LibraryGrid
    var place: String?
    var highlighted = false
    /// Nil while nothing is being chosen.
    var selected: Bool?
    let revision: Int

    static let titleFont = Font.subheadline.weight(.medium)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            picture
            TileLines(lines: 2, font: Self.titleFont) {
                Text(doc.name).truncationMode(.middle)
            }
            .padding(.top, 8)
            if let place {
                TileLines(lines: 1, font: .caption) { PlaceLine(text: place) }
                    .padding(.top, 2)
            }
            TileLines(lines: 1, font: .caption) { DocStatusLabel(doc: doc) }
                .padding(.top, 2)
        }
        .frame(width: grid.tileWidth, alignment: .leading)
        .contentShape(Rectangle())
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private var picture: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let ringed = highlighted || selected == true
        return ZStack {
            Color(uiColor: .secondarySystemBackground)
            LibraryThumbnail(url: files.thumbnail, points: grid.pictureHeight, revision: revision)
        }
        .frame(width: grid.tileWidth, height: grid.pictureHeight)
        .clipShape(shape)
        .overlay(shape.strokeBorder(ringed ? AnyShapeStyle.accent() : AnyShapeStyle(Color.primary.opacity(0.12)), lineWidth: ringed ? 3 : 1))
        .overlay(alignment: .topTrailing) {
            if let selected { SelectionMark(selected: selected).padding(8) }
        }
    }
}

/// A document in the list: small picture, name, where it lies (when asked), pages and the date the order goes by,
/// its state on the right. Dense: many documents at a glance.
struct DocRow: View {
    @Environment(\.appLanguage) private var appLanguage
    let doc: Doc
    let files: DocFiles
    var place: String?
    let order: LibraryTree.Order
    var highlighted = false
    var selected: Bool?
    let revision: Int
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let large = typeSize.isAccessibilitySize
        HStack(spacing: 12) {
            if let selected { SelectionMark(selected: selected) }
            ZStack {
                Color(uiColor: .secondarySystemBackground)
                LibraryThumbnail(url: files.thumbnail, points: 52, revision: revision)
            }
            .frame(width: 39, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
            VStack(alignment: .leading, spacing: 3) {
                Text(doc.name)
                    .font(.body.weight(.medium))
                    .lineLimit(large ? 3 : 1)
                    .truncationMode(.middle)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(large ? 3 : 1)
                    .truncationMode(.head)
                if large { DocStatusLabel(doc: doc).font(.caption) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !large {
                ViewThatFits(in: .horizontal) {
                    DocStatusLabel(doc: doc).font(.caption).fixedSize()
                    DocStatusLabel(doc: doc, iconOnly: true).font(.caption)
                }
                .frame(maxWidth: 200, alignment: .trailing)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .frame(minHeight: 64)
        .background(highlighted || selected == true ? AnyShapeStyle.accent(0.12) : AnyShapeStyle(Color.clear))
        .contentShape(Rectangle())
    }

    /// "Uni › Mathe · 80 Seiten · Geöffnet vor 2 Std."
    private var details: String {
        let date = LibraryHome.dateLine(doc, order: order)
        return [place, LibraryHome.pagesText(doc), "\(date.label) \(date.date.relativeText)"].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A card of "Weitermachen": the page last seen, the name, where it lies, "Seite 12 von 80" with how far that is,
/// when it was opened, its state. Opens on that page.
struct ResumeCard: View {
    @Environment(\.appLanguage) private var appLanguage
    let doc: Doc
    let files: DocFiles
    let place: String
    let compact: Bool
    let revision: Int

    var body: some View {
        let height: CGFloat = compact ? 92 : 124
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Color(uiColor: .systemBackground)
                LibraryPagePicture(doc: doc, files: files, points: height, revision: revision)
            }
            .frame(width: (height * 0.75).rounded(), height: height)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
            VStack(alignment: .leading, spacing: 4) {
                Text(doc.name)
                    .font(.headline)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.leading)
                PlaceLine(text: place).font(.caption).lineLimit(1)
                Spacer(minLength: 6)
                if let page = LibraryHome.pageText(doc) {
                    Text(page).font(.subheadline.weight(.semibold))
                }
                if let progress = LibraryHome.progress(doc) {
                    ProgressView(value: progress)
                        .accessibilityHidden(true)
                }
                HStack(spacing: 6) {
                    Text(doc.lastOpened.relativeText)
                    Spacer(minLength: 4)
                    DocStatusLabel(doc: doc, iconOnly: true)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: height + 24, alignment: .topLeading)
        .background(Color(uiColor: .secondarySystemBackground), in: shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
        .contentShape(shape)
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }

    /// Read aloud: what the card says, in one line.
    static func label(_ doc: Doc, place: String) -> String {
        [tr("Weitermachen: \(doc.name)"), tr("in \(place)"), LibraryHome.pageText(doc), tr("geöffnet \(doc.lastOpened.relativeText)"), DocStatus(doc).text]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

// MARK: A folder

/// A folder's chip: opens it; its menu renames, moves or deletes it; documents dropped on it move into it.
struct FolderItem: View {
    @Environment(\.appLanguage) private var appLanguage
    let folder: LibraryTree.Folder
    var place: String? = nil
    let actions: LibraryActions
    /// "Auswählen": a tap chooses the folder instead of opening it (`selected` nil: not choosing).
    var selected: Bool? = nil
    var toggle: () -> Void = {}
    let open: () -> Void
    @State private var targeted = false

    var body: some View {
        Button(action: selected == nil ? open : toggle) { FolderChip(folder: folder, place: place, targeted: targeted, selected: selected) }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected == true ? .isSelected : [])
            .contextMenu {
                Button { actions.newFolder(folder.keys) } label: { Label(tr("Neuer Ordner darin"), systemImage: "folder.badge.plus") }
                Button { actions.renameFolder(folder.keys) } label: { Label(tr("Umbenennen"), systemImage: "pencil") }
                Button { actions.moveFolder(folder.keys) } label: { Label(tr("Verschieben nach …"), systemImage: "arrowshape.turn.up.right") }
                Divider()
                Button(role: .destructive) { actions.deleteFolder(folder.keys) } label: { Label(tr("Löschen"), systemImage: "trash") }
            }
            .dropDestination(for: String.self) { items, _ in
                actions.dropDocuments(DocumentDrag.ids(items), folder.keys)
            } isTargeted: { targeted = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([tr("Ordner \(folder.name)"), place == nil ? nil : folder.keys.dropLast().last.map { tr("in \($0)") },
                                 folder.summary].compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(.isButton)
    }
}

/// Folder symbol, name, how much lies in it (and, in a search, where it lies); ringed while a document is dragged over it.
struct FolderChip: View {
    @Environment(\.appLanguage) private var appLanguage
    let folder: LibraryTree.Folder
    var place: String?
    var targeted = false
    /// While choosing: whether it is chosen (a tick in front); nil otherwise.
    var selected: Bool? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(spacing: 10) {
            if let selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? AnyShapeStyle.accent() : AnyShapeStyle(Color.secondary))
                    .accessibilityHidden(true)
            }
            Image(systemName: folder.documentCount == 0 && folder.folderCount == 0 ? "folder" : "folder.fill")
                .font(.title3)
                .foregroundStyle(AnyShapeStyle.accent())
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(folder.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.leading)
                Text(place.map { "\($0) · \(folder.summary)" } ?? folder.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .background(AnyShapeStyle.accent(targeted || selected == true ? 0.28 : 0.10), in: shape)
        .overlay(shape.strokeBorder(AnyShapeStyle.accent(), lineWidth: targeted || selected == true ? 2 : 0))
        .contentShape(shape)
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }
}

/// "Alle Ordner (14)" / "Weniger": the folders folded to two rows, or all of them.
struct MoreFoldersChip: View {
    @Environment(\.appLanguage) private var appLanguage
    let hidden: Int
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "square.grid.2x2").font(.title3).frame(width: 28)
                Text(tr("Alle Ordner (+\(hidden))")).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            .background(Color(uiColor: .secondarySystemBackground), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("Alle Ordner zeigen, \(hidden) weitere"))
    }
}

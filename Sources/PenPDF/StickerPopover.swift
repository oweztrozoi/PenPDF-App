import SwiftUI
import UIKit

//  The reader's sticker popover, at the sticker button (or at "Mehr" when it lies there): "Sticker" with a close
//  button and a menu, one row of favourites (or, while there are none, the stickers used last), the sets as tiles; a
//  set opens inside the popover with a back button. A tap places a sticker as before and closes the popover. Holding
//  a sticker: favourite or not, its own size on the sheet. The menu: a picture from the device or from Files onto the
//  sheet, importing stickers, and the full manager (StickerPickerView: packs, AI, renaming, deleting).

struct StickerPopoverView: View {
    @Environment(\.appLanguage) private var appLanguage
    /// Places the sticker picture at the URL; false if it could not be.
    let place: (URL) -> Bool
    /// The full manager (the old picker), after this popover has gone.
    let manage: () -> Void
    /// A picture from the device onto the sheet, after this popover has gone.
    let picture: (PictureSource) -> Void

    static let size = CGSize(width: 360, height: 420)

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var library = StickerLibraryModel()
    @State private var recent: [String] = UserDefaults.standard.stringArray(forKey: StickerRecent.key) ?? []
    @State private var favorites = StickerPicks.favorites(UserDefaults.standard.array(forKey: StickerPicks.favoritesKey))
    @State private var sizing: Item?
    @State private var message: String?
    @State private var importing = false
    @State private var working = false
    @State private var path: [String] = []

    fileprivate struct Item: Identifiable, Hashable {
        let pack: String
        let name: String
        var id: String { pack + "/" + name }

        init(pack: String, name: String) {
            self.pack = pack
            self.name = name
        }

        init?(_ key: String) {
            let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            self.init(pack: parts[0], name: parts[1])
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if library.packs.isEmpty {
                        Text(tr("Noch keine Sticker. Importiere ein Paket (ZIP, WhatsApp-Sticker) oder einzelne Bilder über das Menü oben rechts."))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        quickRow
                        sets
                    }
                }
                .padding(14)
            }
            .navigationTitle(tr("Sticker"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar(showsClose: true) }
            .navigationDestination(for: String.self) { id in packPage(id) }
        }
        .frame(minWidth: 320, idealWidth: Self.size.width, minHeight: 360, idealHeight: Self.size.height)
        .sheet(item: $sizing) { item in StickerSheetSizeView(pack: item.pack, name: item.name) }
        .fileImporter(isPresented: $importing, allowedContentTypes: StickerImport.contentTypes, allowsMultipleSelection: true) { result in
            guard case let .success(urls) = result, !urls.isEmpty else { return }
            working = true
            Task {
                StickerNotices.shared.show(await model.importStickers(urls))
                working = false
            }
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} }
    }

    // MARK: Parts

    @ToolbarContentBuilder
    private func toolbar(showsClose: Bool) -> some ToolbarContent {
        if showsClose {
            ToolbarItem(placement: .topBarLeading) {
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .accessibilityLabel(tr("Schließen"))
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Section {
                    Button { leave { picture(.photos) } } label: { Label(tr("Bild vom Gerät …"), systemImage: "photo.badge.plus") }
                    Button { leave { picture(.files) } } label: { Label(tr("Bild aus Dateien …"), systemImage: "folder") }
                }
                Section {
                    Button { importing = true } label: { Label(tr("Sticker importieren …"), systemImage: "square.and.arrow.down") }
                        .disabled(working)
                    Button { leave(manage) } label: { Label(tr("Alle Sticker verwalten …"), systemImage: "square.grid.2x2") }
                }
            } label: {
                if working { ProgressView() } else { Image(systemName: "ellipsis.circle") }
            }
            .accessibilityLabel(tr("Mehr"))
        }
    }

    /// Favourites, or the ones used last while there are none.
    @ViewBuilder
    private var quickRow: some View {
        let row = StickerPicks.quickRow(favorites: favorites, recent: recent, packs: library.packs)
        VStack(alignment: .leading, spacing: 6) {
            Text(row.title).font(.headline)
            if row.items.isEmpty {
                Text(tr("Halte einen Sticker gedrückt › „Zu Favoriten“, dann steht er hier."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(row.items.compactMap(Item.init), id: \.self) { item in
                            cell(item, side: 58)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private var sets: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tr("Sets")).font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 140), spacing: 10)], spacing: 10) {
                ForEach(library.packs) { pack in
                    NavigationLink(value: pack.id) { tile(pack) }
                        .buttonStyle(.plain)
                }
            }
        }
    }

    private func tile(_ pack: StickerPack) -> some View {
        VStack(spacing: 4) {
            Group {
                if let cover = StickerPicks.cover(of: pack).flatMap(Item.init) {
                    StickerThumb(url: StickerStore.shared.imageURL(pack: cover.pack, name: cover.name))
                } else {
                    Image(systemName: "square.dashed").font(.title).foregroundStyle(.secondary)
                }
            }
            .frame(height: 56)
            .frame(maxWidth: .infinity)
            Text(pack.title).font(.caption.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            Text("\(pack.stickers.count)").font(.caption2).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.secondary.opacity(0.1)))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(pack.title), \(StickerImportReport.stickers(pack.stickers.count))")
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private func packPage(_ id: String) -> some View {
        let pack = library.packs.first { $0.id == id }
        ScrollView {
            if let pack, !pack.stickers.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 64, maximum: 90), spacing: 8)], spacing: 8) {
                    ForEach(pack.stickers, id: \.self) { name in cell(Item(pack: pack.id, name: name), side: nil) }
                }
                .padding(14)
            } else {
                Text(tr("Dieses Set ist leer.")).foregroundStyle(.secondary).padding(14)
            }
        }
        .navigationTitle(pack?.name ?? tr("Set"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar(showsClose: false) }
    }

    /// One sticker: a tap places it and closes the popover; held, favourite and size on the sheet.
    private func cell(_ item: Item, side: CGFloat?) -> some View {
        let url = StickerStore.shared.imageURL(pack: item.pack, name: item.name)
        let animated = library.packs.first { $0.id == item.pack }?.animated.contains(item.name) == true
        let animation = animated ? StickerAnimation.name(forPNG: item.name).map { StickerStore.shared.folder(item.pack).appendingPathComponent($0) } : nil
        return Button {
            if place(url) {
                UserDefaults.standard.set(StickerRecent.noting(item.id, in: recent), forKey: StickerRecent.key)
                dismiss()
            } else {
                message = tr("Der Sticker ließ sich hier nicht einfügen (Dokument schreibgeschützt oder höchstens \(ReaderStickerGeometry.maxPerSheet) Sticker je Seite).")
            }
        } label: {
            StickerThumb(url: url, animation: animation)
                .frame(width: side, height: side ?? 64)
                .frame(maxWidth: side == nil ? .infinity : nil)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
                .overlay(alignment: .topTrailing) {
                    if favorites.contains(item.id) && side == nil {
                        Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow).padding(3)
                    }
                }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                favorites = StickerPicks.toggled(item.id, in: favorites)
                UserDefaults.standard.set(favorites, forKey: StickerPicks.favoritesKey)
            } label: {
                if favorites.contains(item.id) {
                    Label(tr("Aus Favoriten entfernen"), systemImage: "star.slash")
                } else {
                    Label(tr("Zu Favoriten"), systemImage: "star")
                }
            }
            Button { sizing = item } label: { Label(tr("Größe auf dem Blatt …"), systemImage: "arrow.up.left.and.arrow.down.right") }
        }
    }

    /// Closes the popover, then does `next` (a second sheet cannot come up while the popover is still there).
    private func leave(_ next: @escaping () -> Void) {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { next() }
    }
}

/// Where the sticker popover hangs.
enum StickerPopoverAnchor {
    /// At the sticker button of the bar.
    case button
    /// At "Mehr" (the entry is in that menu, or its button has no room in the bar).
    case more

    /// The popover's arrow towards the reader's bar: it lies at the top, or at the bottom when merged there.
    static func arrowEdge(barAtBottom: Bool) -> Edge { barAtBottom ? .bottom : .top }
}

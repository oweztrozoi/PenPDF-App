import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

//  Stickers on screen: the picker of the reader ("…" › "Sticker …": packs as sections, recently used first, import),
//  the default size in Einstellungen › Darstellung. Model and files: StickerModel.swift, StickerStore.swift; taking
//  files in: StickerImport.swift.

/// The packs on this iPad, refreshed after every change.
@MainActor
final class StickerLibraryModel: ObservableObject {
    @Published private(set) var packs: [StickerPack] = []
    private var observer: NSObjectProtocol?

    init() {
        reload()
        observer = NotificationCenter.default.addObserver(forName: StickerStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func reload() { packs = StickerStore.shared.packs() }
}

/// Small pictures for the grids, made off the main thread and kept.
enum StickerThumbnails {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 600
        return cache
    }()

    static func cached(_ url: URL) -> UIImage? { cache.object(forKey: url.path as NSString) }

    static func image(_ url: URL, pixels: Int = 200) async -> UIImage? {
        if let image = cached(url) { return image }
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                                kCGImageSourceThumbnailMaxPixelSize: pixels] as CFDictionary)
            else { return nil }
            return UIImage(cgImage: thumbnail)
        }.value
        if let image { cache.setObject(image, forKey: url.path as NSString) }
        return image
    }
}

struct StickerThumb: View {
    @Environment(\.appLanguage) private var appLanguage
    let url: URL
    /// The animation beside the picture, played when animations are on.
    var animation: URL? = nil
    @State private var image: UIImage?
    @AppStorage(StickerAnimation.enabledKey) private var animate = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let animation, animate, !reduceMotion {
                AnimatedStickerThumb(url: animation)
            } else if let image = image ?? StickerThumbnails.cached(url) {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1))
            }
        }
        .task(id: url) { image = await StickerThumbnails.image(url) }
    }
}

extension AppModel {
    /// Sticker files from the Files app or another app, into the library on this iPad: what to tell about it.
    func importStickers(_ urls: [URL]) async -> StickerImportReport.Message {
        var files: [StickerImportReport.File] = []
        for url in urls {
            let file = await Task.detached(priority: .userInitiated) { () -> StickerImportReport.File in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                var coordination: NSError?
                var file = StickerImportReport.File(name: url.lastPathComponent, failure: .unreadable)
                NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordination) { readable in
                    file = StickerImport.importFile(at: readable)
                    file.name = url.lastPathComponent
                }
                return file
            }.value
            files.append(file)
            Self.clearInbox(url)
        }
        return StickerImportReport.message(files)
    }

    /// A sticker file handed over by another app or opened from the Files app: taken in, and said so above everything.
    func openIncomingStickers(_ url: URL) {
        Task { StickerNotices.shared.show(await importStickers([url])) }
    }
}

struct StickerPickerView: View {
    @Environment(\.appLanguage) private var appLanguage
    /// Places the sticker picture at the URL; false if it could not be.
    let place: (URL) -> Bool
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var library = StickerLibraryModel()
    @State private var recent: [String] = UserDefaults.standard.stringArray(forKey: StickerRecent.key) ?? []
    @State private var favorites = StickerPicks.favorites(UserDefaults.standard.array(forKey: StickerPicks.favoritesKey))
    @State private var collapsed = StickerPicks.collapsed(UserDefaults.standard.array(forKey: StickerPicks.collapsedKey))
    @State private var importing = false
    @State private var working = false
    @State private var message: String?
    @State private var renaming: StickerPack?
    @State private var newName = ""
    @State private var deleting: StickerPack?
    @State private var making = false
    @State private var sizing: Item?
    @ObservedObject private var notices = StickerNotices.shared

    private let columns = [GridItem(.adaptive(minimum: 76, maximum: 110), spacing: 10)]

    private struct Item: Identifiable {
        let pack: String
        let name: String
        var id: String { pack + "/" + name }
    }

    private var recentItems: [Item] {
        let known = Set(library.packs.flatMap { pack in pack.stickers.map { pack.id + "/" + $0 } })
        return recent.filter(known.contains).prefix(12).compactMap { key in
            let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
            return parts.count == 2 ? Item(pack: parts[0], name: parts[1]) : nil
        }
    }

    private func items(_ keys: [String]) -> [Item] {
        keys.compactMap { key in
            let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
            return parts.count == 2 ? Item(pack: parts[0], name: parts[1]) : nil
        }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18, pinnedViews: [.sectionHeaders]) {
                    if library.packs.isEmpty {
                        Text(tr("Noch keine Sticker. Importiere eine ZIP-Datei mit PNG-, WebP- oder SVG-Bildern, ein WhatsApp-Sticker-Paket (.wastickers) oder einzelne Bilder – oder lass dir mit ✨ einen von Claude zeichnen."))
                            .foregroundStyle(.secondary)
                            .padding(.top, 24)
                    }
                    let shownFavorites = StickerPicks.shown(favorites, packs: library.packs)
                    if !shownFavorites.isEmpty {
                        Section {
                            grid(items(shownFavorites))
                        } header: {
                            header(Text(tr("Favoriten")), pack: nil)
                        }
                    }
                    if !recentItems.isEmpty {
                        Section {
                            grid(recentItems)
                        } header: {
                            header(Text(tr("Zuletzt benutzt")), pack: nil)
                        }
                    }
                    ForEach(library.packs) { pack in
                        Section {
                            if !collapsed.contains(pack.id) {
                                grid(pack.stickers.map { Item(pack: pack.id, name: $0) })
                            }
                        } header: {
                            header(Text(pack.title), pack: pack)
                        }
                        .id(pack.id)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            // "Anzeigen" in the import notice: to the pack that came in.
            .onAppear { scroll(reader) }
            .onChange(of: notices.focus) { _, _ in scroll(reader) }
            .onChange(of: library.packs) { _, _ in scroll(reader) }
            }
            .navigationTitle(tr("Sticker"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Schließen")) { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { making = true } label: { Label(tr("Sticker mit KI erstellen"), systemImage: "sparkles") }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        importing = true
                    } label: {
                        if working { ProgressView() } else { Label(tr("Sticker importieren …"), systemImage: "square.and.arrow.down") }
                    }
                    .disabled(working)
                }
            }
            .sheet(item: $sizing) { item in
                StickerSheetSizeView(pack: item.pack, name: item.name)
            }
            .sheet(isPresented: $making) {
                StickerMakerView { url in
                    if place(url) {
                        UserDefaults.standard.set(StickerRecent.noting(StickerStore.aiPack + "/" + url.lastPathComponent, in: recent),
                                                  forKey: StickerRecent.key)
                        dismiss()
                    } else {
                        message = tr("Der Sticker ist gesichert, ließ sich hier aber nicht einfügen.")
                    }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: StickerImport.contentTypes, allowsMultipleSelection: true) { result in
                guard case let .success(urls) = result, !urls.isEmpty else { return }
                working = true
                Task {
                    StickerNotices.shared.show(await model.importStickers(urls))
                    working = false
                }
            }
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} }
            .alert(tr("Paket umbenennen"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField(tr("Name"), text: $newName)
                Button(tr("Umbenennen")) {
                    if let pack = renaming { try? StickerStore.shared.rename(pack.id, to: newName) }
                }
                Button(tr("Abbrechen"), role: .cancel) {}
            }
            .confirmationDialog(deleting.map { tr("„\($0.title)“ löschen?") } ?? "", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible) {
                Button(tr("Paket löschen"), role: .destructive) {
                    if let pack = deleting {
                        StickerStore.shared.deletePack(pack.id)
                        favorites = StickerPicks.removingPack(pack.id, from: favorites)
                        UserDefaults.standard.set(favorites, forKey: StickerPicks.favoritesKey)
                    }
                }
            } message: {
                Text(tr("Sticker, die schon in Dokumenten kleben, bleiben dort."))
            }
        }
    }

    private func scroll(_ reader: ScrollViewProxy) {
        guard let pack = notices.focus?.pack, library.packs.contains(where: { $0.id == pack }) else { return }
        notices.focus = nil
        if collapsed.contains(pack) { toggleCollapsed(pack) }
        DispatchQueue.main.async { withAnimation { reader.scrollTo(pack, anchor: .top) } }
    }

    private func toggleCollapsed(_ id: String) {
        collapsed = StickerPicks.toggledPack(id, in: collapsed)
        UserDefaults.standard.set(collapsed, forKey: StickerPicks.collapsedKey)
    }

    private func toggleFavorite(_ item: String) {
        favorites = StickerPicks.toggled(item, in: favorites)
        UserDefaults.standard.set(favorites, forKey: StickerPicks.favoritesKey)
    }

    private func header(_ title: Text, pack: StickerPack?) -> some View {
        HStack {
            if let pack {
                // The header folds the pack shut and open again; remembered per pack.
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { toggleCollapsed(pack.id) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .rotationEffect(.degrees(collapsed.contains(pack.id) ? 0 : 90))
                        title.font(.headline)
                        Text("\(pack.stickers.count)").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(collapsed.contains(pack.id) ? tr("Aufklappen") : tr("Zuklappen"))
            } else {
                title.font(.headline)
            }
            Spacer()
            if let pack {
                Menu {
                    Button {
                        newName = pack.title
                        renaming = pack
                    } label: { Label(tr("Umbenennen …"), systemImage: "pencil") }
                    Button(role: .destructive) { deleting = pack } label: { Label(tr("Paket löschen"), systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis.circle").imageScale(.large)
                }
            }
        }
        .padding(.vertical, 6)
        .background(Color(uiColor: .systemBackground))
    }

    private func grid(_ items: [Item]) -> some View {
        let animated = Set(library.packs.flatMap { pack in pack.animated.map { pack.id + "/" + $0 } })
        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(items) { item in
                let url = StickerStore.shared.imageURL(pack: item.pack, name: item.name)
                let animation = animated.contains(item.id) ? StickerAnimation.name(forPNG: item.name).map { StickerStore.shared.folder(item.pack).appendingPathComponent($0) } : nil
                Button {
                    if place(url) {
                        let list = StickerRecent.noting(item.id, in: recent)
                        UserDefaults.standard.set(list, forKey: StickerRecent.key)
                        dismiss()
                    } else {
                        message = tr("Der Sticker ließ sich hier nicht einfügen (Dokument schreibgeschützt oder höchstens \(ReaderStickerGeometry.maxPerSheet) Sticker je Seite).")
                    }
                } label: {
                    StickerThumb(url: url, animation: animation)
                        .frame(height: 76)
                        .frame(maxWidth: .infinity)
                        .padding(4)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button {
                        toggleFavorite(item.id)
                    } label: {
                        if favorites.contains(item.id) {
                            Label(tr("Aus Favoriten entfernen"), systemImage: "star.slash")
                        } else {
                            Label(tr("Zu Favoriten"), systemImage: "star")
                        }
                    }
                    Button {
                        sizing = item
                    } label: {
                        Label(tr("Größe auf dem Blatt …"), systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    Button(role: .destructive) {
                        StickerStore.shared.deleteSticker(item.name, inPack: item.pack)
                    } label: {
                        Label(tr("Aus dem Paket löschen"), systemImage: "trash")
                    }
                }
            }
        }
    }
}

/// "Größe auf dem Blatt …" of a pack's picture: a width of its own on every sheet (millimetres), or the default size.
struct StickerSheetSizeView: View {
    @Environment(\.appLanguage) private var appLanguage
    let pack: String
    let name: String
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ReaderStickerGeometry.sizeKey) private var share = ReaderStickerGeometry.defaultShare
    @State private var width: Double = 40
    @State private var own = false
    @State private var aspect: Double = 1

    private static let range = 5.0...200.0
    private static let a4 = ReaderLayoutMetrics.a4

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        preview
                        Spacer()
                    }
                    .padding(.vertical, 8)
                    Toggle(tr("Eigene Größe"), isOn: $own.animation(.easeOut(duration: 0.15)))
                    if own {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(tr("\(Int(width.rounded())) mm breit (\((width / 10).formatted(.number.precision(.fractionLength(1)))) cm)"))
                                .monospacedDigit()
                            Slider(value: $width, in: Self.range, step: 1)
                        }
                    }
                } footer: {
                    Text(own ? tr("Jedes Mal, wenn du diesen Sticker einfügst, ist er auf dem Blatt so breit – auf A4 wie auf jedem anderen Format (in echten Millimetern). Die Größe gehört zum Paket und kommt mit ihm auf deine anderen iPads.")
                             : tr("Ohne eigene Größe gilt die Sticker-Standardgröße aus den Einstellungen (ein Anteil der Blattfläche). Die Vorschau zeigt den Sticker auf einem A4-Blatt."))
                }
                if own {
                    Section {
                        Button(tr("Standard verwenden")) {
                            own = false
                            save()
                        }
                    }
                }
            }
            .navigationTitle(tr("Größe auf dem Blatt"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Abbrechen")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Fertig")) {
                        save()
                        dismiss()
                    }
                }
            }
        }
        .task {
            if let mm = StickerStore.shared.packs().first(where: { $0.id == pack })?.sizes[name] {
                width = min(max(mm, Self.range.lowerBound), Self.range.upperBound)
                own = true
            }
            if let image = await StickerThumbnails.image(StickerStore.shared.imageURL(pack: pack, name: name)), image.size.height > 0 {
                aspect = Double(image.size.width / image.size.height)
            }
        }
    }

    private func save() {
        try? StickerStore.shared.setSize(own ? width : nil, for: name, inPack: pack)
    }

    /// The sticker on an A4 sheet, as large as it will be placed.
    private var preview: some View {
        let sheet = CGSize(width: 150, height: 150 * Self.a4.height / Self.a4.width)
        let picture = CGSize(width: aspect * 100, height: 100)
        let size = own ? ReaderStickerGeometry.fixedSize(widthMM: width, imageSize: picture, format: Self.a4)
            : ReaderStickerGeometry.defaultSize(share: ReaderStickerGeometry.clampShare(share), imageSize: picture, format: Self.a4)
        return ZStack {
            RoundedRectangle(cornerRadius: 3).fill(Color.white)
            RoundedRectangle(cornerRadius: 3).stroke(Color.secondary, lineWidth: 1)
            StickerThumb(url: StickerStore.shared.imageURL(pack: pack, name: name))
                .frame(width: size.width * sheet.width, height: size.height * sheet.width)
        }
        .frame(width: sheet.width, height: sheet.height)
        .animation(.easeOut(duration: 0.15), value: width)
        .accessibilityHidden(true)
    }
}

/// "Sticker-Standardgröße" in Einstellungen › Darstellung, with a sticker on a small sheet as preview.
struct StickerSizeSection: View {
    @Environment(\.appLanguage) private var appLanguage
    @AppStorage(ReaderStickerGeometry.sizeKey) private var share = ReaderStickerGeometry.defaultShare
    @AppStorage(StickerAnimation.enabledKey) private var animate = true
    @State private var sample: URL?

    private var clamped: Double { ReaderStickerGeometry.clampShare(share) }

    var body: some View {
        Section {
            HStack(spacing: 18) {
                preview
                VStack(alignment: .leading, spacing: 6) {
                    Text(tr("\((clamped * 100).formatted(.number.precision(.fractionLength(0...1)))) % der Blattfläche"))
                        .monospacedDigit()
                    Slider(value: Binding(get: { clamped }, set: { share = ($0 * 1000).rounded() / 1000 }),
                           in: ReaderStickerGeometry.shareRange)
                    if abs(clamped - ReaderStickerGeometry.defaultShare) > 0.0001 {
                        Button(tr("Zurücksetzen (3 %)")) { share = ReaderStickerGeometry.defaultShare }.font(.footnote)
                    }
                }
            }
            .padding(.vertical, 4)
            Toggle(tr("Animierte Sticker abspielen"), isOn: $animate)
        } header: {
            Text(tr("Sticker-Standardgröße"))
        } footer: {
            Text(tr("Ein neuer Sticker bedeckt diesen Anteil der Blattfläche (Länge × Breite), sein Seitenverhältnis bleibt – auf jedem Format gleich viel. Danach: mit langem Fingerdruck auswählen und gleich ziehen – oder „…“ › „Sticker bearbeiten“, dann antippen (auch mit dem Stift); Ecke ziehen für die Größe. Animierte GIF- und WebP-Sticker bewegen sich in der Auswahl (nicht bei „Bewegung reduzieren“); im PDF, in Screenshots und für Claude gilt ihr erstes Bild."))
        }
        .task { sample = StickerStore.shared.packs().first.flatMap { pack in pack.stickers.first.map { StickerStore.shared.imageURL(pack: pack.id, name: $0) } } }
    }

    private var preview: some View {
        let sheet = CGSize(width: 64, height: 64 * 841.89 / 595.28)
        let side = (clamped * sheet.width * sheet.height).squareRoot()
        return ZStack {
            RoundedRectangle(cornerRadius: 3).fill(Color.white)
            RoundedRectangle(cornerRadius: 3).stroke(Color.secondary, lineWidth: 1)
            Group {
                if let sample {
                    StickerThumb(url: sample)
                } else {
                    Image(systemName: "star.fill").resizable().scaledToFit().foregroundStyle(.yellow)
                }
            }
            .frame(width: side, height: side)
        }
        .frame(width: sheet.width, height: sheet.height)
        .animation(.easeOut(duration: 0.15), value: clamped)
        .accessibilityHidden(true)
    }
}

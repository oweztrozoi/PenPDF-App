import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// "Papierfarbe wärmer": one section of the settings, with a swatch of the paper at the chosen strength. Stored in
/// UserDefaults (PaperTint.key) and mirrored into the configuration file; the reader re-renders the visible sheets
/// when it changes. Written when the slider is let go, so that dragging does not re-render at every step.
struct PaperTintSection: View {
    @Environment(\.appLanguage) private var appLanguage
    @AppStorage(PaperTint.key) private var stored = 0.0
    @State private var strength = 0.0
    @State private var editing = false

    var body: some View {
        Section {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Self.paper(strength))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.35), lineWidth: 1))
                    .overlay(Text("Aa").font(.footnote.weight(.semibold)).foregroundStyle(.black))
                    .frame(width: 44, height: 32)
                    .accessibilityHidden(true)
                Slider(value: $strength, in: 0...1, step: 0.05, onEditingChanged: { active in
                    editing = active
                    if !active { stored = PaperTint.clamp(strength) }
                })
                .accessibilityLabel(tr("Papierfarbe wärmer"))
                Text(strength == 0 ? tr("Aus") : "\(Int((strength * 100).rounded())) %")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
            }
        } header: {
            Text(tr("Papierfarbe wärmer"))
        } footer: {
            Text(tr("Zeigt das Weiß der Seiten im Dokument wärmer, wie gelbliches Papier. Farben und deine Schrift bleiben, wie sie sind. Nur auf dem Bildschirm: Export, Screenshots und Bilder an Drive oder Claude bleiben weiß."))
        }
        .onAppear { strength = PaperTint.clamp(stored) }
        .onChange(of: stored) { _, value in if !editing { strength = PaperTint.clamp(value) } }
        // Adjusted without dragging (VoiceOver, keyboard): taken at once.
        .onChange(of: strength) { _, value in if !editing, value != stored { stored = PaperTint.clamp(value) } }
    }

    private static func paper(_ strength: Double) -> Color {
        let tint = PaperTint.tint(strength: strength)
        return Color(.sRGB, red: tint.red, green: tint.green, blue: tint.blue, opacity: 1)
    }
}

/// "Dunkles Blatt im Dunkelmodus" (ReaderInvertLogic.swift): while the iPad is dark, the sheets are shown dark, the text
/// and the ink light, photos as they are. Stored in UserDefaults (ReaderInvert.key) and mirrored into the configuration
/// file; the reader follows at once.
struct DarkPaperSection: View {
    @Environment(\.appLanguage) private var appLanguage
    @AppStorage(ReaderInvert.key) private var darkPaper = false
    @AppStorage(PaperTint.key) private var paperTint = 0.0

    var body: some View {
        Section {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Self.color(ReaderInvert.ends(tint: paperTint).paper))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.16), lineWidth: 1))
                    .overlay(Text("Aa").font(.footnote.weight(.semibold)).foregroundStyle(Self.color(ReaderInvert.ends(tint: paperTint).ink)))
                    .frame(width: 44, height: 32)
                    .padding(4)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.black))
                    .accessibilityHidden(true)
                Toggle(tr("Dunkles Blatt im Dunkelmodus"), isOn: $darkPaper)
            }
        } footer: {
            Text(tr("Ist das iPad dunkel eingestellt, werden die Seiten dunkel und Schrift und eigene Striche hell; Farben behalten ihren Ton, Fotos und farbige Bilder in PDFs bleiben, wie sie sind (eingescannte Seiten werden mit umgedreht). Nur auf dem Bildschirm: Export, Teilen, Vorschaubilder der Bibliothek und Bilder für die KI bleiben hell, deine Striche werden nicht verändert."))
        }
    }

    private static func color(_ rgb: ReaderInvert.RGB) -> Color {
        Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: 1)
    }
}

/// "Hintergrund": what lies around the sheets in the reader — black, a colour, a picture from Photos or Files (kept on
/// this iPad only), or the glow of what is on screen — with a small preview. Kind, colour and dimming are stored in
/// UserDefaults and mirrored into the configuration file; the picture is not.
struct ReaderBackgroundSection: View {
    @Environment(\.appLanguage) private var appLanguage
    @AppStorage(ReaderBackground.Key.kind) private var kind = ReaderBackground.Kind.black.rawValue
    @AppStorage(ReaderBackground.Key.color) private var color = ReaderBackground.defaultColor
    @AppStorage(ReaderBackground.Key.dim) private var dim = ReaderBackground.defaultDim
    @AppStorage(ReaderBackground.Key.imageStamp) private var imageStamp = ""
    @AppStorage(PaperTint.key) private var paperTint = 0.0
    /// The reader follows the iPad's appearance: the glow lies on white when it is light.
    @Environment(\.colorScheme) private var scheme
    @State private var photo: PhotosPickerItem?
    @State private var importing = false
    @State private var working = false
    @State private var failed = false
    @State private var preview: UIImage?

    private var chosen: ReaderBackground.Kind { ReaderBackground.kind(from: kind) }

    var body: some View {
        Section {
            HStack(alignment: .center, spacing: 16) {
                previewView
                Picker(tr("Hintergrund"), selection: $kind) {
                    Text(tr("Schwarz")).tag(ReaderBackground.Kind.black.rawValue)
                    Text(tr("Farbe")).tag(ReaderBackground.Kind.color.rawValue)
                    Text(tr("Bild")).tag(ReaderBackground.Kind.image.rawValue)
                    Text(tr("Leuchten")).tag(ReaderBackground.Kind.glow.rawValue)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            if chosen == .color {
                ColorPicker(tr("Farbe"), selection: Binding(
                    get: { ChromeTint.color(ReaderBackground.color(from: color)) ?? .black },
                    set: { color = ChromeTint.hex($0) }), supportsOpacity: false)
            }
            if chosen == .image {
                PhotosPicker(selection: $photo, matching: .images) {
                    Label(tr("Bild aus Fotos wählen"), systemImage: "photo.on.rectangle")
                }
                Button { importing = true } label: { Label(tr("Bild aus Dateien wählen"), systemImage: "folder") }
                if preview != nil {
                    Button(role: .destructive) { removePicture() } label: { Label(tr("Bild entfernen"), systemImage: "trash") }
                } else if !working {
                    Text(tr("Auf diesem iPad ist kein Bild gewählt – das Dokument zeigt Schwarz."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if working { ProgressView() }
                if failed { Text(tr("Das Bild ließ sich nicht laden.")).font(.footnote).foregroundStyle(.red) }
            }
            if chosen == .image || chosen == .glow {
                HStack {
                    Text(tr("Abdunkeln"))
                    Slider(value: $dim, in: 0...ReaderBackground.maximumDim, step: 0.05)
                    Text("\(Int((dim * 100).rounded())) %").monospacedDigit().foregroundStyle(.secondary)
                        .frame(minWidth: 44, alignment: .trailing)
                }
            }
        } header: {
            Text(tr("Hintergrund"))
        } footer: {
            Text(tr("Was im Dokument um die Seiten herum liegt. „Leuchten“ lässt die Farben der sichtbaren Seite weich um sie herum scheinen und passt sich an, wenn du blätterst – im hellen Erscheinungsbild auf Weiß. Das Bild bleibt nur auf diesem iPad. Nur auf dem Bildschirm: Export, Screenshots und Bilder an Drive oder Claude zeigen Schwarz bzw. nur die Seiten."))
        }
        .onAppear { loadPreview() }
        .onChange(of: imageStamp) { _, _ in loadPreview() }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            working = true
            failed = false
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                await store(data)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            guard case let .success(url) = result else { return }
            working = true
            failed = false
            Task {
                let data: Data? = await Task.detached {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try? Data(contentsOf: url)
                }.value
                await store(data)
            }
        }
    }

    @MainActor
    private func store(_ data: Data?) async {
        let saved: Bool
        if let data {
            saved = await Task.detached { ReaderBackgroundImageStore.save(data) }.value
        } else {
            saved = false
        }
        working = false
        failed = !saved
        loadPreview()
    }

    private func removePicture() {
        ReaderBackgroundImageStore.remove()
        preview = nil
    }

    private func loadPreview() {
        guard ReaderBackgroundImageStore.exists else {
            preview = nil
            return
        }
        Task {
            let image = await Task.detached { ReaderBackgroundImageStore.load()?.preparingThumbnail(of: CGSize(width: 240, height: 160)) }.value
            preview = image
        }
    }

    /// The reader in small: the background with a sheet on it.
    private var previewView: some View {
        let paper = PaperTint.tint(strength: paperTint)
        let shown: ReaderBackground.Kind = chosen == .image && preview == nil ? .black : chosen
        let light = scheme == .light
        return ZStack {
            switch shown {
            case .black:
                Color.black
            case .color:
                ChromeTint.color(ReaderBackground.color(from: color)) ?? .black
            case .image:
                if let preview { Image(uiImage: preview).resizable().scaledToFill() }
            case .glow:
                if light {
                    // On white the page's own white does not show: a soft colour stands for what glows.
                    RadialGradient(colors: [Color(.sRGB, red: 0.72, green: 0.8, blue: 0.96), .white],
                                   center: .center, startRadius: 4, endRadius: 52)
                } else {
                    RadialGradient(colors: [Color(.sRGB, red: paper.red, green: paper.green, blue: paper.blue).opacity(0.85), .black],
                                   center: .center, startRadius: 4, endRadius: 52)
                }
            }
            let veil = ReaderBackground.veil(kind: shown, dim: ReaderBackground.dim(from: dim), light: light)
            (veil.white ? Color.white : Color.black).opacity(veil.alpha)
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(.sRGB, red: paper.red, green: paper.green, blue: paper.blue))
                .overlay { if ReaderBackground.lightGround(kind: shown, light: light) { RoundedRectangle(cornerRadius: 2).stroke(Color.black.opacity(0.14), lineWidth: 1) } }
                .frame(width: 30, height: 42)
        }
        .frame(width: 72, height: 54)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.35), lineWidth: 1))
        .accessibilityHidden(true)
    }
}

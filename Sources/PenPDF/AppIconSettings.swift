import SwiftUI
import UIKit

extension AppIconChoice {
    /// Shows the wanted icon when the system allows it and another one shows. The system tells the user
    /// ("Du hast das Symbol geändert") each time; inside a host app such as LiveContainer nothing changes.
    @MainActor
    static func apply(chosen: String?, follows: Bool, accent: String) {
        let app = UIApplication.shared
        guard app.supportsAlternateIcons else { return }
        let name = wanted(chosen: chosen, follows: follows, accent: accent).alternateName
        guard app.alternateIconName != name else { return }
        app.setAlternateIconName(name) { _ in }
    }

    /// The icon as a PNG file in the app's bundle.
    var pictureURL: URL? { Bundle.main.url(forResource: pictureFile, withExtension: "png") }

    var preview: UIImage? {
        Bundle.main.path(forResource: previewFile, ofType: "png").flatMap(UIImage.init(contentsOfFile:))
    }
}

/// "App-Symbol": the icon's colour, chosen by hand or following the accent colour.
struct AppIconSection: View {
    @Environment(\.appLanguage) private var appLanguage
    @AppStorage(AppIconChoice.key) private var chosen = AppIconChoice.standard.rawValue
    @AppStorage(AppIconChoice.followKey) private var follows = false
    @AppStorage(AccentTint.key) private var accent = ""

    private var shown: AppIconChoice { AppIconChoice.wanted(chosen: chosen, follows: follows, accent: accent) }

    var body: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 14)], spacing: 14) {
                ForEach(AppIconChoice.allCases) { icon in
                    Button {
                        follows = false
                        chosen = icon.rawValue
                    } label: {
                        VStack(spacing: 6) {
                            picture(icon)
                                .frame(width: 64, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                                        .strokeBorder(Color.accentColor, lineWidth: shown == icon ? 3 : 0)
                                        .padding(-5)
                                }
                            Text(icon.title).font(.caption).foregroundStyle(shown == icon ? .primary : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("App-Symbol \(icon.title)"))
                    .accessibilityAddTraits(shown == icon ? .isSelected : [])
                    .contextMenu {
                        if let url = icon.pictureURL {
                            ShareLink(item: url) { Label(tr("Als Bild sichern oder teilen"), systemImage: "square.and.arrow.up") }
                        }
                    }
                }
            }
            .padding(.vertical, 8)
            Toggle(tr("An Akzentfarbe anpassen"), isOn: $follows)
            if let url = shown.pictureURL {
                ShareLink(item: url) { Label(tr("Symbol „\(shown.title)“ als Bild sichern"), systemImage: "square.and.arrow.down") }
            }
        } header: {
            Text(tr("App-Symbol"))
        } footer: {
            Text(UIApplication.shared.supportsAlternateIcons
                 ? tr("Mit „An Akzentfarbe anpassen“ nimmt die App das Symbol, das der Akzentfarbe am nächsten kommt. Das System meldet jeden Wechsel kurz. Läuft PenPDF in einer anderen App wie LiveContainer, bleibt das Symbol dort unverändert. Als Bild gesichert, lässt sich ein Symbol in der Kurzbefehle-App einem Kurzbefehl auf dem Home-Bildschirm geben; jedes Symbol gibt es auch einzeln, wenn du es gedrückt hältst.")
                 : tr("Hier lässt sich das Symbol nicht wechseln: PenPDF läuft in einer anderen App, oder das System erlaubt es nicht. Als Bild gesichert, lässt sich ein Symbol aber in der Kurzbefehle-App einem Kurzbefehl auf dem Home-Bildschirm geben; jedes Symbol gibt es auch einzeln, wenn du es gedrückt hältst."))
        }
        .onChange(of: chosen) { _, _ in apply() }
        .onChange(of: follows) { _, _ in apply() }
    }

    @ViewBuilder private func picture(_ icon: AppIconChoice) -> some View {
        if let image = icon.preview {
            Image(uiImage: image).resizable()
        } else {
            Color.secondary.opacity(0.3)
        }
    }

    private func apply() { AppIconChoice.apply(chosen: chosen, follows: follows, accent: accent) }
}

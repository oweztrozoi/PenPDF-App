import SwiftUI

/// "Leisten anpassen" (from "Mehr" in a document and from Einstellungen › Darstellung): where the pen bar sits, which
/// button is the highlighted main button, and in one list what lies in the bar, in the "Mehr" menu and hidden — dragged
/// to reorder and from one part into another, or moved with the button at the end of a line. "Zurücksetzen" brings the
/// reader back as it always looked. The rules (what may go where) are ReaderBarArrangement's.
struct ReaderBarCustomizeView: View {
    @Environment(\.appLanguage) private var appLanguage
    /// Pushed inside the settings, which bring their own "Fertig"; else a sheet of its own.
    var inSettings = false
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ReaderBarArrangement.key) private var data = Data()
    @AppStorage(PenBarPlacement.key) private var placement = PenBarPlacement.floating.rawValue
    @State private var rows: [ReaderBarRow] = []

    private var arrangement: ReaderBarArrangement { ReaderBarArrangement.load(data) }

    var body: some View {
        if inSettings {
            list
        } else {
            NavigationStack {
                list.toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button(tr("Fertig")) { dismiss() } }
                }
            }
        }
    }

    private var list: some View {
        List {
            Section {
                Picker(tr("Stiftleiste"), selection: $placement) {
                    ForEach(PenBarPlacement.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.menu)
                Picker(tr("Hauptknopf"), selection: Binding(get: { arrangement.primary?.rawValue ?? "" }, set: { name in
                    save(arrangement.withPrimary(ReaderAction(rawValue: name)))
                })) {
                    Text(tr("Keiner")).tag("")
                    ForEach(ReaderAction.allCases.filter(\.canBePrimary), id: \.rawValue) { action in
                        Text(action.title).tag(action.rawValue)
                    }
                }
                .pickerStyle(.menu)
            } footer: {
                Text(tr("Stiftleiste: frei verschiebbar wie bisher, fest an einer Kante des Bildschirms (das Blatt rückt dann zur Seite), oder mit den anderen beiden Leisten zu einer verschmolzen. Der Hauptknopf liegt in der Akzentfarbe in der Leiste; wählst du einen anderen, wandert der bisherige ins Mehr-Menü."))
            }
            Section {
                ForEach(rows) { row in
                    line(row)
                        .moveDisabled(Self.isHeader(row))
                }
                .onMove(perform: move)
            } header: {
                Text(tr("Anordnung"))
            } footer: {
                Text(tr("Zum Umsortieren an den Griffen ziehen, auch von einem Teil in den anderen – oder über den Knopf am Ende einer Zeile verschieben. Wird es in der Leiste eng, rutschen die hinteren Knöpfe von selbst ins Mehr-Menü. „Mehr“ bleibt immer in der Leiste, „Leisten anpassen“ immer erreichbar; Ausgeblendetes findest du hier wieder."))
            }
            Section {
                Button(tr("Zurücksetzen"), role: .destructive) {
                    placement = PenBarPlacement.floating.rawValue
                    save(.standard)
                }
                    .disabled(arrangement == .standard && placement == PenBarPlacement.floating.rawValue)
            } footer: {
                Text(tr("Leisten und Stiftleiste wieder wie ursprünglich."))
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle(tr("Leisten anpassen"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { rows = arrangement.rows }
        .onChange(of: data) { _, _ in
            withAnimation(.easeInOut(duration: 0.2)) { rows = arrangement.rows }
        }
    }

    private static func isHeader(_ row: ReaderBarRow) -> Bool {
        if case .header = row { return true }
        return false
    }

    @ViewBuilder
    private func line(_ row: ReaderBarRow) -> some View {
        switch row {
        case let .header(place):
            Text(place.title.uppercased())
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.top, place == .bar ? 0 : 8)
                .accessibilityAddTraits(.isHeader)
        case let .action(action):
            HStack(spacing: 12) {
                ReaderIcon.image(action.icon, pointSize: 15, weight: .semibold)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(action == arrangement.primary ? AnyShapeStyle(Color.white) : AnyShapeStyle(.tint))
                    .frame(width: 30, height: 30)
                    .background {
                        if action == arrangement.primary {
                            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.tint)
                        }
                    }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(action.title)
                    if action == arrangement.primary {
                        Text(tr("Hauptknopf")).font(.caption).foregroundStyle(.secondary)
                    } else if !action.hideable {
                        Text(tr("Immer erreichbar")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                Menu {
                    ForEach(ReaderBarPlace.allCases, id: \.self) { place in
                        if place != arrangement.place(of: action), allowed(action, in: place) {
                            Button(place == .bar ? tr("In die Leiste") : place == .more ? tr("Ins Mehr-Menü") : tr("Ausblenden")) {
                                save(arrangement.moving(action, to: place))
                            }
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down.circle")
                        .font(.system(size: 20))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(tr("\(action.title) verschieben"))
            }
        }
    }

    private func allowed(_ action: ReaderAction, in place: ReaderBarPlace) -> Bool {
        switch place {
        case .bar: return true
        case .more: return action.fitsInMore
        case .hidden: return action.hideable
        }
    }

    private func move(from source: IndexSet, to destination: Int) {
        var moved = rows
        moved.move(fromOffsets: source, toOffset: destination)
        rows = moved
        save(ReaderBarArrangement.from(rows: moved, primary: arrangement.primary))
    }

    /// Stored as a whole (also the standard after "Zurücksetzen": a reset must reach the other iPads too).
    private func save(_ new: ReaderBarArrangement) {
        let normalized = new.normalized()
        data = normalized.data
        withAnimation(.easeInOut(duration: 0.2)) { rows = normalized.rows }
    }
}

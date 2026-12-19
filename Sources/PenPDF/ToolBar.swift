import SwiftUI
import UIKit

// The state of the bar and the rules for its widths: ToolBarState.swift. Here what needs PencilKit or the device.

extension ToolBarState.Kind {
    /// The usual widths of thin, medium, thick (the user can set others, see ToolWidthLogic): what PencilKit
    /// allows for this ink on this device, else common values.
    @MainActor
    var usualWidths: [Double] {
        if let ink, let steps = ReaderController.toolWidthSteps(for: ink), steps.count == 3 { return steps }
        switch self {
        case .pen: return [1.5, 3, 6]
        case .marker: return [10, 18, 30]
        case .pencil: return [2, 4, 8]
        case .eraser, .lasso: return []
        }
    }

    /// The widths a level of this ink can be given: what PencilKit allows, within sensible bounds.
    @MainActor
    var widthRange: ClosedRange<Double> {
        ToolWidthLogic.usable(ink.flatMap { ReaderController.toolWidths(for: $0)?.range })
    }

    /// The sizes the pixel eraser can be given (EraserWidthLogic).
    @MainActor
    static var eraserRange: ClosedRange<Double> {
        EraserWidthLogic.range(ReaderController.toolWidths(for: "bitmap")?.range)
    }
}

extension ToolBarState {
    private static let key = "toolBarState"

    @MainActor
    static func load() -> ToolBarState {
        guard let data = UserDefaults.standard.data(forKey: key),
              let state = try? JSONDecoder().decode(ToolBarState.self, from: data) else {
            var state = ToolBarState()
            // First use of the bar: start from the tool the reader last had.
            if let last = UserDefaults.standard.data(forKey: ConfigStore.Key.toolState) { state.adopt(last) }
            return state
        }
        return state
    }

    @MainActor
    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key)
        UserDefaults.standard.set(json, forKey: ConfigStore.Key.toolState)
    }

    /// The widths of an ink's three levels as they are drawn.
    @MainActor
    func widths(of kind: Kind) -> [Double] {
        widths(of: kind, usual: kind.usualWidths, range: kind.widthRange)
    }

    /// Gives a level of an ink a width (nil: its usual one) and selects the level; `base`: see ToolWidthLogic.set.
    @MainActor
    mutating func setWidth(_ width: Double?, level: Int, of kind: Kind, from base: [Double?]?) {
        setWidth(width, level: level, of: kind, from: base, usual: kind.usualWidths, range: kind.widthRange)
    }

    /// The selection in the reader's format.
    @MainActor
    var json: Data {
        var object: [String: Any] = ["v": 1]
        switch kind {
        case .pen, .marker, .pencil:
            let ink = inks[kind.rawValue] ?? Ink(rgba: Self.defaultPalette[0], level: 1)
            object["kind"] = "ink"
            object["ink"] = kind.ink
            object["rgba"] = ink.rgba
            object["width"] = widths(of: kind)[min(max(ink.level, 0), 2)]
        case .eraser:
            object["kind"] = "eraser"
            object["eraser"] = pixelEraser ? "bitmap" : "vector"
            if pixelEraser { object["width"] = EraserWidthLogic.resolved(eraserWidth, in: Kind.eraserRange) }
        case .lasso:
            object["kind"] = "lasso"
        }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    /// Takes over a tool the reader reports (the Pencil's double tap, the system's own picker). `fromSystemBar`:
    /// the system's pen bar is shown, so a pixel eraser's size may have been chosen there (EraserWidthLogic.adopted).
    @MainActor
    mutating func adopt(_ data: Data, fromSystemBar: Bool = true) {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        switch object["kind"] as? String {
        case "ink":
            // Short names, or PencilKit's own identifiers from states stored earlier.
            guard let id = object["ink"] as? String,
                  let kind = Kind.allCases.first(where: { $0.ink == id || "com.apple.ink." + ($0.ink ?? "-") == id }) else { return }
            self.kind = kind
            var ink = inks[kind.rawValue] ?? Ink(rgba: Self.defaultPalette[0], level: 1)
            if let rgba = (object["rgba"] as? [Double]).flatMap(Self.clampedRGBA) { ink.rgba = rgba }
            if let width = object["width"] as? Double {
                ink.level = ToolWidthLogic.nearestLevel(to: width, in: widths(of: kind), preferring: ink.level) ?? 1
            }
            inks[kind.rawValue] = ink
        case "eraser":
            kind = .eraser
            pixelEraser = (object["eraser"] as? String ?? "vector") != "vector"
            // A pixel eraser's size from the system's picker; what the bar handed out coming back changes nothing.
            if pixelEraser {
                eraserWidth = EraserWidthLogic.adopted(object["width"] as? Double, current: eraserWidth,
                                                       fromSystemBar: fromSystemBar, in: Kind.eraserRange)
            }
        case "lasso":
            kind = .lasso
        default:
            break
        }
    }
}

/// How the pen bar is laid out: the floating panel (a grabber, the tools, below them the settings of the selected one),
/// or everything in one line, across or down, for a bar along an edge of the screen (EdgeToolBar, the merged bar).
enum ToolBarLayout: Equatable {
    case floating
    case line(Axis)
}

/// The app's own tool panel, in the look of its other floating bars: a grabber to move it by, the tools
/// in a row, and below them the settings of the tool that is selected. Always the same size.
/// In a line (`layout`) the same without the grabber and without a background of its own.
struct ToolBar: View {
    @Environment(\.appLanguage) private var appLanguage
    @Binding var state: ToolBarState
    @Binding var ruler: Bool
    var layout: ToolBarLayout = .floating
    /// The grabber is dragged: how far from where the drag began, and whether the finger let go.
    var onDrag: (CGSize, Bool) -> Void = { _, _ in }

    static let size = CGSize(width: 276, height: 112)
    /// The settings of a tool in a line across: as wide as in the floating panel, so the bar keeps its length.
    static let settingsWidth: CGFloat = 264
    @Namespace private var selection
    /// The place among the six colours whose colour is being changed.
    @State private var editing: Int?
    @AppStorage(AccentTint.key) private var accent = ""
    /// The width dot whose panel is open.
    @State private var widthShown: Int?
    /// What that panel sets; kept after it closed, so that it does not go blank while it fades out.
    @State private var widthEdit: WidthEdit?
    /// The panel for the pixel eraser's size is open.
    @State private var eraserShown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let glide = Animation.spring(response: 0.3, dampingFraction: 0.8)

    struct WidthEdit {
        var kind: ToolBarState.Kind
        var level: Int
        /// The ink's stored widths when the panel opened: what a neighbour pushed by the slider goes back to.
        var base: [Double?]?
    }

    private func same(_ a: [Double], _ b: [Double]) -> Bool {
        a.count == 4 && b.count == 4 && zip(a, b).allSatisfy { abs($0 - $1) < 0.02 }
    }

    private func color(_ rgba: [Double]) -> Color {
        Color(.sRGB, red: rgba[0], green: rgba[1], blue: rgba[2], opacity: rgba.count == 4 ? rgba[3] : 1)
    }

    /// Changes one of the six colours, and with it the colour of the ink that uses it.
    private func swatch(_ index: Int) -> Binding<Color> {
        Binding(get: { color(state.palette[index]) }, set: { new in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(new).getRed(&r, green: &g, blue: &b, alpha: &a)
            // The opacity as chosen in the picker (at least 5 %).
            guard let rgba = ToolBarState.clampedRGBA([Double(r), Double(g), Double(b), Double(a)]) else { return }
            var palette = state.palette
            palette[index] = rgba
            state.palette = palette
            state.ink?.rgba = rgba
        })
    }

    /// How a change of the tool or of its colour and width moves: gliding, or (with "Bewegung reduzieren") fading.
    private var change: Animation { reduceMotion ? .easeInOut(duration: 0.18) : Self.glide }

    var body: some View {
        Group {
            switch layout {
            case .floating: floating
            case let .line(axis): line(axis)
            }
        }
        .popover(isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            if let index = editing {
                SystemColorPicker(color: swatch(index), supportsAlpha: true)
                    .frame(minWidth: 340, minHeight: 620)
            }
        }
        // Another tool (also from the Pencil or a gesture): the width panel of the old one closes.
        .onChange(of: state.kind) { _, _ in
            widthShown = nil
            eraserShown = false
        }
    }

    private var floating: some View {
        VStack(spacing: 0) {
            // The grabber, as on the system's sheets and panels.
            Capsule().fill(Color.primary.opacity(0.5))
                .frame(width: 36, height: 5)
                .frame(maxWidth: .infinity)
                .frame(height: 18)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { onDrag($0.translation, false) }
                    .onEnded { onDrag($0.translation, true) })
                .accessibilityLabel(tr("Stiftleiste verschieben"))

            tools(.horizontal)
                .frame(height: 44)

            Rectangle().fill(Color.primary.opacity(0.14)).frame(height: 1).padding(.horizontal, 10)

            settings(.horizontal)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                // The row of another kind of tool fades in; within the inks it stays and only its values move.
                .id(state.ink != nil ? "ink" : state.kind.rawValue)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 4)
        .frame(width: Self.size.width, height: Self.size.height)
        .background { GlassBackdrop(shape: ChromeMetrics.shape()) }
    }

    /// Tools, a divider and the settings in one line.
    private func line(_ axis: Axis) -> some View {
        let stack = axis == .horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return stack {
            tools(axis)
            if axis == .horizontal {
                Rectangle().fill(Color.primary.opacity(0.18)).frame(width: 1, height: 26).padding(.horizontal, 8)
            } else {
                Rectangle().fill(Color.primary.opacity(0.18)).frame(width: 26, height: 1).padding(.vertical, 8)
            }
            settings(axis)
                .frame(width: axis == .horizontal ? Self.settingsWidth : 44)
                .id(state.ink != nil ? "ink" : state.kind.rawValue)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: axis == .horizontal ? 0 : 6, y: axis == .horizontal ? 6 : 0)))
        }
    }

    /// The tools and the ruler. The highlight is one shape that glides from tool to tool and draws in a little on
    /// the way (it springs back at the new one); with "Bewegung reduzieren" it moves without either.
    private func tools(_ axis: Axis) -> some View {
        let stack = axis == .horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return stack {
            ForEach(ToolBarState.Kind.allCases, id: \.self) { kind in
                toolButton(kind)
            }
            tool(icon: "ruler", label: tr("Lineal"), selected: ruler, tint: (AccentTint.color(accent) ?? Color.accentColor).opacity(0.6), glides: false) {
                withAnimation(Self.glide) { ruler.toggle() }
            }
            // Long press: Lineal or Geodreieck (ReaderRuler.swift).
            .contextMenu { RulerKindMenu() }
        }
        .background(alignment: .topLeading) {
            ChromeMetrics.shape(inset: 4).fill(Color.primary.opacity(0.18)).padding(4)
                .keyframeAnimator(initialValue: 1.0, trigger: reduceMotion ? nil : state.kind) { content, scale in
                    content.scaleEffect(scale)
                } keyframes: { _ in
                    KeyframeTrack {
                        CubicKeyframe(0.85, duration: 0.11)
                        SpringKeyframe(1.0, duration: 0.22, spring: Spring(response: 0.26, dampingRatio: 0.62))
                    }
                }
                .matchedGeometryEffect(id: state.kind, in: selection, isSource: false)
                .animation(reduceMotion ? nil : Self.glide, value: state.kind)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// One of the five tools; the selected one is lifted a little.
    private func toolButton(_ kind: ToolBarState.Kind) -> some View {
        let selected = state.kind == kind
        return Button {
            withAnimation(reduceMotion ? nil : Self.glide) { state.kind = kind }
        } label: {
            Image(systemName: kind == .eraser && state.pixelEraser ? "eraser.line.dashed" : kind.icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(selected ? 1 : 0.7))
                .scaleEffect(selected ? 1.1 : 1)
                .offset(y: selected && !reduceMotion ? -1 : 0)
                .shadow(color: .black.opacity(selected ? 0.18 : 0), radius: selected ? 1.5 : 0, y: selected ? 1 : 0)
                .animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.62), value: selected)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .matchedGeometryEffect(id: kind, in: selection)
        .accessibilityLabel(kind.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Holding a width dot (or VoiceOver's action on it) selects its level and opens the panel for its width.
    private func editWidth(_ level: Int) {
        guard let ink = state.ink else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(Self.glide) { state.ink?.level = level }
        widthEdit = WidthEdit(kind: state.kind, level: level, base: ink.widths)
        widthShown = level
    }

    private func widthPanelShown(_ level: Int) -> Binding<Bool> {
        Binding(get: { widthShown == level }, set: { if !$0, widthShown == level { widthShown = nil } })
    }

    /// `glides`: the highlight is one shape that slides from tool to tool.
    private func tool(icon: String, label: String, selected: Bool, tint: Color, glides: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(selected ? 1 : 0.7))
                .scaleEffect(selected ? 1.08 : 1)
                .frame(width: 44, height: 44)
                .background {
                    if selected, glides {
                        ChromeMetrics.shape(inset: 4).fill(tint).padding(4).allowsHitTesting(false)
                            .matchedGeometryEffect(id: "tool", in: selection)
                    } else if selected {
                        ChromeMetrics.shape(inset: 4).fill(tint).padding(4).allowsHitTesting(false)
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// What can be set for the selected tool: in a row below the tools, or in the line after them.
    @ViewBuilder
    private func settings(_ axis: Axis) -> some View {
        let across = axis == .horizontal
        if let ink = state.ink {
            let stack = across ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            let widths = state.widths(of: state.kind)
            stack {
                ForEach(state.palette.indices, id: \.self) { index in
                    colorButton(index, ink: ink, cell: across ? CGSize(width: 29, height: 44) : CGSize(width: 44, height: 30))
                }
                if across {
                    Rectangle().fill(Color.primary.opacity(0.18)).frame(width: 1, height: 22).padding(.horizontal, 4)
                } else {
                    Rectangle().fill(Color.primary.opacity(0.18)).frame(width: 22, height: 1).padding(.vertical, 4)
                }
                ForEach(0..<3, id: \.self) { level in
                    widthButton(level, ink: ink, widths: widths, cell: across ? CGSize(width: 27, height: 44) : CGSize(width: 44, height: 30))
                }
            }
            // Another ink: its colour ring and its widths move over instead of jumping.
            .animation(change, value: state.kind)
        } else if state.kind == .eraser {
            if across {
                HStack(spacing: 6) {
                    Picker(tr("Radierer"), selection: $state.pixelEraser) {
                        Text(tr("Ganze Striche")).tag(false)
                        Text(tr("Pixel")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    if state.pixelEraser { eraserSizeButton.transition(.opacity.combined(with: .scale(scale: 0.6))) }
                }
                .padding(.horizontal, 10)
                .animation(change, value: state.pixelEraser)
            } else {
                VStack(spacing: 0) {
                    eraserMode(tr("Strich"), pixel: false)
                    eraserMode(tr("Pixel"), pixel: true)
                    if state.pixelEraser { eraserSizeButton.transition(.opacity.combined(with: .scale(scale: 0.6))) }
                }
                .animation(change, value: state.pixelEraser)
            }
        } else if across {
            Text(tr("Einkreisen, dann verschieben"))
                .font(.footnote).foregroundStyle(Color.primary.opacity(0.7))
        } else {
            Image(systemName: "hand.draw").font(.footnote).foregroundStyle(Color.primary.opacity(0.5))
                .frame(width: 44, height: 30)
                .accessibilityLabel(tr("Einkreisen, dann verschieben"))
        }
    }

    private func colorButton(_ index: Int, ink: ToolBarState.Ink, cell: CGSize) -> some View {
        let rgba = state.palette[index]
        let selected = same(ink.rgba, rgba)
        return Button {
            // A second tap on the selected colour changes the colour of this place.
            if selected { editing = index } else { withAnimation(change) { state.ink?.rgba = rgba } }
        } label: {
            Circle().fill(color(rgba))
                // A translucent colour over a checkerboard, so it shows as such.
                .background { if rgba.count == 4, rgba[3] < 0.995 { CheckerDot() } }
                .frame(width: 20, height: 20)
                .scaleEffect(selected ? 1.12 : 1)
                .overlay { Circle().strokeBorder(Color.primary.opacity(selected ? 1 : 0.25), lineWidth: selected ? 2.5 : 1) }
                .frame(width: cell.width, height: cell.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in
            // Holding any colour selects it and opens the picker, too.
            state.ink?.rgba = rgba
            editing = index
        })
        .accessibilityLabel(tr("Farbe \(index + 1)"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func widthButton(_ level: Int, ink: ToolBarState.Ink, widths: [Double], cell: CGSize) -> some View {
        // As thick as the level's width, within what stays visible and fits (ToolWidthLogic).
        let size = CGFloat(ToolWidthLogic.dotDiameter(for: widths[level]))
        return Button { withAnimation(change) { state.ink?.level = level } } label: {
            Circle().fill(Color.primary.opacity(ink.level == level ? 1 : 0.45))
                .frame(width: size, height: size)
                .scaleEffect(ink.level == level ? 1.15 : 1)
                .frame(width: cell.width, height: cell.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in editWidth(level) })
        .popover(isPresented: widthPanelShown(level)) {
            if let widthEdit {
                WidthPanel(state: $state, edit: widthEdit)
                    .presentationCompactAdaptation(.popover)
            }
        }
        .accessibilityLabel(ToolWidthLogic.levelNames[level])
        .accessibilityValue(ToolWidthLogic.spoken(widths[level]))
        .accessibilityAddTraits(ink.level == level ? .isSelected : [])
        .accessibilityAction(named: tr("Breite einstellen")) { editWidth(level) }
    }

    /// Whole strokes or pixels, in a bar down the side (across there is the segmented picker).
    private func eraserMode(_ title: String, pixel: Bool) -> some View {
        let selected = state.pixelEraser == pixel
        return Button { withAnimation(change) { state.pixelEraser = pixel } } label: {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.primary.opacity(selected ? 1 : 0.6))
                .frame(width: 40, height: 28)
                .background { if selected { ChromeMetrics.shape(inset: 6).fill(Color.primary.opacity(0.18)) } }
                .frame(width: 44, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pixel ? tr("Pixel radieren") : tr("Ganze Striche radieren"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The pixel eraser's size as a circle; a tap opens the slider for it.
    private var eraserSizeButton: some View {
        let range = ToolBarState.Kind.eraserRange
        let width = EraserWidthLogic.resolved(state.eraserWidth, in: range)
        let size = CGFloat(EraserWidthLogic.dotDiameter(for: width, in: range))
        return Button { eraserShown = true } label: {
            Circle().fill(Color.primary.opacity(0.15))
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.85), lineWidth: 1.5) }
                .frame(width: size, height: size)
                .animation(change, value: size)
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $eraserShown) {
            EraserPanel(state: $state)
                .presentationCompactAdaptation(.popover)
        }
        .accessibilityLabel(tr("Radierergröße"))
        .accessibilityValue(ToolWidthLogic.spoken(width))
        .accessibilityHint(tr("Öffnet den Regler für die Größe des Pixel-Radierers"))
    }
}

/// The pixel eraser's size: a slider over what PencilKit allows (logarithmic, as the inks'), the eraser as a circle at
/// that size on a piece of page, the value in points and the way back to the usual 25.
private struct EraserPanel: View {
    @Environment(\.appLanguage) private var appLanguage
    @Binding var state: ToolBarState
    @State private var held: Double?

    var body: some View {
        let range = ToolBarState.Kind.eraserRange
        let width = EraserWidthLogic.resolved(state.eraserWidth, in: range)
        let usual = EraserWidthLogic.resolved(nil, in: range)
        let shown = CGFloat(min(width, 104))
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(tr("Radierer · Größe")).font(.headline)
                Spacer()
                Text(ToolWidthLogic.label(width)).font(.body.monospacedDigit()).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tr("Radierergröße: \(ToolWidthLogic.spoken(width))"))
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white)
                Circle().fill(Color.black.opacity(0.06))
                    .overlay { Circle().strokeBorder(Color.black.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])) }
                    .frame(width: shown, height: shown)
                    .animation(.easeOut(duration: 0.12), value: shown)
            }
            .frame(height: 112)
            .accessibilityHidden(true)
            Slider(value: Binding(get: { held ?? ToolWidthLogic.position(of: width, in: range) }, set: { position in
                held = position
                state.eraserWidth = EraserWidthLogic.stored(ToolWidthLogic.width(at: position, in: range), in: range)
            }), in: 0...1) {
                Text(tr("Größe"))
            } minimumValueLabel: {
                Image(systemName: "circle").font(.system(size: 6))
            } maximumValueLabel: {
                Image(systemName: "circle").font(.system(size: 16))
            } onEditingChanged: { editing in
                if !editing { held = nil }
            }
            .accessibilityLabel(tr("Größe des Pixel-Radierers"))
            .accessibilityValue(ToolWidthLogic.spoken(width))
            HStack {
                Button(tr("Zurücksetzen")) {
                    held = nil
                    state.eraserWidth = nil
                }
                .disabled(state.eraserWidth == nil)
                Spacer()
                Text(tr("Standard: \(ToolWidthLogic.label(usual))"))
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(16)
        .frame(width: 300)
    }
}

/// The pen bar as a long bar along one edge of the screen (PenBarPlacement): its tools and settings in one line,
/// scrolling when they do not fit, on glass that reaches into the edge. `active` false: shown faded and untouchable
/// (making room, dividing a sheet, the correction mode between its corrections), so the sheet does not move.
struct EdgeToolBar: View {
    @Environment(\.appLanguage) private var appLanguage
    @Binding var state: ToolBarState
    @Binding var ruler: Bool
    let placement: PenBarPlacement
    var active = true

    var body: some View {
        Group {
            if placement.isVertical {
                ViewThatFits(in: .vertical) {
                    bar(.vertical)
                    ScrollView(.vertical, showsIndicators: false) { bar(.vertical) }
                }
                .frame(width: CGFloat(ReaderBarGeometry.verticalThickness))
                .frame(maxHeight: .infinity)
            } else {
                ViewThatFits(in: .horizontal) {
                    bar(.horizontal)
                    ScrollView(.horizontal, showsIndicators: false) { bar(.horizontal) }
                }
                .frame(height: CGFloat(ReaderBarGeometry.edgeThickness))
                .frame(maxWidth: .infinity)
            }
        }
        .opacity(active ? 1 : 0.35)
        .allowsHitTesting(active)
        .animation(.easeOut(duration: 0.2), value: active)
        .background {
            GlassBackdrop(shape: Rectangle())
                .ignoresSafeArea(.container, edges: Self.edges(placement))
        }
        // The keyboard does not push it about.
        .ignoresSafeArea(.keyboard)
    }

    private func bar(_ axis: Axis) -> some View {
        ToolBar(state: $state, ruler: $ruler, layout: .line(axis))
            .padding(axis == .horizontal ? .horizontal : .vertical, 6)
    }

    /// The edge of the screen a bar at `placement` lies flush against, its safe area included.
    static func flushEdge(_ placement: PenBarPlacement) -> Edge.Set {
        switch placement {
        case .top, .mergedTop: return .top
        case .bottom, .mergedBottom: return .bottom
        case .left: return .leading
        case .right: return .trailing
        case .floating: return []
        }
    }

    /// The edges of the screen the glass of a bar at `placement` reaches into.
    static func edges(_ placement: PenBarPlacement) -> Edge.Set {
        switch placement {
        case .top, .mergedTop: return [.top, .horizontal]
        case .bottom, .mergedBottom: return [.bottom, .horizontal]
        case .left: return [.leading, .vertical]
        case .right: return [.trailing, .vertical]
        case .floating: return []
        }
    }
}

/// Sets the width of one level of an ink: a slider over the widths PencilKit allows, the stroke at that width,
/// the value in points, and the way back to the usual width. The tool takes every change at once.
private struct WidthPanel: View {
    @Environment(\.appLanguage) private var appLanguage
    @Binding var state: ToolBarState
    let edit: ToolBar.WidthEdit
    /// Where the finger holds the slider: the thumb follows it smoothly while the width moves in tenths.
    @State private var held: Double?

    var body: some View {
        let range = edit.kind.widthRange
        let width = state.widths(of: edit.kind)[edit.level]
        let usual = ToolWidthLogic.usualWidth(of: edit.level, usual: edit.kind.usualWidths, range: range)
        let name = ToolWidthLogic.levelNames[edit.level]
        let stored = state.inks[edit.kind.rawValue]?.widths ?? []
        // Something to reset: a width of its own, or a usual one moved by a neighbour set on another iPad.
        let own = (stored.indices.contains(edit.level) && stored[edit.level] != nil) || abs(width - usual) > 0.001
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(edit.kind.label) · \(name)").font(.headline)
                Spacer()
                Text(ToolWidthLogic.label(width)).font(.body.monospacedDigit()).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(edit.kind.label), \(name): \(ToolWidthLogic.spoken(width))")
            StrokePreview(width: width, rgba: state.inks[edit.kind.rawValue]?.rgba ?? [], kind: edit.kind)
            Slider(value: Binding(get: { held ?? ToolWidthLogic.position(of: width, in: range) }, set: { position in
                held = position
                state.setWidth(ToolWidthLogic.width(at: position, in: range), level: edit.level, of: edit.kind, from: edit.base)
            }), in: 0...1) {
                Text(tr("Breite"))
            } minimumValueLabel: {
                Image(systemName: "circle.fill").font(.system(size: 5))
            } maximumValueLabel: {
                Image(systemName: "circle.fill").font(.system(size: 15))
            } onEditingChanged: { editing in
                if !editing { held = nil }
            }
            .accessibilityLabel(tr("Breite für \(edit.kind.label), Stufe \(name)"))
            .accessibilityValue(ToolWidthLogic.spoken(width))
            HStack {
                Button(tr("Zurücksetzen")) {
                    held = nil
                    state.setWidth(nil, level: edit.level, of: edit.kind, from: edit.base)
                }
                .disabled(!own)
                .accessibilityHint(tr("Setzt die Breite auf \(ToolWidthLogic.spoken(usual)) zurück"))
                Spacer()
                Text(tr("Standard: \(ToolWidthLogic.label(usual))"))
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(16)
        .frame(width: 300)
    }
}

/// A stroke of an ink on a piece of white page, drawn at the width in points: as the canvas draws it at
/// scale 1.
private struct StrokePreview: View {
    @Environment(\.appLanguage) private var appLanguage
    let width: Double
    let rgba: [Double]
    let kind: ToolBarState.Kind

    var body: some View {
        let color = self.color
        Canvas { context, size in
            let line = min(CGFloat(width), size.height - 8)
            let mid = size.height / 2
            // A gentle wave, flatter the thicker the stroke, so that it stays on the page.
            let swing = max(0, min(8, (size.height - 8 - line) / 3))
            let inset = max(24, line / 2 + 8)
            var path = Path()
            path.move(to: CGPoint(x: inset, y: mid + swing))
            path.addCurve(to: CGPoint(x: size.width - inset, y: mid - swing),
                          control1: CGPoint(x: size.width * 0.45, y: mid + swing * 3),
                          control2: CGPoint(x: size.width * 0.55, y: mid - swing * 3))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
        }
        .frame(height: 76)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white))
        .accessibilityHidden(true)
    }

    /// The ink's colour; the marker's lets the page show through, as PencilKit's does, the pencil's a little.
    private var color: Color {
        let rgb = rgba.count == 4 ? rgba : [0, 0, 0, 1]
        let opacity = (kind == .marker ? 0.5 : kind == .pencil ? 0.85 : 1) * min(max(rgb[3], ToolBarState.minAlpha), 1)
        return Color(.sRGB, red: rgb[0], green: rgb[1], blue: rgb[2], opacity: opacity)
    }
}

/// A small checkerboard in a circle, under a translucent colour dot.
private struct CheckerDot: View {
    @Environment(\.appLanguage) private var appLanguage
    var body: some View {
        Canvas { context, size in
            let side = size.width / 4
            for row in 0..<4 {
                for column in 0..<4 where (row + column) % 2 == 0 {
                    context.fill(Path(CGRect(x: CGFloat(column) * side, y: CGFloat(row) * side, width: side, height: side)),
                                 with: .color(Color(white: 0.55)))
                }
            }
        }
        .background(Color.white)
        .clipShape(Circle())
    }
}

/// Places the tool panel where it was dragged to and keeps it on the screen. Its place is stored as
/// shares of the screen, so it survives turning the iPad.
struct MovableToolBar: View {
    @Environment(\.appLanguage) private var appLanguage
    @Binding var state: ToolBarState
    @Binding var ruler: Bool
    @AppStorage("toolBarX") private var storedX = 0.5
    @AppStorage("toolBarY") private var storedY = 1.0
    /// How far the panel has been dragged from its place.
    @State private var drag = CGSize.zero
    @State private var held = false

    var body: some View {
        GeometryReader { proxy in
            let area = proxy.size
            let margin = ChromeMetrics.margin
            let half = CGSize(width: ToolBar.size.width / 2, height: ToolBar.size.height / 2)
            let clampX = { (x: CGFloat) in min(max(x, margin + half.width), max(margin + half.width, area.width - margin - half.width)) }
            let clampY = { (y: CGFloat) in min(max(y, margin + half.height), max(margin + half.height, area.height - margin - half.height)) }
            // Where it rests, then moved by exactly as much as the finger moved: it does not jump.
            let rest = CGPoint(x: clampX(storedX * area.width), y: clampY(storedY * area.height))
            let x = clampX(rest.x + drag.width), y = clampY(rest.y + drag.height)
            ToolBar(state: $state, ruler: $ruler) { translation, ended in
                if ended {
                    // Let go: it grows back and settles, with a little bounce.
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.65)) {
                        storedX = Double(clampX(rest.x + translation.width) / max(area.width, 1))
                        storedY = Double(clampY(rest.y + translation.height) / max(area.height, 1))
                        drag = .zero
                        held = false
                    }
                } else {
                    if !held {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { held = true }
                    }
                    drag = translation
                }
            }
            // Picked up: a little smaller and lifted off the page.
            .scaleEffect(held ? 0.92 : 1)
            .shadow(color: .black.opacity(held ? 0.45 : 0), radius: held ? 18 : 0, y: held ? 10 : 0)
            .position(x: x, y: y)
        }
    }
}

/// The system's colour picker as a panel of its own. SwiftUI's `ColorPicker` only comes as its small
/// round button, which cannot be laid invisibly over another control and still take the tap.
struct SystemColorPicker: UIViewControllerRepresentable {
    @Binding var color: Color
    /// Offers the opacity slider too (the ink colours).
    var supportsAlpha = false

    func makeCoordinator() -> Coordinator { Coordinator(color: $color) }

    func makeUIViewController(context: Context) -> UIColorPickerViewController {
        let picker = UIColorPickerViewController()
        picker.supportsAlpha = supportsAlpha
        picker.selectedColor = UIColor(color)
        picker.title = tr("Farbe ändern")
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIColorPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIColorPickerViewControllerDelegate {
        let color: Binding<Color>
        init(color: Binding<Color>) { self.color = color }

        func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
            // While a slider is dragged the colour only shows in the picker; it is taken over when the finger lifts.
            if !continuously { self.color.wrappedValue = Color(color) }
        }

        func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {
            color.wrappedValue = Color(viewController.selectedColor)
        }
    }
}

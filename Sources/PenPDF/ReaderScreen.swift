import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Glass behind a floating control: dark in the dark appearance, light in the light one (the environment's, which
/// `readerChrome()` sets). A layer of its own that takes no touches: glass applied to the button itself lets taps
/// fall through.
struct GlassBackdrop<S: Shape>: View {
    @Environment(\.appLanguage) private var appLanguage
    let shape: S
    /// The colour chosen in the settings ("#RRGGBB", with an opacity "#RRGGBBAA"); empty for the usual glass.
    @AppStorage(ConfigStore.Key.chromeTint) private var chosen = ""
    @Environment(\.colorScheme) private var scheme

    /// The usual glass: black at 45 % (white symbols over a white page still about 3.4 : 1), or white at 60 %
    /// (black symbols over the black margin still about 6 : 1).
    private var usual: Color { scheme == .dark ? .black.opacity(0.45) : .white.opacity(0.6) }

    var body: some View {
        Group {
            if let color = ChromeTint.color(chosen) {
                // A chosen colour is laid over the glass. Tinted glass alone takes on what lies behind it:
                // over the white page it showed the colour, over the dark margin it turned grey.
                // With an opacity chosen, that is how much of the colour lies over the glass.
                let chosenOpacity = ChromeTint.opacity(chosen)
                if #available(iOS 26.0, *) {
                    Color.clear.glassEffect(.regular.tint(color.opacity(0.6 * (chosenOpacity ?? 1))), in: shape)
                        .overlay(shape.fill(color.opacity(chosenOpacity ?? 0.72)))
                } else {
                    shape.fill(.ultraThinMaterial).overlay(shape.fill(color.opacity(chosenOpacity ?? 0.85)))
                }
            } else if #available(iOS 26.0, *) {
                Color.clear.glassEffect(.regular.tint(usual), in: shape)
            } else {
                shape.fill(.ultraThinMaterial).overlay(shape.fill(usual))
            }
        }
        .allowsHitTesting(false)
    }
}

/// The floating bars' appearance (ReaderChromeLook): as the iPad's, or by the brightness of the colour chosen for
/// them. Symbols drawn in `.primary` then contrast with the glass. Without a chosen colour it is the iPad's, so the
/// bars' menus look like every other menu of the app.
private struct ReaderChromeScheme: ViewModifier {
    @Environment(\.appLanguage) private var appLanguage
    @Environment(\.colorScheme) private var system
    @AppStorage(ConfigStore.Key.chromeTint) private var chosen = ""

    func body(content: Content) -> some View {
        content.environment(\.colorScheme, ReaderChromeLook.dark(chosen: chosen, systemDark: system == .dark) ? .dark : .light)
    }
}

extension View {
    /// For floating controls on GlassBackdrop (ReaderChromeScheme).
    func readerChrome() -> some View { modifier(ReaderChromeScheme()) }
}

/// The colour of the floating bars as it is stored: "#RRGGBB".
extension AnyShapeStyle {
    /// The accent colour ("Akzentfarbe", AccentTint): the environment's tint, which the app's root sets.
    static func accent(_ opacity: Double = 1) -> AnyShapeStyle { AnyShapeStyle(.tint.opacity(opacity)) }
}

extension AccentTint {
    static func color(_ hex: String) -> Color? { valid(hex).isEmpty ? nil : ChromeTint.color(hex) }

    /// Every window of the app takes it, so that what UIKit shows (and sheets it presents) follows too.
    @MainActor
    static func applyToWindows(_ hex: String) {
        let color = self.color(hex).map { UIColor($0) }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.tintColor = color }
        }
    }
}

enum ChromeTint {
    /// The colour without its opacity ("#RRGGBB" or "#RRGGBBAA").
    static func color(_ hex: String) -> Color? {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6 || digits.count == 8, let value = UInt32(digits.prefix(6), radix: 16) else { return nil }
        return Color(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255, opacity: 1)
    }

    /// The opacity chosen with the colour ("#RRGGBBAA"); nil when none was (the bars' usual one then).
    static func opacity(_ hex: String) -> Double? {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 8, let value = UInt32(digits.suffix(2), radix: 16) else { return nil }
        return Double(value) / 255
    }

    /// The colour as chosen in a picker with opacity.
    static func picked(_ hex: String) -> Color? { color(hex).map { $0.opacity(opacity(hex) ?? 1) } }

    /// `alpha`: with the opacity as a fourth pair, left out when the colour is opaque.
    static func hex(_ color: Color, alpha: Bool = false) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        func part(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        let plain = String(format: "#%02X%02X%02X", part(r), part(g), part(b))
        return alpha && part(a) < 255 ? plain + String(format: "%02X", part(a)) : plain
    }
}

/// How the floating bars sit in the corners of the screen: the same distance from the top and from the
/// side, and corners that run parallel to the rounded corners of the display.
enum ChromeMetrics {
    static let margin: CGFloat = 8

    /// The display's own corner radius. The system does not hand it out officially; without it, the
    /// radius of current iPads is assumed.
    static let displayRadius: CGFloat = {
        let screen = UIScreen.main
        let selector = NSSelectorFromString("_displayCornerRadius")
        if screen.responds(to: selector), let radius = screen.value(forKey: "_displayCornerRadius") as? CGFloat, radius > 0 { return radius }
        return 18
    }()

    /// Concentric with the display: its radius less the distance from the edge.
    static func shape(inset: CGFloat = 0) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: max(displayRadius - margin - inset, 6), style: .continuous)
    }
}

/// The reader with its tabs: one document is shown, the others stay a tap away.
struct ReaderTabs: View {
    @Environment(\.appLanguage) private var appLanguage
    @EnvironmentObject private var library: Library
    @State private var current: UUID
    /// The side the document shown came in from: 1 from the right, -1 from the left, 0 not at all.
    @State private var enterFrom: CGFloat = 0

    init(docID: UUID) { _current = State(initialValue: docID) }

    var body: some View {
        // A new identity per document: the reader is built afresh, the old one saves as it goes.
        ZStack {
            // The reader's ground, as its background and the appearance have it (not black in a light reader).
            ReaderGround().ignoresSafeArea()
            // The bars of the old and the new reader are the same, so the swap itself is not animated and
            // they seem to stand still. Only the sheet moves: the old one has left by now (the reader it
            // belongs to sees to that), the new one comes in from the side the tab lies on.
            ReaderScreen(docID: current, enterFrom: enterFrom, select: { id, direction in
                enterFrom = direction
                current = id
            })
            .id(current)
        }
        .onAppear { library.openTab(current) }
    }
}

/// One document, edge to edge on black, with round glass buttons floating above it.
struct ReaderScreen: View {
    @Environment(\.appLanguage) private var appLanguage
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss

    let docID: UUID
    /// Shows another document in place of this one.
    /// The side this document comes in from after a change of tab (1 right, -1 left, 0 none).
    var enterFrom: CGFloat = 0
    /// Shows another document in place of this one, which comes in from the given side.
    var select: (UUID, CGFloat) -> Void = { _, _ in }
    /// The sheet has come in.
    @State private var arrived = false
    /// The side the sheet is leaving to, on the way to another tab.
    @State private var leavingTo: CGFloat = 0
    /// The tab drawn as the active one; it glides to the tab tapped before the documents swap.
    @State private var highlighted: UUID?
    @Namespace private var tabGlide
    @StateObject private var controller = ReaderController()
    @State private var ready = false
    @State private var flash = false
    /// Screenshots on their way to Drive.
    @State private var uploadingShots = 0
    @State private var toast: String?
    @State private var toastTask: Task<Void, Never>?
    @State private var showOverview = false
    /// "Seite aus Vorlage …".
    @State private var showTemplates = false
    /// "Sticker …".
    @State private var showStickers = false
    /// The sticker popover and where it hangs: at the sticker button while that is in the bar, else at "Mehr".
    @State private var stickerPopover: StickerPopoverAnchor?
    @State private var stickerButtons = 0
    /// "Bild einfügen": the photo picker or the Files app, the picture onto the current sheet.
    @State private var pictureSource: PictureSource?
    /// "Seite(n) scannen …", "Seite(n) aus Fotos …" (ScanViews.swift).
    @State private var scanInsert: ScanStart?
    @State private var showFeedback = false
    @State private var showPrompt = false
    @State private var missingKey = false
    @ObservedObject private var exam = ExamTimer.shared
    @State private var tools = ToolBarState.load()
    /// The tool to go back to when the eraser was taken by a gesture.
    @State private var beforeEraser = ToolBarState.Kind.pen
    /// The app's own tool bar is shown; the system's picker is a separate choice in the menu.
    @AppStorage(ConfigStore.Key.toolPickerVisible) private var showToolBar = true
    @State private var askTimerMinutes = false
    @State private var timerMinutes = ""
    @State private var showSettings = false
    @State private var reviewing = false
    @State private var reviewError: String?
    /// The short request ("Kurz") whose answer could not be read: the alert offers its complete form.
    @State private var fullRequestFor: CorrectionChatRequest?
    /// The pictures last copied for a chat (by the request's code); the pasted answer refers to them. Only a shortcut:
    /// the waiting request itself is stored (CorrectionChatRequest) and its pictures are made again when needed.
    @State private var chatImages: (code: String, images: [ReviewImage])?
    /// The stored request of this document whose answer is awaited.
    @State private var chatWaiting: CorrectionChatRequest?
    /// A text without the awaited code came from the clipboard: offered ("Trotzdem einsetzen").
    @State private var unmatchedAnswer: String?
    /// The correction mode, while it is open.
    @State private var correction: CorrectionSession?
    /// The mode is in its correcting phase (only then the pen bar is shown).
    @State private var correctionPenBar = false
    /// The document has a correction round not finished yet ("Korrektur fortsetzen").
    @State private var openCorrection = false
    /// The page being read reaches the library once scrolling has settled, not on every page passed:
    /// every library change re-renders all views that show the library.
    @State private var pageWrite: Task<Void, Never>?
    @AppStorage("copyLinkOnSync") private var copyLinkOnSync = false
    @AppStorage(ConfigStore.Key.screenshotTarget) private var screenshotTarget = "both"
    /// What lies in the bar, in "Mehr" and hidden (ReaderBarLogic.swift); empty: as always.
    @AppStorage(ReaderBarArrangement.key) private var barData = Data()
    /// The appearance the reader follows (the iPad's; ReaderController.appearanceLight).
    @Environment(\.colorScheme) private var colorScheme
    /// Where the pen bar sits (PenBarPlacement).
    @AppStorage(PenBarPlacement.key) private var placementName = PenBarPlacement.floating.rawValue
    /// Which ways to the AI are offered (AIRoutes); read here so the menus follow a change at once.
    @AppStorage(AIRoutes.key) private var aiRoutesName = AIRoutes.both.rawValue
    @AppStorage(TimerSettings.Key.display) private var timerDisplay = TimerSettings.Display.ring.rawValue
    /// The width the bars have (the screen within its safe area); 0 until it is known.
    @State private var barWidth: CGFloat = 0
    /// The screen's safe area as SwiftUI lays the bars out in it (the overlays below keep inside it).
    @State private var windowInsets = UIEdgeInsets.zero
    /// "Leisten anpassen".
    @State private var showCustomize = false
    @State private var exportingDocument = false
    /// "Exportieren …" (ExportSheetView.swift).
    @State private var showExport = false
    /// The overview opens on "Inhalt" ("Inhaltsverzeichnis").
    @State private var overviewContents = false

    private var doc: Doc? { library.doc(docID) }

    private var arrangement: ReaderBarArrangement { ReaderBarArrangement.load(barData) }
    private var placement: PenBarPlacement { PenBarPlacement.stored(placementName) }
    private var aiRoutes: AIRoutes { AIRoutes.stored(aiRoutesName) }
    /// The app's own pen bar is switched on (and not Apple's).
    private var pensEnabled: Bool { showToolBar && !controller.toolPickerVisible }
    /// The pens can be used now: not while making room or dividing a sheet, in the correction mode only while correcting.
    private var pensActive: Bool {
        !controller.splitMode && !controller.breakMode && (correction == nil || correctionPenBar)
    }
    /// The room the timer ring takes in the bar while it shows.
    private var timerRoom: Double {
        exam.isActive && (TimerSettings.Display(rawValue: timerDisplay) ?? .ring) != .off ? 48 : 0
    }
    private var shownWidth: Double { Double(barWidth > 0 ? barWidth : UIScreen.main.bounds.width) }
    /// The bar's buttons that can be shown now ("Noch eine Seite …" only once there is a last template).
    private func available(_ actions: [ReaderAction]) -> [ReaderAction] {
        actions.filter { $0 != .repeatTemplate || TemplateStore.lastPageSpec != nil }
    }
    private func mergedPlan(_ arrangement: ReaderBarArrangement) -> ReaderBarGeometry.MergedPlan {
        // It floats with the bars' margin on either side.
        ReaderBarGeometry.merged(width: shownWidth - 2 * Double(ChromeMetrics.margin), bar: available(arrangement.bar), primary: arrangement.primary,
                                 pens: pensEnabled, extra: timerRoom)
    }
    /// The room the bars along the edges take from the sheet (none while the pen bar floats).
    private var reserved: EdgeInsets {
        let room = ReaderBarGeometry.insets(placement, pens: pensEnabled,
                                            mergedHeight: placement.isMerged ? mergedPlan(arrangement).height : 0)
        return EdgeInsets(top: room.top, leading: room.leading, bottom: room.bottom, trailing: room.trailing)
    }
    /// The sheet's distance from the screen's edges. A pen bar along an edge lies flush against it (the status bar is
    /// hidden, the glass would only leave an empty strip above or below its tools): the sheet begins right after it.
    /// The merged bar floats over the sheet like the other floating bars; only in the correction mode, whose own bars
    /// take the top, the sheet keeps out from under it. Elsewhere none (the sheet reaches under the safe area as always).
    private var readerInsets: EdgeInsets {
        let room = reserved
        if placement.isMerged {
            guard correction != nil else { return EdgeInsets() }
            let margin = 2 * ChromeMetrics.margin
            return EdgeInsets(top: room.top > 0 ? windowInsets.top + room.top + margin : 0, leading: 0,
                              bottom: room.bottom > 0 ? windowInsets.bottom + room.bottom + margin : 0, trailing: 0)
        }
        return EdgeInsets(top: room.top, leading: room.leading, bottom: room.bottom, trailing: room.trailing)
    }

    /// How far the merged bar floating over the sheet reaches in from the top or the bottom of the screen, its margins
    /// included: the reader keeps the first and the last sheet scrollable clear of it.
    private var floatingInsets: UIEdgeInsets {
        guard placement.isMerged, correction == nil else { return .zero }
        let room = reserved, margin = 2 * ChromeMetrics.margin
        return UIEdgeInsets(top: room.top > 0 ? windowInsets.top + room.top + margin : 0, left: 0,
                            bottom: room.bottom > 0 ? windowInsets.bottom + room.bottom + margin : 0, right: 0)
    }

    /// Where the pen bar along an edge stands.
    private var edgeAlignment: Alignment {
        switch placement {
        case .bottom, .mergedBottom: return .bottom
        case .left: return .leading
        case .right: return .trailing
        default: return .top
        }
    }

    /// A layout's safe area as UIKit insets.
    private static func insets(_ edges: EdgeInsets) -> UIEdgeInsets {
        UIEdgeInsets(top: edges.top, left: edges.leading, bottom: edges.bottom, right: edges.trailing)
    }

    var body: some View {
        ZStack {
            ReaderGround().ignoresSafeArea()
            if ready, let doc {
                ReaderView(pdfURL: library.files(for: docID).original,
                           directory: library.files(for: docID).dir,
                           initialPage: doc.lastPage,
                           controller: controller,
                           initialZoom: doc.zoom,
                           initialToolState: tools.json)
                    .ignoresSafeArea()
                    // A change of tab: the sheet fades a little and wipes towards the side of the new tab.
                    .offset(x: leavingTo != 0 ? leavingTo * 70 : (arrived ? 0 : enterFrom * 70))
                    .opacity(leavingTo != 0 ? 0 : (arrived ? 1 : 0))
                    // A bar along an edge: the sheet keeps out from under it (no room taken while the bar floats).
                    .padding(readerInsets)
                    .ignoresSafeArea()
            }
            Color.white.opacity(flash ? 0.6 : 0).ignoresSafeArea().allowsHitTesting(false)
        }
        .background {
            // Over the whole screen, so that its safe area is the one the overlays below keep inside (the window's
            // own could differ from it while the status bar hides).
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        barWidth = proxy.size.width - proxy.safeAreaInsets.leading - proxy.safeAreaInsets.trailing
                        windowInsets = Self.insets(proxy.safeAreaInsets)
                    }
                    .onChange(of: proxy.size) { _, size in
                        barWidth = size.width - proxy.safeAreaInsets.leading - proxy.safeAreaInsets.trailing
                        windowInsets = Self.insets(proxy.safeAreaInsets)
                    }
                    .onChange(of: proxy.safeAreaInsets) { _, edges in
                        barWidth = proxy.size.width - edges.leading - edges.trailing
                        windowInsets = Self.insets(edges)
                    }
            }
            .ignoresSafeArea()
        }
        .onChange(of: floatingInsets, initial: true) { _, insets in controller.chromeInsets = insets }
        // The appearance the reader follows, known to it before its view exists (no dark first frame).
        .onChange(of: colorScheme, initial: true) { _, scheme in controller.appearanceLight = scheme != .dark }
        .overlay {
            if let correction {
                CorrectionModeView(session: correction, stage: controller.correctionStage, controller: controller,
                                   recheck: recheck, pasteAnswer: chatWaiting?.recheck != nil ? pasteChatAnswer : nil,
                                   close: closeCorrection, penBar: $correctionPenBar)
                    // Light or dark as the reader's bars (ReaderChromeLook): glass and symbols follow the appearance.
                    .readerChrome()
                    // Exactly over the sheet, which keeps out from under a bar along an edge: its frames are the sheet's.
                    .padding(readerInsets)
                    .ignoresSafeArea()
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .top) {
            if correction == nil, !placement.isMerged {
                // Below a pen bar at the top, which lies flush against the screen's edge (not inside the safe area).
                chrome
                    .padding(.top, max(reserved.top - windowInsets.top, 0))
                    .padding(.leading, reserved.leading)
                    .padding(.trailing, reserved.trailing)
                    .readerChrome()
            }
        }
        .overlay(alignment: placement == .mergedBottom ? .bottom : .top) {
            if placement.isMerged { mergedBar.readerChrome() }
        }
        .overlay(alignment: .top) {
            // The notes of the moment below the merged bar (or at the top, when it is at the bottom).
            if placement.isMerged, correction == nil {
                hints
                    .padding(.horizontal, ChromeMetrics.margin)
                    .padding(.top, reserved.top + (reserved.top > 0 ? 2 : 1) * ChromeMetrics.margin)
                    .readerChrome()
            }
        }
        .overlay(alignment: .bottom) {
            // In the correction mode only while correcting (with "Platz schaffen" the only other control).
            if placement == .floating, showToolBar, !controller.toolPickerVisible, !controller.splitMode, !controller.breakMode,
               correction == nil || correctionPenBar {
                MovableToolBar(state: $tools, ruler: $controller.rulerActive)
                    .readerChrome()
                    .transition(.opacity)
            }
        }
        .overlay(alignment: edgeAlignment) {
            // Along an edge it stays while it is switched on, faded while it cannot be used, so the sheet does not move.
            if placement.isEdge, !placement.isMerged, pensEnabled {
                EdgeToolBar(state: $tools, ruler: $controller.rulerActive, placement: placement, active: pensActive)
                    // Flush against its edge of the screen, the safe area there included (see readerInsets).
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edgeAlignment)
                    .ignoresSafeArea(.container, edges: EdgeToolBar.flushEdge(placement))
                    .readerChrome()
                    .transition(.opacity)
            }
        }
        .onChange(of: tools) { _, new in
            // The Pencil's double tap reports its tool through the reader; setting the same again is harmless.
            controller.applyToolState(new.json)
            new.save()
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 18).padding(.vertical, 11)
                    .background { GlassBackdrop(shape: Capsule()) }
                    .readerChrome()
                    .padding(.bottom, 120 + reserved.bottom)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    .allowsHitTesting(false)
            } else if let text = unmatchedAnswer {
                HStack(spacing: 12) {
                    Text(tr("In der Zwischenablage liegt ein Text ohne den Code der Anfrage."))
                        .font(.footnote.weight(.medium)).foregroundStyle(.primary)
                    Button(tr("Trotzdem einsetzen")) {
                        unmatchedAnswer = nil
                        takeChatAnswer(text)
                    }
                    .font(.footnote.weight(.semibold))
                    Button { unmatchedAnswer = nil } label: { Image(systemName: "xmark").font(.footnote.weight(.bold)) }
                        .foregroundStyle(Color.primary.opacity(0.8))
                        .accessibilityLabel(tr("Hinweis schließen"))
                }
                .padding(.horizontal, 16).padding(.vertical, 11)
                .background { GlassBackdrop(shape: Capsule()) }
                .readerChrome()
                .padding(.bottom, 120 + reserved.bottom)
                .transition(.opacity)
            }
        }
        // The timers' notices under the bar and the end of an exam in the middle; they take no touches.
        .overlay {
            TimerOverlay(timer: exam)
                .padding(reserved)
                .readerChrome()
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        // No appearance of its own: the reader, its menus and its sheets follow the iPad's light or dark mode like
        // the rest of the app (it used to be forced dark, so its menus came dark in a light app).
        .onAppear(perform: setUp)
        .onDisappear(perform: tearDown)
        .onChange(of: controller.currentPage) { _, page in
            pageWrite?.cancel()
            pageWrite = Task {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                library.update(docID) { $0.lastPage = page }
            }
        }
        .onChange(of: controller.zoom) { _, zoom in
            guard zoom.isFinite, zoom > 0 else { return }
            library.update(docID) { $0.zoom = zoom }
        }
        .onChange(of: controller.fingerDraws) { _, on in
            UserDefaults.standard.set(on, forKey: ConfigStore.Key.fingerDraws)
        }
        .onChange(of: controller.toolPickerVisible) { _, on in
            UserDefaults.standard.set(on, forKey: "systemToolPicker")
            // Back from the system's picker: the canvas takes the tool of the app's own bar again.
            if !on { controller.applyToolState(tools.json) }
        }
        .onChange(of: controller.pageCount) { _, count in
            if count > 0 { library.update(docID) { $0.pageCount = count } }
        }
        .sheet(isPresented: $showOverview) {
            PageOverview(controller: controller, documentName: doc?.name ?? "", files: library.files(for: docID),
                         startInContents: overviewContents, onOutlineChange: { [model, docID] in model.markChanged(docID) })
                .environmentObject(model)
        }
        .sheet(isPresented: $showExport) {
            ExportSheetView(sources: [exportSource], prepare: { controller.flush() })
        }
        .sheet(isPresented: $showTemplates) {
            TemplateListView(purpose: .page(after: nil), controller: controller).environmentObject(model)
        }
        .scanInsertSheet($scanInsert, controller: controller)
        .pictureOnSheetPicker($pictureSource, controller: controller) { show($0) }
        .sheet(isPresented: $showStickers) {
            StickerPickerView { url in controller.placeSticker(at: url) }.environmentObject(model)
        }
        // "Anzeigen" in a sticker import notice: the picker, at the pack.
        .onReceive(StickerNotices.shared.$focus) { focus in
            if focus != nil, !showStickers { showStickers = true }
        }
        .sheet(isPresented: $showFeedback) {
            FeedbackView(directory: library.files(for: docID).dir)
        }
        .sheet(isPresented: $showPrompt) {
            ReviewPromptView(docID: docID).environmentObject(library)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView().environmentObject(model).environmentObject(library)
        }
        .sheet(isPresented: $showCustomize) {
            ReaderBarCustomizeView()
        }
        .modifier(TimerSwitchConfirmation(timer: exam))
        .alert(tr("Prüfungs-Timer"), isPresented: $askTimerMinutes) {
            TextField(tr("Minuten"), text: $timerMinutes).keyboardType(.numberPad)
            Button(tr("Starten")) { exam.begin(minutes: Int(timerMinutes.trimmingCharacters(in: .whitespaces)) ?? 0) }
            Button(tr("Abbrechen"), role: .cancel) {}
        } message: {
            Text(exam.mode == .pomodoro ? tr("Dauer in Minuten. Der laufende Pomodoro wird beendet.") : tr("Dauer in Minuten"))
        }
        .alert(tr("Kein Claude API-Key eingestellt"), isPresented: $missingKey) {
            Button(tr("Einstellungen")) { showSettings = true }
            Button("OK", role: .cancel) {}
        } message: {
            Text(tr("Kein Claude API-Key eingestellt – Einstellungen → Claude API-Key. Das Bild wurde trotzdem hochgeladen."))
        }
        .alert(tr("Review nicht möglich"), isPresented: Binding(get: { reviewError != nil }, set: { if !$0 { reviewError = nil } })) {
            if let request = fullRequestFor {
                Button(tr("Vollständige Anfrage kopieren")) {
                    fullRequestFor = nil
                    copyFullRequest(for: request)
                }
            }
            Button("OK", role: .cancel) { fullRequestFor = nil }
        } message: {
            Text(reviewError ?? "")
        }
    }

    // MARK: Floating controls

    /// A back button on the left; on the right one capsule holding what is used
    /// while writing: the menu, undo, redo, Claude, sync and the screenshot (as "Leisten anpassen" arranged them; what
    /// does not fit beside the tabs slides into "Mehr").
    private var chrome: some View {
        let arrangement = self.arrangement
        let room = ReaderBarGeometry.classicRoom(width: shownWidth - Double(reserved.leading + reserved.trailing),
                                                 margin: Double(ChromeMetrics.margin), extra: timerRoom)
        let buttons = ReaderBarOverflow.fit(available(arrangement.bar), primary: arrangement.primary, available: room,
                                            width: ReaderBarGeometry.action)
        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                tabStrip
                Spacer(minLength: 0)
                actionCapsule(buttons, primary: arrangement.primary, more: arrangement.more)
                    .background { GlassBackdrop(shape: ChromeMetrics.shape()) }
                    .fixedSize()
            }
            hints
        }
        .padding(.horizontal, ChromeMetrics.margin)
        .padding(.top, ChromeMetrics.margin)
    }

    /// What the reader is in the middle of, under the bar: making room, dividing a sheet, editing stickers, a review.
    private var hints: some View {
        VStack(spacing: 10) {
            if controller.splitMode {
                hint(tr("An der Trennstelle ansetzen und nach unten ziehen")) { controller.splitMode = false }
            } else if controller.breakMode {
                hint(tr("Auf die Stelle tippen, an der das Blatt getrennt werden soll. Halten und ziehen zeigt die Linie.")) { controller.breakMode = false }
            } else if controller.stickerEditing {
                HStack(spacing: 12) {
                    Text(tr("Sticker bearbeiten – antippen, ziehen, Ecke für die Größe")).font(.footnote.weight(.medium)).foregroundStyle(.primary)
                    Button(tr("Fertig")) { controller.stickerEditing = false }.font(.footnote.weight(.semibold))
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background { GlassBackdrop(shape: Capsule()) }
                .transition(.opacity)
            } else if reviewing {
                HStack(spacing: 10) {
                    ProgressView().tint(.primary)
                    Text(tr("Claude prüft … das kann ein paar Minuten dauern"))
                        .font(.footnote.weight(.medium)).foregroundStyle(.primary)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background { GlassBackdrop(shape: Capsule()) }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: controller.splitMode)
        .animation(.easeOut(duration: 0.2), value: controller.breakMode)
        .animation(.easeOut(duration: 0.2), value: controller.stickerEditing)
        .animation(.easeOut(duration: 0.2), value: reviewing)
    }

    private func hint(_ text: String, cancel: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Text(text).font(.footnote.weight(.medium)).foregroundStyle(.primary)
            Button(tr("Abbrechen"), action: cancel).font(.footnote.weight(.semibold))
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background { GlassBackdrop(shape: Capsule()) }
        .transition(.opacity)
    }

    /// The navigation, the buttons and the pens in one bar along the top or the bottom edge: in one row where they fit,
    /// else the pens in a second row; buttons without room slide into "Mehr" (ReaderBarGeometry.merged). In the correction
    /// mode (it has its own bar) the navigation and the buttons are faded; the pens work while correcting.
    private var mergedBar: some View {
        let arrangement = self.arrangement
        let plan = mergedPlan(arrangement)
        let resting = correction != nil
        let navigation = HStack(spacing: 2) {
            backButton
            ScrollView(.horizontal, showsIndicators: false) { tabs }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(resting ? 0.35 : 1)
        .allowsHitTesting(!resting)
        let buttons = actionCapsule(plan.buttons, primary: arrangement.primary, more: arrangement.more)
            .fixedSize()
            .opacity(resting ? 0.35 : 1)
            .allowsHitTesting(!resting)
        let pens = ToolBar(state: $tools, ruler: $controller.rulerActive, layout: .line(.horizontal))
            .opacity(pensActive ? 1 : 0.35)
            .allowsHitTesting(pensActive)
            .animation(.easeOut(duration: 0.2), value: pensActive)
        return Group {
            if plan.rows == 1 {
                HStack(spacing: CGFloat(ReaderBarGeometry.spacing)) {
                    navigation
                    if pensEnabled { pens.fixedSize() }
                    buttons
                }
                .frame(height: CGFloat(ReaderBarGeometry.row))
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: CGFloat(ReaderBarGeometry.spacing)) {
                        navigation
                        buttons
                    }
                    .frame(height: CGFloat(ReaderBarGeometry.row))
                    ViewThatFits(in: .horizontal) {
                        pens
                        ScrollView(.horizontal, showsIndicators: false) { pens }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: CGFloat(ReaderBarGeometry.row))
                }
            }
        }
        .padding(.horizontal, CGFloat(ReaderBarGeometry.sidePadding))
        .padding(.vertical, CGFloat(ReaderBarGeometry.rowPadding / 2))
        .frame(maxWidth: .infinity)
        .frame(height: CGFloat(plan.height))
        // Floating glass as the other bars have it: their shape, their margin from the edges, over the sheet.
        .background { GlassBackdrop(shape: ChromeMetrics.shape()) }
        .padding(.horizontal, ChromeMetrics.margin)
        .padding(placement == .mergedBottom ? .bottom : .top, ChromeMetrics.margin)
        .ignoresSafeArea(.keyboard)
    }

    // MARK: Buttons

    /// The timer ring while a timer runs, then the bar's buttons in their order; "Mehr" holds what had no room.
    private func actionCapsule(_ buttons: ReaderBarOverflow.Result, primary: ReaderAction?, more: [ReaderAction]) -> some View {
        HStack(spacing: 0) {
            TimerRing(timer: exam) { timerMinutes = ""; askTimerMinutes = true }
            ForEach(buttons.shown, id: \.self) { action in
                barItem(action, primary: action == primary, overflow: buttons.overflow, more: more)
            }
        }
    }

    /// One action as a button of the bar, with its long-press menu where it has one (ReaderBarMenus).
    @ViewBuilder
    private func barItem(_ action: ReaderAction, primary: Bool, overflow: [ReaderAction], more: [ReaderAction]) -> some View {
        if ReaderBarMenus.has(action) {
            barButton(action, primary: primary, overflow: overflow, more: more)
                .contextMenu { barMenu(action) }
        } else {
            barButton(action, primary: primary, overflow: overflow, more: more)
        }
    }

    @ViewBuilder
    private func barButton(_ action: ReaderAction, primary: Bool, overflow: [ReaderAction], more: [ReaderAction]) -> some View {
        switch action {
        case .close:
            EmptyView()
        case .more:
            moreMenu(overflow: overflow, items: more)
        case .undo:
            bar(action.icon, label: action.title, dimmed: !controller.canUndo, primary: primary) { controller.undo() }
                .disabled(!controller.canUndo)
        case .redo:
            bar(action.icon, label: action.title, dimmed: !controller.canRedo, primary: primary) { controller.redo() }
                .disabled(!controller.canRedo)
        case .review:
            reviewMenu(primary: primary)
        case .sync:
            Button(action: sync) {
                Group {
                    if model.syncing {
                        ProgressView().tint(primary ? .white : .primary)
                    } else {
                        Image(systemName: syncIcon).font(.system(size: primary ? 17 : 16, weight: .semibold))
                    }
                }
                .foregroundStyle(primary ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
                .frame(width: 40, height: 40)
                .background { if primary { primaryBackdrop } }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr("Sync"))
        case .screenshot:
            Button(action: screenshot) {
                ZStack {
                    // While a screenshot is on its way to Drive, the camera turns into a spinner.
                    if uploadingShots > 0 {
                        ProgressView().tint(primary ? .white : .primary)
                    } else {
                        Image(systemName: "camera.viewfinder")
                            .font(.system(size: primary ? 17 : 16, weight: .semibold))
                            .foregroundStyle(primary ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
                    }
                }
                    .frame(width: 40, height: 40)
                    .background { if primary { primaryBackdrop } }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr("Screenshot kopieren"))
        case .timer:
            Menu {
                TimerMenuItems(timer: exam) { timerMinutes = ""; askTimerMinutes = true }
            } label: {
                barIcon(action.icon, primary: primary)
            }
            .menuOrder(.fixed)
            .accessibilityLabel(action.title)
        case .repeatTemplate:
            if let last = TemplateStore.lastPageSpec {
                bar(action.icon, label: tr("Noch eine Seite „\(last.name)“"), primary: primary) { run(action) }
            }
        case .stickers:
            bar(action.icon, label: menuTitle(action), primary: primary) { run(action) }
                .popover(isPresented: stickerPopoverShown(.button), arrowEdge: stickerArrowEdge) { stickerPopoverContent }
                .onAppear { stickerButtons += 1 }
                .onDisappear { stickerButtons = max(0, stickerButtons - 1) }
        case .viewMode, .fingerDraws, .toolBarToggle, .applePicker, .ruler, .stickerEdit:
            bar(action.icon, label: menuTitle(action), primary: primary, on: isOn(action)) { run(action) }
                .accessibilityAddTraits(isOn(action) ? .isSelected : [])
        case .export:
            Button { run(action) } label: {
                Group {
                    if exportingDocument { ProgressView().tint(primary ? .white : .primary).frame(width: 40, height: 40) } else { barIcon(action.icon, primary: primary) }
                }
            }
            .buttonStyle(.plain)
            .disabled(exportingDocument)
            .accessibilityLabel(action.title)
        default:
            bar(action.icon, label: menuTitle(action), primary: primary) { run(action) }
        }
    }

    private func stickerPopoverShown(_ anchor: StickerPopoverAnchor) -> Binding<Bool> {
        Binding(get: { stickerPopover == anchor }, set: { if !$0, stickerPopover == anchor { stickerPopover = nil } })
    }

    /// The popover's arrow points at the bar, wherever the bar is.
    private var stickerArrowEdge: Edge { StickerPopoverAnchor.arrowEdge(barAtBottom: placement == .mergedBottom) }

    private var stickerPopoverContent: some View {
        StickerPopoverView(place: { controller.placeSticker(at: $0) },
                           manage: { showStickers = true },
                           picture: { pictureSource = $0 })
            .environmentObject(model)
            .presentationCompactAdaptation(horizontal: .sheet, vertical: .popover)
    }

    /// The accent colour behind the main button.
    private var primaryBackdrop: some View {
        ChromeMetrics.shape(inset: 3).fill(AnyShapeStyle.accent(0.85)).padding(3).allowsHitTesting(false)
    }

    private func barIcon(_ icon: String, primary: Bool, dimmed: Bool = false, on: Bool = false) -> some View {
        ReaderIcon.image(icon, pointSize: primary ? 17 : 16, weight: .semibold)
            .font(.system(size: primary ? 17 : 16, weight: .semibold))
            .foregroundStyle(primary ? AnyShapeStyle(Color.white.opacity(dimmed ? 0.5 : 1)) : AnyShapeStyle(Color.primary.opacity(dimmed ? 0.35 : 1)))
            .frame(width: 40, height: 40)
            .background {
                if primary {
                    primaryBackdrop
                } else if on {
                    ChromeMetrics.shape(inset: 3).fill(Color.primary.opacity(0.18)).padding(3).allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
    }

    /// One icon inside the capsule.
    private func bar(_ icon: String, label: String, dimmed: Bool = false, primary: Bool = false, on: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            barIcon(icon, primary: primary, dimmed: dimmed, on: on)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var backButton: some View {
        Button(action: close) {
            Image(systemName: "chevron.left")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("Zurück"))
    }

    /// The open documents beside the back button: tap to switch, the cross closes the one shown.
    /// A document joins them when it is opened from the library.
    private var tabStrip: some View {
        HStack(spacing: 2) {
            backButton
            tabs
        }
        .padding(3)
        .background { GlassBackdrop(shape: ChromeMetrics.shape()) }
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(library.tabs, id: \.self) { id in
                if id == (highlighted ?? docID) {
                    HStack(spacing: 2) {
                        Text(library.doc(id)?.name ?? "")
                            .font(.footnote.weight(.semibold)).foregroundStyle(.primary)
                            .lineLimit(1).truncationMode(.tail)
                            .frame(maxWidth: 170)
                        Button(action: closeTab) {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .bold)).foregroundStyle(Color.primary.opacity(0.8))
                                .frame(width: 30, height: 34)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tr("Tab schließen"))
                    }
                    .padding(.leading, 12)
                    .background {
                        ChromeMetrics.shape(inset: 3).fill(Color.primary.opacity(0.18)).allowsHitTesting(false)
                            .matchedGeometryEffect(id: "active", in: tabGlide)
                    }
                } else {
                    Button { switchTo(id) } label: {
                        Text(library.doc(id)?.name ?? "")
                            .font(.footnote.weight(.medium)).foregroundStyle(Color.primary.opacity(0.75))
                            .lineLimit(1).truncationMode(.tail)
                            .frame(maxWidth: 130)
                            .padding(.horizontal, 12)
                            .frame(height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private static let tabChange = 0.18

    private func switchTo(_ id: UUID) {
        guard id != docID, leavingTo == 0 else { return }
        controller.flush()
        library.openTab(id)
        let tabs = library.tabs
        let right = (tabs.firstIndex(of: id) ?? 0) > (tabs.firstIndex(of: docID) ?? 0)
        leave(for: id, direction: right ? 1 : -1)
    }

    private func closeTab() {
        guard leavingTo == 0 else { return }
        controller.flush()
        let index = library.tabs.firstIndex(of: docID) ?? 0
        if let next = library.closeTab(docID) {
            // The neighbour that takes its place: the one to the right, else the one to the left.
            leave(for: next, direction: (library.tabs.firstIndex(of: next) ?? 0) >= index ? 1 : -1)
        } else {
            dismiss()
        }
    }

    /// The sheet wipes out towards the side opposite the new tab while the mark in the tab bar glides
    /// over to it; then the documents swap and the new sheet comes in from that tab's side.
    private func leave(for id: UUID, direction: CGFloat) {
        withAnimation(.easeInOut(duration: Self.tabChange)) {
            leavingTo = -direction
            highlighted = id
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.tabChange) { select(id, direction) }
    }

    private func reviewMenu(primary: Bool) -> some View {
        Menu {
            reviewMenuContent
        } label: {
            Group {
                if reviewing {
                    ProgressView().tint(primary ? .white : .primary)
                } else {
                    Image(systemName: "sparkles").font(.system(size: primary ? 17 : 16, weight: .semibold))
                }
            }
            // Color.primary as the other icons of the bar: the hierarchical `.primary` inside a menu's label takes the
            // accent colour.
            .foregroundStyle(primary ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.primary))
            .frame(width: 40, height: 40)
            .background { if primary { primaryBackdrop } }
            .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .disabled(reviewing)
        .accessibilityLabel(openCorrection ? tr("Review von Claude, Korrektur offen") : tr("Review von Claude"))
    }

    /// The review's entries: by the API and through a chat as "KI-Wege" allows (an answer waited for can always be put
    /// in), the correction to go on with, the prompt, the feedback.
    @ViewBuilder
    private var reviewMenuContent: some View {
        let routes = aiRoutes
        if routes.offersAPI {
            Section(tr("Von Claude prüfen lassen")) {
                Button { review(.visible) } label: { Label(tr("Sichtbaren Ausschnitt"), systemImage: "viewfinder") }
                Button { review(.document) } label: { Label(tr("Ganzes Dokument"), systemImage: "doc.on.doc") }
            }
        }
        if routes.offersChat || chatWaiting != nil {
            Section(routes.offersAPI ? tr("Ohne API-Key: über den Claude-Chat") : tr("Über den Claude-Chat")) {
                if routes.offersChat {
                    Button { copyChatImage(.visible) } label: { Label(tr("Korrektur per Copy-and-paste: Ausschnitt"), systemImage: "photo.on.rectangle") }
                    Button { copyChatImage(.document) } label: { Label(tr("Korrektur per Copy-and-paste: Dokument"), systemImage: "photo.stack") }
                }
                Button(action: pasteChatAnswer) { Label(tr("Antwort einsetzen"), systemImage: "doc.on.clipboard") }
                    .disabled(chatWaiting == nil)
            }
        }
        if openCorrection {
            Section {
                Button(action: openCorrectionMode) { Label(tr("Korrektur fortsetzen"), systemImage: "play.circle") }
            }
        }
        Section {
            Button { showPrompt = true } label: {
                Label((doc?.reviewInstructions.isEmpty ?? true) ? tr("Prompt für dieses Dokument") : tr("Prompt für dieses Dokument (aktiv)"),
                      systemImage: "slider.horizontal.3")
            }
        }
        Section {
            Toggle(isOn: $controller.reviewVisible) { Label(tr("Korrekturen im Dokument anzeigen"), systemImage: "eye") }
                .disabled(!controller.hasReviewMarks)
            Button { showFeedback = true } label: { Label(tr("Feedback ansehen"), systemImage: "text.bubble") }
            Button(action: copyEverything) { Label(tr("PDF mit Korrekturen und Feedback kopieren"), systemImage: "doc.on.doc") }
            if controller.hasReviewMarks || ReviewHistory.exists(in: library.files(for: docID).dir) {
                // Everything of the reviews goes: the marks on the sheets, the saved feedback texts with their
                // corrections to walk through, and an answer still waited for.
                Button(role: .destructive) {
                    controller.clearReviewMarks()
                    ReviewHistory.clear(in: library.files(for: docID).dir)
                    CorrectionChatRequest.clear()
                    ClipboardAnswer.clear(CorrectionClipboard.kind)
                    // Starting over: the next copied request is complete again ("Chat-Anfragen: Kurz").
                    ChatFormatMemory.forget(doc: docID.uuidString)
                    correction = nil
                    openCorrection = false
                    model.markChanged(docID)
                } label: { Label(tr("Korrekturen und Feedback löschen"), systemImage: "eraser") }
            }
        }
    }

    private var syncIcon: String {
        guard let doc, model.signedIn else { return "icloud.slash" }
        if doc.lastError != nil { return "exclamationmark.icloud" }
        return doc.needsSync ? "arrow.triangle.2.circlepath.icloud" : "checkmark.icloud"
    }

    /// "Mehr": first what had no room in the bar, then the menu's entries in their order, a section per group.
    private func moreMenu(overflow: [ReaderAction], items: [ReaderAction]) -> some View {
        let spill = available(overflow.filter { $0 != .more })
        let sections = Self.sections(available(items))
        return Menu {
            if !spill.isEmpty {
                Section {
                    ForEach(spill, id: \.self) { menuItem($0) }
                }
            }
            ForEach(sections.indices, id: \.self) { index in
                Section {
                    ForEach(sections[index], id: \.self) { menuItem($0) }
                }
            }
        } label: {
            barIcon("ellipsis", primary: false)
        }
        .menuOrder(.fixed)
        .accessibilityLabel(tr("Mehr"))
        // "Sticker …" from this menu (or with its button not in the bar): the popover hangs here.
        .popover(isPresented: stickerPopoverShown(.more), arrowEdge: stickerArrowEdge) { stickerPopoverContent }
    }

    /// The entries in their order, a new section wherever the group changes (as the menu always had them).
    private static func sections(_ items: [ReaderAction]) -> [[ReaderAction]] {
        var sections: [[ReaderAction]] = []
        for item in items where item != .more && item != .close {
            if let last = sections.last?.last, last.group == item.group {
                sections[sections.count - 1].append(item)
            } else {
                sections.append([item])
            }
        }
        return sections
    }

    /// One action as an entry of "Mehr".
    @ViewBuilder
    private func menuItem(_ action: ReaderAction) -> some View {
        switch action {
        case .close, .more:
            EmptyView()
        case .review:
            Menu {
                reviewMenuContent
            } label: {
                Label(action.title, systemImage: action.icon)
            }
            .disabled(reviewing)
        case .timer:
            TimerMenuItems(timer: exam) { timerMinutes = ""; askTimerMinutes = true }
        case .viewMode:
            // "Ansicht: Scrollen | Buch", remembered for this document.
            Picker(selection: Binding(get: { controller.bookMode ? ReaderViewMode.book : .scroll }, set: { setViewMode($0) })) {
                ForEach(ReaderViewMode.allCases, id: \.rawValue) { mode in
                    Label(mode.title, systemImage: mode == .book ? "book" : "scroll").tag(mode)
                }
            } label: {
                Label(tr("Ansicht"), systemImage: "book")
            }
            .pickerStyle(.menu)
        case .fingerDraws:
            Toggle(isOn: $controller.fingerDraws) { Label(tr("Mit dem Finger zeichnen"), systemImage: "hand.draw") }
        case .toolBarToggle:
            Toggle(isOn: $showToolBar) { Label(tr("Stiftleiste zeigen"), systemImage: "pencil.tip.crop.circle") }
        case .applePicker:
            Toggle(isOn: $controller.toolPickerVisible) { Label(tr("Stiftleiste von Apple"), systemImage: "applepencil") }
        case .ruler:
            Toggle(isOn: $controller.rulerActive) { Label(tr("Lineal"), systemImage: "ruler") }
        case .undo:
            Button { run(action) } label: { Label(action.title, systemImage: action.icon) }.disabled(!controller.canUndo)
        case .redo:
            Button { run(action) } label: { Label(action.title, systemImage: action.icon) }.disabled(!controller.canRedo)
        case .repeatTemplate:
            if TemplateStore.lastPageSpec != nil {
                Button { run(action) } label: { Label(menuTitle(action), systemImage: action.icon) }
            }
        case .export:
            Button { run(action) } label: { Label(menuTitle(action), systemImage: action.icon) }.disabled(exportingDocument)
        default:
            Button { run(action) } label: { ReaderIcon.label(menuTitle(action), action == .sync ? syncIcon : action.icon) }
        }
    }

    /// What an entry says where it depends on the moment.
    private func menuTitle(_ action: ReaderAction) -> String {
        switch action {
        case .repeatTemplate: return TemplateStore.lastPageSpec.map { tr("Noch eine Seite „\($0.name)“") } ?? action.title
        case .stickerEdit: return controller.stickerEditing ? tr("Sticker bearbeiten beenden") : tr("Sticker bearbeiten")
        case .viewMode: return controller.bookMode ? tr("Ansicht: Buch") : tr("Ansicht: Scrollen")
        case .pages: return controller.pageCount > 0 ? tr("Seiten (\(controller.currentPage + 1) von \(controller.pageCount))") : tr("Seiten")
        case .screenshot: return tr("Screenshot kopieren")
        default: return action.title
        }
    }

    /// A switch that is on (shown highlighted in the bar).
    private func isOn(_ action: ReaderAction) -> Bool {
        switch action {
        case .viewMode: return controller.bookMode
        case .fingerDraws: return controller.fingerDraws
        case .toolBarToggle: return showToolBar
        case .applePicker: return controller.toolPickerVisible
        case .ruler: return controller.rulerActive
        case .stickerEdit: return controller.stickerEditing
        default: return false
        }
    }

    /// What a button of the bar or an entry of "Mehr" does (the menus and switches aside).
    private func run(_ action: ReaderAction) {
        switch action {
        case .undo: if controller.canUndo { controller.undo() }
        case .redo: if controller.canRedo { controller.redo() }
        case .sync: sync()
        case .screenshot: screenshot()
        case .splitSpace: controller.splitMode = true
        case .blankPage:
            controller.addBlankPage(after: nil)
            show(tr("Leere Seite eingefügt"))
        case .templatePage: showTemplates = true
        case .scanPages: scanInsert = .camera
        case .photoPages: scanInsert = .photos
        case .repeatTemplate:
            if let last = TemplateStore.lastPageSpec {
                controller.addTemplatePage(after: nil, spec: last, matchFormat: UserDefaults.standard.bool(forKey: TemplateStore.matchFormatKey))
                show(tr("„\(last.name)“ eingefügt"))
            }
        case .breakPage: controller.breakMode = true
        case .stickers: stickerPopover = stickerButtons > 0 ? .button : .more
        case .placePicture: pictureSource = .photos
        case .stickerEdit: controller.stickerEditing.toggle()
        case .pages:
            overviewContents = false
            showOverview = true
        case .outline:
            overviewContents = true
            showOverview = true
        case .viewMode: setViewMode(controller.bookMode ? .scroll : .book)
        case .fingerDraws: controller.fingerDraws.toggle()
        case .toolBarToggle: showToolBar.toggle()
        case .applePicker: controller.toolPickerVisible.toggle()
        case .ruler: controller.rulerActive.toggle()
        case .export: exportDocument()
        case .settings: showSettings = true
        case .customize: showCustomize = true
        case .close, .more, .review, .timer: break
        }
    }

    /// "Ansicht": scrolling or the book, remembered for this document on this iPad (a document without a choice opens in
    /// the view set in the settings).
    private func setViewMode(_ mode: ReaderViewMode) {
        let defaults = UserDefaults.standard
        defaults.set(ReaderViewMode.remembering(mode, for: docID.uuidString, in: defaults.object(forKey: ReaderViewMode.documentsKey),
                                                standard: defaults.object(forKey: ReaderViewMode.key)),
                     forKey: ReaderViewMode.documentsKey)
        guard controller.bookMode != (mode == .book) else { return }
        controller.bookMode = mode == .book
        show(mode == .book ? tr("Buch-Ansicht: Wischen oder Tippen am Rand blättert") : tr("Scroll-Ansicht"))
    }

    /// "Exportieren …": the export sheet (ExportSheetView.swift) for this document.
    private func exportDocument() {
        guard !controller.sheets.isEmpty else { return }
        controller.flush()
        showExport = true
    }

    private var exportSource: ExportSource {
        let files = library.files(for: docID)
        return ExportSource(id: docID, name: doc?.name ?? "", original: files.original, directory: files.dir,
                            sheetCount: controller.sheets.count, currentSheet: controller.currentPage,
                            sheetIDs: controller.sheets.map(\.id))
    }

    private func round(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 40, height: 40)
                .background { GlassBackdrop(shape: ChromeMetrics.shape()) }
                .contentShape(ChromeMetrics.shape())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: Actions

    private func setUp() {
        StickerNotices.shared.openReaders += 1
        library.update(docID) { $0.lastOpened = Date() }
        let id = docID
        controller.onChange = { [weak model] in model?.markChanged(id) }
        // Settings that hold for every document, as they were left (or came back from Drive).
        controller.fingerDraws = UserDefaults.standard.bool(forKey: ConfigStore.Key.fingerDraws)
        controller.appearanceLight = colorScheme != .dark
        controller.toolPickerVisible = UserDefaults.standard.bool(forKey: "systemToolPicker")
        // The view this document was left in, else the standard ("Ansicht").
        controller.bookMode = ReaderViewMode.resolve(document: docID.uuidString,
                                                     choices: UserDefaults.standard.object(forKey: ReaderViewMode.documentsKey),
                                                     standard: UserDefaults.standard.object(forKey: ReaderViewMode.key)) == .book
        controller.onMultiFingerDoubleTap = { fingers in
            let key = fingers >= 3 ? ConfigStore.Key.threeFingerTap : ConfigStore.Key.twoFingerTap
            perform(UserDefaults.standard.string(forKey: key) ?? "none")
        }
        controller.onToolChange = { state in
            UserDefaults.standard.set(state, forKey: ConfigStore.Key.toolState)
            var taken = tools
            taken.adopt(state, fromSystemBar: controller.toolPickerVisible)
            if taken != tools { tools = taken }
        }
        model.flushOpenDocument = { [weak controller] in controller?.flush() }
        model.flushOwner = id
        // The notes as they were when the document was opened stay fetchable.
        model.keepBackup(of: id)
        ready = true
        if enterFrom != 0 {
            // One turn later, so that the sheet exists at its starting place before it moves.
            DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.24)) { arrived = true } }
        } else {
            arrived = true
        }
        exam.check()
        openCorrection = CorrectionSession.hasUnfinished(in: library.files(for: docID).dir)
        // A copied correction's answer: taken here when this document's request waits for it (also one that came
        // while the document was closed).
        CorrectionClipboard.register()
        CorrectionClipboard.reader = (doc: id.uuidString, take: { takeChatAnswer($0) }, offer: { unmatchedAnswer = $0 })
        let request = CorrectionChatRequest.load()
        chatWaiting = request?.doc == id.uuidString ? request : nil
        // Only an answer kept for exactly this request (document and code).
        let kept = chatWaiting?.keptAnswer()
        // Once the document is laid out (the pictures are made again from it); tried once, so a failure is said once
        // and not on every opening ("Antwort einsetzen" stays for the request).
        Task {
            guard await waitForLayout() else { return }
            if let kept {
                CorrectionChatRequest.dropKeptAnswer()
                await readChatAnswer(kept)
            }
            await retryUnreadAnswer()
        }
    }

    /// Waits until the reader has laid the document out (at most about 20 s); false if it did not.
    private func waitForLayout() async -> Bool {
        for _ in 0..<200 {
            if controller.pageCount > 0, controller.sheets.count == controller.pageCount {
                // One moment more for the regions and the first positioning.
                try? await Task.sleep(nanoseconds: 300_000_000)
                return true
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    /// The app's version and build, to read a kept unreadable answer again once per version.
    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    /// An answer whose block could not be read, kept with its round: after an update it is read once more; if the new
    /// version reads the block, it takes the round's place (its pictures made again from the stored anchors).
    private func retryUnreadAnswer() async {
        let directory = library.files(for: docID).dir
        let version = Self.appVersion
        var history = ReviewHistory.load(from: directory)
        guard let index = ReviewHistory.retryIndex(history, version: version), var unread = history[index].unread else { return }
        // Tried once by this version, whatever comes of it.
        unread.version = version
        history[index].unread = unread
        ReviewHistory.save(history, to: directory)
        guard let result = try? ClaudeClient.result(ofText: unread.text, model: history[index].model), result.correction != nil else { return }
        let images = await picturesAgain(for: unread.request)
        guard !images.isEmpty, images.count == unread.request.pictureCount else { return }
        let replacing = history[index].id
        let read: Bool
        if let sent = unread.request.recheck {
            read = finishRecheck(result, images: images, sent: sent, request: unread.request, replacing: replacing)
        } else {
            read = finish(result, images: images, scope: unread.request.document ? .document : .visible,
                          request: unread.request, replacing: replacing)
        }
        if read { show(tr("Eine gespeicherte Antwort ließ sich jetzt lesen"), seconds: 3) }
    }

    private func tearDown() {
        if CorrectionClipboard.reader?.doc == docID.uuidString { CorrectionClipboard.reader = nil }
        controller.setCorrectionFocus(nil)
        StickerNotices.shared.openReaders = max(0, StickerNotices.shared.openReaders - 1)
        controller.stickerEditing = false
        pageWrite?.cancel()
        if controller.pageCount > 0 {
            let page = controller.currentPage
            library.update(docID) { $0.lastPage = page }
        }
        controller.flush()
        if model.flushOwner == docID {
            model.flushOpenDocument = nil
            model.flushOwner = nil
        }
        library.saveNow()
        model.refreshThumbnail(for: docID)
        Task { await model.syncAll() }
    }

    private func close() {
        controller.flush()
        dismiss()
    }

    /// The camera button. To the clipboard goes what is visible, as always; to Drive the same, the
    /// written part of the current page or the whole page, depending on the setting.
    private func screenshot() {
        // Without a Google account there is nowhere to upload to; "both" then means the clipboard.
        let hasAccount = model.signedIn || model.email != nil
        let toClipboard = screenshotTarget != "drive"
        let toDrive = screenshotTarget != "clipboard" && (hasAccount || screenshotTarget == "drive")
        let crop = UserDefaults.standard.string(forKey: ConfigStore.Key.screenshotCrop) ?? "screen"
        let ofScreen = crop != "page" && crop != "handwriting"
        // Taken now, before anything is scrolled further.
        let visible = toClipboard || (toDrive && ofScreen) ? controller.snapshotVisibleArea() : nil
        let shown = controller.visibleSheetRows()
        if toClipboard {
            guard let visible else {
                show(tr("Screenshot nicht möglich"))
                return
            }
            UIPasteboard.general.image = visible
            ClipboardWatcher.markSeen()
            show(tr("Screenshot kopiert"))
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        flash = true
        withAnimation(.easeOut(duration: 0.35)) { flash = false }
        guard toDrive else { return }

        // The visible area belongs to the sheet that takes most of the screen.
        let index = ofScreen ? shown?.index ?? controller.currentPage : controller.currentPage
        let pages = controller.pageCount
        let page = index + 1
        let aspect = index < controller.sheets.count ? Double(controller.sheets[index].aspect) : 0
        let wholePage = crop == "page"
        let transcribe = AppModel.transcriptionOn
        uploadingShots += 1
        Task {
            defer { uploadingShots -= 1 }
            controller.flush()
            if ofScreen {
                if !toClipboard { show(tr("Bildschirm wird hochgeladen …"), seconds: 60) }
                guard let visible, let main = visible.pngData() else {
                    show(tr("Screenshot nicht möglich"))
                    return
                }
                var pictures = ScreenshotUploader.Pictures(main: main)
                if transcribe, let picture = Self.png(of: visible, longEdge: CGFloat(Transcription.pictureEdge)) {
                    pictures.forTranscript.append(picture)
                }
                await upload(pictures, rows: shown?.rows ?? 0...1, page: page, pages: pages)
                return
            }
            // Only the part that is written on, unless the whole page is wanted or nothing is written.
            let written = wholePage ? nil : await controller.handwritingRows(at: index)
            let rows = written ?? 0...1
            if !toClipboard { show(tr("Seite \(page) wird hochgeladen …"), seconds: 60) }
            guard let main = await controller.sheetPNG(at: index, rows: rows, longEdge: 2000) else {
                show(tr("Seite \(page) konnte nicht gerendert werden"))
                return
            }
            var pictures = ScreenshotUploader.Pictures(main: main)
            let halves = ScreenshotLogic.isTall(rows, aspect: aspect) ? ScreenshotLogic.halves(of: rows) : nil
            if let halves, let upper = await controller.sheetPNG(at: index, rows: halves.upper, longEdge: 2000),
               let lower = await controller.sheetPNG(at: index, rows: halves.lower, longEdge: 2000) {
                pictures.halves = (upper, lower)
            }
            if transcribe {
                // Smaller pictures for Claude; of a high part its two halves, top to bottom.
                for part in pictures.halves != nil ? [halves!.upper, halves!.lower] : [rows] {
                    if let picture = await controller.sheetPNG(at: index, rows: part, longEdge: Transcription.pictureEdge) {
                        pictures.forTranscript.append(picture)
                    }
                }
            }
            await upload(pictures, rows: rows, page: page, pages: pages)
        }
    }

    /// Sends the pictures to Drive and says what became of them.
    private func upload(_ pictures: ScreenshotUploader.Pictures, rows: ClosedRange<Double>, page: Int, pages: Int) async {
        switch await model.uploadScreenshot(pictures, rows: rows, docID: docID, page: page, pages: pages) {
        case let .uploaded(transcript):
            switch transcript {
            case let .done(result):
                show(tr("Seite \(page) hochgeladen und transkribiert (\(result.uncertain == 1 ? tr("1 unsichere Stelle") : tr("\(result.uncertain) unsichere Stellen")))"))
            case .off:
                show(tr("Seite \(page) hochgeladen"))
            case .failed(.noKey):
                show(tr("Seite \(page) hochgeladen, nicht transkribiert"))
                missingKey = true
            case let .failed(failure):
                show(tr("Seite \(page) hochgeladen, nicht transkribiert: \(failure.message)"))
            }
        case let .waiting(reason):
            show(tr("\(reason) – Seite \(page) wird später hochgeladen"))
        case let .failed(message):
            show(tr("Upload fehlgeschlagen: \(message)"))
        }
    }

    /// The picture as a PNG, its longer side at most `longEdge` pixels.
    private static func png(of image: UIImage, longEdge: CGFloat) -> Data? {
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let longest = max(pixels.width, pixels.height)
        guard longest > 0 else { return nil }
        guard longest > longEdge else { return image.pngData() }
        let factor = longEdge / longest
        let size = CGSize(width: (pixels.width * factor).rounded(), height: (pixels.height * factor).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.pngData()
    }

    /// Uploads now; with the setting on, the link to the copy in Drive lands in the clipboard.
    private func sync() {
        guard model.signedIn else { show(tr("Nicht bei Google angemeldet")); return }
        guard !model.syncing else { return }
        Task {
            await model.syncAll()
            if let error = library.doc(docID)?.lastError ?? model.syncError {
                show(tr("Upload fehlgeschlagen: \(error)"))
            } else if let link = model.driveLink(for: docID) {
                if copyLinkOnSync {
                    UIPasteboard.general.url = link
                    ClipboardWatcher.markSeen()
                    show(tr("Hochgeladen, Link kopiert"))
                } else {
                    show(tr("Hochgeladen"))
                }
            } else {
                show(tr("Noch keine Notizen zum Hochladen"))
            }
        }
    }

    /// Sends the pages to Claude and puts its corrections on the sheet.
    private func review(_ scope: ReviewScope) {
        guard !reviewing else { return }
        guard let key = ClaudeKey.load() else {
            reviewError = ClaudeClient.ReviewError.noKey.localizedDescription
            return
        }
        let directory = library.files(for: docID).dir
        let extra = doc?.reviewInstructions ?? ""
        // A copied request of this document waiting meanwhile would be answered into the new round: it ends here.
        dropChatRequest()
        reviewing = true
        Task {
            defer { reviewing = false }
            controller.flush()
            let images = await controller.reviewImages(scope: scope)
            guard !images.isEmpty else {
                reviewError = tr("Es gibt nichts zu prüfen.")
                return
            }
            do {
                let context = CorrectionPrompt.context(activeSet(directory), pictured: controller.correctionRegionIDs(within: images))
                let result = try await ClaudeClient.review(images: images.map(\.jpeg), context: context,
                                                           wholeDocument: scope == .document, extra: extra,
                                                           answer: CorrectionAnswerMode.current, apiKey: key)
                if !finish(result, images: images, scope: scope, request: pictures(images, recheck: nil, document: scope == .document)) {
                    reviewError = Self.unreadableMessage(chat: false)
                }
            } catch {
                reviewError = error.localizedDescription
            }
        }
    }

    /// What the pictures were, as a request without a code (an answer through the API): kept with an answer whose block
    /// could not be read, so that a later version can place it.
    private func pictures(_ images: [ReviewImage], recheck: [String]?, document: Bool, code: String = "") -> CorrectionChatRequest {
        let anchors = images.compactMap { CorrectionPictureAnchor(capture: $0.capture) }
        return CorrectionChatRequest(doc: docID.uuidString, code: code, recheck: recheck, areas: images.map(\.capture.shown),
                                     document: document, name: doc?.name,
                                     round: ReviewHistory.activeID(ReviewHistory.load(from: library.files(for: docID).dir)),
                                     anchors: anchors.count == images.count ? anchors : nil)
    }

    /// The copied request of this document and its expected answer are forgotten (an API review or re-check started).
    private func dropChatRequest() {
        guard let request = CorrectionChatRequest.load(), request.doc == docID.uuidString else { return }
        CorrectionChatRequest.clear()
        ClipboardAnswer.clear(CorrectionClipboard.kind)
        chatWaiting = nil
        chatImages = nil
        unmatchedAnswer = nil
    }

    /// Puts the answer on the sheets and into the history; with a block for the correction mode the mode opens (the
    /// text stays in "Feedback ansehen"), else the feedback is shown. An answer whose block could not be read keeps
    /// the whole text and `request` (its pictures) with its round, to be read again by a later version. `replacing`:
    /// a round that kept this answer unread before. False when the answer had a block that could not be read.
    @discardableResult
    private func finish(_ result: ReviewResult, images: [ReviewImage], scope: ReviewScope, request: CorrectionChatRequest,
                        replacing: UUID? = nil) -> Bool {
        let directory = library.files(for: docID).dir
        let mode = CorrectionAnswerMode.current
        var built: (set: CorrectionSet, regions: [CorrectionRegion])?
        if let draft = result.correction {
            built = CorrectionBuilder.build(draft, locate: controller.correctionLocator(for: images))
            if built?.set.examples.isEmpty == true { built = nil }
        }
        // An unreadable block leaves the sheets as they are (no marks would replace the ones there).
        if !result.unreadableBlock {
            controller.applyReview(result.marks, to: images, show: built == nil && mode == .text,
                                   regions: built?.regions ?? [], replaceRegions: built != nil)
        }
        var history = ReviewHistory.load(from: directory)
        if let replacing { history.removeAll { $0.id == replacing } }
        ReviewHistory.dropUnread(&history, code: request.code)
        var round = ReviewRound(scope: scope == .document ? "document" : "visible", feedback: result.feedback,
                                errors: result.marks.filter { $0.kind == "error" }.count, model: result.model,
                                correction: built?.set)
        if result.unreadableBlock, let raw = result.raw {
            round.unread = UnreadAnswer(text: raw, request: request, version: Self.appVersion)
        }
        history.append(round)
        ReviewHistory.save(history, to: directory)
        model.markChanged(docID)
        if result.unreadableBlock {
            // The caller says so (an alert; the text is under "Feedback ansehen").
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            return false
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        if built != nil {
            openCorrectionMode()
        } else {
            showFeedback = true
        }
        return true
    }

    /// What the user is told when an answer's correction block could not be read.
    private static func unreadableMessage(chat: Bool) -> String {
        chat
            ? tr("Der Korrekturblock in der Antwort ließ sich nicht lesen; der Text steht unter „Feedback ansehen“. Bitte den Chat, den Block noch einmal vollständig zu schicken, und setz die neue Antwort mit „Antwort einsetzen“ ein – die Anfrage bleibt dafür offen.")
            : tr("Der Korrekturblock in Claudes Antwort ließ sich nicht lesen; der Text steht unter „Feedback ansehen“. Die ganze Antwort ist gespeichert und wird nach einem Update der App noch einmal gelesen.")
    }

    // MARK: Correction mode

    private func openCorrectionMode() {
        controller.splitMode = false
        controller.breakMode = false
        controller.stickerEditing = false
        if let correction {
            correction.reload(available: controller.correctionStage.regionIDs)
            return
        }
        guard let session = CorrectionSession(directory: library.files(for: docID).dir) else {
            show(tr("Keine Korrektur für den Korrekturmodus"))
            openCorrection = false
            return
        }
        withAnimation(.easeOut(duration: 0.25)) { correction = session }
    }

    /// Leaves the mode where it is; it starts there again next time.
    private func closeCorrection() {
        controller.splitMode = false
        correction?.save()
        controller.setCorrectionFocus(nil)
        openCorrection = correction.map { CorrectionSession.isUnfinished($0.set) } ?? false
        correctionPenBar = false
        withAnimation(.easeOut(duration: 0.25)) { correction = nil }
    }

    /// The most pictures one copied request carries.
    private static let chatPictureLimit = 20

    /// "Korrektur prüfen lassen": pictures of just the corrected examples, with what was found before, to Claude
    /// (`api`) or by copy and paste. One picture per example; the task names exactly the examples that got one, so
    /// picture k always shows the example sent k-th.
    private func recheck(api: Bool) {
        guard let session = correction, !session.checking else { return }
        let wanted = session.examplesToCheck
        guard !wanted.isEmpty else { return }
        controller.flush()
        let mode = CorrectionAnswerMode.current == .text ? CorrectionAnswerMode.both : CorrectionAnswerMode.current
        let key = api ? ClaudeKey.load() : nil
        if api {
            guard key != nil else {
                reviewError = ClaudeClient.ReviewError.noKey.localizedDescription
                return
            }
            // A copied request of this document waiting meanwhile would be merged into the round this one makes.
            dropChatRequest()
        }
        session.checking = true
        Task {
            defer { session.checking = false }
            let pictured = await recheckPictures(api ? wanted : Array(wanted.prefix(Self.chatPictureLimit)))
            guard !pictured.images.isEmpty else {
                reviewError = tr("Die Beispiele lassen sich nicht mehr finden.")
                return
            }
            let left = wanted.count - pictured.examples.count
            let note = left == 0 ? nil : left == 1 ? tr("1 Beispiel bleibt außen vor") : tr("\(left) Beispiele bleiben außen vor")
            let task = CorrectionPrompt.recheckTask(pictured.examples)
            let sent = pictured.examples.map(\.id)
            guard let key else {
                // The chat may already have the earlier answers ("Frühere KI-Antworten in Chat-Anfragen mitschicken").
                copyChat(images: pictured.images, mode: mode, examples: pictured.examples, recheck: sent, note: note)
                return
            }
            if let note { show(note, seconds: 3) }
            // Made now: the round the re-check is asked for.
            let request = pictures(pictured.images, recheck: sent, document: false)
            do {
                // The task names the earlier findings of the examples sent; nothing else goes along.
                let result = try await ClaudeClient.review(images: pictured.images.map(\.jpeg),
                                                           wholeDocument: false, extra: doc?.reviewInstructions ?? "",
                                                           answer: mode, task: task, apiKey: key)
                if !finishRecheck(result, images: pictured.images, sent: sent, request: request) {
                    reviewError = result.unreadableBlock ? Self.unreadableMessage(chat: false)
                        : result.correction == nil ? tr("Claudes Antwort hatte keinen Korrekturblock. Der Text steht unter „Feedback ansehen“.")
                        : Self.staleRoundMessage
                }
            } catch {
                reviewError = error.localizedDescription
            }
        }
    }

    /// One picture per example, in order (numbered again); an example whose region cannot be pictured is left out
    /// together with its picture, so pictures and examples never get out of step.
    private func recheckPictures(_ examples: [CorrectionExample]) async -> (examples: [CorrectionExample], images: [ReviewImage]) {
        var kept: [CorrectionExample] = [], images: [ReviewImage] = []
        for example in examples {
            guard let image = await controller.reviewImages(regions: [example.region]).first else { continue }
            kept.append(example)
            images.append(ReviewImage(index: images.count, sheetIndex: image.sheetIndex, jpeg: image.jpeg,
                                      pixelSize: image.pixelSize, capture: image.capture))
        }
        return (kept, images)
    }

    private static var staleRoundMessage: String { tr("Die Antwort gehört zur Nachkontrolle einer früheren Korrekturrunde; inzwischen gibt es eine neuere. Sie wird nicht eingesetzt, damit nichts doppelt oder beim falschen Beispiel landet. Der Text steht unter „Feedback ansehen“.") }

    /// The re-check's answer updates the round it was asked for (`request.round`): a new round in the history carries
    /// the merged set. False when nothing was merged: no block (the text is kept as a round; an unreadable block with
    /// the whole answer, to be read again by a later version), or the active round is another one by now. The caller
    /// says why.
    @discardableResult
    private func finishRecheck(_ result: ReviewResult, images: [ReviewImage], sent: [String], request: CorrectionChatRequest,
                               replacing: UUID? = nil) -> Bool {
        let directory = library.files(for: docID).dir
        var history = ReviewHistory.load(from: directory)
        if let replacing { history.removeAll { $0.id == replacing } }
        ReviewHistory.dropUnread(&history, code: request.code)
        guard let active = ReviewHistory.activeIndex(history), let set = history[active].correction,
              request.fits(activeRound: history[active].id), let draft = result.correction else {
            var round = ReviewRound(scope: "recheck", feedback: result.feedback, errors: 0, model: result.model)
            if result.unreadableBlock, let raw = result.raw {
                round.unread = UnreadAnswer(text: raw, request: request, version: Self.appVersion)
            }
            history.append(round)
            ReviewHistory.save(history, to: directory)
            return false
        }
        // Each picture shows one sent example: its boxes go onto that picture (also the marks drawn from them).
        let pinned = CorrectionFlow.pinned(draft, sent: sent)
        let merged = CorrectionFlow.merge(set, recheck: pinned, sent: sent, locate: controller.correctionLocator(for: images))
        // Regions no finding or line of the merged set refers to any more (earlier rounds') go.
        controller.applyReview(pinned.marks, to: images, show: false, regions: merged.regions, replaceRegions: false,
                               keep: merged.set.regionIDs)
        history.append(ReviewRound(scope: "recheck", feedback: result.feedback,
                                   errors: CorrectionFlow.summary(merged.set).errors, model: result.model, correction: merged.set))
        ReviewHistory.save(history, to: directory)
        model.markChanged(docID)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        if correction == nil { openCorrectionMode() } else { correction?.reload(available: controller.correctionStage.regionIDs) }
        return true
    }

    // The same review by hand: picture and prompt go into a Claude chat, its answer comes back
    // through the clipboard.

    private func copyChatImage(_ scope: ReviewScope) {
        controller.flush()
        Task {
            let all = await controller.reviewImages(scope: scope)
            let images = Array(all.prefix(Self.chatPictureLimit))
            copyChat(images: images, mode: CorrectionAnswerMode.current, examples: nil, recheck: nil, document: scope == .document,
                     note: all.count > images.count ? tr("nur die ersten \(images.count) von \(all.count) Seiten") : nil)
        }
    }

    /// Pictures and prompt (with the PenPDF code the answer repeats) to the clipboard, all in one paste; the answer
    /// comes back with "Antwort einsetzen" or by itself when the app is entered with it in the clipboard. The request
    /// stores the pictures anchored to their sheets, so they can be made again exactly when the answer comes.
    ///
    /// How much goes along ("Chat-Anfragen", ChatRequestStyle): the earlier answers only pointed at unless
    /// "Vollständig"; with "Kurz" a follow-up also without the format's rules, once the chat answered a complete request
    /// of this document readably (ChatFormatMemory). `complete`: everything, whatever the setting ("Vollständige
    /// Anfrage kopieren" after an answer that could not be read). `examples`: those of a re-check, in picture order.
    private func copyChat(images: [ReviewImage], mode: CorrectionAnswerMode, examples: [CorrectionExample]?, recheck: [String]?,
                          document: Bool = false, note: String? = nil, complete: Bool = false) {
        guard !images.isEmpty else {
            show(tr("Bild nicht möglich"))
            return
        }
        let plan = ChatFormatMemory.plan(doc: docID.uuidString, mode: mode, style: ChatRequestStyle.current(), complete: complete)
        let short = plan.short
        let task = examples.map { CorrectionPrompt.recheckTask($0, brief: plan.brief) }
        let code = ClipboardAnswer.newCode()
        chatImages = (code, images)
        var request = pictures(images, recheck: recheck, document: document, code: code)
        request.short = short ? true : nil
        request.formatHash = plan.formatHash
        request.save()
        chatWaiting = request
        unmatchedAnswer = nil
        ClipboardAnswer.expect(CorrectionClipboard.kind, code: code)
        // Only what earlier rounds found in what the pictures show; a re-check names its examples' in its task.
        let context = recheck != nil ? "" : CorrectionPrompt.context(activeSet(library.files(for: docID).dir),
                                                                      pictured: controller.correctionRegionIDs(within: images),
                                                                      brief: plan.brief)
        let prompt = CorrectionPrompt.chat(mode: mode, images: images.count, context: context,
                                           extra: doc?.reviewInstructions ?? "", task: task, code: code, short: short)
        // One clipboard entry per picture and one for the text, so that one paste puts all into the chat.
        // Each picture with its number and the coordinate scale on it (a chat may reorder pasted pictures and only
        // guesses positions); the mapping back uses the plain pictures' captures, the same size.
        let chatPictures = images.map(ReaderReviewImageRenderer.chatJPEG)
        UIPasteboard.general.setItems(chatPictures.map { [UTType.jpeg.identifier: $0] } + [[UTType.utf8PlainText.identifier: prompt]])
        ClipboardWatcher.markSeen()
        let copied = (images.count == 1 ? tr("Bild und Prompt kopiert – im Chat einfügen") : tr("\(images.count) Bilder und Prompt kopiert – im Chat einfügen"))
            + (short ? tr(" (kurze Anfrage)") : "")
        show(note.map { "\(copied) (\($0))" } ?? copied, seconds: note == nil ? 1.6 : 3)
    }

    /// The whole document as a PDF with ink and corrections, plus all feedback as text, in one copy:
    /// pasted into a chat, the other side sees the work and what was said about it.
    private func copyEverything() {
        guard let doc else { return }
        if controller.hasReviewMarks, !controller.reviewVisible { controller.reviewVisible = true }
        controller.flush()
        let files = library.files(for: docID)
        let name = Config.annotatedName(for: doc.name)
        show(tr("PDF wird erstellt …"))
        Task {
            let output = FileManager.default.temporaryDirectory.appendingPathComponent("copy-\(docID.uuidString).pdf")
            let data = await Task.detached(priority: .userInitiated) { () -> Data? in
                defer { try? FileManager.default.removeItem(at: output) }
                guard (try? PDFExport.writeAnnotatedPDF(original: files.original, directory: files.dir, to: output)) != nil else { return nil }
                return try? Data(contentsOf: output)
            }.value
            guard let data else {
                show(tr("PDF nicht möglich"))
                return
            }
            let pdf = NSItemProvider()
            pdf.suggestedName = name
            pdf.registerDataRepresentation(forTypeIdentifier: UTType.pdf.identifier, visibility: .all) { done in
                done(data, nil)
                return nil
            }
            var providers = [pdf]
            let rounds = ReviewHistory.load(from: files.dir)
            if !rounds.isEmpty {
                let formatter = AppLanguage.formatter("d.M.yyyy HH:mm", other: "dMMMyyyyHHmm")
                var text = tr("Korrektur aus PenPDF zu „\(doc.name)“ – \(rounds.count == 1 ? tr("ein Durchgang") : tr("\(rounds.count) Durchgänge, ältester zuerst")). Das PDF zeigt meine Rechnung mit den eingezeichneten Korrekturen.\n")
                for (number, round) in rounds.enumerated() {
                    text += "\n[\(number + 1)] \(formatter.string(from: round.date)), \(round.scopeText):\n\(round.feedback)\n"
                }
                providers.append(NSItemProvider(object: text as NSString))
            }
            UIPasteboard.general.itemProviders = providers
            // The app's own copy is never read back as an answer.
            ClipboardWatcher.markSeen()
            show(rounds.isEmpty ? tr("PDF kopiert") : tr("PDF und Feedback kopiert"))
        }
    }

    private func pasteChatAnswer() {
        guard chatWaiting != nil else { return }
        guard let text = UIPasteboard.general.string, !text.isEmpty else {
            reviewError = tr("In der Zwischenablage liegt kein Text.")
            return
        }
        unmatchedAnswer = nil
        takeChatAnswer(text)
    }

    /// The active round's set of the document in `directory`.
    private func activeSet(_ directory: URL) -> CorrectionSet? {
        let rounds = ReviewHistory.load(from: directory)
        return ReviewHistory.activeIndex(rounds).flatMap { rounds[$0].correction }
    }

    /// A chat's answer in any form (prose with the block, the old JSON, or text alone) for the stored request of this
    /// document; its pictures as copied, or made again from their anchors (the reader was rebuilt, the app closed).
    private func takeChatAnswer(_ text: String) {
        Task { await readChatAnswer(text) }
    }

    private func readChatAnswer(_ text: String) async {
        guard let request = CorrectionChatRequest.load(), request.doc == docID.uuidString else { return }
        let directory = library.files(for: docID).dir
        // A re-check's answer belongs to the round it was asked for; merged into a newer one it would count twice or
        // land on other examples (their ids are positional).
        guard request.fits(activeRound: ReviewHistory.activeID(ReviewHistory.load(from: directory))) else {
            forgetChatRequest()
            reviewError = tr("Diese Antwort gehört zur Nachkontrolle einer früheren Korrekturrunde; inzwischen gibt es eine neuere. Sie wird nicht eingesetzt, damit nichts doppelt oder beim falschen Beispiel landet. Lass die Korrektur bei Bedarf noch einmal prüfen.")
            return
        }
        let result: ReviewResult
        do {
            result = try ClaudeClient.result(ofText: text, model: tr("Chat"))
        } catch {
            let offer = ChatFormatMemory.answered(request, block: false)
            reviewError = error.localizedDescription + (offer ? Self.shortFailedNote : "")
            fullRequestFor = offer ? request : nil
            return
        }
        var images = chatImages?.code == request.code ? chatImages?.images ?? [] : []
        if images.count != request.pictureCount { images = await picturesAgain(for: request) }
        guard !images.isEmpty, images.count == request.pictureCount else {
            reviewError = tr("Die Bilder der Anfrage lassen sich nicht mehr genau so machen (eine Seite fehlt oder ist noch nicht geladen). Die Antwort wird nicht eingesetzt; versuch „Antwort einsetzen“ gleich noch einmal oder kopiere die Anfrage neu.")
            return
        }
        let read: Bool
        if let sent = request.recheck {
            read = finishRecheck(result, images: images, sent: sent, request: request)
        } else {
            read = finish(result, images: images, scope: request.document ? .document : .visible, request: request)
        }
        // Whether the chat kept to the format ("Kurz": after a short request that it did not, the complete one is
        // offered, and the document asks completely until the next readable answer).
        let offer = ChatFormatMemory.answered(request, block: result.correction != nil && !result.unreadableBlock)
        fullRequestFor = offer ? request : nil
        // A block that could not be read (or a re-check's answer without one): the request stays open, so the chat's
        // complete answer can still be put in with "Antwort einsetzen" or by coming back with it.
        if !read, result.unreadableBlock || request.recheck != nil {
            ClipboardAnswer.expect(CorrectionClipboard.kind, code: request.code)
            chatWaiting = request
            unmatchedAnswer = nil
            reviewError = (result.unreadableBlock ? Self.unreadableMessage(chat: true)
                : tr("Die Antwort hatte keinen Korrekturblock; der Text steht unter „Feedback ansehen“. Bitte den Chat um den Block und setz die neue Antwort mit „Antwort einsetzen“ ein – die Anfrage bleibt dafür offen."))
                + (offer ? Self.shortFailedNote : "")
            return
        }
        forgetChatRequest()
        if offer {
            // A new correction's answer without a block was taken as text only: said, with the way back.
            showFeedback = false
            reviewError = tr("Die Antwort hatte keinen Korrekturblock; der Text steht unter „Feedback ansehen“.") + Self.shortFailedNote
            return
        }
        show(tr("Antwort übernommen"))
    }

    /// Said when the answer to a short request could not be read.
    private static var shortFailedNote: String { tr("\n\nDas war eine kurze Anfrage ohne Formatbeschreibung („Chat-Anfragen: Kurz“); der Chat hat sich wohl nicht mehr ans Format gehalten. Kopiere die vollständige Anfrage und füge sie im Chat ein – bis zur nächsten lesbaren Antwort fragt dieses Dokument wieder vollständig.") }

    /// The complete request (format, rules and earlier answers) for the same round as `request`, with a new code: its
    /// pictures as copied, or made again from their anchors.
    private func copyFullRequest(for request: CorrectionChatRequest) {
        Task {
            var images = chatImages?.code == request.code ? chatImages?.images ?? [] : []
            if images.count != request.pictureCount { images = await picturesAgain(for: request) }
            guard !images.isEmpty, images.count == request.pictureCount else {
                reviewError = tr("Die Bilder der Anfrage lassen sich nicht mehr genau so machen (eine Seite fehlt oder ist noch nicht geladen). Kopiere die Anfrage neu.")
                return
            }
            guard let sent = request.recheck else {
                copyChat(images: images, mode: CorrectionAnswerMode.current, examples: nil, recheck: nil, document: request.document,
                         complete: true)
                return
            }
            let directory = library.files(for: docID).dir
            let examples = activeSet(directory).map { set in sent.compactMap { set.example($0) } } ?? []
            guard examples.count == sent.count, request.fits(activeRound: ReviewHistory.activeID(ReviewHistory.load(from: directory))) else {
                reviewError = tr("Die Beispiele dieser Nachkontrolle gibt es so nicht mehr. Lass die Korrektur noch einmal prüfen.")
                return
            }
            let mode = CorrectionAnswerMode.current == .text ? CorrectionAnswerMode.both : CorrectionAnswerMode.current
            copyChat(images: images, mode: mode, examples: examples, recheck: sent, complete: true)
        }
    }

    /// The request is answered (or cannot be any more): it and its expected answer go.
    private func forgetChatRequest() {
        chatImages = nil
        chatWaiting = nil
        unmatchedAnswer = nil
        CorrectionChatRequest.clear()
        ClipboardAnswer.clear(CorrectionClipboard.kind)
    }

    /// The request's pictures made again: from the sheets they are anchored to (none if one of them is gone), or from
    /// the stored areas for a request from before.
    private func picturesAgain(for request: CorrectionChatRequest) async -> [ReviewImage] {
        if let anchors = request.anchors {
            guard let areas = CorrectionPictureAnchor.areas(anchors, frame: { controller.sheetFrame(id: $0) }) else { return [] }
            return await controller.reviewImages(areas: areas)
        }
        return await controller.reviewImages(areas: request.areas)
    }

    /// What a double tap with two or three fingers is set to do.
    private func perform(_ action: String) {
        switch action {
        case "undo":
            if controller.canUndo { controller.undo() }
        case "redo":
            if controller.canRedo { controller.redo() }
        case "eraser":
            if tools.kind == .eraser {
                tools.kind = beforeEraser
            } else {
                beforeEraser = tools.kind
                tools.kind = .eraser
            }
            show(tools.kind.label)
        case "ruler":
            controller.rulerActive.toggle()
        case "screenshot":
            screenshot()
        case "toolbar":
            showToolBar.toggle()
        default:
            break
        }
    }

    private func show(_ text: String, seconds: Double = 1.6) {
        toastTask?.cancel()
        withAnimation(.spring(duration: 0.25)) { toast = text }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.25)) { toast = nil } }
        }
    }
}

/// All sheets at a glance: tap to jump, add blank pages, remove them again; move sheets (drag one onto another, or
/// choose some and "Verschieben") and export some as a PDF of their own ("Exportieren", through the share sheet).
struct PageOverview: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var controller: ReaderController
    /// The document's name, for the exported file.
    var documentName: String = ""
    /// The document's files: its table of contents (OutlineView.swift) and the export sheet.
    let files: DocFiles
    /// "Seiten | Inhalt": the table of contents shows instead of the sheets.
    @State private var contents: Bool
    /// The table of contents was changed (the document goes up with the next sync).
    var onOutlineChange: () -> Void = {}
    @StateObject private var outline = OutlineEditor()
    @State private var outlineEditing = false
    @State private var adding: OutlineAddRequest?
    @State private var addTitle = ""
    @State private var addPage = ""
    /// The export sheet for the chosen sheets.
    @State private var exportChosen: ExportChoice?

    private struct ExportChoice: Identifiable {
        let id = UUID()
        var ids: [String]
    }

    init(controller: ReaderController, documentName: String = "", files: DocFiles, startInContents: Bool = false,
         onOutlineChange: @escaping () -> Void = {}) {
        self.controller = controller
        self.documentName = documentName
        self.files = files
        _contents = State(initialValue: startInContents)
        self.onOutlineChange = onOutlineChange
    }

    private var refs: [OutlineSheetRef] { controller.sheets.map(\.outlineRef) }

    private func askToAdd(sheet: Int) {
        addTitle = ""
        addPage = "\(sheet + 1)"
        adding = OutlineAddRequest(sheet: sheet)
    }
    @Environment(\.dismiss) private var dismiss
    @State private var selecting = false
    @State private var selection = Set<String>()
    @State private var exporting = false
    @State private var exportFailed = false
    /// "Vor Seite …" / "Nach Seite …": asking for the number.
    @State private var asking: Place?
    @State private var number = ""
    /// The sheet a dragged one hovers over.
    @State private var dropTarget: String?
    /// "Seite aus Vorlage …": after which sheet (-2: none asked).
    @State private var templateAfter: TemplatePlace?

    private struct TemplatePlace: Identifiable {
        var after: Int?
        var id: Int { after ?? -2 }
    }

    private enum Place: Identifiable {
        case before, after
        var id: Self { self }
    }

    var body: some View {
        NavigationStack {
            Group {
                if contents && !selecting {
                    OutlineListView(editor: outline, controller: controller, jumped: { dismiss() },
                                    add: { askToAdd(sheet: controller.currentPage) }, editing: $outlineEditing)
                } else {
                    sheetsGrid
                }
            }
            .task {
                await outline.load(directory: files.dir, original: files.original, sheets: refs, onChange: onOutlineChange)
            }
            .outlineAddAlert(request: $adding, title: $addTitle, page: $addPage, count: controller.sheets.count) { title, sheet in
                outline.add(title: title, sheet: sheet, sheets: refs)
            }
            .sheet(item: $exportChosen) { choice in
                ExportSheetView(sources: [ExportSource(id: UUID(), name: documentName, original: files.original, directory: files.dir,
                                                       sheetCount: controller.sheets.count, currentSheet: controller.currentPage,
                                                       sheetIDs: controller.sheets.map(\.id))],
                                selection: choice.ids, prepare: { controller.flush() })
            }
            .background(Color(uiColor: .systemBackground))
            .safeAreaInset(edge: .bottom) {
                if selecting {
                    Text(selection.isEmpty ? tr("Seiten antippen, um sie auszuwählen. Seiten lassen sich auch einzeln auf eine andere ziehen.")
                                           : tr("Die Teile einer getrennten Seite werden zusammen verschoben."))
                        .font(.footnote).foregroundStyle(.secondary)
                        .padding(.horizontal, 20).padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                        .background(.bar)
                }
            }
            .navigationTitle(selecting ? (selection.isEmpty ? tr("Seiten auswählen") : tr("\(selection.count) ausgewählt")) : contents ? tr("Inhalt") : tr("Seiten"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .alert(asking == .before ? tr("Vor welche Seite?") : tr("Nach welcher Seite?"), isPresented: Binding(
                get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { place in
                TextField(tr("Seite"), text: $number).keyboardType(.numberPad)
                Button(tr("Verschieben")) { move(place) }
                Button(tr("Abbrechen"), role: .cancel) {}
            } message: { _ in
                Text(tr("Nummer der Seite, 1 bis \(controller.sheets.count)"))
            }
            .alert(tr("Export nicht möglich"), isPresented: $exportFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(tr("Die Seiten konnten nicht als PDF geschrieben werden."))
            }
            .sheet(item: $templateAfter) { place in
                TemplateListView(purpose: .page(after: place.after), controller: controller)
            }
        }
    }

    /// "Seiten | Inhalt".
    private var modePicker: some View {
        Picker(tr("Ansicht"), selection: $contents) {
            Text(tr("Seiten")).tag(false)
            Text(tr("Inhalt")).tag(true)
        }
        .pickerStyle(.segmented)
        .frame(width: 200)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if selecting {
            ToolbarItem(placement: .topBarLeading) {
                Button(selection.count == controller.sheets.count ? tr("Keine") : tr("Alle")) {
                    selection = selection.count == controller.sheets.count ? [] : Set(controller.sheets.map(\.id))
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button { move(to: .start) } label: { Label(tr("An den Anfang"), systemImage: "arrow.up.to.line") }
                    Button { move(to: .end) } label: { Label(tr("Ans Ende"), systemImage: "arrow.down.to.line") }
                    Button { number = ""; asking = .before } label: { Label(tr("Vor Seite …"), systemImage: "arrow.up") }
                    Button { number = ""; asking = .after } label: { Label(tr("Nach Seite …"), systemImage: "arrow.down") }
                } label: {
                    Label(tr("Verschieben"), systemImage: "arrow.up.arrow.down")
                }
                .disabled(selection.isEmpty)
                Button { export(chosen) } label: {
                    Label(tr("Exportieren"), systemImage: "square.and.arrow.up")
                }
                .disabled(selection.isEmpty)
                Button(tr("Fertig")) {
                    selecting = false
                    selection = []
                }
            }
        } else if contents {
            ToolbarItem(placement: .principal) { modePicker }
            ToolbarItemGroup(placement: .topBarLeading) {
                Button { askToAdd(sheet: controller.currentPage) } label: { Label(tr("Eintrag"), systemImage: "plus") }
                if !outline.entries.isEmpty {
                    Button(outlineEditing ? tr("Fertig bearbeiten") : tr("Bearbeiten")) { outlineEditing.toggle() }
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if outline.pdfHasOutline {
                    Menu {
                        Button { outline.reloadFromPDF(sheets: refs) } label: {
                            Label(tr("Aus dem PDF neu laden"), systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Label(tr("Mehr"), systemImage: "ellipsis.circle")
                    }
                }
                Button(tr("Fertig")) { dismiss() }
            }
        } else {
            ToolbarItem(placement: .principal) { modePicker }
            ToolbarItemGroup(placement: .topBarLeading) {
                Button { controller.addBlankPage(after: nil) } label: {
                    Label(tr("Leere Seite"), systemImage: "doc.badge.plus")
                }
                Button { templateAfter = TemplatePlace(after: nil) } label: {
                    Label(tr("Seite aus Vorlage"), systemImage: "square.grid.3x3")
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(tr("Auswählen")) { selecting = true }
                Button(tr("Fertig")) { dismiss() }
            }
        }
    }

    private var sheetsGrid: some View {
        let bookmarks = outline.titles(refs)
        return ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 18)], spacing: 22) {
                        ForEach(controller.sheets) { sheet in
                            Button {
                                if selecting {
                                    if selection.contains(sheet.id) { selection.remove(sheet.id) } else { selection.insert(sheet.id) }
                                } else {
                                    controller.goToPage(sheet.index)
                                    dismiss()
                                }
                            } label: {
                                SheetCell(controller: controller, sheet: sheet, current: sheet.index == controller.currentPage,
                                          selected: selecting ? selection.contains(sheet.id) : nil,
                                          dropTarget: dropTarget == sheet.id, bookmarks: bookmarks[sheet.id] ?? [])
                            }
                            .buttonStyle(.plain)
                            .id(sheet.id)
                            .draggable(sheet.id)
                            .dropDestination(for: String.self) { items, _ in
                                drop(items, on: sheet)
                            } isTargeted: { over in
                                if over { dropTarget = sheet.id } else if dropTarget == sheet.id { dropTarget = nil }
                            }
                            .contextMenu {
                                Button { controller.addBlankPage(after: sheet.index) } label: {
                                    Label(tr("Leere Seite danach"), systemImage: "doc.badge.plus")
                                }
                                Button { templateAfter = TemplatePlace(after: sheet.index) } label: {
                                    Label(tr("Seite aus Vorlage danach …"), systemImage: "square.grid.3x3")
                                }
                                Button { askToAdd(sheet: sheet.index) } label: {
                                    Label(tr("Zum Inhaltsverzeichnis hinzufügen …"), systemImage: "bookmark")
                                }
                                Button { export([sheet.id]) } label: {
                                    Label(tr("Seite exportieren …"), systemImage: "square.and.arrow.up")
                                }
                                if sheet.isBlank {
                                    Button(role: .destructive) { controller.deleteSheet(at: sheet.index) } label: {
                                        Label(tr("Seite löschen"), systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                    .padding(20)
                    .animation(.easeInOut(duration: 0.25), value: controller.sheets.map(\.id))
                }
                .onAppear {
                    ReaderSheetExport.cleanUp()
                    if let current = controller.sheets.first(where: { $0.index == controller.currentPage }) {
                        proxy.scrollTo(current.id, anchor: .center)
                    }
                }
            }
    }

    /// The chosen sheets in the document's order.
    private var chosen: [String] { controller.sheets.map(\.id).filter(selection.contains) }

    private func move(to target: ReaderReorder.Target) {
        controller.moveSheets(chosen, to: target)
    }

    private func move(_ place: Place) {
        guard let value = Int(number.trimmingCharacters(in: .whitespaces)), value >= 1, value <= controller.sheets.count else { return }
        let id = controller.sheets[value - 1].id
        move(to: place == .before ? .before(id) : .after(id))
    }

    /// A sheet dropped on another: it goes there (after it when it came from above, before it when from below); a
    /// chosen one takes the other chosen ones with it.
    private func drop(_ items: [String], on target: ReaderSheetInfo) -> Bool {
        dropTarget = nil
        let known = Set(controller.sheets.map(\.id))
        guard let dragged = items.first, known.contains(dragged), dragged != target.id,
              let from = controller.sheets.firstIndex(where: { $0.id == dragged }) else { return false }
        let ids = selecting && selection.contains(dragged) ? chosen : [dragged]
        controller.moveSheets(ids, to: from < target.index ? .after(target.id) : .before(target.id))
        return true
    }

    /// The export sheet with these sheets chosen.
    private func export(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        controller.flush()
        exportChosen = ExportChoice(ids: ids)
    }
}

private struct SheetCell: View {
    @Environment(\.appLanguage) private var appLanguage
    let controller: ReaderController
    let sheet: ReaderSheetInfo
    let current: Bool
    /// Chosen in the selection (nil: not selecting).
    var selected: Bool? = nil
    /// A dragged sheet hovers over this one.
    var dropTarget = false
    /// Titles of the table of contents' entries that lead here.
    var bookmarks: [String] = []
    @State private var image: UIImage?

    var body: some View {
        VStack(spacing: 7) {
            // A fixed frame with the picture laid over it keeps every cell the same size.
            Color.primary.opacity(0.06)
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit()
                    } else {
                        ProgressView()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(current ? AnyShapeStyle.accent() : AnyShapeStyle(Color.primary.opacity(0.15)), lineWidth: current ? 3 : 1))
                .overlay {
                    if dropTarget { RoundedRectangle(cornerRadius: 8).stroke(Color.primary, lineWidth: 3) }
                }
                .overlay(alignment: .topTrailing) {
                    if let selected {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .foregroundStyle(selected ? AnyShapeStyle.accent() : AnyShapeStyle(Color.white.opacity(0.7)))
                            .background(Circle().fill(Color.black.opacity(0.4)))
                            .padding(6)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let first = bookmarks.first {
                        Label(bookmarks.count > 1 ? "\(first) +\(bookmarks.count - 1)" : first, systemImage: "bookmark.fill")
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(.thinMaterial, in: Capsule())
                            .padding(5)
                            .frame(maxWidth: 140, alignment: .leading)
                            .accessibilityLabel(tr("Im Inhaltsverzeichnis: \(bookmarks.joined(separator: ", "))"))
                    }
                }
                .opacity(selected == false ? 0.75 : 1)
            HStack(spacing: 5) {
                Text("\(sheet.index + 1)").font(.caption.weight(.semibold).monospacedDigit())
                if sheet.isBlank {
                    Text(sheet.template ?? tr("leer")).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                } else if sheet.group != nil {
                    Text(tr("Teil")).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .contentShape(Rectangle())
        .task(id: sheet) {
            image = await controller.thumbnail(forSheet: sheet.index, width: 200)
        }
    }
}

// MARK: - Long-press menus of the bar's buttons

extension ReaderScreen {
    /// What a bar button offers when held (ReaderBarMenus.has): more of what it does, from what the app has anyway.
    @ViewBuilder
    fileprivate func barMenu(_ action: ReaderAction) -> some View {
        switch action {
        case .stickers, .stickerEdit:
            stickerMenu(action)
        case .placePicture:
            Button { pictureSource = .photos } label: { Label(tr("Aus Fotos …"), systemImage: "photo.on.rectangle") }
            Button { pictureSource = .files } label: { Label(tr("Aus Dateien …"), systemImage: "folder") }
        case .pages, .outline:
            if action == .pages {
                Button { run(.outline) } label: { Label(ReaderAction.outline.title, systemImage: ReaderAction.outline.icon) }
            } else {
                Button { run(.pages) } label: { Label(tr("Seitenübersicht"), systemImage: ReaderAction.pages.icon) }
            }
            Section {
                Button { controller.goToPage(0) } label: { Label(tr("Zur ersten Seite"), systemImage: "arrow.up.to.line") }
                Button { controller.goToPage(max(controller.sheets.count - 1, 0)) } label: {
                    Label(tr("Zur letzten Seite"), systemImage: "arrow.down.to.line")
                }
            }
            .disabled(controller.sheets.isEmpty)
        case .export:
            // The kinds of the export sheet: it opens with the one chosen.
            ForEach(ExportFormat.allCases, id: \.self) { format in
                Button {
                    var settings = ExportSettings.load(UserDefaults.standard.data(forKey: ExportSettings.key))
                    settings.format = format
                    UserDefaults.standard.set(settings.data, forKey: ExportSettings.key)
                    exportDocument()
                } label: {
                    Label(format.title + " …", systemImage: format == .images ? "photo.on.rectangle" : format == .notesOnly ? "scribble" : "doc.richtext")
                }
            }
            .disabled(exportingDocument || controller.sheets.isEmpty)
        case .viewMode:
            Picker(selection: Binding(get: { controller.bookMode ? ReaderViewMode.book : .scroll }, set: { setViewMode($0) })) {
                ForEach(ReaderViewMode.allCases, id: \.rawValue) { mode in
                    Label(mode.title, systemImage: mode == .book ? "book" : "scroll").tag(mode)
                }
            } label: {
                Label(tr("Ansicht"), systemImage: "book")
            }
            .pickerStyle(.inline)
        case .blankPage, .templatePage, .repeatTemplate:
            pageMenu(action)
        case .ruler:
            RulerKindMenu()
        case .screenshot:
            Picker(selection: $screenshotTarget) {
                Label(tr("In die Zwischenablage"), systemImage: "doc.on.clipboard").tag("clipboard")
                Label(tr("Zu Drive"), systemImage: "icloud.and.arrow.up").tag("drive")
                Label(tr("Beides"), systemImage: "square.on.square").tag("both")
            } label: {
                Label(tr("Screenshot"), systemImage: "camera.viewfinder")
            }
            .pickerStyle(.inline)
        default:
            EmptyView()
        }
    }

    /// Stickers: the last ones used, placed at once; the picker; editing; the default size of a new one.
    @ViewBuilder
    private func stickerMenu(_ action: ReaderAction) -> some View {
        let store = StickerStore.shared
        let recent = ReaderBarMenus.recent(UserDefaults.standard.stringArray(forKey: StickerRecent.key) ?? []) { pack, name in
            FileManager.default.fileExists(atPath: store.imageURL(pack: pack, name: name).path)
        }
        if !recent.isEmpty {
            Section(tr("Zuletzt verwendet")) {
                ForEach(recent.indices, id: \.self) { index in
                    let item = recent[index]
                    Button {
                        if controller.placeSticker(at: store.imageURL(pack: item.pack, name: item.name)) {
                            let list = UserDefaults.standard.stringArray(forKey: StickerRecent.key) ?? []
                            UserDefaults.standard.set(StickerRecent.noting(item.pack + "/" + item.name, in: list), forKey: StickerRecent.key)
                        } else {
                            show(tr("Der Sticker ließ sich hier nicht einfügen"))
                        }
                    } label: {
                        ReaderIcon.label(ReaderBarMenus.stickerTitle(item.name), ReaderAction.stickerIcon)
                    }
                }
            }
        }
        Section {
            Button { run(.stickers) } label: { Label(tr("Alle Sticker …"), systemImage: "square.grid.2x2") }
            Toggle(isOn: $controller.stickerEditing) { Label(tr("Sticker bearbeiten"), systemImage: ReaderAction.stickerEdit.icon) }
        }
        Picker(selection: Binding(get: {
            ReaderStickerGeometry.clampShare(UserDefaults.standard.object(forKey: ReaderStickerGeometry.sizeKey))
        }, set: { UserDefaults.standard.set($0, forKey: ReaderStickerGeometry.sizeKey) })) {
            ForEach(ReaderBarMenus.stickerSizes.indices, id: \.self) { index in
                let size = ReaderBarMenus.stickerSizes[index]
                Text("\(size.title) (\((size.share * 100).formatted(.number.precision(.fractionLength(0...1)))) %)").tag(size.share)
            }
        } label: {
            Label(tr("Standardgröße"), systemImage: "arrow.up.left.and.arrow.down.right")
        }
        .pickerStyle(.menu)
    }

    /// New pages: the built-in patterns inserted at once, the last template again, the template list, a blank page.
    @ViewBuilder
    private func pageMenu(_ action: ReaderAction) -> some View {
        Section(tr("Seite einfügen")) {
            ForEach(TemplateOptions.builtIn, id: \.pattern) { options in
                Button {
                    let spec = options.spec
                    UserDefaults.standard.set(spec.text, forKey: TemplateStore.lastPageKey)
                    controller.addTemplatePage(after: nil, spec: spec,
                                               matchFormat: UserDefaults.standard.bool(forKey: TemplateStore.matchFormatKey))
                    show(tr("„\(spec.name)“ eingefügt"))
                } label: {
                    Label(options.pattern.name, systemImage: "doc.badge.plus")
                }
            }
        }
        Section {
            if action != .repeatTemplate, let last = TemplateStore.lastPageSpec {
                Button { run(.repeatTemplate) } label: {
                    Label(tr("Noch eine Seite „\(last.name)“"), systemImage: ReaderAction.repeatTemplate.icon)
                }
            }
            if action != .templatePage {
                Button { run(.templatePage) } label: { Label(ReaderAction.templatePage.title, systemImage: ReaderAction.templatePage.icon) }
            }
            if action != .blankPage {
                Button { run(.blankPage) } label: { Label(ReaderAction.blankPage.title, systemImage: ReaderAction.blankPage.icon) }
            }
        }
    }
}

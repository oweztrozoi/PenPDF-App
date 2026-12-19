//
//  CorrectionMode.swift
//  PenPDF
//
//  The correction mode over the reader: the reader underneath stays the real one, locked onto the active example
//  (CorrectionFocus); around it the reader blurs the page (CorrectionBlurView, a hole with a feathered edge over the
//  example), the whole page dimmed a little and the current spot lifted out; a glass card explains (headline, what and why,
//  the article step by step), the end sums up. Correct lines get a green bar and a check that sweep in once per
//  example; open findings a small numbered dot, the one in focus an outline. "Jetzt verbessern" takes the card away
//  and leaves the pen on the example (pinch and scroll within it). Confetti from the lower corners when a round is
//  all correct. Every frame comes from the reader in this view's coordinates (CorrectionLayout.screenRect).
//

import QuartzCore
import SwiftUI
import UIKit

/// The mode's spacing scale and control height.
enum CorrectionMetrics {
    static let small: CGFloat = 8
    static let gap: CGFloat = 12
    static let medium: CGFloat = 16
    static let inset: CGFloat = 24
    static let control: CGFloat = 48
    static let bar: CGFloat = 44
}

struct CorrectionModeView: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var session: CorrectionSession
    @ObservedObject var stage: CorrectionStage
    @ObservedObject var controller: ReaderController
    /// "Korrektur prüfen lassen" with the API (true) or by copy and paste (false).
    let recheck: (_ api: Bool) -> Void
    /// "Antwort einsetzen" for a copied re-check; nil while none is waited for.
    let pasteAnswer: (() -> Void)?
    let close: () -> Void
    /// True while correcting: the reader screen shows its pen bar then.
    @Binding var penBar: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Examples whose correct lines have swept in (once each while the mode is open; again after a re-check gave
    /// new lines: revealKey).
    @State private var revealed: Set<String> = []
    /// The example whose correct lines glow right now (the sweep).
    @State private var glowing: String?
    @State private var dragDown: CGFloat = 0

    private var correcting: Bool { session.phase.isCorrecting }

    /// The example and everything drawn over it, on screen.
    private var exampleFrame: CGRect? { stage.area }

    /// An example with its correct lines as they are now.
    private func revealKey(_ example: CorrectionExample) -> String { ([example.id] + example.ok).joined(separator: "|") }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                dim(in: geometry.size)
                if !correcting {
                    // The page takes no touches while the cards are shown — except on this example's sketches laid on
                    // the sheet (and around them, for the resize corner): those are moved and resized right here.
                    Color.clear.contentShape(TouchShield(holes: stage.sketches.map { $0.insetBy(dx: -28, dy: -28) }))
                        .onTapGesture {}
                }
                highlights
                if !correcting, session.card != .end {
                    card(in: geometry.size)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
                if session.card == .end, !correcting {
                    endScreen(size: geometry.size)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
                topBar
                // The round's celebration: from the lower corners of the screen, over everything (not one example's).
                ConfettiView(trigger: session.confetti).allowsHitTesting(false)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .ignoresSafeArea()
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.45, dampingFraction: 0.86), value: session.phase)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.45, dampingFraction: 0.86), value: session.index)
        .onAppear {
            penBar = session.phase.isCorrecting
            controller.setCorrectionMode(true, owner: session.token)
            session.setAvailable(stage.regionIDs)
            applyFocus()
        }
        // Only this session's close counts (a session opened meanwhile keeps the mode).
        .onDisappear { controller.setCorrectionMode(false, owner: session.token) }
        .onChange(of: session.focus) { _, _ in applyFocus() }
        .onChange(of: stage.regionsVersion) { _, _ in
            // Examples whose region went (undo, a deleted sheet) are left out; the walk goes on to the next one.
            session.setAvailable(stage.regionIDs)
            applyFocus()
        }
        .onChange(of: session.example?.id) { _, _ in
            // Nothing of the example before carries over.
            glowing = nil
            dragDown = 0
        }
        .onChange(of: session.phase) { _, phase in penBar = phase.isCorrecting }
    }

    /// Leaves the mode: blur, paper and lock go at once, whatever happens to this view afterwards.
    private func leave() {
        controller.setCorrectionMode(false, owner: session.token)
        close()
    }

    private func applyFocus() {
        controller.setCorrectionFocus(session.focus)
        reveal()
    }

    /// The correct lines of the example shown sweep in the first time it is shown (and after a re-check gave new
    /// ones), never again on "Weiter"/"Zurück".
    private func reveal() {
        guard let example = session.example, !reduceMotion else { return }
        let key = revealKey(example)
        guard !revealed.contains(key), glowing != key else { return }
        glowing = key
        // Lines that come on screen while the lock moves there sweep in; once it is reached they are just there.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            revealed.insert(key)
            if glowing == key { glowing = nil }
        }
    }

    // MARK: Spotlight

    /// The whole page under the mode a little darker, evenly (the blur outside has no tint of its own); the current
    /// spot lifted out of it, soft-edged. While correcting, the example is lifted instead: a normally bright page to
    /// write on.
    private func dim(in size: CGSize) -> some View {
        let light: CGRect?
        if correcting {
            light = exampleFrame.map { CorrectionLayout.blurHole($0) }
        } else {
            light = session.focus?.spot.flatMap { stage.frames[$0] }.map { CorrectionLayout.spotlight($0) }
        }
        return Path { path in
            path.addRect(CGRect(origin: .zero, size: size).insetBy(dx: -60, dy: -60))
            if let light { path.addRoundedRect(in: light, cornerSize: CGSize(width: 14, height: 14), style: .continuous) }
        }
        .fill(Color.black.opacity(0.14), style: FillStyle(eoFill: true))
        .blur(radius: 10)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Highlights

    /// Correct lines (and fixed findings): a green bar at the left and a check, swept in once. Open findings: a small
    /// numbered dot. The finding in focus: an outline in its colour.
    @ViewBuilder
    private var highlights: some View {
        if let example = session.example {
            let findings = example.allFindings
            let fixed = findings.filter { $0.status == .fixed }.compactMap(\.region)
            // Only what the reader reports over this example (CorrectionStageGeometry), each line by its region.
            let green = (correcting ? [] : example.ok + fixed).compactMap { id in stage.frames[id].map { RegionFrame(id: id, frame: $0) } }
            let key = revealKey(example)
            let sweep = !revealed.contains(key) && !reduceMotion
            let glow = glowing == key && !reduceMotion
            ForEach(Array(green.enumerated()), id: \.element.id) { number, line in
                OkLine(frame: line.frame, sweep: sweep, glow: glow, delay: 0.15 + 0.07 * Double(min(number, 10)))
                    .id("\(key)/\(line.id)")
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            let focus = session.finding?.id ?? correctingFinding
            if !correcting {
                ForEach(Array(findings.enumerated()), id: \.element.id) { number, finding in
                    if finding.status != .fixed, finding.id != focus, let region = finding.region, let frame = stage.frames[region] {
                        FindingDot(number: number + 1, color: findingColor(finding))
                            .position(x: max(frame.minX - 14, 10), y: frame.minY + 10)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            if let focus, let finding = findings.first(where: { $0.id == focus }), finding.status != .fixed,
               let region = finding.region, let frame = stage.frames[region] {
                let color = findingColor(finding)
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(color, lineWidth: 2)
                    .shadow(color: color.opacity(0.45), radius: 6)
                    .frame(width: frame.width + 14, height: frame.height + 10)
                    .position(x: frame.midX, y: frame.midY)
                    .id(focus)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var correctingFinding: String? {
        if case let .correcting(_, finding) = session.phase { return finding }
        return nil
    }

    private func findingColor(_ finding: CorrectionFinding) -> Color {
        if finding.status == .improved { return Color(red: 0.3, green: 0.78, blue: 0.45) }
        return finding.isError ? Color(red: 0.93, green: 0.27, blue: 0.27) : Color(red: 0.96, green: 0.65, blue: 0.14)
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: CorrectionMetrics.small) {
            Button(action: leave) {
                Image(systemName: "xmark").font(.system(size: 16, weight: .bold)).foregroundStyle(Color.primary)
                    .frame(width: CorrectionMetrics.bar, height: CorrectionMetrics.bar).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .background { GlassBackdrop(shape: Circle()) }
            .accessibilityLabel(tr("Korrekturmodus verlassen, später weiter"))
            if let example = session.example {
                VStack(alignment: .leading, spacing: 3) {
                    Text(example.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary).lineLimit(1)
                    progressDots()
                }
                .padding(.horizontal, CorrectionMetrics.medium)
                .frame(height: CorrectionMetrics.bar)
                .background { GlassBackdrop(shape: Capsule()) }
            }
            Spacer(minLength: 0)
            if correcting {
                HStack(spacing: 0) {
                    Button { controller.undo() } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .frame(width: CorrectionMetrics.bar, height: CorrectionMetrics.bar).contentShape(Rectangle())
                    }
                    .disabled(!controller.canUndo)
                    .accessibilityLabel(tr("Rückgängig"))
                    Button { controller.redo() } label: {
                        Image(systemName: "arrow.uturn.forward")
                            .frame(width: CorrectionMetrics.bar, height: CorrectionMetrics.bar).contentShape(Rectangle())
                    }
                    .disabled(!controller.canRedo)
                    .accessibilityLabel(tr("Wiederholen"))
                }
                .buttonStyle(.plain)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 4)
                .background { GlassBackdrop(shape: Capsule()) }
                if controller.splitMode {
                    Text(tr("An der Stelle ansetzen und nach unten ziehen")).font(.footnote.weight(.medium)).foregroundStyle(Color.primary)
                        .padding(.horizontal, CorrectionMetrics.gap)
                        .frame(height: CorrectionMetrics.bar)
                        .background { GlassBackdrop(shape: Capsule()) }
                }
                Button { controller.splitMode.toggle() } label: {
                    Label(controller.splitMode ? tr("Abbrechen") : tr("Platz schaffen"), systemImage: "arrow.up.and.down")
                }
                .buttonStyle(CorrectionButtonStyle(kind: .glass, height: CorrectionMetrics.bar, fill: false))
                // Over the page, not over a card: on the bars' glass, light or dark, so its label reads on any page (the
                // page stays light when the iPad is dark).
                .background { GlassBackdrop(shape: Capsule()) }
                Button {
                    controller.splitMode = false
                    session.finishCorrecting()
                } label: {
                    Label(tr("Fertig"), systemImage: "checkmark")
                }
                .buttonStyle(CorrectionButtonStyle(kind: .primary, height: CorrectionMetrics.bar, fill: false))
                .accessibilityLabel(tr("Verbessern fertig, zurück zur Erklärung"))
            }
        }
        .padding(.horizontal, ChromeMetrics.margin + safeInsets.left)
        .padding(.top, safeInsets.top + ChromeMetrics.margin)
    }

    private var safeInsets: UIEdgeInsets {
        (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first?.safeAreaInsets ?? UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0)
    }

    /// One dot per card; with several tasks grouped by task (its number in front, the current one lifted out), far
    /// tasks shrunk to a mark when they do not all fit (CorrectionDots).
    private func progressDots() -> some View {
        let layout = CorrectionDots.layout(cards: session.cards, set: session.set, index: session.index)
        let grouped = layout.groups.count + layout.hiddenBefore + layout.hiddenAfter > 1
        let current = layout.groups.first { $0.current }
        let number = current?.number ?? 1
        let total = session.set.examples.count
        let step = current.map { group in (group.dots.firstIndex { $0.card == session.index } ?? 0) + 1 } ?? 1
        return HStack(spacing: grouped ? 7 : 5) {
            if layout.hiddenBefore > 0 { more(layout.hiddenBefore) }
            ForEach(layout.groups, id: \.example) { group in
                dotGroup(group, grouped: grouped)
            }
            if layout.hiddenAfter > 0 { more(layout.hiddenAfter) }
            if !grouped {
                Text(tr("\(number) von \(total)")).font(.caption2.weight(.medium)).foregroundStyle(Color.primary.opacity(0.7))
                    .padding(.leading, 4)
            }
        }
        .fixedSize()
        .animation(.easeInOut(duration: 0.2), value: session.index)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(grouped ? tr("Aufgabe \(number) von \(total), Schritt \(step) von \(current?.count ?? 1)")
                                    : tr("Beispiel \(number) von \(total)"))
    }

    private func more(_ count: Int) -> some View {
        Text("+\(count)").font(.system(size: 9, weight: .semibold, design: .rounded)).foregroundStyle(Color.primary.opacity(0.55))
    }

    @ViewBuilder
    private func dotGroup(_ group: CorrectionDots.Group, grouped: Bool) -> some View {
        if group.collapsed {
            Capsule()
                .fill(group.done ? Color.green : Color.primary.opacity(0.45))
                .frame(width: 10, height: 5)
        } else {
            HStack(spacing: 4) {
                if grouped {
                    Text("\(group.number)")
                        .font(.system(size: 9, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(group.done ? Color.green : Color.primary.opacity(group.current ? 0.95 : 0.55))
                }
                if group.clippedBefore { ellipsis }
                ForEach(group.dots, id: \.card) { dot in
                    let here = dot.card == session.index
                    Circle()
                        .fill(dotColor(dot.kind))
                        .frame(width: here ? 8 : (group.current ? 6 : 5), height: here ? 8 : (group.current ? 6 : 5))
                        .opacity(here ? 1 : (group.current ? 0.75 : 0.55))
                }
                if group.clippedAfter { ellipsis }
            }
            .padding(.horizontal, grouped && group.current ? 5 : 0)
            .padding(.vertical, grouped && group.current ? 2 : 0)
            .background {
                if grouped && group.current { Capsule().fill(Color.primary.opacity(0.16)) }
            }
        }
    }

    private var ellipsis: some View {
        Circle().fill(Color.primary.opacity(0.35)).frame(width: 3, height: 3)
    }

    private func dotColor(_ kind: CorrectionDots.Kind) -> Color {
        switch kind {
        case .correct: return .green
        case .plain: return .primary
        case .improved: return .green.opacity(0.8)
        case .error: return .red
        case .hint: return .orange
        }
    }

    // MARK: The card

    /// The card hugs its content (scrolling when long) within the planned frame: beside the example from the top,
    /// below it from the bottom; the buttons always at its foot.
    private func card(in size: CGSize) -> some View {
        let frame = stage.plan?.card ?? CGRect(x: 16, y: size.height - 320, width: size.width - 32, height: 300)
        let beside = frame.height > size.height * 0.6
        return CorrectionCardView(session: session, width: frame.width, controller: controller)
            .background { CorrectionGlass(shape: RoundedRectangle(cornerRadius: 28, style: .continuous)) }
            .frame(width: frame.width, height: frame.height, alignment: beside ? .top : .bottom)
            .offset(y: max(dragDown, 0))
            .gesture(DragGesture(minimumDistance: 20)
                .onChanged { value in dragDown = value.translation.height }
                .onEnded { value in
                    if value.translation.height > 120 { leave() }
                    withAnimation(.spring) { dragDown = 0 }
                })
            .position(x: frame.midX, y: frame.midY)
            .accessibilityAction(named: tr("Später weiter"), leave)
    }

    // MARK: The end

    private func endScreen(size: CGSize) -> some View {
        let summary = session.summary
        let toFix = session.set.examples.filter { !$0.isCorrect }
        return VStack(alignment: .leading, spacing: CorrectionMetrics.inset) {
            Text(summary.toFix == 0 ? tr("Alles richtig") : tr("Geschafft – durchgeklickt"))
                .font(.system(.largeTitle, design: .rounded).weight(.bold)).foregroundStyle(Color.primary)
            HStack(spacing: CorrectionMetrics.gap) {
                stat("\(summary.examples)", summary.examples == 1 ? tr("Beispiel") : tr("Beispiele"), Color.primary)
                stat("\(summary.correct)", tr("richtig"), .green)
                stat("\(summary.toFix)", tr("zu verbessern"), summary.toFix == 0 ? Color.primary.opacity(0.5) : .orange)
            }
            if !toFix.isEmpty {
                ScrollView {
                    VStack(spacing: CorrectionMetrics.small) {
                        ForEach(toFix) { example in
                            HStack(spacing: CorrectionMetrics.gap) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(example.title).font(.headline).foregroundStyle(Color.primary)
                                    let open = example.allFindings.filter { $0.isError && $0.status == .open }.count
                                    let done = example.allFindings.filter { $0.status == .improved }.count
                                    Text(done > 0 ? tr("\(done) verbessert, \(open) offen") : open == 1 ? tr("1 Fehler") : tr("\(open) Fehler"))
                                        .font(.subheadline).foregroundStyle(Color.primary.opacity(0.7))
                                }
                                Spacer(minLength: 0)
                                Button {
                                    session.show(example: example.id)
                                    session.correct(example: example.id, finding: nil)
                                } label: { Label(tr("Verbessern"), systemImage: "pencil.tip") }
                                .buttonStyle(CorrectionButtonStyle(kind: .glass, height: CorrectionMetrics.bar, fill: false))
                            }
                            .padding(CorrectionMetrics.gap)
                            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.08)))
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
            VStack(spacing: CorrectionMetrics.gap) {
                if !toFix.isEmpty {
                    // "KI-Wege" (AIRoutes): with one way left, the main button takes it and the other goes.
                    let routes = AIRoutes.current
                    Button { recheck(routes.offersAPI) } label: {
                        Label(session.checking ? tr("Claude prüft …") : tr("Korrektur prüfen lassen"), systemImage: "checkmark.seal")
                    }
                    .buttonStyle(CorrectionButtonStyle(kind: .primary))
                    .disabled(session.checking)
                    HStack(spacing: CorrectionMetrics.gap) {
                        if !routes.single {
                            Button { recheck(false) } label: { Label(tr("Per Copy-and-paste"), systemImage: "doc.on.clipboard") }
                        }
                        if let pasteAnswer {
                            Button(action: pasteAnswer) { Label(tr("Antwort einsetzen"), systemImage: "arrow.down.doc") }
                        }
                    }
                    .buttonStyle(CorrectionButtonStyle(kind: .glass))
                }
                HStack(spacing: CorrectionMetrics.gap) {
                    Button { session.go(to: 0) } label: { Label(tr("Erklärungen noch einmal"), systemImage: "arrow.counterclockwise") }
                    Button(action: leave) { Label(tr("Schließen"), systemImage: "xmark") }
                }
                .buttonStyle(CorrectionButtonStyle(kind: .glass))
            }
        }
        .padding(CorrectionMetrics.inset + 4)
        .frame(maxWidth: 560)
        .background { CorrectionGlass(shape: RoundedRectangle(cornerRadius: 32, style: .continuous)) }
        .padding(CorrectionMetrics.medium)
        .frame(width: size.width, height: size.height)
    }

    private func stat(_ value: String, _ label: String, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 34, weight: .bold, design: .rounded)).foregroundStyle(color)
            Text(label).font(.footnote).foregroundStyle(Color.primary.opacity(0.75))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.07)))
        .accessibilityElement(children: .combine)
    }
}

/// The whole screen but `holes` (screen rects).
private struct TouchShield: Shape {
    var holes: [CGRect]

    func path(in rect: CGRect) -> Path {
        let whole = Path(rect.insetBy(dx: -60, dy: -60))
        guard !holes.isEmpty else { return whole }
        var cut = Path()
        for hole in holes { cut.addRect(hole) }
        return whole.subtracting(cut)
    }
}

/// A region's frame on screen, drawn by its id.
private struct RegionFrame: Identifiable {
    let id: String
    let frame: CGRect
}

/// A correct line: a soft green bar at its left and a check at its right that sweep in, a glow that fades.
private struct OkLine: View {
    @Environment(\.appLanguage) private var appLanguage
    let frame: CGRect
    let glow: Bool
    let delay: Double
    /// Shown, swept in from its first appearance when `sweep`, else there at once.
    @State private var on: Bool
    private let sweep: Bool

    init(frame: CGRect, sweep: Bool, glow: Bool, delay: Double) {
        self.frame = frame
        self.sweep = sweep
        self.glow = glow
        self.delay = delay
        _on = State(initialValue: !sweep)
    }

    private static let green = Color(red: 0.3, green: 0.82, blue: 0.48)

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Self.green.opacity(glow ? 0.16 : 0))
                .frame(width: frame.width + 12, height: frame.height + 8)
                .offset(x: frame.minX - 6, y: frame.minY - 4)
                .animation(.easeInOut(duration: glow ? 0.5 : 0.9).delay(glow ? delay : 0), value: glow)
            Capsule()
                .fill(Self.green)
                .frame(width: 3, height: max(frame.height, 8))
                .scaleEffect(x: 1, y: on ? 1 : 0.01, anchor: .top)
                .opacity(on ? 0.9 : 0)
                .offset(x: frame.minX - 9, y: frame.minY)
                .animation(.easeOut(duration: 0.45).delay(delay), value: on)
            Image(systemName: "checkmark")
                .font(.system(size: 13, weight: .heavy))
                .foregroundStyle(Self.green)
                .scaleEffect(on ? 1 : 0.4)
                .opacity(on ? 1 : 0)
                .frame(width: 18, height: 18)
                .offset(x: frame.maxX + 4, y: frame.midY - 9)
                .animation(.spring(response: 0.4, dampingFraction: 0.65).delay(delay + 0.25), value: on)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            // One turn later, so that it appears from its starting state.
            if sweep, !on { DispatchQueue.main.async { on = true } }
        }
    }
}

/// An open finding that is not in focus: a small numbered dot at its line.
private struct FindingDot: View {
    @Environment(\.appLanguage) private var appLanguage
    let number: Int
    let color: Color

    var body: some View {
        Text("\(number)")
            .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
            .foregroundStyle(.white)
            .frame(width: 17, height: 17)
            .background(Circle().fill(color.opacity(0.75)))
            .overlay(Circle().stroke(Color.white.opacity(0.6), lineWidth: 1))
    }
}

/// The mode's buttons: one height; primary in the accent colour and destructive in red with white labels, glass for
/// the rest with labels in the appearance's primary colour (white when dark, black when light).
struct CorrectionButtonStyle: ButtonStyle {
    enum Kind { case primary, glass, destructive }
    let kind: Kind
    var height: CGFloat = CorrectionMetrics.control
    /// Takes the width it is given (false: as wide as its label).
    var fill = true
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.titleAndIcon)
            .font(.body.weight(.semibold))
            .foregroundStyle(kind == .glass ? Color.primary : Color.white)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, CorrectionMetrics.medium)
            .frame(maxWidth: fill ? .infinity : nil)
            .frame(height: height)
            .background {
                switch kind {
                case .primary: Capsule().fill(AnyShapeStyle.accent())
                case .glass:
                    // On the light glass a darker shade of the same, so the label stands out as on the dark one.
                    Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.16 : 0.08))
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(scheme == .dark ? 0.18 : 0.14), lineWidth: 1))
                case .destructive: Capsule().fill(Color(red: 0.86, green: 0.2, blue: 0.2).opacity(0.85))
                }
            }
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The explanation card's content.
private struct CorrectionCardView: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var session: CorrectionSession
    /// The card's width.
    let width: CGFloat
    /// For "Auf das Blatt legen" of a sketch (CorrectionSketchView.swift).
    let controller: ReaderController

    var body: some View {
        VStack(alignment: .leading, spacing: CorrectionMetrics.medium) {
            ViewThatFits(in: .vertical) {
                text
                ScrollView { text }
            }
            buttons
        }
        .padding(CorrectionMetrics.inset)
        .foregroundStyle(Color.primary)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: CorrectionMetrics.gap) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var content: some View {
        switch session.card {
        case let .intro(id):
            if let example = session.set.example(id) {
                chapter(example.title, nil)
                Text(tr("Überblick")).font(.system(.title, design: .rounded).weight(.bold))
                if !example.summary.isEmpty { MathRichText(text: example.summary, size: bodySize).font(.title3) }
                CorrectionSketchCard(sketch: example.sketch, region: example.region, controller: controller)
                let open = example.allFindings.filter { $0.status != .fixed }
                Text(open.count == 1 ? tr("1 Stelle zum Anschauen") : tr("\(open.count) Stellen zum Anschauen"))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary.opacity(0.7))
            }
        case let .allCorrect(id):
            if let example = session.set.example(id) {
                chapter(example.title, nil)
                Label(tr("Alles richtig"), systemImage: "checkmark.seal.fill")
                    .font(.system(.largeTitle, design: .rounded).weight(.bold)).foregroundStyle(.green)
                if !example.summary.isEmpty { MathRichText(text: example.summary, size: bodySize).font(.title3) }
                CorrectionSketchCard(sketch: example.sketch, region: example.region, controller: controller)
            }
        case .finding:
            if let example = session.example, let finding = session.finding {
                chapter(example.title, example.section(of: finding.id)?.title)
                HStack(spacing: CorrectionMetrics.small) {
                    badge(finding.isError ? tr("Fehler") : tr("Hinweis"), finding.isError ? .red : .orange)
                    if finding.status == .improved { badge(tr("verbessert"), .green) }
                }
                Text(CorrectionMath.plainText(finding.headline)).font(.system(.title, design: .rounded).weight(.bold))
                if case let .article(step) = session.phase {
                    article(finding, upTo: step)
                } else {
                    MathRichText(text: finding.text, size: bodySize).font(.title3)
                    CorrectionSketchCard(sketch: finding.sketch, region: finding.region ?? example.region, controller: controller)
                }
            }
        case .end:
            EmptyView()
        }
    }

    /// The size formulas are set in, next to .title3 text.
    private var bodySize: CGFloat { UIFont.preferredFont(forTextStyle: .title3).pointSize }

    private func article(_ finding: CorrectionFinding, upTo step: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(finding.steps.prefix(step + 1).enumerated()), id: \.offset) { number, text in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(number + 1)").font(.headline.monospacedDigit())
                        .frame(width: 26, height: 26).background(Circle().fill(Color.primary.opacity(0.15)))
                    VStack(alignment: .leading, spacing: CorrectionMetrics.small) {
                        MathRichText(text: text, size: bodySize).font(.system(.title3, design: .rounded))
                        CorrectionSketchCard(sketch: finding.sketch(ofStep: number), region: finding.region, controller: controller)
                    }
                }
                .opacity(number == step ? 1 : 0.5)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private func chapter(_ title: String, _ section: String?) -> some View {
        Text(section.map { "\(title) · \($0)" } ?? title)
            .font(.footnote.weight(.semibold)).textCase(.uppercase).foregroundStyle(Color.primary.opacity(0.6))
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption.weight(.bold)).foregroundStyle(.white)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Capsule().fill(color.opacity(0.85)))
    }

    /// The actions in one row of equal widths (stacked when the card is narrow), below them back and forth filling
    /// the width, "Weiter" with the larger share.
    private var buttons: some View {
        let content = max(width - 2 * CorrectionMetrics.inset, 1)
        return VStack(spacing: CorrectionMetrics.gap) {
            if hasActions {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: CorrectionMetrics.gap) { actions }
                    VStack(spacing: CorrectionMetrics.gap) { actions }
                }
                .buttonStyle(CorrectionButtonStyle(kind: .glass))
            }
            HStack(spacing: CorrectionMetrics.gap) {
                back.frame(width: ((content - CorrectionMetrics.gap) * 0.38).rounded())
                forward
            }
        }
        .frame(width: content)
    }

    private var hasActions: Bool {
        if case .article = session.phase { return true }
        if let finding = session.finding, !finding.steps.isEmpty { return true }
        if let example = session.example, !example.isCorrect || session.finding != nil { return true }
        return false
    }

    private var back: some View {
        Button { session.back() } label: { Label(tr("Zurück"), systemImage: "chevron.left") }
            .buttonStyle(CorrectionButtonStyle(kind: .glass))
            .disabled(session.index == 0)
    }

    @ViewBuilder
    private var actions: some View {
        if case .article = session.phase {
            Button { session.phase = .card } label: { Label(tr("Schließen"), systemImage: "xmark") }
        } else {
            if let finding = session.finding, !finding.steps.isEmpty {
                Button { session.openArticle() } label: { Label(tr("Erklärung"), systemImage: "lightbulb") }
            }
            if let example = session.example, !example.isCorrect || session.finding != nil {
                Button { session.correct(example: example.id, finding: session.finding?.id) } label: {
                    Label(tr("Jetzt verbessern"), systemImage: "pencil.tip")
                }
            }
        }
    }

    @ViewBuilder
    private var forward: some View {
        if case let .article(step) = session.phase, let finding = session.finding {
            Button { session.nextStep() } label: {
                Label(step + 1 < finding.steps.count ? tr("Weiter") : tr("Fertig"), systemImage: "chevron.down")
            }
            .buttonStyle(CorrectionButtonStyle(kind: .primary))
        } else {
            Button { session.next() } label: { Label(tr("Weiter"), systemImage: "chevron.right") }
                .buttonStyle(CorrectionButtonStyle(kind: .primary))
        }
    }
}

/// The blur around the example, from UIKit so that it really blurs the page behind (a masked SwiftUI material did
/// not): a plain light UIVisualEffectView, no tint of its own (the mode dims the whole page evenly), masked (through
/// its `mask` view, the supported way) to everything but `hole`; outside the hole the mask rises smoothly over a wide
/// feather (CorrectionLayout.blurAlpha), so the page cross-fades from sharp to blurred. No hole blurs all. Takes no
/// touches.
final class CorrectionBlurView: UIView {
    private let effectView = UIVisualEffectView(effect: nil)
    private let cutout = UIView()
    private let holeView = UIImageView()
    private let strips = (0..<4).map { _ in UIView() }
    private(set) var isActive = false
    private var hole: CGRect?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        effectView.frame = bounds
        effectView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // Light around the paper-coloured sheets whatever the system's appearance.
        effectView.overrideUserInterfaceStyle = .light
        addSubview(effectView)
        for strip in strips {
            strip.backgroundColor = .black
            cutout.addSubview(strip)
        }
        cutout.addSubview(holeView)
        effectView.mask = cutout
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        cutout.frame = effectView.bounds
        layoutMask()
    }

    func setActive(_ active: Bool, animated: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            isHidden = false
            layoutMask()
        }
        let change = { self.effectView.effect = active ? UIBlurEffect(style: .light) : nil }
        guard animated else {
            change()
            isHidden = !active
            return
        }
        UIView.animate(withDuration: 0.3, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: change) { _ in
            if !self.isActive { self.isHidden = true }
        }
    }

    /// The clear part, in this view's coordinates (nil: blur everything). Cheap: five frames (a new image only when
    /// the feather's step changes).
    func setHole(_ rect: CGRect?) {
        guard rect != hole else { return }
        hole = rect
        if isActive { layoutMask() }
    }

    private func layoutMask() {
        let size = bounds.size
        guard let hole, !hole.isNull, hole.width > 1, hole.height > 1 else {
            holeView.isHidden = true
            strips[0].frame = CGRect(origin: .zero, size: size)
            for strip in strips.dropFirst() { strip.frame = .zero }
            return
        }
        let feather = CorrectionLayout.blurFeather(hole.size)
        let image = Self.holeImage(feather: feather)
        if holeView.image !== image { holeView.image = image }
        // Whole points, and the strips reach a point into the image's opaque border: no hairline between them.
        let outer = hole.insetBy(dx: -feather, dy: -feather).integral
        holeView.isHidden = false
        holeView.frame = outer
        let inner = outer.insetBy(dx: 1, dy: 1)
        strips[0].frame = CGRect(x: 0, y: 0, width: size.width, height: max(inner.minY, 0))
        strips[1].frame = CGRect(x: 0, y: inner.maxY, width: size.width, height: max(size.height - inner.maxY, 0))
        strips[2].frame = CGRect(x: 0, y: outer.minY, width: max(inner.minX, 0), height: outer.height)
        strips[3].frame = CGRect(x: inner.maxX, y: outer.minY, width: max(size.width - inner.maxX, 0), height: outer.height)
    }

    private static var holeImages: [CGFloat: UIImage] = [:]

    /// Opaque at the border, clear in a rounded rect `feather` in from it, the alpha computed per pixel from the
    /// distance to that rect (CorrectionLayout.blurAlpha); the middle 2 points stretch, where the alpha only depends
    /// on the distance across, so the stretched image has no seams.
    private static func holeImage(feather: CGFloat) -> UIImage {
        if let image = holeImages[feather] { return image }
        let radius = CorrectionLayout.blurRadius
        let cap = feather + radius + 1
        let side = cap * 2 + 2
        let scale: CGFloat = 2
        let pixels = Int(side * scale)
        let inner = CGRect(x: feather, y: feather, width: side - 2 * feather, height: side - 2 * feather)
        var image = UIImage()
        if let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: pixels * 4,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
           let data = context.data?.assumingMemoryBound(to: UInt8.self) {
            for y in 0..<pixels {
                for x in 0..<pixels {
                    let point = CGPoint(x: (CGFloat(x) + 0.5) / scale, y: (CGFloat(y) + 0.5) / scale)
                    let alpha = CorrectionLayout.blurAlpha(at: point, hole: inner, radius: radius, feather: feather)
                    let offset = (y * pixels + x) * 4
                    data[offset] = 0; data[offset + 1] = 0; data[offset + 2] = 0
                    data[offset + 3] = UInt8((alpha * 255).rounded())
                }
            }
            if let cgImage = context.makeImage() { image = UIImage(cgImage: cgImage, scale: scale, orientation: .up) }
        }
        let resizable = image.resizableImage(withCapInsets: UIEdgeInsets(top: cap, left: cap, bottom: cap, right: cap), resizingMode: .stretch)
        holeImages[feather] = resizable
        return resizable
    }
}

/// Glass for the mode's card: Liquid Glass on iOS 26, else a material. Dark enough for white type when dark; when
/// light the reader's light glass (GlassBackdrop's) for dark type.
struct CorrectionGlass<S: Shape>: View {
    @Environment(\.appLanguage) private var appLanguage
    let shape: S
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        Group {
            if dark {
                if #available(iOS 26.0, *) {
                    Color.clear.glassEffect(.regular.tint(.black.opacity(0.35)), in: shape)
                } else {
                    shape.fill(.ultraThinMaterial).overlay(shape.fill(Color.black.opacity(0.4)))
                }
            } else {
                // The reader's own light glass (and its chosen colour, if any), as on its bars.
                GlassBackdrop(shape: shape)
            }
        }
        .overlay(shape.stroke(dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08), lineWidth: 1))
        .shadow(color: .black.opacity(dark ? 0.35 : 0.15), radius: 24, y: 10)
        .allowsHitTesting(false)
    }
}

/// A short burst of confetti from both lower corners each time `trigger` grows; takes no touches.
struct ConfettiView: UIViewRepresentable {
    let trigger: Int

    final class Coordinator { var fired = 0 }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        guard trigger > context.coordinator.fired else { return }
        context.coordinator.fired = trigger
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { Self.burst(in: view) }
    }

    private static func burst(in view: UIView) {
        let size = view.bounds.size
        guard size.width > 1 else { return }
        let colors: [UIColor] = [.systemGreen, .systemYellow, .systemPink, .systemBlue, .systemOrange, .systemPurple]
        for (corner, angle) in [(CGPoint(x: 0, y: size.height), -CGFloat.pi / 3), (CGPoint(x: size.width, y: size.height), -2 * CGFloat.pi / 3)] {
            let emitter = CAEmitterLayer()
            emitter.emitterPosition = corner
            emitter.emitterShape = .point
            emitter.emitterCells = colors.map { color in
                let cell = CAEmitterCell()
                cell.contents = confettiImage(color)
                cell.birthRate = 28
                cell.lifetime = 3.5
                cell.velocity = 900
                cell.velocityRange = 300
                cell.emissionLongitude = angle
                cell.emissionRange = .pi / 9
                cell.yAcceleration = 700
                cell.spin = 4
                cell.spinRange = 8
                cell.scale = 0.9
                cell.scaleRange = 0.4
                cell.alphaSpeed = -0.25
                return cell
            }
            emitter.beginTime = CACurrentMediaTime()
            view.layer.addSublayer(emitter)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { emitter.birthRate = 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { emitter.removeFromSuperlayer() }
        }
    }

    private static func confettiImage(_ color: UIColor) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: CGSize(width: 10, height: 6), format: format).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 10, height: 6))
        }.cgImage
    }
}

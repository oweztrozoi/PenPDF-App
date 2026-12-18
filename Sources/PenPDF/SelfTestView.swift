import PencilKit
import SwiftUI
import UIKit

//  Einstellungen › Ablage › Selbsttest: "Alle Tests starten" runs SelfTestDevice's steps (each in a temporary folder of
//  its own: the real library, settings, clipboard and Drive stay untouched), shows each step as it finishes and copies
//  the result as text. "Beispieldokument öffnen" lays a document of test data into the real library — two sheets,
//  handwriting, an animated sticker, a correction put in — and opens it, to look at what only the eye can judge;
//  "Beispieldokument entfernen" deletes it again.

struct SelfTestView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    /// Closes the whole settings sheet (the reader opens beneath it).
    let closeSettings: () -> Void

    @State private var results: [SelfTestResult] = []
    @State private var running = false
    @State private var copied = false
    @State private var sampleBusy = false
    @State private var sampleProblem: String?
    @State private var diagnosis: [String] = []

    private let steps = SelfTestDevice.steps

    private var groups: [String] {
        var seen: [String] = []
        for step in steps where !seen.contains(step.group) { seen.append(step.group) }
        return seen
    }

    private var samples: [Doc] { SelfTestSampleDocument.existing(in: library) }

    var body: some View {
        Form {
            Section {
                Button {
                    Task { await runAll() }
                } label: {
                    HStack {
                        Label(running ? "Tests laufen …" : "Alle Tests starten", systemImage: "checklist")
                        Spacer()
                        if running { ProgressView() }
                    }
                }
                .disabled(running)
                if !results.isEmpty, !running {
                    let counts = SelfTestReport.counts(results)
                    Label(SelfTestReport.headline(results), systemImage: counts.failed == 0 ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(counts.failed == 0 ? AnyShapeStyle(.green) : AnyShapeStyle(.orange))
                    Button {
                        UIPasteboard.general.string = SelfTestReport.text(results, environment: SelfTestDevice.environment,
                                                                            appendix: [("Sticker-Diagnose", diagnosis)])
                        ClipboardWatcher.markSeen()
                        copied = true
                    } label: {
                        Label(copied ? "Ergebnis kopiert" : "Ergebnis kopieren", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                }
            } footer: {
                Text("Spielt Abläufe mit dem Code der App auf diesem iPad durch: Ablage, Schreiben und Export, Vorlagen, Korrekturmodus, Sticker, Timer. Jeder Test arbeitet in einem eigenen, vorübergehenden Ordner mit eigenen Einstellungen – deine Ablage, deine Einstellungen, die Zwischenablage und Google Drive bleiben unberührt. Was eine Anmeldung oder einen API-Schlüssel braucht, wird übersprungen. „Ergebnis kopieren“ legt den Bericht mit App-Version, iPadOS und Gerät in die Zwischenablage, zum Weiterschicken.")
            }
            if !results.isEmpty || running {
                ForEach(groups, id: \.self) { group in
                    Section(group) {
                        ForEach(steps.filter { $0.group == group }, id: \.id) { step in
                            row(step, result: results.first { $0.id == step.id })
                        }
                    }
                }
            }
            if !diagnosis.isEmpty {
                Section {
                    ForEach(Array(diagnosis.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.footnote).textSelection(.enabled)
                    }
                } header: {
                    Text("Sticker-Diagnose")
                } footer: {
                    Text("Nur gelesen, nichts verändert: deine Stickerpakete, ihre Animationen, die Schalter fürs Abspielen und der Stickerordner des zuletzt geöffneten Dokuments. Steht mit im kopierten Ergebnis.")
                }
            }
            Section {
                Button {
                    Task { await openSample() }
                } label: {
                    HStack {
                        Label("Beispieldokument öffnen", systemImage: "doc.richtext")
                        Spacer()
                        if sampleBusy { ProgressView() }
                    }
                }
                .disabled(sampleBusy)
                if !samples.isEmpty {
                    Button(role: .destructive) {
                        Task { await removeSample() }
                    } label: {
                        Label("Beispieldokument entfernen", systemImage: "trash")
                    }
                    .disabled(sampleBusy)
                }
                if let sampleProblem {
                    Text(sampleProblem).font(.footnote).foregroundStyle(.orange)
                }
            } header: {
                Text("Zum Ansehen")
            } footer: {
                Text("Legt „\(SelfTestSample.documentName)“ in die Bibliothek – zwei karierte Blätter mit Handschrift, einem animierten Sticker und einer fertig eingesetzten Beispielkorrektur (ohne KI) – und öffnet es. Es sind Testdaten; „Beispieldokument entfernen“ löscht es wieder ganz. Bist du angemeldet, wird es wie jedes Dokument mit Drive abgeglichen, bis du es entfernst.")
            }
            Section("Darauf achten") {
                ForEach(Array(Self.lookFor.enumerated()), id: \.offset) { _, item in
                    Label {
                        Text(item.text)
                    } icon: {
                        Image(systemName: item.icon).foregroundStyle(AnyShapeStyle.accent())
                    }
                }
            }
        }
        .navigationTitle("Selbsttest")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ step: SelfTestStep, result: SelfTestResult?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Group {
                switch result?.outcome {
                case .passed?: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed?: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                case .skipped?: Image(systemName: "minus.circle").foregroundStyle(.secondary)
                case nil: Image(systemName: "circle.dotted").foregroundStyle(.tertiary)
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title)
                if let result, let detail = SelfTestReport.detail(result.outcome) {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(Self.failed(result) ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        .textSelection(.enabled)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private static func failed(_ result: SelfTestResult) -> Bool {
        if case .failed = result.outcome { return true }
        return false
    }

    private func runAll() async {
        running = true
        copied = false
        results = []
        // Let the list show its empty rows first.
        await Task.yield()
        _ = await SelfTestDevice.run { _, result in results.append(result) }
        diagnosis = SelfTestStickers.diagnosis(library: library)
        running = false
        UINotificationFeedbackGenerator().notificationOccurred(SelfTestReport.counts(results).failed == 0 ? .success : .warning)
    }

    private func openSample() async {
        sampleBusy = true
        sampleProblem = nil
        defer { sampleBusy = false }
        do {
            await SelfTestSampleDocument.remove(model: model, library: library)
            let doc = try await SelfTestSampleDocument.create(model: model, library: library)
            closeSettings()
            // Let the sheet go before the reader comes up.
            try? await Task.sleep(nanoseconds: 450_000_000)
            model.openRequest = doc.id
        } catch {
            sampleProblem = "Das Beispieldokument ließ sich nicht anlegen: \(SelfTestRunner.describe(error))"
        }
    }

    private func removeSample() async {
        sampleBusy = true
        defer { sampleBusy = false }
        await SelfTestSampleDocument.remove(model: model, library: library)
    }

    /// What to look at in the sample document.
    static let lookFor: [(icon: String, text: String)] = [
        ("photo", "In der Bibliothek: die Kachel „\(SelfTestSample.documentName)“ zeigt im Vorschaubild die Handschrift, darunter „Nur auf diesem iPad“ (ohne Anmeldung)."),
        ("sparkles", "Auf Blatt 1 unten rechts wechselt der runde Sticker laufend die Farbe (rot, orange, gelb, grün). Mit „Bewegung reduzieren“ oder ausgeschalteten animierten Stickern steht er still."),
        ("scope", "Im Korrekturmenü steht „Korrektur fortsetzen“: der Modus beginnt bei Aufgabe 1, nur sie ist scharf, der Rest des Blatts verschwommen, die rote Markierung liegt über „2x = 10“."),
        ("function", "Bei „Erklärung“ kommen drei Schritte nacheinander; Formeln wie 4/2 stehen als echter Bruch, nicht als „\\frac“."),
        ("arrow.down.doc", "„Weiter“ führt über Aufgabe 2 (grün, richtig) zu Aufgabe 3 auf Blatt 2; der Blick wandert mit, auf Blatt 2 ist nur Aufgabe 3 scharf."),
        ("scribble.variable", "Aufgabe 3: die Skizze (rote Gerade) ist auf der Karte zu sehen. „Auf das Blatt legen“ legt sie neben die Stelle, nicht unter die Karte oder über die Handschrift; „Vom Blatt entfernen“ nimmt sie wieder weg."),
        ("arrow.uturn.backward", "Den Modus verlassen und wieder öffnen: es geht an derselben Karte weiter."),
        ("square.and.arrow.up", "Als PDF teilen oder exportieren: Handschrift und Sticker sind im PDF, der Sticker als stehendes Bild."),
    ]
}

/// The sample document of "Beispieldokument öffnen" (SelfTestSample.swift): a PDF of two squared A4 pages with the
/// tasks printed, the notes as the reader writes them (layout.json, ink.drawing, the sticker's files), the correction
/// put in (review.json, feedback.json) — taken into the library as a new document is.
@MainActor
enum SelfTestSampleDocument {
    static func existing(in library: Library) -> [Doc] {
        library.docs.filter { $0.name.hasPrefix(SelfTestSample.documentName) }
    }

    static func create(model: AppModel, library: Library) async throws -> Doc {
        let incoming = library.store.incomingURL
        try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
        let staged = incoming.appendingPathComponent(UUID().uuidString + ".pdf")
        try pdf().write(to: staged, options: .atomic)
        let doc = try await model.importStaged(staged, name: SelfTestSample.documentName + ".pdf", fallback: SelfTestSample.documentName,
                                               origin: .created)
        let directory = library.files(for: doc.id).dir
        let size = SelfTestDevice.a4
        var layout = SelfTestSample.layout(ids: [UUID().uuidString, UUID().uuidString], pageSize: { _ in size })
        // The animated sticker: through a sticker store of its own, as a picked sticker comes into a document.
        let packs = StickerStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("PenPDF-Selbsttest-Sticker-\(UUID().uuidString)", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: packs.directory) }
        if let gif = SelfTestDevice.gif(SelfTestDevice.gifColors, delays: [0.35, 0.35, 0.35, 0.35], size: 160),
           let still = StickerImport.normalizedPNG(gif), let animation = StickerImport.animatedGIF(gif) {
            let name = try packs.add(still, toPack: StickerStore.ownPack, name: "Eigene", notify: false, animation: animation)
            _ = try ReaderStickerFiles.store(still, in: directory, packs: packs)
            layout.sheets[0].stickers = [ReaderSticker(id: UUID().uuidString, image: name, x: 0.8, y: 1.12, width: 0.16, height: 0.16)]
        }
        let geometry = ReaderGeometry(layout: layout, pageSize: { _ in size })
        let drawing = SelfTestDevice.drawing(SelfTestSample.strokes(geometry: geometry))
        guard ReaderStorage(directory: directory).writeNow(layout: layout, drawing: drawing, pageCount: 2, pageSizes: [size, size]) else {
            throw PDFExport.ExportError.cannotWrite
        }
        // The answer as "Antwort einsetzen" puts it in: marks and regions on the sheets, the round in the history.
        guard let placed = try SelfTestSample.place(SelfTestSample.answer, layout: layout, geometry: geometry,
                                                    path: directory.standardizedFileURL.path),
              let review = ReaderReviewStore.encode(ReaderReviewState(visible: false, marks: placed.marks, regions: placed.regions)) else {
            throw PDFExport.ExportError.notesUnreadable
        }
        try review.write(to: ReaderReviewStore.url(in: directory), options: .atomic)
        ReviewHistory.save([placed.round], to: directory)
        model.markChanged(doc.id)
        library.saveNow()
        model.refreshThumbnail(for: doc.id)
        return library.doc(doc.id) ?? doc
    }

    /// Deletes every sample document for good (with its own files in Drive, if it got there).
    static func remove(model: AppModel, library: Library) async {
        let docs = existing(in: library)
        guard !docs.isEmpty else { return }
        for doc in docs { model.moveToTrash(doc) }
        let trashed = docs.compactMap { library.trashed($0.id) }
        await model.deleteForGood(trashed, alsoDriveCopy: true)
    }

    /// Two squared A4 pages with the tasks printed on them.
    static func pdf() -> Data {
        let size = SelfTestDevice.a4
        let spec = TemplateOptions.builtIn(.grid).spec
        let grid = TemplateDrawing.cached(spec: spec, width: Double(size.width), height: Double(size.height))
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size))
        return renderer.pdfData { context in
            for sheet in 0..<2 {
                context.beginPage()
                let cg = context.cgContext
                cg.setFillColor(UIColor.white.cgColor)
                cg.fill(CGRect(origin: .zero, size: size))
                TemplatePainter.draw(grid, in: cg, clip: CGRect(origin: .zero, size: size))
                for line in SelfTestSample.printed where line.sheet == sheet {
                    let font = line.bold ? UIFont.systemFont(ofSize: 13, weight: .semibold) : UIFont.systemFont(ofSize: 9)
                    let color = line.bold ? UIColor.black : UIColor.darkGray
                    let box = CGRect(x: 40, y: line.y / 1000 * size.height - font.lineHeight / 2, width: size.width - 80, height: font.lineHeight * 2.2)
                    (line.text as NSString).draw(with: box, options: [.usesLineFragmentOrigin],
                                                 attributes: [.font: font, .foregroundColor: color], context: nil)
                }
            }
        }
    }
}

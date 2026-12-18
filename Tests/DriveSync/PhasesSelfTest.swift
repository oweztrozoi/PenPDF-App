import Foundation

//  The self test ("selftest"): the runner (passed, failed with every reason, skipped, a thrown error, what needs Google
//  or a key not run at all, the folders gone afterwards), the text for "Ergebnis kopieren", and every step that needs
//  Foundation only (SelfTestLogic.swift) passing here, off the device — so a failure on the iPad points at the device.

@MainActor
func phaseSelfTest() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    func makePDF(_ pages: Int) throws -> Data { Data("%PDF-1.4\n% \(pages) Seiten \(UUID().uuidString)\n%%EOF\n".utf8) }
    let validate: (URL) -> Bool = { url in (try? Data(contentsOf: url))?.starts(with: Data("%PDF-".utf8)) ?? false }

    // MARK: The runner
    struct Boom: LocalizedError { var errorDescription: String? { "Bumm" } }
    var folders: [URL] = []
    var ran: [String] = []
    let steps = [
        SelfTestStep(id: "gut", group: "G", title: "Gut", run: { context, probe in
            folders.append(context.folder)
            ran.append("gut")
            context.defaults.set(1, forKey: "x")
            probe.expect(FileManager.default.fileExists(atPath: context.folder.path), "folder there")
        }),
        SelfTestStep(id: "schlecht", group: "G", title: "Schlecht", run: { _, probe in
            ran.append("schlecht")
            probe.expect(false, "erstens")
            probe.expect(true, "nie")
            probe.expect(false, "zweitens")
        }),
        SelfTestStep(id: "stopp", group: "G", title: "Stopp", run: { _, probe in
            let _: Int = try probe.require(nil, "fehlt")
            ran.append("nach dem Stopp")
        }),
        SelfTestStep(id: "wurf", group: "G", title: "Wurf", run: { _, probe in
            probe.expect(false, "vorher")
            throw Boom()
        }),
        SelfTestStep(id: "aus", group: "G", title: "Aus", run: { _, _ in throw SelfTestSkip("geht hier nicht") }),
        SelfTestStep(id: "netz", group: "N", title: "Netz", needs: .signIn, run: { _, _ in ran.append("netz") }),
        SelfTestStep(id: "schluessel", group: "N", title: "Schlüssel", needs: .apiKey, run: { _, _ in ran.append("schluessel") }),
        SelfTestStep(id: "defaults", group: "G", title: "Eigene Einstellungen", run: { context, probe in
            probe.expect(context.defaults.object(forKey: "x") == nil, "a step's defaults are its own")
        }),
    ]
    var heard: [Int] = []
    let results = await SelfTestRunner.run(steps, base: base, makePDF: makePDF, validatePDF: validate) { index, _ in heard.append(index) }
    check(results.map(\.outcome) == [.passed, .failed("erstens; zweitens"), .failed("fehlt"), .failed("vorher; Fehler: Bumm"),
                                     .skipped("geht hier nicht"), .skipped("braucht Anmeldung"), .skipped("braucht API-Schlüssel"), .passed],
          "outcomes: \(results.map(\.outcome))")
    check(ran == ["gut", "schlecht"], "a stopped step stops, steps needing Google or a key never run (\(ran))")
    check(heard == Array(0..<steps.count), "progress for every step in order")
    check(results[1].checks == 3, "the checks are counted")
    check(folders.count == 1 && !FileManager.default.fileExists(atPath: folders[0].path)
          && (try? FileManager.default.contentsOfDirectory(atPath: base.path))?.isEmpty == true, "nothing is left behind")

    // MARK: The text
    check(SelfTestReport.headline(results) == "3 von 5 fehlgeschlagen, 3 übersprungen", "headline: \(SelfTestReport.headline(results))")
    let passing = [results[0], results[7]]
    check(SelfTestReport.headline(passing) == "Alle 2 Tests bestanden", "headline when all pass")
    let environment = SelfTestEnvironment(appVersion: "1.0.1 (7)", system: "iPadOS 26.1", device: "iPad16,3",
                                          date: Date(timeIntervalSince1970: 1_800_000_000))
    let text = SelfTestReport.text(results, environment: environment)
    let lines = text.components(separatedBy: "\n")
    check(lines.first == "PenPDF-Selbsttest" && lines[1].hasPrefix("App 1.0.1 (7) · iPadOS 26.1 · iPad16,3 · 15.01.2027"),
          "the text names app, system, device and date (\(lines.prefix(2)))")
    check(lines.contains("✓ G · Gut") && lines.contains("✗ G · Schlecht: erstens; zweitens") && lines.contains("✗ G · Wurf: vorher; Fehler: Bumm")
          && lines.contains("– N · Netz: übersprungen (braucht Anmeldung)"), "every step with its reason:\n\(text)")

    check(SelfTestReport.text(passing, environment: environment, appendix: [("Sticker-Diagnose", ["a", "b"]), ("Leer", [])])
            .hasSuffix("✓ G · Eigene Einstellungen\n\nSticker-Diagnose\na\nb"), "the diagnosis goes below the steps, an empty part not at all")

    // MARK: The steps that need Foundation only, as on the device
    let all = SelfTestLogic.steps + SelfTestLogic.networkSteps
    check(Set(all.map(\.id)).count == all.count, "the step ids are unique")
    let real = await SelfTestRunner.run(all, base: base, makePDF: makePDF, validatePDF: validate)
    for result in real {
        check(result.outcome == .passed || result.id.hasPrefix("drive") || result.id.hasPrefix("claude"),
              "\(result.group) · \(result.title): \(SelfTestReport.detail(result.outcome) ?? "")")
    }
    check(real.filter { if case .skipped = $0.outcome { return true } else { return false } }.count == 3, "the network steps are skipped")

    // MARK: The sample's handwriting lies under the answer's boxes
    let layout = SelfTestSample.layout()
    let geometry = ReaderGeometry(layout: layout, pageSize: { _ in ReaderLayoutMetrics.a4 })
    let placed = try SelfTestSample.place(SelfTestSample.answer, layout: layout, geometry: geometry, path: SelfTestLogic.path)!
    let strokes = SelfTestSample.strokes(geometry: geometry)
    func layoutRect(_ region: CorrectionRegion) -> CGRect {
        let index = layout.sheets.firstIndex { $0.id == region.sheetID }!
        return region.rect.offsetBy(dx: geometry.frames[index].frame.minX, dy: geometry.frames[index].frame.minY)
    }
    let errors = placed.set.examples.flatMap(\.allFindings).filter(\.isError).compactMap(\.region)
        .compactMap { id in placed.regions.first { $0.id == id } }.map(layoutRect)
    check(errors.count == 3 && errors.allSatisfy { box in strokes.contains { $0.contains { box.contains($0) } } },
          "every error's box lies over handwriting")
    check(strokes.allSatisfy { stroke in stroke.allSatisfy { point in geometry.frames.contains { $0.frame.contains(point) } } },
          "all handwriting lies on the sheets")
}

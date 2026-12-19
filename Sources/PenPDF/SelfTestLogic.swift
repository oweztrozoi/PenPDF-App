import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

//  The self test's steps that need Foundation only (SelfTestCore.swift): the library in a folder of its own, the
//  correction mode's way from a pasted answer to the cards, the sticker packs as zips, the exam timer, the app icon's
//  colour, the start journal. They run on the device and in Tests/DriveSync (phase "selftest") alike; what needs
//  UIKit, PencilKit, PDFKit or ImageIO is in SelfTestDevice.swift.

enum SelfTestLogic {
    static let library = "Ablage"
    static let correction = "Korrekturmodus"
    static let stickers = "Sticker"
    static let various = "Timer & Symbol"
    static let network = "Netz"

    static var steps: [SelfTestStep] {
        [
            SelfTestStep(id: "ablage-index", group: library, title: "Bibliothek anlegen, Index schreiben und neu laden", run: libraryIndex),
            SelfTestStep(id: "ablage-import", group: library, title: "PDF importieren, Doppeltes erkennen, „Nur auf diesem iPad“", run: libraryImport),
            SelfTestStep(id: "ablage-ordner", group: library, title: "Ordner anlegen, Dokument hinein, umbenennen", run: libraryFolders),
            SelfTestStep(id: "ablage-papierkorb", group: library, title: "Papierkorb und Löschvermerke", run: libraryTrash),
            SelfTestStep(id: "ablage-protokoll", group: library, title: "Startprotokoll schreibt eine Zeile", run: launchJournal),
            SelfTestStep(id: "korrektur-einsetzen", group: correction, title: "Beispielantwort einsetzen (Code, zwei Blätter)", run: correctionPaste),
            SelfTestStep(id: "korrektur-karten", group: correction, title: "Aufgaben, Befunde und Schritte", run: correctionCards),
            SelfTestStep(id: "korrektur-nachkontrolle", group: correction, title: "Nachkontrolle einer Aufgabe", run: correctionRecheck),
            SelfTestStep(id: "korrektur-kaputt", group: correction, title: "Kaputter Block ergibt eine Meldung", run: correctionBroken),
            SelfTestStep(id: "korrektur-bindung", group: correction, title: "Antwort gehört zu Dokument, Code und Runde", run: correctionBinding),
            SelfTestStep(id: "korrektur-skizze-platz", group: correction, title: "Skizze neben ihrer Stelle platzieren", run: sketchPlacement),
            SelfTestStep(id: "sticker-zip", group: stickers, title: "Stickerpaket als ZIP schreiben und lesen", run: stickerZip),
            SelfTestStep(id: "timer", group: various, title: "Prüfungstimer: Hinweise, Pause, Neustart", run: examTimer),
            SelfTestStep(id: "appsymbol-logik", group: various, title: "App-Symbol zur Akzentfarbe", run: appIconLogic),
        ]
    }

    /// What needs Google or a key: shown as skipped.
    static var networkSteps: [SelfTestStep] {
        [
            SelfTestStep(id: "drive-sync", group: network, title: "Abgleich mit Google Drive", needs: .signIn, run: { _, _ in }),
            SelfTestStep(id: "drive-sticker", group: network, title: "Stickerpakete in Drive sichern", needs: .signIn, run: { _, _ in }),
            SelfTestStep(id: "claude-api", group: network, title: "Korrektur und Transkript über die Claude-API", needs: .apiKey, run: { _, _ in }),
        ]
    }

    // MARK: Library

    @MainActor
    static func newLibrary(_ context: SelfTestContext, now: @escaping () -> Date = Date.init) -> Library {
        Library(root: context.folder.appendingPathComponent("Ablage", isDirectory: true), defaults: context.defaults, now: now)
    }

    /// Takes a PDF in as the app does (staged, checked, duplicates looked for, adopted).
    @MainActor
    static func importPDF(_ data: Data, name: String, into library: Library, context: SelfTestContext) throws -> Library.ImportResult {
        let source = context.folder.appendingPathComponent("\(UUID().uuidString).pdf")
        try data.write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let staged = try ImportLogic.stage(source, in: library.store.incomingURL)
        let prepared = try ImportLogic.prepare(staged: staged, name: name, validate: { context.validatePDF($0) ? nil : .notAPDF(name) })
        let found = ImportLogic.duplicate(of: prepared.content, among: library.knownOriginals())
        library.remember(found.learned)
        return try library.adopt(prepared, duplicate: found.id, fallback: "Importiert", origin: .imported)
    }

    @MainActor
    static func libraryIndex(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let library = newLibrary(context)
        probe.expect(library.docs.isEmpty && !library.readOnly, "eine neue Bibliothek ist leer und beschreibbar")
        var doc = Doc(name: "Selbsttest Skript", driveFileID: "selbsttest-\(UUID().uuidString)", driveParentID: nil)
        doc.lastPage = 3
        doc = library.add(doc, origin: .restored)
        library.saveNow()
        library.flush()
        probe.expect(library.saveFailure == nil, "Index geschrieben (\(library.saveFailure ?? ""))")
        let again = newLibrary(context)
        let read = try probe.require(again.doc(doc.id), "nach dem Neuladen ist das Dokument wieder da")
        probe.expect(read.name == doc.name && read.lastPage == 3 && read.driveFileID == doc.driveFileID,
                     "Name, Seite und Drive-ID kommen unverändert zurück")
        probe.expect(again.store.identity().id == library.store.identity().id, "die Ablage behält ihre ID")
    }

    @MainActor
    static func libraryImport(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let library = newLibrary(context)
        let pdf = try context.makePDF(2)
        let first = try importPDF(pdf, name: "Übungsblatt 3.pdf", into: library, context: context)
        guard case let .added(doc) = first else {
            probe.expect(false, "ein neues PDF wird ein neues Dokument (\(first))")
            return
        }
        probe.expect(doc.name == "Übungsblatt 3", "der Name kommt aus dem Dateinamen (\(doc.name))")
        probe.expect(library.hasOriginal(doc.id), "das Original liegt in der Ablage")
        let stored = (try? Data(contentsOf: library.files(for: doc.id).original)) ?? Data()
        probe.expect(stored == pdf, "das Original ist Byte für Byte das importierte PDF")
        probe.expect(doc.driveFileID.hasPrefix("local-") && doc.originalPending == true, "ohne Drive: wartet auf den Upload")
        probe.expect(doc.onlyOnThisDevice && TileStatus(doc).text(relative: { _ in "" }) == tr("Nur auf diesem iPad"),
                     "die Kachel sagt „Nur auf diesem iPad“")
        let second = try importPDF(pdf, name: "Kopie.pdf", into: library, context: context)
        probe.expect(second == .existing(library.doc(doc.id) ?? doc) || second.doc.id == doc.id, "dasselbe PDF noch einmal: kein zweites Dokument")
        probe.expect(library.docs.count == 1, "genau ein Dokument (\(library.docs.count))")
        let other = try importPDF(try context.makePDF(1), name: "Übungsblatt 3.pdf", into: library, context: context)
        probe.expect(other.doc.id != doc.id && other.doc.name == "Übungsblatt 3 (2)", "ein anderes PDF gleichen Namens heißt „… (2)“ (\(other.doc.name))")
        do {
            _ = try importPDF(Data("kein PDF".utf8), name: "falsch.pdf", into: library, context: context)
            probe.expect(false, "eine Datei ohne PDF-Kopf wird abgelehnt")
        } catch {
            probe.expect(error is ImportProblem, "eine Datei ohne PDF-Kopf wird mit einer Meldung abgelehnt")
        }
        library.saveNow()
        probe.expect(newLibrary(context).docs.count == 2, "nach dem Neuladen zwei Dokumente")
    }

    @MainActor
    static func libraryFolders(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let library = newLibrary(context)
        let doc = library.add(Doc(name: "Mitschrift", driveFileID: "selbsttest-\(UUID().uuidString)", driveParentID: nil), origin: .restored)
        let made = try library.createFolder(named: "Mathe", in: [])
        let inner = try library.createFolder(named: "Übungen", in: made)
        probe.expect(made == ["Mathe"] && inner == ["Mathe", "Übungen"], "Ordner und Unterordner angelegt (\(inner))")
        probe.expect((try? library.createFolder(named: "mathe", in: [])) == nil, "derselbe Name noch einmal wird abgelehnt")
        _ = library.moveDocuments([doc.id], to: inner)
        probe.expect(library.doc(doc.id)?.folder == inner, "das Dokument liegt im Unterordner")
        _ = try library.renameFolder(["Mathe"], to: "Analysis")
        probe.expect(library.doc(doc.id)?.folder == ["Analysis", "Übungen"], "umbenannt: das Dokument geht mit (\(library.doc(doc.id)?.folder ?? []))")
        library.saveNow()
        let again = newLibrary(context)
        probe.expect(again.folders.contains(["Analysis", "Übungen"]) && !again.folders.contains(["Mathe"]),
                     "nach dem Neuladen stehen die Ordner, wie sie jetzt heißen")
        probe.expect(again.doc(doc.id)?.folder == ["Analysis", "Übungen"], "nach dem Neuladen liegt das Dokument im Ordner")
        _ = again.deleteFolder(["Analysis"])
        probe.expect(!again.folders.contains { $0.first == "Analysis" } && again.doc(doc.id) != nil && again.doc(doc.id)?.folder?.first != "Analysis", "Ordner gelöscht: das Dokument bleibt in der Bibliothek (\(again.folders), \(again.doc(doc.id)?.folder ?? ["–"]))")
    }

    @MainActor
    static func libraryTrash(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let library = newLibrary(context, now: { clock })
        let driveID = "selbsttest-drive-\(UUID().uuidString)"
        let doc = library.add(Doc(name: "Altes Blatt", driveFileID: driveID, driveParentID: nil), origin: .restored)
        let local = library.add(Doc(name: "Nur hier", driveFileID: "local-\(UUID().uuidString)", driveParentID: nil), origin: .created)
        _ = try library.prepareFiles(for: doc.id)
        library.moveToTrash(doc.id)
        probe.expect(library.doc(doc.id) == nil && library.trashed(doc.id) != nil, "in den Papierkorb gelegt")
        probe.expect(library.trashed(doc.id).map { library.daysLeft($0) } == 30, "30 Tage bis zum Löschen")
        library.restoreFromTrash(doc.id)
        probe.expect(library.doc(doc.id) != nil && library.trash.isEmpty, "wiederhergestellt")
        library.moveToTrash(doc.id)
        library.moveToTrash(local.id)
        library.deleteForGood([doc.id, local.id])
        probe.expect(library.trash.isEmpty && library.doc(doc.id) == nil, "endgültig gelöscht")
        probe.expect(!FileManager.default.fileExists(atPath: library.files(for: doc.id).dir.path), "sein Ordner ist weg")
        probe.expect(library.isGone(driveFileID: driveID), "ein Löschvermerk für die Drive-Datei bleibt")
        probe.expect(library.removedDocuments.contains { $0.driveFileID == driveID }
                     && !library.removedDocuments.contains { $0.driveFileID.hasPrefix("local-") },
                     "der Vermerk geht an andere Geräte, nur für Dateien in Drive")
        clock = clock.addingTimeInterval(3600)
        library.saveNow()
        let again = newLibrary(context, now: { clock })
        probe.expect(again.isGone(driveFileID: driveID), "nach dem Neuladen gilt der Löschvermerk noch")
        // Expired after 30 days.
        let late = again.add(Doc(name: "Abgelaufen", driveFileID: "selbsttest-\(UUID().uuidString)", driveParentID: nil), origin: .restored)
        again.moveToTrash(late.id)
        clock = clock.addingTimeInterval(31 * 86_400)
        probe.expect(again.purgeExpired() == [late.id], "nach 30 Tagen wird der Papierkorb geleert")
    }

    @MainActor
    static func launchJournal(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let library = newLibrary(context)
        let root = library.store.root
        let before = LaunchJournal.read(in: root)
        let line = LaunchJournal.line(.init(date: Date(), libraryID: library.store.identity().id, home: "/selbsttest", bundle: "PenPDF.app",
                                            environment: ["LC_TEST": "1", "SECRET": "x"], signedIn: false, documents: 2, localOnly: 1,
                                            trash: 0, orphans: 0, report: library.report))
        LaunchJournal.append(line, in: root)
        let lines = LaunchJournal.read(in: root).split(separator: "\n").map(String.init)
        probe.expect(lines.count == before.split(separator: "\n").count + 1, "genau eine Zeile dazu")
        let last = lines.last ?? ""
        probe.expect(last.contains(" Start") && last.contains("nicht angemeldet") && last.contains("1 nur hier"), "die Zeile nennt Start, Anmeldung, Dokumente")
        probe.expect(last.contains("LC_TEST=1") && !last.contains("SECRET"), "nur LiveContainer-Variablen, keine anderen")
        for index in 0..<(LaunchJournal.maxLines + 5) { LaunchJournal.append("Zeile \(index)", in: root) }
        probe.expect(LaunchJournal.read(in: root).split(separator: "\n").count == LaunchJournal.maxLines, "höchstens \(LaunchJournal.maxLines) Zeilen")
    }

    // MARK: Correction mode

    static let path = "/selbsttest/dokument"

    /// The sample answer on two A4 sheets "A" and "B".
    static func sample() throws -> (layout: ReaderLayout, geometry: ReaderGeometry, placed: SelfTestSample.Placed?) {
        let layout = SelfTestSample.layout()
        let geometry = ReaderGeometry(layout: layout, pageSize: { _ in ReaderLayoutMetrics.a4 })
        return (layout, geometry, try SelfTestSample.place(SelfTestSample.answer, layout: layout, geometry: geometry, path: path))
    }

    @MainActor
    static func correctionPaste(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let waiting = ["review": ClipboardAnswer.Waiting(code: SelfTestSample.code, since: Date())]
        probe.expect(ClipboardAnswer.verdict(SelfTestSample.answer, waiting: waiting) == .answer("review"), "die Antwort trägt den Code der Anfrage")
        probe.expect(ClipboardAnswer.verdict("Antwort ohne Code", waiting: waiting) == .noCode, "eine Antwort ohne Code wird nicht von selbst genommen")
        let request = "Bitte korrigieren." + ClipboardAnswer.promptSuffix(SelfTestSample.code)
        probe.expect(ClipboardAnswer.verdict(request, waiting: waiting) == .ownRequest, "die eigene Anfrage ist nie ihre Antwort")
        let (_, _, placed) = try sample()
        let answer = try probe.require(placed, "die Antwort hat einen lesbaren Korrekturblock")
        probe.expect(answer.result.correction?.code == SelfTestSample.code, "der Code im Block wird gelesen")
        probe.expect(answer.set.examples.count == 3, "drei Aufgaben (\(answer.set.examples.count))")
        let sheet = Dictionary(answer.regions.map { ($0.id, $0.sheetID) }, uniquingKeysWith: { a, _ in a })
        let sheets = answer.set.examples.map { sheet[$0.region] ?? "?" }
        probe.expect(sheets == ["A", "A", "B"], "Aufgaben 1 und 2 auf Blatt A, Aufgabe 3 auf Blatt B (\(sheets))")
        probe.expect(answer.set.examples.allSatisfy { example in example.allFindings.allSatisfy { $0.region.map { sheet[$0] } == sheet[example.region] } },
                     "jeder Befund liegt auf dem Blatt seiner Aufgabe")
        probe.expect(answer.marks.count == answer.result.marks.count && answer.marks.count == 5, "fünf Markierungen auf den Blättern (\(answer.marks.count))")
        probe.expect(answer.result.feedback.hasPrefix("Drei Aufgaben"), "der Text vor dem Block wird das Feedback")
        probe.expect(answer.set.example("b3")?.sketch?.caption?.contains("$y = 2x + 1$") == true, "Aufgabe 3 hat ihre Skizze mit Beschriftung")
        // Round trip through feedback.json.
        ReviewHistory.save([answer.round], to: context.folder)
        let rounds = ReviewHistory.load(from: context.folder)
        probe.expect(rounds.count == 1 && rounds[0].correction == answer.set, "feedback.json schreibt und liest die Runde unverändert")
        let state = ReaderReviewState(visible: false, marks: answer.marks, regions: answer.regions)
        probe.expect(ReaderReviewStore.encode(state).flatMap(ReaderReviewStore.decode) == state, "review.json schreibt und liest Markierungen und Bereiche")
    }

    @MainActor
    static func correctionCards(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let answer = try probe.require(try sample().placed, "die Antwort ist lesbar")
        let set = answer.set
        let summary = CorrectionFlow.summary(set)
        probe.expect(summary == .init(examples: 3, correct: 1, toFix: 2, errors: 3), "Übersicht: 3 Aufgaben, 1 richtig, 3 Fehler (\(summary))")
        let walk = CorrectionWalk(set: set, available: Set(answer.regions.map(\.id)))
        let keys = walk.cards.map(\.key)
        probe.expect(keys.first == "x:b1" && keys.contains("ok:b2") && keys.contains("x:b3") && keys.last == "end",
                     "Karten: Aufgabe 1, Aufgabe 2 richtig, Aufgabe 3, Ende (\(keys.joined(separator: " ")))")
        probe.expect(walk.cards.filter { if case .finding = $0 { return true } else { return false } }.count == 4, "vier Befunde als Karten")
        let first = try probe.require(set.example("b1")?.findings.first, "Aufgabe 1 hat Befunde")
        probe.expect(first.steps.count == 3 && first.isError, "der erste Befund hat drei Schritte")
        probe.expect(CorrectionMath.blocks(first.steps[1]).contains { block in
            if case let .paragraph(runs) = block { return runs.contains { if case .formula = $0 { return true } else { return false } } }
            return false
        }, "Formeln in den Schritten werden erkannt")
        probe.expect(CorrectionMath.plainText(first.headline) == "2x = 10 stimmt nicht", "Formel in der Überschrift als Text (\(CorrectionMath.plainText(first.headline)))")
        let step = set.example("b3")?.findings.first
        probe.expect(step?.sketch(ofStep: 1) != nil && step?.sketch(ofStep: 0) == nil, "der zweite Schritt von Aufgabe 3 hat seine Skizze")
        probe.expect(CorrectionSketch.keys(of: set.example("b3")!).count == 2, "Aufgabe 3: zwei Skizzen")
        // Without the regions of sheet B, task 3 drops out of the walk.
        let onlyA = Set(answer.regions.filter { $0.sheetID == "A" }.map(\.id))
        probe.expect(!CorrectionWalk(set: set, available: onlyA).cards.contains { $0.exampleID == "b3" }, "fehlt Blatt B, fällt Aufgabe 3 aus dem Durchgang")
        var moving = walk
        moving.go(to: 1)
        probe.expect(moving.focus?.example == set.example("b1")?.region && moving.focus?.spot == first.region, "auf einem Befund: Blick auf Aufgabe 1 und die Stelle (\(moving.card.key), \(String(describing: moving.focus)))")
        moving.openArticle()
        moving.nextStep()
        probe.expect(moving.phase == .article(step: 1), "„Erklären“: Schritt für Schritt")
        // Where the user was goes into feedback.json: the next opening starts there.
        var round = answer.round
        round.correction = moving.set
        ReviewHistory.save([round], to: context.folder)
        let saved = ReviewHistory.load(from: context.folder).first?.correction
        probe.expect(saved.map { CorrectionWalk(set: $0, available: Set(answer.regions.map(\.id))).index } == 1, "nach dem Verlassen geht es an derselben Karte weiter")
        var end = walk
        end.go(to: end.cards.count - 1)
        probe.expect(end.card == .end && end.set.progress.finished, "am Ende gilt der Durchgang als fertig")
    }

    @MainActor
    static func correctionRecheck(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let (layout, geometry, placed) = try sample()
        let answer = try probe.require(placed, "die Antwort ist lesbar")
        var walk = CorrectionWalk(set: answer.set, available: Set(answer.regions.map(\.id)))
        walk.correct(example: "b1", finding: nil)
        probe.expect(walk.finishCorrecting(), "„Fertig“ nach dem Verbessern")
        probe.expect(walk.set.example("b1")!.allFindings.allSatisfy { $0.status == .improved }, "Aufgabe 1 gilt als verbessert")
        let result = try ClaudeClient.result(ofText: SelfTestSample.recheck, model: "Chat")
        let draft = try probe.require(result.correction, "die Nachkontrolle hat einen lesbaren Block")
        let region = try probe.require(answer.regions.first { $0.id == answer.set.example("b1")?.region }, "Aufgabe 1 hat ihren Bereich")
        let frame = geometry.frames[0].frame
        let shown = region.rect.offsetBy(dx: frame.minX, dy: frame.minY).insetBy(dx: -16, dy: -16)
        let picture = ReviewImage(index: 0, sheetIndex: 0, jpeg: Data(), pixelSize: CGSize(width: 1000, height: 1000),
                                  capture: ReaderReviewCapture(documentPath: path, shown: shown, regions: [
                                      ReaderReviewCapture.Region(layout: layout, geometry: geometry, index: 0,
                                                                 covered: shown.offsetBy(dx: -frame.minX, dy: -frame.minY))]))
        let merged = CorrectionFlow.merge(walk.set, recheck: CorrectionFlow.pinned(draft, sent: ["b1"]), sent: ["b1"],
                                          locate: SelfTestSample.locate([picture], layout: layout, geometry: geometry, path: path))
        let b1 = try probe.require(merged.set.example("b1"), "Aufgabe 1 ist nach der Nachkontrolle noch da")
        probe.expect(b1.isCorrect && b1.allFindings.filter(\.isError).allSatisfy { $0.status == .fixed }, "Aufgabe 1 ist jetzt richtig")
        probe.expect(CorrectionFlow.summary(merged.set).errors == 1, "noch ein Fehler offen, der von Aufgabe 3 (\(CorrectionFlow.summary(merged.set).errors))")
        probe.expect(merged.set.example("b3") == walk.set.example("b3"), "Aufgabe 3 bleibt, wie sie war")
        probe.expect(merged.regions.allSatisfy { $0.sheetID == "A" }, "die neuen Stellen liegen auf Blatt A")
        walk.reload(merged.set, available: walk.available)
        probe.expect(walk.cards.contains(.allCorrect(example: "b1")), "Aufgabe 1 zeigt sich jetzt grün")
    }

    @MainActor
    static func correctionBroken(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let broken = try ClaudeClient.result(ofText: SelfTestSample.broken, model: "Chat")
        probe.expect(broken.unreadableBlock && broken.correction == nil, "ein kaputter Block wird als unlesbar erkannt")
        probe.expect(broken.feedback == "Gut gemacht." && broken.raw == SelfTestSample.broken, "der Text bleibt, die ganze Antwort wird aufbewahrt")
        do {
            _ = try ClaudeClient.result(ofText: "   ", model: "Chat")
            probe.expect(false, "eine leere Antwort ergibt eine Meldung")
        } catch {
            probe.expect(!SelfTestRunner.describe(error).isEmpty, "eine leere Antwort ergibt eine Meldung")
        }
        let plain = try ClaudeClient.result(ofText: "Nur Text, ohne Block.", model: "Chat")
        probe.expect(!plain.unreadableBlock && plain.correction == nil, "Text ohne Block ist kein kaputter Block")
    }

    @MainActor
    static func correctionBinding(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let defaults = context.defaults
        let round = UUID()
        let request = CorrectionChatRequest(doc: "DOK-1", code: SelfTestSample.code, recheck: nil, areas: [CGRect(x: 0, y: 0, width: 1000, height: 1414)],
                                            document: true, name: "Selbsttest", round: round)
        request.save(in: defaults)
        ClipboardAnswer.expect(CorrectionPrompt.clipboardKind, code: SelfTestSample.code, in: defaults)
        probe.expect(ClipboardAnswer.kind(answeredBy: SelfTestSample.answer, in: defaults) == CorrectionPrompt.clipboardKind, "die Antwort wird der wartenden Anfrage zugeordnet")
        probe.expect(!ClipboardAnswer.needsConfirmation(SelfTestSample.answer, kind: CorrectionPrompt.clipboardKind, in: defaults)
                     && ClipboardAnswer.needsConfirmation("ohne Code", kind: CorrectionPrompt.clipboardKind, in: defaults),
                     "„Antwort einsetzen“ fragt nur ohne Code nach")
        request.keep(answer: SelfTestSample.answer, in: defaults)
        probe.expect(request.keptAnswer(in: defaults) == SelfTestSample.answer, "aufbewahrt für genau diese Anfrage")
        var other = request
        other.doc = "DOK-2"
        probe.expect(other.keptAnswer(in: defaults) == nil, "nie für ein anderes Dokument")
        other = request
        other.code = "999999"
        probe.expect(other.keptAnswer(in: defaults) == nil, "nie für einen anderen Code")
        var recheck = request
        recheck.recheck = ["b1"]
        probe.expect(recheck.fits(activeRound: round) && !recheck.fits(activeRound: UUID()), "eine Nachkontrolle passt nur zu ihrer Runde")
        ClipboardAnswer.clear(CorrectionPrompt.clipboardKind, in: defaults)
        CorrectionChatRequest.clear(in: defaults)
        probe.expect(!ClipboardAnswer.isWaiting(in: defaults) && CorrectionChatRequest.load(in: defaults) == nil, "danach wartet nichts mehr")
    }

    @MainActor
    static func sketchPlacement(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let sketch = try probe.require(CorrectionSketchReader.read(["svg": SelfTestSample.sketchSVG, "text": "So"]), "die Skizze wird gelesen")
        probe.expect(sketch.caption == "So" && sketch.key.count == 32, "Beschriftung und Schlüssel")
        probe.expect(CorrectionSketchReader.read("<svg viewBox='0 0 10 10'><script>alert(1)</script></svg>") == nil, "eine Skizze mit Skript wird verworfen")
        let room = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let spot = CGRect(x: 100, y: 200, width: 300, height: 60)
        let size = CGSize(width: 240, height: 160)
        let free = CorrectionSketchPlacement.place(size: size, beside: spot, clear: room, room: room, ink: [])
        probe.expect(free.minX >= spot.maxX && free.size == size, "nichts im Weg: rechts neben der Stelle")
        let ink = [CGRect(x: 420, y: 150, width: 560, height: 400)]
        let around = CorrectionSketchPlacement.place(size: size, beside: spot, clear: room, room: room, ink: ink)
        probe.expect(!around.intersects(spot) && !around.intersects(ink[0]) && room.contains(around), "Handschrift rechts: ein freier Platz anderswo")
        let edge = CGRect(x: 820, y: 10, width: 170, height: 40)
        let pushed = CorrectionSketchPlacement.place(size: size, beside: edge, clear: room, room: room, ink: [])
        probe.expect(room.contains(pushed) && !pushed.intersects(edge.insetBy(dx: 2, dy: 2)), "am Rand: ins Blatt geschoben")
    }

    // MARK: Stickers

    /// A PNG's bytes as far as the store looks at them (the header); `tag` makes each one different.
    static func fakePNG(_ tag: UInt8) -> Data { Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: tag, count: 24) }

    @MainActor
    static func stickerZip(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        let store = StickerStore(directory: context.folder.appendingPathComponent("stickers", isDirectory: true))
        let gif = Data("GIF89a".utf8) + Data(repeating: 7, count: 40)
        let pack = "selbsttest"
        let first = try store.add(fakePNG(1), toPack: pack, name: "Selbsttest", notify: false, animation: gif)
        let second = try store.add(fakePNG(2), toPack: pack, name: "Selbsttest", notify: false)
        let packs = store.packs()
        probe.expect(packs.count == 1 && packs[0].stickers == [first, second], "ein Paket mit zwei Stickern in Reihenfolge")
        probe.expect(packs.first?.animated == [first], "der erste ist animiert")
        let zip = try probe.require(store.archive(pack), "das Paket wird als ZIP geschrieben")
        let archive = try StickerZip.Archive(data: zip)
        probe.expect(Set(archive.items.map(\.name)).isSuperset(of: ["pack.json", first, second]), "das ZIP enthält pack.json und die Bilder")
        let unpacked = try probe.require(StickerStore.unpack(zip), "das ZIP wird wieder gelesen")
        probe.expect(unpacked.name == packs.first?.name && unpacked.order == [first, second], "Name und Reihenfolge kommen zurück (\(unpacked.name), \(unpacked.order.count), \(unpacked.files.keys.sorted()))")
        probe.expect(unpacked.files[first] == fakePNG(1) && unpacked.files[StickerAnimation.name(forPNG: first)!] == gif, "Bild und Animation Byte für Byte")
        probe.expect(StickerStore.unpack(Data("kein zip".utf8)) == nil, "kein ZIP: nichts")
    }

    // MARK: Timer and icon

    @MainActor
    static func examTimer(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = { now }
        let settings = TimerSettings()
        var timer = ExamTimerState(defaults: context.defaults, clock: clock)
        probe.expect(!timer.isActive, "anfangs läuft nichts")
        probe.expect(timer.begin(minutes: 90) && timer.duration == 5400, "eine Prüfung von 90 Minuten beginnt")
        now = now.addingTimeInterval(20 * 60)
        let tick = timer.tick(settings: settings)
        probe.expect(tick.notice?.text == "20 min vorbei – noch 70 min", "nach 20 Minuten der Hinweis (\(tick.notice?.text ?? "keiner"))")
        probe.expect(timer.tick(settings: settings).notice == nil, "nicht zweimal")
        probe.expect(timer.togglePause() && timer.isPaused, "Pause")
        now = now.addingTimeInterval(3600)
        timer = ExamTimerState(defaults: context.defaults, clock: clock)
        probe.expect(timer.isPaused && timer.elapsed() == 1200, "nach einem Neustart noch pausiert bei 20 Minuten")
        _ = timer.togglePause()
        now = now.addingTimeInterval(65 * 60)
        probe.expect(timer.tick(settings: settings).notice?.text == tr("Noch \(5) Minuten"), "fünf Minuten vor Schluss die Warnung")
        timer.clear()
        probe.expect(!ExamTimerState(defaults: context.defaults, clock: clock).isActive, "beendet bleibt beendet")
        let plan = PomodoroLogic.Plan()
        probe.expect(PomodoroLogic.phase(at: 0, plan: plan) != PomodoroLogic.phase(at: Double(plan.work) * 60 + 1, plan: plan), "Pomodoro wechselt nach der Arbeitszeit in die Pause")
    }

    @MainActor
    static func appIconLogic(_ context: SelfTestContext, _ probe: SelfTestProbe) async throws {
        probe.expect(AppIconChoice.nearest(hex: "#2F6BFF") == .blau && AppIconChoice.nearest(hex: "#E03030") == .rot, "Blau und Rot werden erkannt")
        probe.expect(AppIconChoice.nearest(hex: "#808080") == .graphit && AppIconChoice.nearest(hex: "#000000") == .graphit, "Grau und Schwarz: Graphit")
        probe.expect(AppIconChoice.nearest(hex: "kaputt") == .standard, "keine Farbe: das Standardsymbol")
        probe.expect(AppIconChoice.wanted(chosen: "gruen", follows: false, accent: "#E03030") == .gruen
                     && AppIconChoice.wanted(chosen: "gruen", follows: true, accent: "#E03030") == .rot,
                     "„An Akzentfarbe anpassen“ entscheidet zwischen Wahl und Akzent")
        probe.expect(AppIconChoice.standard.alternateName == nil && AppIconChoice.allCases.filter { $0.alternateName != nil }.count == 9,
                     "neun andere Symbole, das Standardsymbol ohne Namen")
    }
}

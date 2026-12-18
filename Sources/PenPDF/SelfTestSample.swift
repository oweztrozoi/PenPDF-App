import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

//  The self test's sample data (SelfTestCore.swift): an answer of the correction mode as a chat gives it back — three
//  tasks on two sheets, formulas, steps, a sketch, the code —, its re-check, a broken one, the tasks printed on the
//  sheets and the "handwriting" that answers them, all placed so that the answer's boxes lie over that handwriting.
//  Used by the automatic steps and by "Beispieldokument öffnen". Foundation only.

enum SelfTestSample {
    /// The name of the document "Beispieldokument öffnen" lays into the library (and finds again to remove it).
    static let documentName = "PenPDF-Selbsttest (Beispiel)"
    static let code = "314159"
    static let recheckCode = "271828"

    /// The sketch of task 3: axes and the line y = 2x + 1.
    static let sketchSVG = "<svg viewBox='0 0 220 200'><line x1='20' y1='170' x2='210' y2='170' stroke='#333' stroke-width='2'/>"
        + "<line x1='60' y1='195' x2='60' y2='10' stroke='#333' stroke-width='2'/>"
        + "<line x1='25' y1='175' x2='135' y2='15' stroke='#d0342c' stroke-width='4'/>"
        + "<circle cx='60' cy='124' r='5' fill='#d0342c'/>"
        + "<text x='140' y='40' font-size='16' fill='#d0342c'>y = 2x + 1</text>"
        + "<text x='200' y='190' font-size='14'>x</text><text x='66' y='22' font-size='14'>y</text></svg>"

    /// A step's small sketch: one step right, two up.
    static let stepSVG = "<svg viewBox='0 0 120 120'><polyline points='20,100 70,100 70,20' fill='none' stroke='#2a6bd1' stroke-width='4'/>"
        + "<text x='30' y='116' font-size='14'>1</text><text x='78' y='64' font-size='14'>2</text></svg>"

    /// The answer, as copied out of a chat: prose, the block, the code line.
    static let answer = #"""
    Drei Aufgaben angeschaut: eine richtig, zwei mit Fehlern.

    ```penpdf-korrektur
    {"code": "314159", "examples": [
     {"id": "b1", "title": "Aufgabe 1", "image": 0, "box": [40, 40, 920, 230], "correct": false,
      "summary": "Beim Umformen wurde $3$ addiert statt abgezogen.",
      "findings": [
       {"box": [70, 115, 420, 70], "kind": "error", "headline": "$2x = 10$ stimmt nicht",
        "text": "Auf beiden Seiten muss $3$ **abgezogen** werden: $2x + 3 - 3 = 7 - 3$.",
        "steps": ["Ziehe auf beiden Seiten $3$ ab: $2x = 4$.", "Teile durch $2$: $x = \\frac{4}{2} = 2$.",
                  "Probe: $2 \\cdot 2 + 3 = 7$"]},
       {"box": [70, 180, 320, 70], "kind": "error", "headline": "Folgefehler: $x = 5$",
        "text": "Mit $2x = 4$ ergibt sich $x = 2$."}]},
     {"id": "b2", "title": "Aufgabe 2", "image": 0, "box": [40, 330, 920, 180], "correct": true,
      "summary": "Punkt vor Strich richtig beachtet: $3 \\cdot 4 + 5 = 17$.", "ok": [[70, 410, 520, 70]]},
     {"id": "b3", "title": "Aufgabe 3", "image": 1, "box": [40, 40, 920, 500], "correct": false,
      "summary": "Die Steigung ist der Faktor vor $x$.",
      "skizze": {"svg": "\#(sketchSVG)", "text": "Die Gerade $y = 2x + 1$"},
      "findings": [
       {"box": [70, 115, 460, 70], "kind": "error", "headline": "Steigung und Abschnitt vertauscht",
        "text": "Gesucht ist $y = 2x + 1$: Steigung $k = 2$, durch $(0|1)$.",
        "steps": ["Steigung $k = 2$: ein Schritt nach rechts, zwei nach oben.",
                  {"text": "Vom Punkt $(0|1)$ aus zeichnen.", "skizze": {"svg": "\#(stepSVG)"}}]},
       {"box": [70, 250, 600, 260], "kind": "hint", "headline": "Achsen beschriften",
        "text": "Schreib $x$ und $y$ an die Achsen."}]}
    ]}
    ```
    PenPDF-Code: 314159
    """#

    /// The re-check of task 1 (its one picture): both findings fixed.
    static let recheck = #"""
    Jetzt stimmt Aufgabe 1.

    ```penpdf-korrektur
    {"code": "271828", "examples": [{"id": "b1", "correct": true, "fixed": ["b1.1", "b1.2"], "box": [0, 0, 1000, 1000],
      "summary": "Richtig umgeformt: $x = 2$.", "ok": [[100, 100, 600, 120]]}]}
    ```
    PenPDF-Code: 271828
    """#

    /// A block that is no JSON (a comma missing).
    static let broken = "Gut gemacht.\n\n```penpdf-korrektur\n{\"examples\": [{\"id\": \"b1\" \"title\": \"A\", \"box\": [1,2,3,4]}\n```\nPenPDF-Code: 314159"

    // MARK: The sheets

    /// What is printed on the sheets: sheet, text, y in thousandths of the sheet's height, bold.
    static let printed: [(sheet: Int, text: String, y: Double, bold: Bool)] = [
        (0, "PenPDF-Selbsttest · Beispieldaten · kann gelöscht werden", 22, false),
        (0, "Aufgabe 1: Löse die Gleichung 2x + 3 = 7.", 60, true),
        (0, "Aufgabe 2: Berechne 3 · 4 + 5.", 350, true),
        (1, "Aufgabe 3: Zeichne die Gerade mit Steigung 2 durch den Punkt (0|1) und gib ihre Gleichung an.", 60, true),
    ]

    /// The handwriting: sheet, text, left edge and top in thousandths of the sheet's width and height, letter height
    /// in thousandths of the height.
    static let handwriting: [(sheet: Int, text: String, x: Double, y: Double, height: Double)] = [
        (0, "2x = 10", 90, 130, 40),
        (0, "x = 5", 90, 195, 40),
        (0, "12 + 5 = 17", 90, 425, 40),
        (1, "y = x + 2", 90, 130, 40),
    ]

    /// A two-sheet layout of a PDF of two pages, the sheets with the given ids (A4 unless the pages say otherwise).
    static func layout(ids: [String] = ["A", "B"], pageSize: (Int) -> CGSize = { _ in ReaderLayoutMetrics.a4 }) -> ReaderLayout {
        ReaderLayout(sheets: ids.enumerated().map { index, id in
            ReaderSheet(id: id, kind: .page(index: index, segments: [.slice(top: 0, bottom: pageSize(index).height)]))
        })
    }

    /// One picture per sheet, each showing the whole sheet: picture k is sheet k (as a whole-document review sends them).
    static func pictures(layout: ReaderLayout, geometry: ReaderGeometry, path: String) -> [ReviewImage] {
        geometry.frames.indices.map { index in
            let frame = geometry.frames[index].frame
            let region = ReaderReviewCapture.Region(layout: layout, geometry: geometry, index: index,
                                                    covered: CGRect(origin: .zero, size: frame.size))
            return ReviewImage(index: index, sheetIndex: index, jpeg: Data(), pixelSize: CGSize(width: 1000, height: 1414),
                               capture: ReaderReviewCapture(documentPath: path, shown: frame, regions: [region]))
        }
    }

    /// Picture boxes to places on the sheets, as the reader places them (ReaderReviewConverter).
    static func locate(_ images: [ReviewImage], layout: ReaderLayout, geometry: ReaderGeometry, path: String) -> CorrectionBuilder.Locate {
        { box in
            let mark = ReviewMark(image: box.image, x: box.x, y: box.y, width: box.width, height: box.height, kind: "ok", text: "")
            return ReaderReviewConverter.convert([mark], images: images, documentPath: path, layout: layout, geometry: geometry).marks.first
                .map { ($0.sheetID, $0.rect) }
        }
    }

    /// The answer put in as the reader does after "Antwort einsetzen": the correction set, its regions, the marks on
    /// the sheets and the round for feedback.json.
    struct Placed {
        var result: ReviewResult
        var set: CorrectionSet
        var regions: [CorrectionRegion]
        var marks: [ReaderReviewMark]
        var round: ReviewRound
    }

    static func place(_ text: String, layout: ReaderLayout, geometry: ReaderGeometry, path: String) throws -> Placed? {
        let result = try ClaudeClient.result(ofText: text, model: "Chat")
        guard let draft = result.correction else { return nil }
        let images = pictures(layout: layout, geometry: geometry, path: path)
        let built = CorrectionBuilder.build(draft, locate: locate(images, layout: layout, geometry: geometry, path: path))
        let marks = ReaderReviewConverter.convert(result.marks, images: images, documentPath: path, layout: layout, geometry: geometry).marks
        let round = ReviewRound(scope: "document", feedback: result.feedback, errors: result.marks.filter { $0.kind == "error" }.count,
                                model: result.model, correction: built.set)
        return Placed(result: result, set: built.set, regions: built.regions, marks: marks, round: round)
    }

    // MARK: Handwriting

    /// Strokes in a box one unit high (x 0…0.6, y down), per character.
    private static let glyphs: [Character: [[(Double, Double)]]] = [
        "0": [[(0.3, 0), (0.1, 0.12), (0.03, 0.5), (0.1, 0.88), (0.3, 1), (0.5, 0.88), (0.57, 0.5), (0.5, 0.12), (0.3, 0)]],
        "1": [[(0.12, 0.22), (0.35, 0), (0.35, 1)]],
        "2": [[(0.05, 0.22), (0.18, 0.04), (0.36, 0), (0.52, 0.1), (0.55, 0.3), (0.4, 0.55), (0.05, 1), (0.6, 1)]],
        "5": [[(0.55, 0), (0.13, 0), (0.08, 0.45), (0.33, 0.4), (0.53, 0.53), (0.56, 0.82), (0.32, 1), (0.05, 0.9)]],
        "7": [[(0.02, 0), (0.58, 0), (0.22, 1)]],
        "x": [[(0.05, 0.4), (0.55, 1)], [(0.55, 0.4), (0.05, 1)]],
        "y": [[(0.05, 0.4), (0.3, 0.78)], [(0.55, 0.4), (0.15, 1.25)]],
        "=": [[(0.05, 0.52), (0.55, 0.52)], [(0.05, 0.74), (0.55, 0.74)]],
        "+": [[(0.3, 0.38), (0.3, 0.9)], [(0.04, 0.64), (0.56, 0.64)]],
    ]

    /// The handwriting as strokes (points in document layout coordinates), a little uneven like a hand.
    static func strokes(geometry: ReaderGeometry) -> [[CGPoint]] {
        var strokes: [[CGPoint]] = []
        var wobble = 0
        for line in handwriting where line.sheet < geometry.frames.count {
            let frame = geometry.frames[line.sheet].frame
            let height = line.height / 1000 * Double(frame.height)
            var left = Double(frame.minX) + line.x / 1000 * Double(frame.width)
            let top = Double(frame.minY) + line.y / 1000 * Double(frame.height)
            for character in line.text {
                defer { left += height * (character == " " ? 0.35 : 0.72) }
                guard let shape = glyphs[character] else { continue }
                for piece in shape {
                    wobble += 1
                    let tilt = Double(wobble % 5 - 2) * 0.015
                    strokes.append(piece.map { point in
                        CGPoint(x: left + (point.0 + tilt * (1 - point.1)) * height, y: top + point.1 * height)
                    })
                }
            }
        }
        return strokes
    }
}

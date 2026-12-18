import Foundation

//  Scanning and "Sauber neu setzen" without the device (ScanLogic.swift, RewriteFormat.swift): the document filters on
//  a made-up photo with a shadow (paper white on both sides, writing black, a faint pencil line kept, a dark board
//  turned round), the page sizes, the page order and outputs, the reader of the AI's answers (chat-style JSON, LaTeX
//  with single backslashes, SVG, pages, broken answers) and the page breaking.

func phaseScanFilter() {
    let width = 900, height = 1200
    let photo = ScanFilter.samplePhoto(width: width, height: height)
    // The shadow is real: the right edge's paper is far darker than the left's.
    check(photo.mean(x: 20, y: height - 60, width: 40, height: 40) > 200, "Probe: Papier links hell")
    check(photo.mean(x: width - 60, y: height - 60, width: 40, height: 40) < 130, "Probe: Papier rechts im Schatten")

    let started = Date()
    let bw = ScanFilter.blackWhite(photo)
    let seconds = Date().timeIntervalSince(started)
    print("  S/W für \(width)×\(height) in \(String(format: "%.2f", seconds)) s")
    check(bw.width == width && bw.height == height && bw.pixels.count == width * height, "S/W: gleiche Größe")
    check(bw.pixels.allSatisfy { $0 == 0 || $0 == 255 }, "S/W: nur Schwarz und Weiß")
    // Paper without writing, in the light and in the shadow: white.
    let leftPaper = 1 - bw.share(below: 128, x: 10, y: height * 3 / 4, width: 60, height: 60)
    let rightPaper = 1 - bw.share(below: 128, x: width - 70, y: height * 3 / 4, width: 60, height: 60)
    check(leftPaper > 0.99, "S/W: Papier im Licht weiß (\(leftPaper))")
    check(rightPaper > 0.99, "S/W: Papier im Schatten weiß (\(rightPaper))")
    // The writing black, in the light and in the shadow.
    for line in ScanFilter.sampleLines(width: width, height: height).prefix(3) {
        let leftInk = bw.share(below: 128, x: line.x0 + 2, y: line.y, width: 20, height: line.thickness)
        let rightInk = bw.share(below: 128, x: line.x1 - 70, y: line.y, width: 20, height: line.thickness)
        check(leftInk > 0.95, "S/W: Schrift im Licht schwarz (\(leftInk))")
        check(rightInk > 0.95, "S/W: Schrift im Schatten schwarz (\(rightInk))")
    }
    // A plain threshold would have lost the paper in the shadow.
    let naive = photo.share(below: 128, x: width - 70, y: height * 3 / 4, width: 60, height: 60)
    check(naive > 0.5, "Probe: ein fester Schwellwert macht den Schatten schwarz (\(naive))")
    // The faint pencil line stays.
    let pencil = height * 9 / 10
    let faint = bw.share(below: 128, x: width / 5, y: pencil, width: width / 2, height: max(2, height / 400))
    check(faint > 0.8, "S/W: schwache Bleistiftlinie bleibt (\(faint))")

    // Graustufen (aufgehellt): paper white on both sides, writing dark, grey kept in between.
    let light = ScanFilter.lightened(photo)
    check(light.mean(x: 10, y: height * 3 / 4, width: 60, height: 60) > 245, "Aufgehellt: Papier links weiß")
    check(light.mean(x: width - 70, y: height * 3 / 4, width: 60, height: 60) > 245, "Aufgehellt: Papier im Schatten weiß")
    let line = ScanFilter.sampleLines(width: width, height: height)[1]
    check(light.mean(x: line.x1 - 70, y: line.y, width: 20, height: line.thickness) < 80, "Aufgehellt: Schrift im Schatten dunkel")
    check(light.pixels.contains { $0 > 20 && $0 < 235 }, "Aufgehellt: Zwischentöne bleiben")
    // The writing only (word gaps left out): what the self test on the device measures, at its picture size too.
    for size in [(width, height), (1200, 1600)] {
        let original = ScanFilter.samplePhoto(width: size.0, height: size.1)
        let result = ScanFilter.blackWhite(original)
        for line in ScanFilter.sampleLines(width: size.0, height: size.1).prefix(3) {
            let shadow = result.share(below: 128, x: line.x1 - size.0 / 5, y: line.y, width: size.0 / 5, height: line.thickness,
                                      where: original, below: 100)
            check(shadow.pixels > 50 && shadow.share > 0.95, "S/W \(size.0)×\(size.1): Schrift im Schatten (\(shadow))")
        }
    }

    // A page photographed in poor light (dark, noisy, the table in the corners): no board, never turned round. It was
    // taken for a board and came out almost blank with black blobs in the corners.
    let dim = ScanFilter.dimSamplePhoto(width: width, height: height)
    check(dim.mean(x: width / 3, y: height * 3 / 4, width: 60, height: 60) < 95, "Probe dunkel: Papier unter 95")
    let polarity = ScanFilter.strokePolarity(dim)
    check(!ScanFilter.isDarkBoard(dim), "Probe dunkel: keine Tafel (heller \(polarity.lighter), dunkler \(polarity.darker))")
    let clean = ScanFilter.noise(ScanFilter.flattened(photo)), noisy = ScanFilter.noise(ScanFilter.flattened(dim))
    check(clean < ScanFilter.noisy && noisy >= ScanFilter.noisy, "Rauschen erkannt (sauber \(clean), dunkel \(noisy))")
    let dimBW = ScanFilter.blackWhite(dim)
    for line in ScanFilter.sampleLines(width: width, height: height).prefix(4) {
        let left = dimBW.share(below: 128, x: line.x0, y: line.y, width: width / 5, height: line.thickness, where: photo, below: 100)
        let right = dimBW.share(below: 128, x: line.x1 - width / 5, y: line.y, width: width / 5, height: line.thickness, where: photo, below: 100)
        check(left.share > 0.9 && right.share > 0.9, "S/W dunkel: Schrift schwarz (links \(left.share), im Schatten \(right.share))")
    }
    let dimPaper = dimBW.share(below: 128, x: width / 4, y: height * 3 / 4, width: width / 2, height: 60)
    let dimShadow = dimBW.share(below: 128, x: width - 90, y: height * 3 / 4, width: 60, height: 60)
    check(dimPaper < 0.01 && dimShadow < 0.01, "S/W dunkel: Papier weiß (\(dimPaper), im Schatten \(dimShadow))")
    let blob = dimBW.share(below: 128, x: width / 9, y: height / 40, width: width / 9, height: height / 15)
    check(blob < 0.05, "S/W dunkel: keine schwarzen Flecken neben den Ecken (\(blob))")
    let dimLight = ScanFilter.lightened(dim)
    check(dimLight.mean(x: width / 4, y: height * 3 / 4, width: width / 2, height: 60) > 235, "Aufgehellt dunkel: Papier weiß")
    let dimInk = dimLight.share(below: 128, x: line.x1 - width / 5, y: line.y, width: width / 5, height: line.thickness, where: photo, below: 100)
    check(dimInk.share > 0.9, "Aufgehellt dunkel: Schrift dunkel (\(dimInk))")
    // A photo onto the sheet one is on: fitted into 60 % of what is visible, centred, proportions kept, the next ones a
    // little offset; never the camera's size.
    let visible = CGRect(x: 100, y: 300, width: 500, height: 400)
    let wide = ScanGeometry.onSheetRect(pixels: CGSize(width: 4000, height: 3000), visible: visible)
    check(abs(wide.midX - visible.midX) < 0.01 && abs(wide.midY - visible.midY) < 0.01, "Aufs Blatt: mittig (\(wide))")
    check(abs(wide.width / wide.height - 4.0 / 3) < 0.001 && wide.width <= 300.01 && wide.height <= 240.01
          && (abs(wide.width - 300) < 0.01 || abs(wide.height - 240) < 0.01), "Aufs Blatt: 60 % des Sichtbaren (\(wide.size))")
    let tall = ScanGeometry.onSheetRect(pixels: CGSize(width: 1000, height: 3000), visible: visible)
    check(abs(tall.height - 240) < 0.01 && abs(tall.width - 80) < 0.01, "Aufs Blatt: ein hohes Bild passt in die Höhe (\(tall.size))")
    let second = ScanGeometry.onSheetRect(pixels: CGSize(width: 4000, height: 3000), visible: visible, index: 1)
    check(second.minX > wide.minX && second.minY > wide.minY && second.size == wide.size, "Aufs Blatt: das zweite etwas versetzt")
    check(ScanGeometry.onSheetRect(pixels: .zero, visible: visible) == .zero, "Aufs Blatt: ohne Pixel nichts")
    check(ScanGeometry.onSheetLongEdge(for: .color) <= 1400 && ScanGeometry.onSheetLongEdge(for: .blackWhite) <= ScanGeometry.insertLongEdge,
          "Aufs Blatt: höchstens so groß wie eine eingefügte Seite")

    // The same photo, noise-free: no change of mind about it.
    check(!ScanFilter.isDarkBoard(ScanFilter.dimSamplePhoto(width: width, height: height, noise: 0)), "Probe dunkel ohne Rauschen: keine Tafel")
    check(ScanFilter.apply(.gray, to: photo) == photo && ScanFilter.apply(.color, to: photo) == photo, "Farbe/Grau: unverändert")

    // A dark board with light writing: turned round, the writing black on white.
    var board = ScanGray(width: 400, height: 300, fill: 50)
    for y in 100..<104 { for x in 40..<360 { board[x, y] = 220 } }
    check(ScanFilter.isDarkBoard(board), "Tafel: als dunkel erkannt")
    check(!ScanFilter.isDarkBoard(photo), "Blatt: nicht als Tafel erkannt")
    let boardBW = ScanFilter.blackWhite(board)
    check(boardBW.share(below: 128, x: 60, y: 100, width: 200, height: 4) > 0.95, "Tafel: Kreide wird schwarz")
    check(boardBW.share(below: 128, x: 40, y: 200, width: 300, height: 60) < 0.01, "Tafel: Tafel wird weiß")

    // Edges: an empty, a tiny and an all-white picture.
    check(ScanFilter.blackWhite(ScanGray(width: 0, height: 0, fill: 0)).pixels.isEmpty, "leeres Bild")
    let tiny = ScanFilter.blackWhite(ScanGray(width: 3, height: 2, fill: 200))
    check(tiny.pixels.count == 6, "winziges Bild")
    let white = ScanFilter.blackWhite(ScanGray(width: 64, height: 64, fill: 240))
    check(white.pixels.allSatisfy { $0 == 255 }, "weißes Blatt bleibt weiß")

    // 1 bit per pixel: rows padded, 1 white.
    var bits = ScanGray(width: 10, height: 2, fill: 255)
    bits[0, 0] = 0
    bits[9, 1] = 0
    let packed = ScanFilter.packedBits(bits)
    check(packed.bytesPerRow == 2 && packed.data.count == 4, "1-Bit: Zeilenlänge")
    check(packed.data[0] == 0x7F && packed.data[1] == 0xC0 && packed.data[2] == 0xFF && packed.data[3] == 0x80, "1-Bit: Bits \(packed.data)")

    check(ScanFilter.otsu([Int](repeating: 0, count: 256)) == 128, "Otsu ohne Pixel")
    var two = [Int](repeating: 0, count: 256)
    two[40] = 100
    two[220] = 900
    let level = ScanFilter.otsu(two)
    check(level >= 40 && level < 220, "Otsu trennt zwei Gruppen (\(level))")
}

func phaseScanPages() {
    // Sizes.
    check(ScanGeometry.scaled(width: 4032, height: 3024, longEdge: 2400) == (2400, 1800), "verkleinert, Verhältnis bleibt")
    check(ScanGeometry.scaled(width: 800, height: 600, longEdge: 2400) == (800, 600), "nie vergrößert")
    check(ScanGeometry.scaled(width: 0, height: 0, longEdge: 2400) == (1, 1), "mindestens 1×1")
    let upright = ScanGeometry.page(width: 1800, height: 2400, format: .image)
    check(abs(upright.page.height - 841.89) < 0.02 && abs(upright.page.width - 631.42) < 0.02, "Seite wie das Bild: \(upright.page)")
    check(upright.image == CGRect(origin: .zero, size: upright.page), "Bild füllt die Seite")
    let across = ScanGeometry.page(width: 2400, height: 1800, format: .image)
    check(abs(across.page.width - 841.89) < 0.02 && across.page.width > across.page.height, "quer bleibt quer")
    let fitted = ScanGeometry.page(width: 1800, height: 2400, format: .a4)
    check(fitted.page == ScanGeometry.a4, "A4 hoch")
    check(fitted.image.minX >= ScanGeometry.margin - 0.01 && fitted.image.minY >= ScanGeometry.margin - 0.01
          && fitted.image.maxX <= fitted.page.width - ScanGeometry.margin + 0.01 && fitted.image.maxY <= fitted.page.height - ScanGeometry.margin + 0.01,
          "A4: Bild mit Rand eingepasst \(fitted.image)")
    check(abs(fitted.image.width / fitted.image.height - 0.75) < 0.001, "A4: Verhältnis bleibt")
    check(ScanGeometry.page(width: 2400, height: 1000, format: .a4).page.width > 800, "A4 quer für ein Querbild")
    let receipt = ScanGeometry.page(width: 500, height: 2400, format: .image, maxAspect: 2)
    check(receipt.page == ScanGeometry.a4, "sehr langes Bild: auf A4 statt einer Seite > 2:1")

    // Order.
    let pages = (0..<4).map { ScanPage(id: "p\($0)", file: "\($0).jpg", source: .camera, pixelWidth: 10, pixelHeight: 20) }
    check(ScanPageList.moving(pages, "p0", onto: "p2").map(\.id) == ["p1", "p2", "p0", "p3"], "nach hinten gezogen")
    check(ScanPageList.moving(pages, "p3", onto: "p1").map(\.id) == ["p0", "p3", "p1", "p2"], "nach vorn gezogen")
    check(ScanPageList.moving(pages, "x", onto: "p1") == pages, "unbekannt: nichts")
    check(ScanPageList.shifting(pages, "p0", by: -1) == pages, "erste bleibt erste")
    check(ScanPageList.shifting(pages, "p1", by: 1).map(\.id) == ["p0", "p2", "p1", "p3"], "einen weiter")
    var turned = pages[0]
    turned.turns = 1
    check(turned.turnedSize == (20, 10), "gedreht: Breite und Höhe getauscht")

    // What goes into the document.
    var rewritten = pages
    rewritten[1].rewrite = [.paragraph("x")]
    rewritten[2].rewrite = []
    check(ScanPageList.outputs(rewritten, placement: .after) == [.picture(0), .picture(1), .rewrite(1), .picture(2), .picture(3)], "dahinter")
    check(ScanPageList.outputs(rewritten, placement: .replace) == [.picture(0), .rewrite(1), .picture(2), .picture(3)], "statt des Fotos")

    // The session's state survives as JSON (the page with its rewrite).
    if let data = try? JSONEncoder().encode(rewritten), let back = try? JSONDecoder().decode([ScanPage].self, from: data) {
        check(back == rewritten, "Seiten als JSON")
    } else {
        check(false, "Seiten als JSON")
    }

    // Quads.
    let quad = ScanQuad(topLeft: [0.1, 0.9], topRight: [0.9, 0.9], bottomRight: [0.9, 0.1], bottomLeft: [0.1, 0.1])
    check(abs(quad.area - 0.64) < 1e-9 && quad.isValid, "Viereck: Fläche")
    check(!ScanQuad(topLeft: [0.1], topRight: [0.9, 0.9], bottomRight: [0.9, 0.1], bottomLeft: [0.1, 0.1]).isValid, "Viereck: kaputt")
}

func phaseRewriteFormat() {
    // The sample: a chat's answer with a fence, single backslashes, an SVG and a trailing comma.
    guard case let .success(pages) = RewriteFormat.parse(RewriteFormat.sampleAnswer) else {
        check(false, "Beispielantwort lesbar")
        return
    }
    check(pages.count == 1, "eine Seite")
    let blocks = pages[0]
    check(blocks.count == 6, "sechs Blöcke (\(blocks.count))")
    check(blocks.first == .heading("Schiefe Ebene", level: 1), "Überschrift")
    if case let .paragraph(text) = blocks[1] {
        check(text.contains("$G = m g$") && text.contains("[unleserlich]"), "Absatz mit Formel und [unleserlich]")
    } else { check(false, "Absatz") }
    check(blocks[2] == .formula("F_H = G \\sin\\alpha"), "Formel mit einfachem Backslash: \(blocks[2])")
    check(blocks[3] == .formula("\\frac{F_N}{G} = \\cos\\alpha"), "\\frac trotz JSON-Escape \\f: \(blocks[3])")
    if case let .list(items, numbered) = blocks[4] {
        check(numbered && items.count == 3, "nummerierte Liste")
    } else { check(false, "Liste") }
    if case let .sketch(svg, caption) = blocks[5] {
        check(svg.hasPrefix("<svg") && caption == "Keil mit Winkel α", "Skizze mit Beschriftung")
    } else { check(false, "Skizze: \(blocks[5])") }

    // English keys, a bare array, levels clamped, $$ around a formula line, unknown types as paragraphs.
    let english = #"[{"type":"heading","level":7,"content":"Intro"},{"type":"equation","latex":"$$E=mc^2$$"},{"type":"note","text":"Rest"},"lose Zeile"]"#
    if case let .success(found) = RewriteFormat.parse(english) {
        check(found[0] == [.heading("Intro", level: 3), .formula("E=mc^2"), .paragraph("Rest"), .paragraph("lose Zeile")], "englisch: \(found[0])")
    } else { check(false, "englische Schlüssel: \(RewriteFormat.parse(english))") }

    // Several pages for several pictures; a wrong number of pages is said.
    let two = #"{"seiten":[{"bloecke":[{"typ":"absatz","text":"Eins"}]},{"bloecke":[{"typ":"absatz","text":"Zwei"}]}]}"#
    if case let .success(found) = RewriteFormat.parse(two, expected: 2) {
        check(found == [[.paragraph("Eins")], [.paragraph("Zwei")]], "zwei Seiten")
    } else { check(false, "zwei Seiten") }
    check(RewriteFormat.parse(two, expected: 3) == .failure(.pageCount(expected: 3, got: 2)), "falsche Seitenzahl")
    if case let .success(found) = RewriteFormat.parse(two, expected: 1) {
        check(found == [[.paragraph("Eins"), .paragraph("Zwei")]], "eine erwartet: zusammengelegt")
    } else { check(false, "eine erwartet") }

    // Broken answers: a clear error, never a crash.
    check(RewriteFormat.parse("Leider kann ich das Bild nicht lesen.") == .failure(.noBlocks), "kein JSON")
    check(RewriteFormat.parse(#"{"bloecke": []}"#) == .failure(.empty), "leer")
    check(RewriteFormat.parse(#"{"foo": 1}"#) == .failure(.noBlocks), "ohne Blöcke")
    check(RewriteFormat.parse(#"{"bloecke": [{"typ": "absatz", "text": "abgeschnitt"#) == .failure(.noBlocks), "abgeschnitten")
    if case .failure = RewriteFormat.parse(String(repeating: "{[", count: 5000)) {} else { check(false, "Unsinn") }
    let hostile = #"{"bloecke":[{"typ":"skizze","svg":"<svg viewBox='0 0 10 10'><script>alert(1)</script></svg>","text":"Kraft"}]}"#
    if case let .success(found) = RewriteFormat.parse(hostile) {
        check(found[0] == [.paragraph("[Skizze: Kraft]")], "gefährliches SVG: nur die Beschriftung")
    } else { check(false, "gefährliches SVG") }
    // A fence inside the JSON (```svg in a string) does not cut the answer short.
    let fenced = "```json\n{\"bloecke\":[{\"typ\":\"skizze\",\"svg\":\"```svg\\n<svg viewBox='0 0 10 10'><line x1='0' y1='0' x2='10' y2='10' stroke='black'/></svg>\\n```\"}]}\n```"
    if case let .success(found) = RewriteFormat.parse(fenced), case .sketch = found[0].first {} else { check(false, "Zaun im JSON") }
    // Limits.
    let many = "{\"bloecke\":[" + (0..<500).map { _ in "{\"typ\":\"absatz\",\"text\":\"x\"}" }.joined(separator: ",") + "]}"
    if case let .success(found) = RewriteFormat.parse(many) { check(found[0].count == RewriteFormat.maxBlocks, "höchstens \(RewriteFormat.maxBlocks) Blöcke") }
    else { check(false, "viele Blöcke") }

    // The round trip of blocks as JSON (kept in the session).
    if let data = try? JSONEncoder().encode(blocks), let back = try? JSONDecoder().decode([RewriteBlock].self, from: data) {
        check(back == blocks, "Blöcke als JSON")
    } else { check(false, "Blöcke als JSON") }

    // The prompt: general, keeps the language, nothing made up, the marker for unreadable parts, the code.
    let prompt = RewriteFormat.chatPrompt(pictures: 3, code: "482913")
    for needed in ["Sprache des Originals", "Erfinde nichts", "[unleserlich]", "bloecke", "PenPDF-Code: 482913", "genau 3 Einträge"] {
        check(prompt.contains(needed), "Prompt enthält „\(needed)“")
    }
    for subject in ["mathematik", "mechanik", "physik", "statik", "studierende"] {
        check(!RewriteFormat.systemPrompt.lowercased().contains(subject), "Prompt nennt kein Fach (\(subject))")
    }
    check(ClipboardAnswer.carries(RewriteFormat.sampleAnswer, code: "123456"), "die Beispielantwort trägt ihren Code")
}

func phaseRewritePages() {
    typealias Item = RewriteFormat.FlowItem
    // Everything on one page.
    let small = RewriteFormat.paginate([Item(lines: [10, 10], spaceBefore: 5), Item(lines: [20], spaceBefore: 5)], height: 100)
    check(small.count == 1 && small[0].map(\.y) == [0, 25], "eine Seite: \(small)")
    // A paragraph broken over two pages.
    let long = RewriteFormat.paginate([Item(lines: Array(repeating: 10, count: 15), spaceBefore: 0)], height: 100)
    check(long.count == 2 && long[0][0].lines == 0..<10 && long[1][0].lines == 10..<15 && long[1][0].y == 0, "Absatz umbrochen: \(long)")
    // A heading never last on a page.
    let heading = RewriteFormat.paginate([Item(lines: [85], spaceBefore: 0), Item(lines: [10], spaceBefore: 2, keepWithNext: true),
                                          Item(lines: [10, 10], spaceBefore: 2)], height: 100)
    check(heading.count == 2 && heading[1].first?.item == 1, "Überschrift wandert mit: \(heading)")
    // The room before an item falls away at the top of a page.
    let top = RewriteFormat.paginate([Item(lines: [95], spaceBefore: 0), Item(lines: [10], spaceBefore: 30)], height: 100)
    check(top.count == 2 && top[1][0].y == 0, "kein Abstand oben")
    // A block taller than a page stands alone.
    let tall = RewriteFormat.paginate([Item(lines: [10], spaceBefore: 0), Item(lines: [250], spaceBefore: 5), Item(lines: [10], spaceBefore: 5)], height: 100)
    check(tall.count == 3 && tall[1].count == 1 && tall[1][0].item == 1, "zu hoher Block allein: \(tall)")
    // Nothing: no page; empty items skipped.
    check(RewriteFormat.paginate([], height: 100).isEmpty, "nichts: keine Seite")
    check(RewriteFormat.paginate([Item(lines: [], spaceBefore: 5)], height: 100).isEmpty, "leere Blöcke")
    // Every line placed exactly once, in order.
    let lines = (0..<40).map { Item(lines: Array(repeating: Double(5 + $0 % 7), count: 1 + $0 % 4), spaceBefore: 6, keepWithNext: $0 % 9 == 0) }
    let placed = RewriteFormat.paginate(lines, height: 120)
    let flat = placed.flatMap { $0 }.flatMap { p in p.lines.map { (p.item, $0) } }
    let expected = lines.indices.flatMap { item in lines[item].lines.indices.map { (item, $0) } }
    check(flat.map(\.0) == expected.map(\.0) && flat.map(\.1) == expected.map(\.1), "jede Zeile genau einmal")
    for page in placed {
        let bottom = page.map { $0.y + lines[$0.item].lines[$0.lines].reduce(0, +) }.max() ?? 0
        check(bottom <= 120.0001, "nichts über den Rand (\(bottom))")
    }
}

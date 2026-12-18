import Foundation

//  The correction card's mathematics ("correction-math"): the formula parser's trees, fallbacks and hostile input,
//  the JSON-escape repairs, texts split into paragraphs, formula lines and inline runs, markdown cleaned, old plain
//  answers unchanged, the prompt's rules; the blur mask's ramp and feather; the mode's backdrop colour.

private func v(_ s: String) -> MathNode { .symbol(s, .variable) }
private func n(_ s: String) -> MathNode { .symbol(s, .upright) }

/// The deepest nesting of a tree.
private func depth(_ node: MathNode) -> Int {
    switch node {
    case let .row(items): return 1 + (items.map(depth).max() ?? 0)
    case let .fraction(a, b): return 1 + max(depth(a), depth(b))
    case let .scripts(base, sub, sup): return 1 + max(depth(base), sub.map(depth) ?? 0, sup.map(depth) ?? 0)
    case let .radical(content, index): return 1 + max(depth(content), index.map(depth) ?? 0)
    case let .bigOp(_, lower, upper): return 1 + max(lower.map(depth) ?? 0, upper.map(depth) ?? 0)
    case let .fenced(_, content, _): return 1 + depth(content)
    case .symbol, .text, .space: return 1
    }
}

func phaseCorrectionMath() async throws {
    let parse = CorrectionMath.parse

    // Each construct.
    check(parse("x^2") == .scripts(v("x"), sub: nil, sup: n("2")), "Hochzahl")
    check(parse("x_{1}^{2}") == .scripts(v("x"), sub: n("1"), sup: n("2")), "Index und Hochzahl")
    check(parse("\\frac{1}{3}") == .fraction(n("1"), n("3")), "Bruch")
    check(parse("\\sqrt{x}") == .radical(v("x"), index: nil), "Wurzel")
    check(parse("\\sqrt[3]{8}") == .radical(n("8"), index: n("3")), "Wurzel mit Index")
    check(parse("\\sum_{k=1}^{n} k") == .row([.bigOp("∑", lower: .row([v("k"), .symbol("=", .relation), n("1")]), upper: v("n")), v("k")]),
          "Summe mit Grenzen")
    check(parse("\\int_0^1 x\\,dx") == .row([.bigOp("∫", lower: n("0"), upper: n("1")), v("x"), .space(0.17), v("d"), v("x")]),
          "Integral")
    check(parse("\\lim_{x \\to 0}") == .bigOp("lim", lower: .row([v("x"), .symbol("→", .relation), n("0")]), upper: nil), "Limes")
    check(parse("\\prod_{i}") == .bigOp("∏", lower: v("i"), upper: nil), "Produkt")
    check(parse("\\left( \\frac{a}{b} \\right)") == .fenced("(", .fraction(v("a"), v("b")), ")"), "\\left( \\right)")
    check(parse("\\mathbb{R}") == n("ℝ") && parse("\\mathbb{N}") == n("ℕ"), "Zahlenmengen")
    check(parse("\\text{für alle}") == .text("für alle"), "\\text")
    check(parse("\\alpha") == v("α") && parse("\\Delta") == n("Δ") && parse("\\infty") == n("∞"), "Griechisch, ∞")
    check(parse("\\sin x") == .row([.symbol("sin", .function), v("x")]), "Funktionsname aufrecht")
    check(parse("a-b") == .row([v("a"), .symbol("−", .op), v("b")]), "Minus als Operator")
    check(parse("3,5 \\cdot 2") == .row([n("3,5"), .symbol("·", .op), n("2")]), "Dezimalzahl, Malpunkt")
    check(parse("x \\le y \\ne z \\approx w") == .row([v("x"), .symbol("≤", .relation), v("y"), .symbol("≠", .relation), v("z"),
                                                       .symbol("≈", .relation), v("w")]), "Relationen")
    check(parse("A \\Rightarrow B \\Leftrightarrow C") == .row([v("A"), .symbol("⇒", .relation), v("B"), .symbol("⇔", .relation), v("C")]),
          "Pfeile")
    check(parse("\\forall x \\in \\mathbb{Z} \\exists y") == .row([n("∀"), v("x"), .symbol("∈", .relation), n("ℤ"), n("∃"), v("y")]),
          "Quantoren")
    check(parse("\\pm \\times") == .row([.symbol("±", .op), .symbol("×", .op)]), "± ×")

    // Nesting.
    check(parse("\\frac{\\sqrt{x^2+1}}{2}") == .fraction(.radical(.row([.scripts(v("x"), sub: nil, sup: n("2")), .symbol("+", .op), n("1")]),
                                                                   index: nil), n("2")), "Verschachtelt")
    check(parse("e^{-\\frac{x}{2}}") == .scripts(v("e"), sub: nil, sup: .row([.symbol("−", .op), .fraction(v("x"), n("2"))])),
          "Bruch in der Hochzahl")

    // Fallbacks.
    check(parse("\\foo{x}") == .row([.text("foo"), v("x")]), "Unbekannter Befehl wird sein Name")
    check(parse("\\frac{1}{") == .fraction(n("1"), .row([])), "Offener Bruch")
    check(parse("\\left( x") == .fenced("(", v("x"), ""), "\\left ohne \\right")
    check(parse("}}}{{{x") == v("x"), "Verirrte Klammern")
    check(parse("^2") == .scripts(.row([]), sub: nil, sup: n("2")), "Hochzahl ohne Basis")
    check(parse("\\") == .row([]), "Einzelner Backslash")

    // Hostile input: bounded, no crash.
    let long = String(repeating: "x^{2}+", count: 2000)
    let started = Date()
    _ = parse(long)
    _ = parse(String(repeating: "\\frac", count: 2000))
    _ = parse(String(repeating: "\\sqrt[", count: 2000))
    _ = parse(String(repeating: "\\left(", count: 2000))
    _ = parse(String(repeating: "^", count: 10000))
    let deep = parse(String(repeating: "{", count: 5000) + "x" + String(repeating: "}", count: 5000))
    check(depth(deep) <= CorrectionMath.maxDepth + 3, "Tiefe Verschachtelung begrenzt (\(depth(deep)))")
    let deepFrac = parse(String(repeating: "\\frac{1}{", count: 400))
    check(depth(deepFrac) <= 2 * CorrectionMath.maxDepth + 4, "Tiefe Brüche begrenzt (\(depth(deepFrac)))")
    check(Date().timeIntervalSince(started) < 2, "Feindliche Eingaben schnell")
    _ = CorrectionMath.blocks(String(repeating: "$\\frac{", count: 2000) + String(repeating: "$", count: 3))

    // JSON escapes eaten inside formulas.
    check(CorrectionMath.blocks("Das ist $\u{0C}rac{1}{3}$.") == [.paragraph([.text("Das ist "), .formula(.fraction(n("1"), n("3"))), .text(".")])],
          "\\f + rac repariert")
    check(CorrectionMath.blocks("$x \to 0$") == [.display(.row([v("x"), .symbol("→", .relation), n("0")]))], "\\t + o repariert")
    check(CorrectionMath.blocks("$a \neq b$") == [.display(.row([v("a"), .symbol("≠", .relation), v("b")]))], "\\n + eq repariert")
    check(CorrectionMath.blocks("$a \ne b$") == [.display(.row([v("a"), .symbol("≠", .relation), v("b")]))], "\\n + e repariert")
    check(CorrectionMath.blocks("$\u{08}eta$") == [.display(v("β"))], "\\b + eta repariert")
    check(CorrectionMath.blocks("Satz eins.\nSatz zwei.") == [.paragraph([.text("Satz eins.")]), .paragraph([.text("Satz zwei.")])],
          "Zeilenumbruch außerhalb bleibt")
    check(CorrectionMath.blocks("Kosten 5$\nweiter") == [.paragraph([.text("Kosten 5$")]), .paragraph([.text("weiter")])],
          "Einzelnes $ bleibt Text")
    let json = #"{"examples": [{"title": "A", "box": [0, 0, 10, 10], "findings": [{"box": [0, 0, 5, 5], "kind": "error", "headline": "h", "text": "$a \cdot b$"}]}]}"#
    let repaired = CorrectionMath.repairJSONEscapes(json)
    check(repaired.contains(#"$a \\cdot b$"#), "Einfacher Backslash im JSON verdoppelt")
    check(CorrectionMath.repairJSONEscapes(#""\\frac \n \" ä""#) == #""\\frac \n \" ä""#, "Gültige Escapes bleiben")
    let draft = CorrectionAnswer.draft(fromJSON: json)
    check(draft?.examples.first?.findings.first?.text == "$a \\cdot b$", "Antwort mit \\cdot lesbar")

    // Splitting.
    let text = "Satz eins.\n$x^2$\nSatz mit $\\frac{1}{2}$ drin."
    check(CorrectionMath.blocks(text) == [.paragraph([.text("Satz eins.")]), .display(.scripts(v("x"), sub: nil, sup: n("2"))),
                                          .paragraph([.text("Satz mit "), .formula(.fraction(n("1"), n("2"))), .text(" drin.")])],
          "Absatz, Formelzeile, Inline")
    check(CorrectionMath.blocks("$x = 1$.") == [.display(.row([.row([v("x"), .symbol("=", .relation), n("1")]), .symbol(".", .punct)]))],
          "Formelzeile mit Punkt")
    check(CorrectionMath.blocks("\n\n Hallo \n\n") == [.paragraph([.text("Hallo")])], "Leere Zeilen fallen weg")
    check(CorrectionMath.blocks("$$x$$") == [.display(v("x"))] && CorrectionMath.blocks("\\(x\\)") == [.display(v("x"))]
          && CorrectionMath.blocks("\\[x\\]") == [.display(v("x"))], "Andere Begrenzer")
    check(parse("x^2").isSimple && parse("\\left(x_1\\right)").isSimple && !parse("\\frac{1}{2}").isSimple
          && !parse("\\sqrt{2}").isSimple && !parse("\\sum_k k").isSimple, "Einfach oder Renderer")
    check(CorrectionMath.plainText("$x^2 + \\frac{1}{3}$") == "x² + 1/3", "Als Klartext: \(CorrectionMath.plainText("$x^2 + \\frac{1}{3}$"))")
    check(CorrectionMath.plainText("Ableitung von $\\sin x$") == "Ableitung von sin x", "Klartext inline")

    // Markdown.
    check(CorrectionMath.blocks("**Wichtig:** `x` gilt") == [.paragraph([.text("Wichtig: x gilt")])], "** und Backticks weg")
    check(CorrectionMath.blocks("## Titel") == [.paragraph([.text("Titel")])], "# weg")
    check(CorrectionMath.blocks("- erster\n- zweiter\n* dritter") == [.paragraph([.text("erster")]), .paragraph([.text("zweiter")]),
                                                                     .paragraph([.text("dritter")])], "Listen werden Zeilen")
    check(CorrectionMath.blocks("$a - b$") == [.display(.row([v("a"), .symbol("−", .op), v("b")]))], "Minus in Formel bleibt")

    // Old plain answers.
    let old = "Die Kraft F₂ zeigt nach unten, also −3 kN statt 3 kN. ΣF = 0 ⇒ F₁ = 3 kN."
    check(CorrectionMath.blocks(old) == [.paragraph([.text(old)])], "Alte Antwort unverändert")
    check(CorrectionMath.plainText(old) == old, "Alte Überschrift unverändert")

    // The prompt.
    let prompt = CorrectionPrompt.system(.mode)
    check(prompt.contains(#""$\\frac{1}{3}$""#) && prompt.contains(#"\lim_{x \to 0}"#) && prompt.contains("$…$")
          && !prompt.contains("kein LaTeX") && !prompt.contains("\u{0C}") && !prompt.contains("\t"), "Prompt: Formelregeln")

    // The blur mask.
    let L = CorrectionLayout.self
    check(L.blurRamp(0) == 0 && L.blurRamp(1) == 1 && abs(L.blurRamp(0.5) - 0.5) < 1e-9, "Rampe 0 … 1")
    var monotone = true, smooth = true
    var last = 0.0
    for step in 1...200 {
        let t = Double(step) / 200
        let value = L.blurRamp(t)
        if value < last { monotone = false }
        if value - last > 0.0095 { smooth = false }
        last = value
    }
    check(monotone && smooth, "Rampe monoton und ohne Sprung")
    check(L.blurRamp(0.01) < 0.0001 && L.blurRamp(0.99) > 0.9999, "Rampe flach an beiden Enden")
    let hole = CGRect(x: 100, y: 100, width: 300, height: 200)
    let feather: CGFloat = 80
    check(L.blurAlpha(at: CGPoint(x: 250, y: 200), hole: hole, radius: 20, feather: feather) == 0
          && L.blurAlpha(at: CGPoint(x: 101, y: 150), hole: hole, radius: 20, feather: feather) == 0, "Innen klar")
    check(L.blurAlpha(at: CGPoint(x: 250, y: 100 - feather), hole: hole, radius: 20, feather: feather) == 1
          && L.blurAlpha(at: CGPoint(x: 0, y: 0), hole: hole, radius: 20, feather: feather) == 1, "Außen ganz unscharf")
    var rising = true
    var previous = -1.0
    for d in stride(from: CGFloat(0), through: 100, by: 2) {
        let value = L.blurAlpha(at: CGPoint(x: 400 + d, y: 200), hole: hole, radius: 20, feather: feather)
        if value < previous { rising = false }
        previous = value
    }
    check(rising, "Nach außen steigend")
    // Around a corner the same distance gives the same alpha as along a side: no seam.
    let side = L.blurAlpha(at: CGPoint(x: 250, y: 100 - 30), hole: hole, radius: 20, feather: feather)
    let corner = CGPoint(x: 400 - 20 + 50 / 2.0.squareRoot(), y: 100 + 20 - 50 / 2.0.squareRoot())
    check(abs(L.blurAlpha(at: corner, hole: hole, radius: 20, feather: feather) - side) < 1e-6, "Ecke wie Seite")
    check(L.blurFeather(CGSize(width: 600, height: 400)) == 80 && L.blurFeather(CGSize(width: 60, height: 40)) == 40
          && L.blurFeather(CGSize(width: 200, height: 100)) == 48, "Weiche Kante: groß 80, klein 40, dazwischen in Achterschritten")
    check(L.blurHole(CGRect(x: 10, y: 10, width: 50, height: 50)).contains(CGRect(x: 10, y: 10, width: 50, height: 50)),
          "Das Beispiel liegt ganz im klaren Teil")

    // The mode's backdrop.
    check(L.modeBackdrop(fill: nil, paperTint: 0) == .white, "Weißes Papier")
    let warm = L.modeBackdrop(fill: nil, paperTint: 1)
    check(abs(warm.red - PaperTint.full.red) < 1e-9 && abs(warm.blue - PaperTint.full.blue) < 1e-9, "Wärmeres Papier")
    let grey = ReaderColor(red: 0.9, green: 0.9, blue: 0.9)
    check(L.modeBackdrop(fill: grey, paperTint: 0) == grey, "Farbiges leeres Blatt")
    check(L.modeBackdrop(fill: ReaderColor(red: 1, green: 0.5, blue: 0.5), paperTint: 1) != ReaderColor(red: 1, green: 0.5, blue: 0.5),
          "Farbiges Blatt mit wärmerem Papier getönt")
}

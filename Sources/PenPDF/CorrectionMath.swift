//
//  CorrectionMath.swift
//  PenPDF
//
//  The texts of the correction card (Foundation only): split into paragraphs, formula lines and inline runs, markdown
//  that still arrives cleaned away, and formulas between single dollar signs read from a small LaTeX subset into a
//  tree (MathNode) that CorrectionMathView lays out. Tolerant: JSON escapes the answer lost are repaired, unknown
//  commands become their name, anything malformed still gives a tree; bounded in length and depth.
//

import Foundation

/// A formula as a tree.
indirect enum MathNode: Equatable {
    enum Kind: Equatable {
        /// Italic: single letters, lower-case Greek.
        case variable
        /// Upright: numbers, upper-case Greek, ∞ and the like.
        case upright
        /// Upright with a little room after it: sin, cos, ln …
        case function
        case op, relation, open, close, punct
    }

    case row([MathNode])
    case symbol(String, Kind)
    case fraction(MathNode, MathNode)
    case scripts(MathNode, sub: MathNode?, sup: MathNode?)
    case radical(MathNode, index: MathNode?)
    /// ∑, ∏, ∫ (a symbol) or lim, max … (a word); limits above and below in a display line.
    case bigOp(String, lower: MathNode?, upper: MathNode?)
    /// \left( … \right): delimiters as tall as the content ("" for none).
    case fenced(String, MathNode, String)
    case text(String)
    /// Room in em.
    case space(Double)

    /// Laid out as text (symbols, scripts, brackets): flows within a sentence. Fractions, roots and big operators
    /// need the renderer.
    var isSimple: Bool {
        switch self {
        case .symbol, .text, .space: return true
        case let .row(items): return items.allSatisfy(\.isSimple)
        case let .scripts(base, sub, sup): return base.isSimple && (sub?.isSimple ?? true) && (sup?.isSimple ?? true)
        case let .fenced(_, content, _): return content.isSimple
        case .fraction, .radical, .bigOp: return false
        }
    }

    /// As plain Unicode text (labels, places without the renderer).
    var plain: String {
        switch self {
        case let .row(items): return items.map(\.plain).joined()
        case let .symbol(text, kind):
            switch kind {
            case .op, .relation: return " \(text) "
            case .function: return text + " "
            default: return text
            }
        case let .fraction(num, den): return Self.grouped(num.plain) + "/" + Self.grouped(den.plain)
        case let .scripts(base, sub, sup):
            return base.plain + (sub.map { Self.script($0.plain, Self.subscripts, "_") } ?? "")
                + (sup.map { Self.script($0.plain, Self.superscripts, "^") } ?? "")
        case let .radical(content, index):
            return (index.map { Self.script($0.plain, Self.superscripts, "^") } ?? "") + "√" + Self.grouped(content.plain)
        case let .bigOp(name, lower, upper):
            return name + (lower.map { Self.script($0.plain, Self.subscripts, "_") } ?? "")
                + (upper.map { Self.script($0.plain, Self.superscripts, "^") } ?? "") + " "
        case let .fenced(left, content, right): return left + content.plain + right
        case let .text(text): return text
        case let .space(em): return em >= 0.25 ? " " : ""
        }
    }

    private static func grouped(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespaces)
        return text.count <= 1 || text.allSatisfy({ $0.isNumber || $0.isLetter }) ? text : "(\(text))"
    }

    private static let superscripts: [Character: Character] = ["0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶",
        "7": "⁷", "8": "⁸", "9": "⁹", "+": "⁺", "−": "⁻", "-": "⁻", "=": "⁼", "(": "⁽", ")": "⁾", "n": "ⁿ", "i": "ⁱ", "x": "ˣ", "k": "ᵏ", "′": "′"]
    private static let subscripts: [Character: Character] = ["0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆",
        "7": "₇", "8": "₈", "9": "₉", "+": "₊", "−": "₋", "-": "₋", "=": "₌", "(": "₍", ")": "₎", "n": "ₙ", "i": "ᵢ", "x": "ₓ", "k": "ₖ"]

    private static func script(_ text: String, _ table: [Character: Character], _ mark: String) -> String {
        let text = text.replacingOccurrences(of: " ", with: "")
        if !text.isEmpty, text.allSatisfy({ table[$0] != nil }) { return String(text.map { table[$0]! }) }
        return text.count == 1 ? mark + text : "\(mark)(\(text))"
    }
}

/// A run of a paragraph.
enum MathInline: Equatable {
    case text(String)
    case formula(MathNode)
}

/// A paragraph of running text (with inline formulas) or a line that is one formula (shown centred, larger).
enum MathBlock: Equatable {
    case paragraph([MathInline])
    case display(MathNode)
}

enum CorrectionMath {
    /// Longest formula read (longer ones are cut); deepest nesting read (deeper braces stay text).
    static let maxLength = 2000
    static let maxDepth = 24

    /// The card's text in blocks: one per line (empty lines dropped); a line that is a single formula is a display
    /// line. A text without "$" and line breaks is one paragraph of one run, as before.
    static func blocks(_ text: String) -> [MathBlock] {
        let text = normalizeDelimiters(repairEscapes(text))
        var blocks: [MathBlock] = []
        for raw in text.components(separatedBy: "\n") {
            let line = cleanMarkdown(raw)
            guard !line.isEmpty else { continue }
            let runs = inline(line)
            if runs.count == 1, case let .formula(node) = runs[0] {
                blocks.append(.display(node))
            } else if runs.count == 2, case let .formula(node) = runs[0], case let .text(tail) = runs[1],
                      tail.count <= 2, tail.allSatisfy({ ".,;:".contains($0) }) {
                // "$…$." : a formula line with its full stop.
                blocks.append(.display(.row([node, .symbol(tail, .punct)])))
            } else {
                blocks.append(.paragraph(runs))
            }
        }
        return blocks
    }

    /// The text as plain Unicode (headlines, the sheet's marks): formulas flattened, markdown removed.
    static func plainText(_ text: String) -> String {
        blocks(text).map { block -> String in
            switch block {
            case let .display(node): return node.plain
            case let .paragraph(runs):
                return runs.map { run -> String in
                    switch run {
                    case let .text(text): return text
                    case let .formula(node): return node.plain.trimmingCharacters(in: .whitespaces)
                    }
                }.joined()
            }
        }.joined(separator: " ").replacingOccurrences(of: "  ", with: " ")
    }

    /// A line in runs: text and the formulas between pairs of "$" (a last unpaired "$" stays text).
    static func inline(_ line: String) -> [MathInline] {
        let parts = line.components(separatedBy: "$")
        var runs: [MathInline] = []
        for (index, part) in parts.enumerated() {
            let formula = index % 2 == 1 && index < parts.count - 1
            if formula {
                if !part.trimmingCharacters(in: .whitespaces).isEmpty { runs.append(.formula(parse(part))) }
            } else {
                let text = index % 2 == 1 ? "$" + part : part
                guard !text.isEmpty else { continue }
                if case let .text(last)? = runs.last {
                    runs[runs.count - 1] = .text(last + text)
                } else {
                    runs.append(.text(text))
                }
            }
        }
        // Space at the line's ends goes.
        if case let .text(first)? = runs.first {
            let trimmed = String(first.drop(while: { $0 == " " }))
            if trimmed.isEmpty { runs.removeFirst() } else { runs[0] = .text(trimmed) }
        }
        if case let .text(last)? = runs.last {
            let trimmed = String(last.reversed().drop(while: { $0 == " " }).reversed())
            if trimmed.isEmpty { runs.removeLast() } else { runs[runs.count - 1] = .text(trimmed) }
        }
        return runs
    }

    /// One formula (without its "$") as a tree.
    static func parse(_ source: String) -> MathNode {
        var parser = MathParser(Array(source.prefix(maxLength)))
        let node = parser.row(.end, depth: 0)
        if case let .row(items) = node, items.count == 1 { return items[0] }
        return node
    }

    /// JSON escapes that ate a backslash inside a formula ("\frac" read as form feed + "rac", "\to" as tab + "o",
    /// "\neq" as line break + "eq", "\right" as return + "ight", "\beta" as backspace + "eta"): repaired.
    static func repairEscapes(_ text: String) -> String {
        let controls: [Character: String] = ["\u{0C}": "f", "\t": "t", "\n": "n", "\r": "r", "\u{08}": "b"]
        guard text.contains("$"), text.contains(where: { controls[$0] != nil }) else { return text }
        let chars = Array(text)
        // The last "$" of an odd number is no delimiter.
        let dollars = chars.indices.filter { chars[$0] == "$" }
        let limit = dollars.count % 2 == 1 ? dollars.last! : chars.count
        var out = "", inFormula = false
        for (index, char) in chars.enumerated() {
            if char == "$", index < limit { inFormula.toggle() }
            if inFormula, let letter = controls[char], index + 1 < chars.count, chars[index + 1].isLetter {
                out += "\\" + letter
            } else {
                out.append(char)
            }
        }
        return out
    }

    /// Single backslashes before characters JSON does not escape ("\cdot", "\sqrt", "\alpha"): doubled, so that the
    /// object can be read at all.
    static func repairJSONEscapes(_ json: String) -> String {
        let chars = Array(json)
        var out = "", index = 0
        while index < chars.count {
            let char = chars[index]
            if char == "\\", index + 1 < chars.count {
                let next = chars[index + 1]
                let hex = index + 5 < chars.count && chars[(index + 2)...(index + 5)].allSatisfy(\.isHexDigit)
                if "\"\\/bfnrt".contains(next) || (next == "u" && hex) {
                    out.append(char); out.append(next)
                } else {
                    out += "\\\\"; out.append(next)
                }
                index += 2
            } else {
                out.append(char)
                index += 1
            }
        }
        return out
    }

    /// "$$…$$", "\(…\)" and "\[…\]" as "$…$".
    static func normalizeDelimiters(_ text: String) -> String {
        guard text.contains("$$") || text.contains("\\(") || text.contains("\\[") else { return text }
        var text = text.replacingOccurrences(of: "$$", with: "$")
        for delimiter in ["\\(", "\\)", "\\[", "\\]"] { text = text.replacingOccurrences(of: delimiter, with: "$") }
        return text
    }

    /// Markdown that still arrives: no **, __, backticks, no leading # or list marks.
    static func cleanMarkdown(_ line: String) -> String {
        var line = line.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("#") {
            line = String(line.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)
        }
        for mark in ["- ", "* ", "• ", "+ ", "– "] where line.hasPrefix(mark) {
            line = String(line.dropFirst(mark.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        for mark in ["**", "__", "`"] { line = line.replacingOccurrences(of: mark, with: "") }
        return line
    }
}

/// Recursive descent over the subset; every path consumes input, braces deeper than maxDepth stay text.
private struct MathParser {
    enum Stop { case end, brace, bracket, right }

    let chars: [Character]
    var index = 0

    init(_ chars: [Character]) { self.chars = chars }

    private var current: Character? { index < chars.count ? chars[index] : nil }

    private mutating func skipSpaces() {
        while let char = current, char.isWhitespace { index += 1 }
    }

    mutating func row(_ stop: Stop, depth: Int) -> MathNode {
        var items: [MathNode] = []
        while true {
            skipSpaces()
            guard let char = current else { break }
            switch (stop, char) {
            case (.brace, "}"), (.bracket, "]"):
                index += 1
                return .row(items)
            case (.right, "\\") where peekCommand() == "right":
                return .row(items)
            case (.end, "}"):
                // A stray brace.
                index += 1
                continue
            case (_, "}"):
                // Closes an outer group: left to it.
                return .row(items)
            default:
                break
            }
            var base: MathNode
            if char == "^" || char == "_" {
                base = .row([])
            } else {
                base = atom(depth: depth)
            }
            base = scripts(on: base, depth: depth)
            items.append(base)
        }
        return .row(items)
    }

    /// "^" and "_" after a base: scripts, or the limits of a big operator.
    private mutating func scripts(on base: MathNode, depth: Int) -> MathNode {
        var base = base
        var sub: MathNode?, sup: MathNode?
        var count = 0
        while true {
            skipSpaces()
            guard let char = current, char == "^" || char == "_" else { break }
            index += 1
            let argument = self.argument(depth: depth + 1)
            // "x^^^^…": a few levels, the rest read and dropped.
            count += 1
            guard count <= 6 else { continue }
            if char == "^" {
                if sup != nil { base = .scripts(base, sub: sub, sup: sup); sub = nil }
                sup = argument
            } else {
                if sub != nil { base = .scripts(base, sub: sub, sup: sup); sup = nil }
                sub = argument
            }
        }
        guard sub != nil || sup != nil else { return base }
        if case let .bigOp(name, lower, upper) = base, lower == nil, upper == nil { return .bigOp(name, lower: sub, upper: sup) }
        return .scripts(base, sub: sub, sup: sup)
    }

    /// A group in braces or a single atom.
    private mutating func argument(depth: Int) -> MathNode {
        skipSpaces()
        guard let char = current else { return .row([]) }
        if char == "{" {
            index += 1
            return group(depth: depth)
        }
        if char == "\\" { return command(depth: depth) }
        if char == "}" || char == "^" || char == "_" { return .row([]) }
        index += 1
        return Self.symbol(char)
    }

    /// After "{": up to the matching "}".
    private mutating func group(depth: Int) -> MathNode {
        guard depth < CorrectionMath.maxDepth else { return .text(rawGroup()) }
        let node = row(.brace, depth: depth + 1)
        if case let .row(items) = node, items.count == 1 { return items[0] }
        return node
    }

    /// After "{": the text up to the matching "}", not parsed.
    private mutating func rawGroup() -> String {
        var level = 1, text = ""
        while let char = current {
            index += 1
            if char == "{" { level += 1 } else if char == "}" { level -= 1; if level == 0 { break } }
            text.append(char)
        }
        return text
    }

    private mutating func atom(depth: Int) -> MathNode {
        let char = chars[index]
        if char == "{" {
            index += 1
            return group(depth: depth)
        }
        if char == "\\" { return command(depth: depth) }
        if char.isNumber {
            var number = ""
            while let next = current {
                if next.isNumber {
                    number.append(next)
                } else if next == "." || next == ",", index + 1 < chars.count, chars[index + 1].isNumber, !number.isEmpty {
                    number.append(next)
                } else {
                    break
                }
                index += 1
            }
            return .symbol(number, .upright)
        }
        index += 1
        return Self.symbol(char)
    }

    private func peekCommand() -> String {
        var name = "", position = index + 1
        while position < chars.count, chars[position].isLetter { name.append(chars[position]); position += 1 }
        return name
    }

    private mutating func command(depth: Int) -> MathNode {
        index += 1
        guard let char = current else { return .row([]) }
        guard char.isLetter else {
            index += 1
            switch char {
            case ",": return .space(0.17)
            case ":", ">": return .space(0.22)
            case ";": return .space(0.28)
            case "!": return .space(-0.17)
            case " ", "\\": return .space(0.33)
            case "{": return .symbol("{", .open)
            case "}": return .symbol("}", .close)
            case "|": return .symbol("‖", .punct)
            default: return .symbol(String(char), .punct)
            }
        }
        var name = ""
        while let next = current, next.isLetter { name.append(next); index += 1 }
        if depth > CorrectionMath.maxDepth, Self.nesting.contains(name) { return .text(name) }
        switch name {
        case "frac", "dfrac", "tfrac", "cfrac":
            let num = argument(depth: depth + 1)
            return .fraction(num, argument(depth: depth + 1))
        case "sqrt":
            skipSpaces()
            var rootIndex: MathNode?
            if current == "[" {
                index += 1
                rootIndex = depth < CorrectionMath.maxDepth ? Self.single(row(.bracket, depth: depth + 1)) : .text("")
            }
            return .radical(argument(depth: depth + 1), index: rootIndex)
        case "sum": return .bigOp("∑", lower: nil, upper: nil)
        case "prod": return .bigOp("∏", lower: nil, upper: nil)
        case "int": return .bigOp("∫", lower: nil, upper: nil)
        case "iint": return .bigOp("∬", lower: nil, upper: nil)
        case "oint": return .bigOp("∮", lower: nil, upper: nil)
        case "lim", "max", "min", "sup", "inf", "limsup", "liminf":
            return .bigOp(name, lower: nil, upper: nil)
        case "text", "textrm", "mbox", "textit", "textbf", "mathrm", "operatorname":
            skipSpaces()
            guard current == "{" else { return .text("") }
            index += 1
            let text = rawGroup()
            return name == "mathrm" || name == "operatorname" ? .symbol(text, .function) : .text(text)
        case "mathbb":
            let letter = argument(depth: depth + 1).plain
            let map = ["N": "ℕ", "Z": "ℤ", "Q": "ℚ", "R": "ℝ", "C": "ℂ"]
            return .symbol(map[letter] ?? letter, .upright)
        case "mathbf", "boldsymbol", "mathit", "vec", "overline", "bar", "hat":
            // No accents or bold: the content as it is.
            return argument(depth: depth + 1)
        case "left":
            let left = delimiter()
            let content = depth < CorrectionMath.maxDepth ? Self.single(row(.right, depth: depth + 1)) : .row([])
            var right = ""
            if peekCommand() == "right", current == "\\" {
                index += 1 + 5
                right = delimiter()
            }
            return .fenced(left, content, right)
        case "right":
            let right = delimiter()
            return .symbol(right, .close)
        case "quad": return .space(1)
        case "qquad": return .space(2)
        default:
            if let symbol = Self.commands[name] { return .symbol(symbol.0, symbol.1) }
            if Self.functions.contains(name) { return .symbol(name, .function) }
            return .text(name)
        }
    }

    /// The delimiter after \left or \right ("." none).
    private mutating func delimiter() -> String {
        skipSpaces()
        guard let char = current else { return "" }
        index += 1
        switch char {
        case ".": return ""
        case "\\":
            if let next = current, !next.isLetter {
                index += 1
                return next == "|" ? "‖" : String(next)
            }
            var name = ""
            while let next = current, next.isLetter { name.append(next); index += 1 }
            return ["langle": "⟨", "rangle": "⟩", "lvert": "|", "rvert": "|", "lVert": "‖", "rVert": "‖",
                    "lbrace": "{", "rbrace": "}", "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉"][name] ?? ""
        default:
            return String(char)
        }
    }

    static func single(_ node: MathNode) -> MathNode {
        if case let .row(items) = node, items.count == 1 { return items[0] }
        return node
    }

    static func symbol(_ char: Character) -> MathNode {
        switch char {
        case "-", "−": return .symbol("−", .op)
        case "+", "±", "∓", "·", "×", "÷", "∪", "∩": return .symbol(String(char), .op)
        case "*": return .symbol("·", .op)
        case "=", "<", ">", "≤", "≥", "≠", "≈", "→", "⇒", "⇔", "∈", "≡", "↦", "⟹", "⟺":
            return .symbol(String(char), .relation)
        case "(", "[": return .symbol(String(char), .open)
        case ")", "]": return .symbol(String(char), .close)
        case "'": return .symbol("′", .punct)
        case ",", ";", "!", ".", ":", "|", "/": return .symbol(String(char), .punct)
        default:
            return .symbol(String(char), char.isLetter && !"ℕℤℚℝℂ∞".contains(char) ? .variable : .upright)
        }
    }

    /// Commands that nest: plain text beyond maxDepth.
    static let nesting: Set<String> = ["frac", "dfrac", "tfrac", "cfrac", "sqrt", "left", "mathbf", "boldsymbol", "mathit",
                                       "vec", "overline", "bar", "hat", "mathbb"]

    static let functions: Set<String> = ["sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh", "cosh",
                                         "tanh", "log", "ln", "lg", "exp", "det", "dim", "ker", "deg", "arg", "gcd", "Re", "Im", "sgn"]

    static let commands: [String: (String, MathNode.Kind)] = {
        var map: [String: (String, MathNode.Kind)] = [:]
        let lower = ["alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε", "zeta": "ζ",
                     "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ", "nu": "ν",
                     "xi": "ξ", "pi": "π", "rho": "ρ", "sigma": "σ", "tau": "τ", "upsilon": "υ", "phi": "φ", "varphi": "φ",
                     "chi": "χ", "psi": "ψ", "omega": "ω", "ell": "ℓ"]
        for (name, symbol) in lower { map[name] = (symbol, .variable) }
        let upright = ["Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ",
                       "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω", "infty": "∞", "partial": "∂", "nabla": "∇",
                       "forall": "∀", "exists": "∃", "emptyset": "∅", "varnothing": "∅", "neg": "¬", "lnot": "¬",
                       "angle": "∠", "degree": "°", "ldots": "…", "dots": "…", "cdots": "⋯", "prime": "′", "hbar": "ℏ"]
        for (name, symbol) in upright { map[name] = (symbol, .upright) }
        let ops = ["cdot": "·", "times": "×", "pm": "±", "mp": "∓", "div": "÷", "cup": "∪", "cap": "∩", "setminus": "∖",
                   "circ": "∘", "wedge": "∧", "land": "∧", "vee": "∨", "lor": "∨", "ast": "∗"]
        for (name, symbol) in ops { map[name] = (symbol, .op) }
        let relations = ["to": "→", "rightarrow": "→", "Rightarrow": "⇒", "implies": "⇒", "leftarrow": "←", "gets": "←",
                         "Leftarrow": "⇐", "Leftrightarrow": "⇔", "iff": "⇔", "leftrightarrow": "↔", "le": "≤", "leq": "≤",
                         "ge": "≥", "geq": "≥", "ne": "≠", "neq": "≠", "approx": "≈", "equiv": "≡", "sim": "∼", "in": "∈",
                         "notin": "∉", "subset": "⊂", "subseteq": "⊆", "mapsto": "↦", "perp": "⊥", "parallel": "∥",
                         "propto": "∝", "coloneqq": "≔", "ll": "≪", "gg": "≫"]
        for (name, symbol) in relations { map[name] = (symbol, .relation) }
        return map
    }()
}

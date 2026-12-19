//
//  CorrectionModel.swift
//  PenPDF
//
//  The correction mode's data, Foundation only:
//  • CorrectionDraft: what the AI sends in its ```penpdf-korrektur block (picture coordinates), read tolerantly
//    and bounded (CorrectionAnswer.parse); sketches ("skizze") via CorrectionSketchReader,
//  • CorrectionSet: the same anchored to sheets (region ids, CorrectionRegion in review.json) and kept with its
//    review round in feedback.json, with the progress (where the user is, what was seen and corrected),
//  • CorrectionFlow: the order of the cards, resuming, the counts, "all correct", and merging a re-check.
//

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// "Antwort der KI": what a review asks Claude for.
enum CorrectionAnswerMode: String, CaseIterable, Sendable {
    /// The usual text and the block for the correction mode (default).
    case both
    /// The block and a one-sentence summary.
    case mode
    /// The text and the marks only, as before the correction mode (answer format json_schema).
    case text

    static let key = "correctionAnswer"

    static var current: CorrectionAnswerMode {
        UserDefaults.standard.string(forKey: key).flatMap(CorrectionAnswerMode.init(rawValue:)) ?? .both
    }

    var title: String {
        switch self {
        case .both: return tr("Text und Korrekturmodus")
        case .mode: return tr("Nur Korrekturmodus")
        case .text: return tr("Nur Text")
        }
    }
}

// MARK: - Claude's block

/// A box on a picture, 0…1000 of its width and height.
struct CorrectionBox: Equatable, Sendable {
    var image: Int
    var x: Double, y: Double, width: Double, height: Double
}

/// The block as Claude wrote it, validated and bounded; boxes still in picture coordinates.
struct CorrectionDraft: Equatable, Sendable {
    struct Finding: Equatable, Sendable {
        var box: CorrectionBox?
        /// "error" or "hint".
        var kind: String
        var headline: String
        var text: String
        var steps: [String]
        /// Re-check: the id of the earlier finding this one still is.
        var of: String?
        var sketch: CorrectionSketch? = nil
        /// The steps' sketches, by the steps' positions; empty when no step has one.
        var stepSketches: [CorrectionSketch?] = []
    }

    struct Section: Equatable, Sendable {
        var title: String
        var box: CorrectionBox?
        var findings: [Finding]
    }

    struct Example: Equatable, Sendable {
        /// Claude's id (a re-check answers with the ids it was given).
        var id: String
        var title: String
        var box: CorrectionBox?
        var correct: Bool
        var summary: String
        var findings: [Finding]
        var sections: [Section]
        /// Correct lines, lit up green.
        var ok: [CorrectionBox]
        /// Re-check: ids of earlier findings that are right now.
        var fixed: [String]
        /// A sketch for the overview.
        var sketch: CorrectionSketch? = nil
    }

    var examples: [Example]
    /// The request's code the chat put into the block ("code"), digits only; nil without one.
    var code: String?

    /// The marks drawn on the sheets (ReviewMark), derived so nothing is said twice: a frame per finding, a tick
    /// per correct line.
    var marks: [ReviewMark] {
        var marks: [ReviewMark] = []
        for example in examples {
            for finding in example.findings + example.sections.flatMap(\.findings) {
                guard let box = finding.box else { continue }
                marks.append(ReviewMark(image: box.image, x: box.x, y: box.y, width: box.width, height: box.height,
                                        kind: finding.kind, text: CorrectionMath.plainText(finding.headline)))
            }
            for box in example.ok {
                marks.append(ReviewMark(image: box.image, x: box.x, y: box.y, width: box.width, height: box.height, kind: "ok", text: ""))
            }
        }
        return marks
    }
}

/// Reads an answer: the prose, the block, or the old JSON answer.
enum CorrectionAnswer {
    static let fence = "penpdf-korrektur"
    static let maxText = 400_000
    static let maxExamples = 30
    static let maxSections = 12
    static let maxFindingsPerPart = 40
    static let maxFindings = 120
    static let maxSteps = 8
    static let maxOK = 40
    static let maxImage = 99

    struct Parsed: Equatable {
        /// The text for the feedback (without the block and the code line).
        var prose: String
        var draft: CorrectionDraft?
        /// Marks of an answer in the old JSON form ({feedback, marks}); nil otherwise.
        var legacyMarks: [ReviewMark]?
        /// A block was there (the fence, or an object with "examples") but could not be read: the answer is only
        /// text now, which a caller waiting for a block may want to say rather than take as done.
        var unreadableBlock = false
    }

    static func parse(_ answer: String) -> Parsed {
        var text = answer.count > maxText ? String(answer.prefix(maxText)) : answer
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
        var prose = text
        var json: String?
        if let open = text.range(of: "```" + fence, options: .caseInsensitive)
            ?? text.range(of: "``` " + fence, options: .caseInsensitive) {
            let rest = text[open.upperBound...]
            // The block ends at a fence on a line of its own; a fence inside the JSON (```svg around a sketch) does
            // not end it. Tried in that order, then any fence, then the end.
            let fences = closingFences(in: rest)
            var chosen = fences.first
            var draft: CorrectionDraft?
            for close in fences.map(Optional.some) + [nil] {
                if let read = self.draft(fromJSON: String(rest[..<(close?.lowerBound ?? rest.endIndex)])) {
                    chosen = close
                    draft = read
                    break
                }
            }
            prose = String(text[..<open.lowerBound]) + (chosen.map { String(rest[$0.upperBound...]) } ?? "")
            return Parsed(prose: cleanProse(prose), draft: draft, legacyMarks: nil, unreadableBlock: draft == nil)
        } else if let key = text.range(of: #""examples""#), let start = text[..<key.lowerBound].lastIndex(of: "{") {
            // The fence forgotten or another one (```json): the object around "examples" ("code" may come first),
            // to its own closing brace — a remark after it (with "}" in a formula) stays prose.
            var before = String(text[..<start])
            if before.hasSuffix("```json\n") { before.removeLast(8) } else if before.hasSuffix("```\n") { before.removeLast(4) }
            if let end = objectEnd(text, from: start) {
                json = String(text[start...end])
                var after = String(text[text.index(after: end)...])
                if after.hasPrefix("\n```") { after.removeFirst(4) } else if after.hasPrefix("```") { after.removeFirst(3) }
                prose = before + after
            } else {
                json = String(text[start...])
                prose = before
            }
        }
        prose = cleanProse(prose)
        if let json {
            let draft = draft(fromJSON: json)
            return Parsed(prose: prose, draft: draft, legacyMarks: nil, unreadableBlock: draft == nil)
        }
        // The old form: {"feedback": …, "marks": [...]}, with or without a fence.
        struct Old: Decodable { let feedback: String; let marks: [ReviewMark] }
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
           let old = try? JSONDecoder().decode(Old.self, from: Data(text[start...end].utf8)) {
            return Parsed(prose: old.feedback.trimmingCharacters(in: .whitespacesAndNewlines), draft: nil,
                          legacyMarks: old.marks.map { var mark = $0; mark.kind = mark.kind.lowercased(); return mark })
        }
        return Parsed(prose: prose, draft: nil, legacyMarks: nil)
    }

    /// The fences after a block's opening: those at the start of a line first, then the others (at most 6: each is a
    /// try at reading the JSON).
    static func closingFences(in rest: Substring) -> [Range<Substring.Index>] {
        var atLineStart: [Range<Substring.Index>] = [], inside: [Range<Substring.Index>] = []
        var from = rest.startIndex
        while atLineStart.count + inside.count < 6, let found = rest[from...].range(of: "```") {
            let lineStart = rest[..<found.lowerBound].last { $0 != " " && $0 != "\t" }
            if lineStart == nil || lineStart == "\n" { atLineStart.append(found) } else { inside.append(found) }
            from = found.upperBound
        }
        return atLineStart + inside
    }

    /// Without the code line a chat answer repeats and without trailing fences.
    static func cleanProse(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n").filter { line in
            !line.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("penpdf-code:")
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The object in `json` (from its first "{" to its last "}"); nil if it cannot be read or holds no example.
    static func draft(fromJSON json: String) -> CorrectionDraft? {
        guard let start = json.firstIndex(of: "{"), let last = json.lastIndex(of: "}"), start < last else { return nil }
        // The object to its own closing brace (strings respected); if the braces do not add up, to the last one.
        let balanced = objectEnd(json, from: start).map { String(json[start...$0]) }
        let whole = String(json[start...last])
        for text in balanced == nil || balanced == whole ? [whole] : [balanced!, whole] {
            if let draft = draft(object: text) { return draft }
        }
        return nil
    }

    /// The draft in one JSON object's text, tried as it is and then repaired step by step.
    private static func draft(object text: String) -> CorrectionDraft? {
        // Formulas with single backslashes ("\cdot") are no valid JSON: read again with them doubled. Chat answers
        // also bring trailing commas, // comments and raw line breaks inside strings.
        let read = { (text: String) in try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] }
        // Then with the sketches' SVG made fit for a JSON string (quotes, line breaks, fences a chat left in), last
        // without the sketches at all: a broken sketch never costs the rest.
        let lazy: [() -> String] = [
            { text }, { CorrectionMath.repairJSONEscapes(text) },
            { CorrectionMath.repairJSONEscapes(CorrectionSketchReader.escapingControls(relaxed(text))) },
            { CorrectionSketchReader.escapingControls(CorrectionSketchReader.repairingSVGStrings(CorrectionSketchReader.removingFences(text))) },
            { CorrectionMath.repairJSONEscapes(CorrectionSketchReader.escapingControls(relaxed(
                CorrectionSketchReader.repairingSVGStrings(CorrectionSketchReader.removingFences(text))))) },
            { CorrectionMath.repairJSONEscapes(CorrectionSketchReader.escapingControls(relaxed(
                CorrectionSketchReader.removingSVG(CorrectionSketchReader.removingFences(text))))) },
        ]
        var found: [String: Any]?
        for attempt in lazy {
            if let object = read(attempt()) { found = object; break }
        }
        guard let object = found, let list = object["examples"] as? [Any] else { return nil }
        var total = 0
        var sketches = 0
        /// A sketch while the answer's budget lasts.
        func sketch(_ raw: [String: Any]) -> CorrectionSketch? {
            guard sketches < CorrectionSketchReader.maxPerAnswer,
                  let value = raw["skizze"] ?? raw["sketch"] ?? raw["svg"],
                  let read = CorrectionSketchReader.read(value, caption: raw["skizze_text"] ?? raw["skizzeText"]) else { return nil }
            sketches += 1
            return read
        }
        var examples: [CorrectionDraft.Example] = []
        for (index, item) in list.prefix(maxExamples).enumerated() {
            guard let raw = item as? [String: Any] else { continue }
            let image = int(raw["image"]) ?? 0
            let box = self.box(raw["box"], image: image)
            func findings(_ value: Any?, image: Int) -> [CorrectionDraft.Finding] {
                guard let list = value as? [Any] else { return [] }
                var result: [CorrectionDraft.Finding] = []
                for item in list.prefix(maxFindingsPerPart) where total < maxFindings {
                    guard let raw = item as? [String: Any] else { continue }
                    let headline = string(raw["headline"], 140), text = string(raw["text"], 700)
                    guard !headline.isEmpty || !text.isEmpty else { continue }
                    let kind = string(raw["kind"], 10).lowercased()
                    // A step is a text or {"text", "skizze"}.
                    var steps: [String] = [], stepSketches: [CorrectionSketch?] = []
                    for item in (raw["steps"] as? [Any] ?? []).prefix(maxSteps) {
                        let object = item as? [String: Any]
                        let value: Any? = object == nil ? item : object?["text"]
                        let text = string(value, 300)
                        let drawn = object.flatMap(sketch)
                        guard !text.isEmpty || drawn != nil else { continue }
                        steps.append(text)
                        stepSketches.append(drawn)
                    }
                    let own = int(raw["image"]) ?? image
                    result.append(CorrectionDraft.Finding(box: self.box(raw["box"], image: own), kind: kind == "hint" ? "hint" : "error",
                                                          headline: headline.isEmpty ? String(text.prefix(60)) : headline,
                                                          text: text, steps: steps,
                                                          of: raw["of"].map { string($0, 40) }.flatMap { $0.isEmpty ? nil : $0 },
                                                          sketch: sketch(raw),
                                                          stepSketches: stepSketches.contains { $0 != nil } ? stepSketches : []))
                    total += 1
                }
                return result
            }
            let direct = findings(raw["findings"], image: image)
            var sections: [CorrectionDraft.Section] = []
            for item in (raw["sections"] as? [Any] ?? []).prefix(maxSections) {
                guard let section = item as? [String: Any] else { continue }
                let own = int(section["image"]) ?? image
                let found = findings(section["findings"], image: own)
                let title = string(section["title"], 80)
                guard !found.isEmpty || !title.isEmpty else { continue }
                sections.append(CorrectionDraft.Section(title: title, box: self.box(section["box"], image: own), findings: found))
            }
            let ok = (raw["ok"] as? [Any] ?? []).prefix(maxOK).compactMap { self.box($0, image: image) }
            let fixed = (raw["fixed"] as? [Any] ?? []).prefix(maxFindings).map { string($0, 40) }.filter { !$0.isEmpty }
            let id = string(raw["id"], 40)
            let title = string(raw["title"], 80)
            let hasErrors = (direct + sections.flatMap(\.findings)).contains { $0.kind == "error" }
            examples.append(CorrectionDraft.Example(
                id: id.isEmpty ? "b\(index + 1)" : id, title: title.isEmpty ? tr("Beispiel \(index + 1)") : title, box: box,
                correct: (bool(raw["correct"]) ?? !hasErrors) && !hasErrors, summary: string(raw["summary"], 900),
                findings: direct, sections: sections, ok: Array(ok), fixed: Array(fixed), sketch: sketch(raw)))
        }
        guard !examples.isEmpty else { return nil }
        let code = string(object["code"], 20).filter(\.isNumber)
        return CorrectionDraft(examples: examples, code: code.count == 6 ? code : nil)
    }

    // MARK: Chat-style JSON

    /// The index of the "}" closing the object that opens at `start`, braces inside strings not counted; nil if the
    /// braces do not add up.
    static func objectEnd(_ text: String, from start: String.Index) -> String.Index? {
        var depth = 0
        var inString = false, escaped = false
        var index = start
        while index < text.endIndex {
            let char = text[index]
            if inString {
                if escaped { escaped = false } else if char == "\\" { escaped = true } else if char == "\"" { inString = false }
            } else if char == "\"" {
                inString = true
            } else if char == "{" {
                depth += 1
            } else if char == "}" {
                depth -= 1
                if depth == 0 { return index }
                if depth < 0 { return nil }
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// Without what JSON does not allow but chats write: // and /* */ comments and commas before "}" or "]",
    /// outside strings only (Foundation's reader takes neither, on Linux at all).
    static func relaxed(_ json: String) -> String {
        let chars = Array(json)
        var out = ""
        out.reserveCapacity(chars.count)
        var inString = false, escaped = false
        var i = 0
        while i < chars.count {
            let char = chars[i]
            if inString {
                if escaped { escaped = false } else if char == "\\" { escaped = true } else if char == "\"" { inString = false }
                out.append(char)
                i += 1
                continue
            }
            if char == "\"" {
                inString = true
            } else if char == "/", i + 1 < chars.count, chars[i + 1] == "/" {
                while i < chars.count, chars[i] != "\n" { i += 1 }
                continue
            } else if char == "/", i + 1 < chars.count, chars[i + 1] == "*" {
                i += 2
                while i + 1 < chars.count, !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
                i += 2
                continue
            } else if char == "," {
                var j = i + 1
                while j < chars.count, chars[j].isWhitespace { j += 1 }
                if j < chars.count, chars[j] == "}" || chars[j] == "]" {
                    i += 1
                    continue
                }
            }
            out.append(char)
            i += 1
        }
        return out
    }

    // Loose readers: numbers may come as strings, texts as numbers.

    static func string(_ value: Any?, _ limit: Int) -> String {
        var text: String
        switch value {
        case let value as String: text = value
        case let value as NSNumber: text = value.stringValue
        default: return ""
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
    }

    static func double(_ value: Any?) -> Double? {
        switch value {
        case let value as NSNumber: return value.doubleValue.isFinite ? value.doubleValue : nil
        case let value as String: return Double(value.trimmingCharacters(in: .whitespaces)).flatMap { $0.isFinite ? $0 : nil }
        default: return nil
        }
    }

    static func int(_ value: Any?) -> Int? {
        guard let number = double(value), abs(number) < 1e6 else { return nil }
        return Int(number.rounded())
    }

    static func bool(_ value: Any?) -> Bool? {
        switch value {
        case let value as Bool: return value
        case let value as String: return ["true", "ja", "yes", "1"].contains(value.lowercased())
        case let value as NSNumber: return value.intValue != 0
        default: return nil
        }
    }

    /// [x, y, w, h], [image, x, y, w, h], {x, y, width, height[, image]} or {left, top, right, bottom[, image]} (also
    /// x1, y1, x2, y2); nil if not readable, empty or off the picture.
    static func box(_ value: Any?, image: Int) -> CorrectionBox? {
        var picture = image
        var numbers: [Double] = []
        if let list = value as? [Any] {
            numbers = list.compactMap(double)
            guard numbers.count == list.count else { return nil }
            if numbers.count == 5 {
                // Bounded before it becomes an Int (1e20 would trap).
                guard numbers[0].isFinite, abs(numbers[0]) <= Double(maxImage) + 1 else { return nil }
                picture = Int(numbers[0].rounded())
                numbers.removeFirst()
            }
        } else if let object = value as? [String: Any] {
            // Edges by name (the chat's form, CorrectionPrompt.block): no order of four numbers to mix up.
            let left = double(object["left"] ?? object["x1"]), top = double(object["top"] ?? object["y1"])
            let right = double(object["right"] ?? object["x2"]), bottom = double(object["bottom"] ?? object["y2"])
            if let left, let top, let right, let bottom {
                numbers = [left, top, right - left, bottom - top]
            } else {
                numbers = [object["x"], object["y"], object["width"] ?? object["w"], object["height"] ?? object["h"]].compactMap(double)
            }
            picture = int(object["image"]) ?? image
        }
        guard numbers.count == 4, picture >= 0, picture <= maxImage,
              let clamped = clamp(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]) else { return nil }
        return CorrectionBox(image: picture, x: clamped.x, y: clamped.y, width: clamped.width, height: clamped.height)
    }

    /// Like ReaderReviewMapping.clampedBox: inside 0…1000, nil if nothing is left.
    static func clamp(x: Double, y: Double, width: Double, height: Double) -> (x: Double, y: Double, width: Double, height: Double)? {
        var left = x, right = x + width, top = y, bottom = y + height
        if right < left { swap(&left, &right) }
        if bottom < top { swap(&top, &bottom) }
        left = min(max(left, 0), 1000); right = min(max(right, 0), 1000)
        top = min(max(top, 0), 1000); bottom = min(max(bottom, 0), 1000)
        guard right - left > 0.5, bottom - top > 0.5 else { return nil }
        return (left, top, right - left, bottom - top)
    }
}

// MARK: - Anchored to the sheets

struct CorrectionFinding: Codable, Equatable, Identifiable, Sendable {
    enum Status: String, Codable, Sendable {
        /// To be looked at and corrected.
        case open
        /// The user corrected it ("Fertig" after "Jetzt verbessern"); not yet checked.
        case improved
        /// A re-check found it right now.
        case fixed
    }

    var id: String
    var region: String?
    /// "error" or "hint".
    var kind: String
    var headline: String
    var text: String
    var steps: [String]
    var status: Status = .open
    /// Optional, so feedback.json from before sketches still reads.
    var sketch: CorrectionSketch? = nil
    /// The steps' sketches by position; nil when none has one.
    var stepSketches: [CorrectionSketch?]? = nil

    var isError: Bool { kind == "error" }

    func sketch(ofStep index: Int) -> CorrectionSketch? {
        guard let list = stepSketches, index >= 0, index < list.count else { return nil }
        return list[index]
    }
}

struct CorrectionSection: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var region: String?
    var findings: [CorrectionFinding]
}

struct CorrectionExample: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var region: String
    var summary: String
    var findings: [CorrectionFinding]
    var sections: [CorrectionSection]
    /// Regions of correct lines.
    var ok: [String]
    /// A sketch for the overview (optional, for files from before sketches).
    var sketch: CorrectionSketch? = nil

    /// In reading order: the example's own findings, then those of its sections.
    var allFindings: [CorrectionFinding] { findings + sections.flatMap(\.findings) }

    /// No error that is still open or only corrected by the user (hints do not count).
    var isCorrect: Bool { !allFindings.contains { $0.isError && $0.status != .fixed } }

    /// The section a finding is in.
    func section(of findingID: String) -> CorrectionSection? {
        sections.first { $0.findings.contains { $0.id == findingID } }
    }

    mutating func updateFinding(_ id: String, _ change: (inout CorrectionFinding) -> Void) {
        if let index = findings.firstIndex(where: { $0.id == id }) { change(&findings[index]); return }
        for s in sections.indices {
            if let index = sections[s].findings.firstIndex(where: { $0.id == id }) { change(&sections[s].findings[index]); return }
        }
    }
}

struct CorrectionProgress: Codable, Equatable, Sendable {
    /// The card the user is at (CorrectionCard.key); nil: the beginning.
    var card: String?
    /// Cards seen.
    var viewed: [String] = []
    /// The confetti of this round was shown.
    var celebrated = false
    /// The end was reached once.
    var finished = false
}

/// The correction mode of one round.
struct CorrectionSet: Codable, Equatable, Sendable {
    var examples: [CorrectionExample]
    var progress = CorrectionProgress()

    var regionIDs: Set<String> {
        var ids = Set<String>()
        for example in examples {
            ids.insert(example.region)
            ids.formUnion(example.ok)
            for finding in example.allFindings { if let region = finding.region { ids.insert(region) } }
            for section in example.sections { if let region = section.region { ids.insert(region) } }
        }
        return ids
    }

    func example(_ id: String) -> CorrectionExample? { examples.first { $0.id == id } }

    mutating func updateFinding(_ id: String, _ change: (inout CorrectionFinding) -> Void) {
        for index in examples.indices { examples[index].updateFinding(id, change) }
    }
}

/// Builds the set from a draft: every box goes through `locate` (picture → sheet; nil: off every sheet, dropped).
enum CorrectionBuilder {
    typealias Locate = (CorrectionBox) -> (sheetID: String, rect: CGRect)?

    static func build(_ draft: CorrectionDraft, locate: Locate,
                      newID: () -> String = { UUID().uuidString }) -> (set: CorrectionSet, regions: [CorrectionRegion]) {
        var regions: [CorrectionRegion] = []
        var examples: [CorrectionExample] = []
        for (number, example) in draft.examples.enumerated() {
            let id = "b\(number + 1)"
            var counter = 0
            if let built = buildExample(example, id: id, counter: &counter, regions: &regions, locate: locate, newID: newID) {
                examples.append(built)
            }
        }
        return (CorrectionSet(examples: examples), regions)
    }

    static func place(_ box: CorrectionBox?, regions: inout [CorrectionRegion], locate: Locate, newID: () -> String) -> String? {
        guard let box, let found = locate(box), found.rect.width > 0, found.rect.height > 0,
              found.rect.minX.isFinite, found.rect.minY.isFinite, found.rect.maxX.isFinite, found.rect.maxY.isFinite else { return nil }
        let id = newID()
        regions.append(CorrectionRegion(id: id, sheetID: found.sheetID, rect: found.rect))
        return id
    }

    static func finding(_ draft: CorrectionDraft.Finding, id: String, regions: inout [CorrectionRegion], locate: Locate,
                        newID: () -> String) -> CorrectionFinding {
        CorrectionFinding(id: id, region: place(draft.box, regions: &regions, locate: locate, newID: newID), kind: draft.kind,
                          headline: draft.headline, text: draft.text, steps: draft.steps, sketch: draft.sketch,
                          stepSketches: draft.stepSketches.isEmpty ? nil : draft.stepSketches)
    }

    /// Nil if the example has no place on a sheet: neither its own box nor any of its parts' boxes.
    static func buildExample(_ example: CorrectionDraft.Example, id: String, counter: inout Int, regions: inout [CorrectionRegion],
                             locate: Locate, newID: () -> String) -> CorrectionExample? {
        var local: [CorrectionRegion] = []
        let own = place(example.box, regions: &local, locate: locate, newID: newID)
        func next() -> String { counter += 1; return "\(id).\(counter)" }
        let findings = example.findings.map { finding($0, id: next(), regions: &local, locate: locate, newID: newID) }
        var sections: [CorrectionSection] = []
        for (index, section) in example.sections.enumerated() {
            let region = place(section.box, regions: &local, locate: locate, newID: newID)
            sections.append(CorrectionSection(id: "\(id).s\(index + 1)", title: section.title, region: region,
                                              findings: section.findings.map { finding($0, id: next(), regions: &local, locate: locate, newID: newID) }))
        }
        let ok = example.ok.compactMap { place($0, regions: &local, locate: locate, newID: newID) }
        var region = own
        if region == nil {
            // Without a box of its own: around its parts on the sheet of the first one.
            guard let first = local.first else { return nil }
            let union = local.filter { $0.sheetID == first.sheetID }.reduce(first.rect) { $0.union($1.rect) }
            let made = CorrectionRegion(id: newID(), sheetID: first.sheetID, rect: union.insetBy(dx: -8, dy: -8))
            local.append(made)
            region = made.id
        }
        regions += local
        return CorrectionExample(id: id, title: example.title, region: region!, summary: example.summary,
                                 findings: findings, sections: sections, ok: ok, sketch: example.sketch)
    }
}

// MARK: - The flow

enum CorrectionCard: Equatable, Sendable {
    /// The overall explanation of an example with errors.
    case intro(example: String)
    case finding(example: String, finding: String)
    /// An example without errors: all its lines light up green.
    case allCorrect(example: String)
    case end

    var key: String {
        switch self {
        case let .intro(example): return "x:\(example)"
        case let .finding(example, finding): return "f:\(example)/\(finding)"
        case let .allCorrect(example): return "ok:\(example)"
        case .end: return "end"
        }
    }

    var exampleID: String? {
        switch self {
        case let .intro(example), let .finding(example, _), let .allCorrect(example): return example
        case .end: return nil
        }
    }

    /// The example a stored key belongs to.
    static func exampleID(ofKey key: String) -> String? {
        guard let colon = key.firstIndex(of: ":") else { return nil }
        let rest = key[key.index(after: colon)...]
        return String(rest.split(separator: "/").first ?? rest)
    }
}

enum CorrectionFlow {
    /// Example by example: a correct one as one card; else its overall explanation, then its findings that are not
    /// fixed yet, in reading order (sections are chapters). Finally the end.
    static func cards(_ set: CorrectionSet) -> [CorrectionCard] {
        var cards: [CorrectionCard] = []
        for example in set.examples {
            let open = example.allFindings.filter { $0.status != .fixed }
            if open.isEmpty {
                cards.append(.allCorrect(example: example.id))
            } else {
                cards.append(.intro(example: example.id))
                cards += open.map { .finding(example: example.id, finding: $0.id) }
            }
        }
        return cards + [.end]
    }

    /// Where to go on: the stored card; if it is gone (the structure changed), the first card of its example; else
    /// the first card not seen; else the end.
    static func resumeIndex(_ set: CorrectionSet) -> Int {
        let cards = cards(set)
        guard let key = set.progress.card else { return 0 }
        if let index = cards.firstIndex(where: { $0.key == key }) { return index }
        if let example = CorrectionCard.exampleID(ofKey: key), let index = cards.firstIndex(where: { $0.exampleID == example }) {
            return index
        }
        return cards.firstIndex { !set.progress.viewed.contains($0.key) } ?? cards.count - 1
    }

    struct Summary: Equatable {
        var examples: Int
        var correct: Int
        var toFix: Int
        var errors: Int
    }

    static func summary(_ set: CorrectionSet) -> Summary {
        let correct = set.examples.filter(\.isCorrect).count
        let errors = set.examples.reduce(0) { $0 + $1.allFindings.filter { $0.isError && $0.status != .fixed }.count }
        return Summary(examples: set.examples.count, correct: correct, toFix: set.examples.count - correct, errors: errors)
    }

    /// The round has no error left at all.
    static func allCorrect(_ set: CorrectionSet) -> Bool { !set.examples.isEmpty && set.examples.allSatisfy(\.isCorrect) }

    /// Confetti now: everything correct and not shown for this round yet.
    static func shouldCelebrate(_ set: CorrectionSet) -> Bool { allCorrect(set) && !set.progress.celebrated }

    /// Re-check: Claude's answer for the examples `sent` (ids). A finding listed as fixed (or all of them when the
    /// example is correct now) turns fixed; one Claude still sees (`of`) is open again with the new wording and spot;
    /// one not mentioned stays as it was; findings without a known `of` are new. Starts the walk again at the
    /// first re-checked example that still has something open (else the end) and allows confetti again.
    static func merge(_ set: CorrectionSet, recheck draft: CorrectionDraft, sent: [String], locate: CorrectionBuilder.Locate,
                      newID: () -> String = { UUID().uuidString }) -> (set: CorrectionSet, regions: [CorrectionRegion]) {
        let draft = pinned(draft, sent: sent)
        var result = set
        var regions: [CorrectionRegion] = []
        for (position, answer) in draft.examples.enumerated() {
            // By id; an answer without a known id goes to the example sent at its position.
            let id = sent.contains(answer.id) ? answer.id : (position < sent.count ? sent[position] : nil)
            guard let id, let index = result.examples.firstIndex(where: { $0.id == id }) else { continue }
            var example = result.examples[index]
            let known = Set(example.allFindings.map(\.id))
            let answered = answer.findings + answer.sections.flatMap(\.findings)
            let still = Set(answered.compactMap(\.of).filter(known.contains))
            let fixed = Set(answer.fixed).union(answer.correct ? known.subtracting(still) : [])
            for findingID in known {
                if fixed.contains(findingID), !still.contains(findingID) {
                    example.updateFinding(findingID) { $0.status = .fixed }
                }
            }
            var counter = example.allFindings.count + example.sections.count
            for finding in answered {
                if let of = finding.of, known.contains(of) {
                    let region = CorrectionBuilder.place(finding.box, regions: &regions, locate: locate, newID: newID)
                    example.updateFinding(of) {
                        $0.status = .open
                        $0.headline = finding.headline
                        $0.text = finding.text
                        if !finding.steps.isEmpty {
                            $0.steps = finding.steps
                            $0.stepSketches = finding.stepSketches.isEmpty ? nil : finding.stepSketches
                        }
                        if let sketch = finding.sketch { $0.sketch = sketch }
                        if let region { $0.region = region }
                    }
                } else {
                    var made: String
                    repeat { counter += 1; made = "\(example.id).\(counter)" } while known.contains(made)
                    example.findings.append(CorrectionBuilder.finding(finding, id: made, regions: &regions, locate: locate, newID: newID))
                }
            }
            // The answer's correct lines replace the earlier ones (a re-check never stacks them).
            example.ok = answer.ok.compactMap { CorrectionBuilder.place($0, regions: &regions, locate: locate, newID: newID) }
            if !answer.summary.isEmpty { example.summary = answer.summary }
            if let sketch = answer.sketch { example.sketch = sketch }
            result.examples[index] = example
        }
        let cards = cards(result)
        let first = cards.first { card in
            guard case let .intro(example) = card else { return false }
            return sent.contains(example)
        }
        result.progress.card = (first ?? .end).key
        result.progress.viewed.removeAll { key in sent.contains { CorrectionCard.exampleID(ofKey: key) == $0 } }
        result.progress.celebrated = false
        result.progress.finished = false
        return (result, regions)
    }

    /// A re-check's picture k shows exactly the example sent k-th, so every box of an answered example goes onto that
    /// picture, whatever "image" the answer gave (left out it read as 0, and the template shows 0): otherwise the boxes
    /// of the second example land on the first one's sheet. The example is matched as in `merge`.
    static func pinned(_ draft: CorrectionDraft, sent: [String]) -> CorrectionDraft {
        var draft = draft
        for (position, answer) in draft.examples.enumerated() {
            let id = sent.contains(answer.id) ? answer.id : (position < sent.count ? sent[position] : nil)
            guard let id, let picture = sent.firstIndex(of: id) else { continue }
            func pin(_ box: CorrectionBox?) -> CorrectionBox? { box.map { var box = $0; box.image = picture; return box } }
            func pin(_ findings: [CorrectionDraft.Finding]) -> [CorrectionDraft.Finding] {
                findings.map { var finding = $0; finding.box = pin(finding.box); return finding }
            }
            var example = answer
            example.box = pin(example.box)
            example.findings = pin(example.findings)
            example.sections = example.sections.map { var section = $0; section.box = pin(section.box); section.findings = pin(section.findings); return section }
            example.ok = example.ok.compactMap { pin($0) }
            draft.examples[position] = example
        }
        return draft
    }
}

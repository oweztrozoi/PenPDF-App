//
//  CorrectionPrompt.swift
//  PenPDF
//
//  What the AI is told for the correction mode (Foundation only): the system prompt for "Text und Korrekturmodus"
//  and "Nur Korrekturmodus" (no answer schema: the prose and one ```penpdf-korrektur block, read tolerantly by
//  CorrectionAnswer — a large json_schema was refused by the API), the chat prompt for the copy-and-paste path
//  (with the PenPDF code the answer repeats) and the task of a re-check. General on purpose: no subject or kind of
//  task is assumed; only what the app technically needs is fixed (the block, coordinates, sub-tasks, the formula
//  subset, the sketch subset, limits), each with its reason, and the rest is left to the model's judgement.
//

import Foundation

enum CorrectionPrompt {
    /// The kind of answer waited for in the clipboard (ClipboardAnswer).
    static let clipboardKind = "review"

    static var intro: String { AppLanguage.prompt(germanIntro, EnglishPrompts.intro) }
    private static let germanIntro = """
    Du gibst Rückmeldung zu handschriftlicher Arbeit. Du bekommst nummerierte Bilder von Seiten: oft gedruckter \
    Text (Angabe, Vorlage, Skript), darauf oder daneben die Handschrift. Worum es geht und woran die Arbeit zu \
    messen ist, erkennst du selbst. Beurteilt wird die Handschrift; das Gedruckte ist ihr Kontext.

    Wie du rückmeldest, entscheidest du danach, was dieser Person beim Lernen am meisten hilft: wie ausführlich, \
    wie viele Befunde und Schritte, ob ein Anstoß reicht oder der ganze Weg gezeigt wird, welcher Ton. Nutze die \
    Mittel der App, wo sie helfen: gegliederte Erklärungen, gesetzte Formeln, Schritt-für-Schritt-Erklärungen, Skizzen.
    """

    static var prose: String { AppLanguage.prompt(germanProse, EnglishPrompts.prose) }
    private static let germanProse = """
    Antworte zuerst ganz normal mit deinem Feedback als Text. Er bleibt zum Nachlesen und Kopieren, auch ohne das \
    Blatt; nenne Stellen also so, dass man sie wiederfindet. Kein Markdown: die App zeigt den Text unformatiert.
    """

    static var proseShort: String {
        AppLanguage.prompt("Schreib vor dem Block nur einen kurzen Satz mit dem Gesamteindruck; alles Weitere steht im Block.", EnglishPrompts.proseShort)
    }

    /// The block: one example of its shape and what each field does in the app (so the model can use judgement
    /// instead of following rules). With `code` (copy and paste) the object carries the request's code first.
    static func block(code: String? = nil) -> String {
        guard AppLanguage.isGerman else { return EnglishPrompts.block(code: code) }
        let codeField = code.map { #""code": "\#($0)", "# } ?? ""
        let codeRule = code.map { "\n- code: genau \"\($0)\"; daran erkennt die App, dass die Antwort zu dieser Anfrage gehört." } ?? ""
        // A chat (copy and paste) names the edges: four bare numbers are read in a chat's own habit just as well
        // ([ymin, xmin, ymax, xmax], or corners instead of width and height), which puts every frame somewhere else.
        // Its pictures carry their number and a scale (ReaderReviewImageRenderer.chatJPEG). The API keeps the arrays.
        let chat = code != nil
        func b(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> String {
            chat ? #"{"left": \#(x), "top": \#(y), "right": \#(x + width), "bottom": \#(y + height)}"# : "[\(x), \(y), \(width), \(height)]"
        }
        let imageRule = chat
            ? """
            - image: die Nummer des Bildes, auf das sich die Rahmen des Beispiels beziehen, wie sie oben links auf dem \
            Bild steht ("Bild 0", "Bild 1" …; es zählt diese Nummer, nicht die Reihenfolge, in der der Chat die Bilder \
            zeigt); gib sie bei jedem Beispiel an. Ein Befund oder Abschnitt auf einem anderen Bild trägt sein eigenes "image".
            """
            : """
            - image: die Nummer des Bildes, auf das sich die Rahmen des Beispiels beziehen; gib sie bei jedem Beispiel an. \
            Ein Befund oder Abschnitt auf einem anderen Bild trägt sein eigenes "image".
            """
        let boxRule = chat
            ? """
            - box: Rahmen {"left", "top", "right", "bottom"}: seine Kanten, 0 bis 1000 relativ zum ganzen Bild, left und \
            right von links gemessen, top und bottom von oben (right > left, bottom > top). Die Skala am Bildrand zeigt \
            diese Werte, Striche alle 100. Damit rahmt die App die Stelle auf dem Blatt ein und richtet die Ansicht darauf \
            aus: beim Beispiel um Angabe und ganze Bearbeitung, beim Befund eng um die gemeinte Stelle. Die Einträge von \
            ok haben dieselbe Form.
            """
            : """
            - box: Rahmen [x, y, Breite, Höhe], 0 bis 1000 relativ zum Bild, x von links, y von oben. Damit rahmt die App \
            die Stelle auf dem Blatt ein und richtet die Ansicht darauf aus: beim Beispiel um Angabe und ganze \
            Bearbeitung, beim Befund eng um die gemeinte Stelle.
            """
        return """
        Ganz am Ende deiner Antwort, nach allem anderen, hängst du genau einen Codeblock an, der mit \
        ```\(CorrectionAnswer.fence) beginnt und mit ``` endet; danach schreibst du nichts mehr. Die App liest ihn und \
        führt damit durch die Korrektur: Sie rahmt die Stellen auf dem Blatt ein und zeigt deine Erklärungen Karte für \
        Karte daneben. Er enthält ein JSON-Objekt dieser Form (Felder ohne Inhalt darfst du weglassen):

        {\(codeField)"examples": [
          {"id": "b1", "title": "Aufgabe 3a", "image": 0, "box": \(b(80, 120, 840, 300)), "correct": false, "summary": "…",
           "findings": [{"box": \(b(100, 300, 600, 40)), "kind": "error", "headline": "…", "text": "…",
                         "steps": ["…", {"text": "…", "skizze": {"svg": "<svg viewBox='0 0 400 250'>…</svg>", "text": "…"}}]}],
           "ok": [\(b(100, 160, 500, 40))]},
          {"id": "b2", "title": "Aufgabe 3b", "image": 1, "box": \(b(80, 40, 840, 200)), "correct": true, "summary": "…",
           "findings": [], "ok": [\(b(100, 60, 500, 40)), \(b(100, 120, 400, 40))]},
          {"id": "b3", "title": "Aufgabe 4", "image": 1, "box": \(b(80, 660, 840, 180)), "correct": true, "summary": "…",
           "sections": [{"title": "a)", "box": \(b(80, 660, 840, 60)), "findings": []},
                        {"title": "b)", "box": \(b(80, 730, 840, 60)), "findings": []}],
           "ok": [\(b(100, 670, 300, 40)), \(b(100, 740, 300, 40))]}]}

        Was die Felder in der App bewirken:\(codeRule)
        - examples: die Einheiten, durch die die App führt, in der Reihenfolge des Blatts; meist eine Aufgabe samt der \
        Handschrift dazu. title ist ihr Name wie auf dem Blatt ("Beispiel 3b", "Aufgabe 2"), sonst ein kurzer Name.
        - Teilaufgaben (a), (b), (c) … sind eigene Beispiele (title "Aufgabe 5a", "Aufgabe 5b" …, jedes mit box, \
        summary, findings und ok), weil die App sie einzeln zeigt und einzeln nachprüfen lässt. Sind die Teilaufgaben \
        nur Einzeiler, ist die Aufgabe EIN Beispiel und die Teilaufgaben sind seine sections (title "a)", "b)" …, ihre \
        Befunde dort).
        \(imageRule)
        \(boxRule)
        - correct: true, wenn im Beispiel kein Fehler ist. ok: Rahmen von Stellen, die stimmen; die App hakt sie grün ab.
        - summary: der Überblick über das Beispiel auf seiner ersten Karte.
        - findings: je eine Karte zu einer Stelle, in Lesereihenfolge. kind "error" zählt als Fehler (das Beispiel ist \
        zu verbessern), "hint" als Hinweis. headline: wenige Worte als Überschrift, ohne Formel. text: deine Erklärung. \
        Ein Folgefehler braucht keine eigene Karte.
        - steps: eine Erklärung, die die Person Schritt für Schritt aufdeckt, wo das beim Verstehen hilft; ein Schritt \
        ist ein Text oder {"text": …, "skizze": …}.
        - skizze: bei Beispiel, Befund oder Schritt möglich, siehe unten.
        - Höchstens 30 Beispiele, 100 Befunde und 8 Schritte je Befund; mehr schneidet die App ab. Gibt es keine \
        Handschrift, ist examples leer.

        \(germanMath)

        \(germanSketch)
        """
    }

    /// How summary, text and steps are written: no Markdown, formulas in a small LaTeX subset between single "$"
    /// (CorrectionMath reads exactly that).
    static var math: String { AppLanguage.prompt(germanMath, EnglishPrompts.math) }
    private static let germanMath = #"""
    Texte (summary, text, steps, Bildunterschriften) zeigt die App auf Karten:
    - Kein Markdown (keine **, #, Backticks, Aufzählungszeichen): es erschiene als Zeichen. Ein Zeilenumbruch (\n im JSON-String) beginnt einen neuen Absatz; kurze, getrennte Gedanken lesen sich auf einer Karte besser als ein langer Block.
    - Formeln und Symbole setzt die App, wenn sie zwischen einfachen Dollarzeichen stehen, auch kurze: $x^{2}$, $\frac{1}{3}$. Ein Absatz, der nur eine Formel ist, wird groß und mittig gesetzt. Nur dieser Begrenzer (kein $$, \( \), \[ \]).
    - In $…$ versteht sie nur: \frac{a}{b}, x^{…}, x_{…}, \sqrt{…}, \sqrt[n]{…}, \sum_{k=1}^{n}, \prod_{…}^{…}, \int_{a}^{b}, \lim_{x \to 0}, \to, \infty, \cdot, \times, \pm, \le, \ge, \ne, \approx, \Rightarrow, \Leftrightarrow, \in, \forall, \exists, \mathbb{N}, \mathbb{Z}, \mathbb{Q}, \mathbb{R}, \mathbb{C}, griechische Buchstaben (\alpha, \beta, \pi, \varphi, \Delta, \Omega …), \sin, \cos, \tan, \ln, \log, \exp, Klammern ( ) [ ] und \left( … \right), \text{…} für Wörter, \, für Abstand. Anderes erschiene roh.
    - Im JSON wird jeder Backslash verdoppelt: "$\\frac{1}{3}$", "$x \\to \\infty$".
    """#

    /// What a sketch may hold: the SVG subset StickerSVG draws, how it is shown, the budget (CorrectionSketchReader).
    static var sketch: String { AppLanguage.prompt(germanSketch, EnglishPrompts.sketch) }
    private static let germanSketch = #"""
    Skizzen: Wo ein Bild mehr sagt als Worte (eine Anordnung, ein Verlauf, eine Zuordnung, ein Aufbau), kannst du "skizze": {"svg": "<svg …>…</svg>", "text": "kurze Bildunterschrift"} anfügen. Die App zeigt sie auf der Karte; auf Wunsch legt die Person sie als verschiebbares Bild aufs Blatt. Gezeichnet wird nur diese SVG-Auswahl, alles andere fällt weg:
    - <svg viewBox>, <g>, <path d> (alle Befehle), <rect>, <circle>, <ellipse>, <line>, <polyline>, <polygon>, <text> mit <tspan> (x, y, dx, dy, font-size, font-weight, text-anchor, dominant-baseline; reiner Text ohne $…$, Unicode wie ², √, π, → geht);
    - fill, stroke, stroke-width, stroke-dasharray, stroke-linecap, stroke-linejoin, opacity, transform (translate, scale, rotate, matrix), als Attribut oder in style;
    - marker-end="url(#p)" bzw. marker-start: dort setzt die App eine Pfeilspitze in Strichfarbe (wie das <marker> aussieht, zählt nicht);
    - nicht: Bilder, Links, Skripte, <use>, <style>, Verläufe, Filter, Masken, Webfonts.
    Der Hintergrund ist Papier, weiß oder gelblich getönt: zeichne mit dunklen, kräftigen Farben, ohne weißen Hintergrund und ohne weiße Flächen, die etwas abdecken sollen. Eine viewBox von etwa 300 bis 600 Einheiten Breite mit Schrift ab font-size 14 bleibt auch klein lesbar. Höchstens etwa 8000 Zeichen und 300 Elemente je Skizze; eine Skizze, die die App nicht lesen kann, lässt sie weg, der Rest bleibt. Schreib die Attribute mit einfachen Anführungszeichen (viewBox='0 0 400 250'), dann muss im JSON-String nichts escaped werden.
    """#

    static var format: String { block() }

    static var closing: String {
        guard AppLanguage.isGerman else { return EnglishPrompts.closing + " " + AppLanguage.answerRule }
        return """
        Stehen frühere Befunde dabei, dann vergleiche: Nenne ausdrücklich, welche davon jetzt behoben sind, welche \
        noch da sind und was neu ist. Was du nicht sicher lesen kannst, sagst du, statt zu raten. \(AppLanguage.answerRule)
        """
    }

    /// A chat may already be going on: the usual answer first, the block only at the very end.
    static var conversation: String { AppLanguage.prompt(germanConversation, EnglishPrompts.conversation) }
    private static let germanConversation = """
    Das kann ein laufendes Gespräch sein. Antworte zuerst ganz normal, so wie es zum Gespräch passt (Erklärungen, \
    Hinweise, Antworten auf Fragen, was der Chat bisher gemacht hat). Erst danach, als Allerletztes deiner Antwort, \
    kommt genau ein Codeblock ```\(CorrectionAnswer.fence) mit dem JSON; nach dem Block steht nichts mehr.
    """

    /// What everything a complete chat request says about the format adds up to, for `mode`: a follow-up request is
    /// short only while the chat got exactly this (ChatFormatMemory). Changes with every change of those texts (an
    /// update of the app) and with the answer mode.
    static func formatHash(_ mode: CorrectionAnswerMode) -> String {
        "\(mode.rawValue)-" + NotesSync.md5(of: Data((conversation + "\n\n" + system(mode, code: "000000")).utf8))
    }

    /// The compact reminder of the answer format in a short request: the fence and the field names in one skeleton.
    static func formatReminder(code: String) -> String {
        guard AppLanguage.isGerman else { return EnglishPrompts.formatReminder(code: code) }
        return """
        Format wie in der ersten Anfrage: zuerst deine Antwort als Text, ganz am Ende genau ein Codeblock \
        ```\(CorrectionAnswer.fence), danach nichts mehr. Darin:
        {"code": "\(code)", "examples": [{"id", "title", "image", "box": {"left", "top", "right", "bottom"}, "correct", \
        "summary", "findings": [{"box", "kind": "error|hint", "headline", "text", "steps", "skizze", "of"}], "sections", "ok", "fixed"}]}
        """
    }

    /// The one sentence that stands for the earlier answers in a brief request.
    static var historyAbove: String {
        AppLanguage.prompt("Deine früheren Antworten dazu stehen weiter oben in diesem Chat.", EnglishPrompts.historyAbove)
    }

    /// What the request says about earlier rounds: only the findings that concern what its pictures show (`pictured`:
    /// the regions in them; a re-check names its own in its task and sends none), at most `limit`, short. `brief`
    /// (a chat that has them): only which examples had findings, and that they are above.
    static func context(_ set: CorrectionSet?, pictured: Set<String>, limit: Int = 12, brief: Bool = false) -> String {
        guard let set, !pictured.isEmpty else { return "" }
        if brief {
            let titles = set.examples.filter { pictured.contains($0.region) && !$0.allFindings.isEmpty }.map(\.title)
            guard !titles.isEmpty else { return "" }
            let names = titles.joined(separator: ", ")
            return AppLanguage.prompt("Frühere Befunde gibt es zu: \(names). \(historyAbove)", "There are earlier findings on: \(names). \(historyAbove)")
        }
        var lines: [String] = []
        for example in set.examples where pictured.contains(example.region) {
            for finding in example.allFindings where lines.count < limit {
                let state: String
                switch finding.status {
                case .open: state = AppLanguage.prompt("offen", "open")
                case .improved: state = AppLanguage.prompt("verbessert, noch nicht geprüft", "improved, not checked yet")
                case .fixed: state = AppLanguage.prompt("behoben", "fixed")
                }
                let text = finding.text.count > 200 ? String(finding.text.prefix(199)) + "…" : finding.text
                lines.append("- \(example.title): \(finding.headline) (\(kind(finding)), \(state)): \(text)")
            }
        }
        guard !lines.isEmpty else { return "" }
        return AppLanguage.prompt("Frühere Befunde zu dem, was die Bilder zeigen:\n", "Earlier findings on what the pictures show:\n") + lines.joined(separator: "\n")
    }

    private static func kind(_ finding: CorrectionFinding) -> String {
        finding.isError ? AppLanguage.prompt("Fehler", "mistake") : AppLanguage.prompt("Hinweis", "hint")
    }

    static func system(_ mode: CorrectionAnswerMode, code: String? = nil) -> String {
        switch mode {
        case .text: return ClaudeClient.systemPrompt
        case .both: return [intro, prose, block(code: code), closing].joined(separator: "\n\n")
        case .mode: return [intro, proseShort, block(code: code), closing].joined(separator: "\n\n")
        }
    }

    /// The task of a re-check: which picture shows which example and what was found before. `brief` (a chat that has
    /// the earlier answers): the ids of the findings to check only — the answer names them in "fixed" and "of" — and
    /// that the rest is above.
    static func recheckTask(_ examples: [CorrectionExample], brief: Bool = false) -> String {
        var text = AppLanguage.prompt("""
        Das ist eine Nachkontrolle: Die Person hat die Beispiele nach deiner letzten Korrektur verbessert. Jedes \
        Bild zeigt ein Beispiel:
        """, EnglishPrompts.recheckHead)
        for (index, example) in examples.enumerated() {
            if brief {
                let ids = example.allFindings.filter { $0.status != .fixed }.map(\.id)
                text += "\n\n\(CorrectionChatPicture.label(index)): \(example.title) (id \(example.id))."
                if !ids.isEmpty { text += AppLanguage.prompt(" Zu prüfen: ", " To check: ") + ids.joined(separator: ", ") + "." }
                continue
            }
            text += "\n\n\(CorrectionChatPicture.label(index)): \(example.title) (id \(example.id)). " + AppLanguage.prompt("Damals gefunden:", "Found then:")
            for finding in example.allFindings where finding.status != .fixed {
                text += "\n- \(finding.id) [\(kind(finding))] \(finding.headline): \(finding.text)"
            }
        }
        if brief { text += AppLanguage.prompt("\n\nWas du damals zu diesen Befunden geschrieben hast, steht weiter oben in diesem Chat.", "\n\nWhat you wrote about these findings then is further up in this chat.") }
        guard AppLanguage.isGerman else { return text + "\n\n" + EnglishPrompts.recheckRules }
        text += """


        Prüfe, ob die damaligen Befunde jetzt richtig sind und ob neue Fehler dazugekommen sind. Gib im Block jedes \
        Beispiel mit seiner id zurück (box und image beziehen sich auf die Bilder dieser Nachkontrolle). Ein \
        Befund, der jetzt richtig ist, kommt mit seiner id in die Liste "fixed" des Beispiels, z. B. "fixed": ["b1.2"]. \
        Ein Befund, der noch falsch ist, steht in findings mit "of": seiner id. Neue Fehler stehen in findings ohne "of". \
        correct ist true, wenn im Beispiel jetzt alles stimmt.
        """
        return text
    }

    private static func pictures(_ count: Int) -> String {
        if count == 1 { return AppLanguage.prompt("Das angehängte Bild ist Bild 0.", "The attached picture is image 0.") }
        return AppLanguage.prompt("Die \(count) angehängten Bilder sind Bild 0 bis Bild \(count - 1); jedes trägt seine Nummer oben links.",
                                  "The \(count) attached pictures are image 0 to image \(count - 1); each carries its number at the top left.")
    }

    /// One message for an ordinary chat (copy and paste): the task, the pictures attached in their order, what
    /// earlier rounds found there (`context`), the format with the request's code inside the block, and the order
    /// of a running conversation (the usual answer first, the block last).
    /// `short` (a follow-up in a chat that got a complete request and answered it readably, ChatFormatMemory): no
    /// rules, no example of the block, only a reminder of its shape; never for "Nur Text".
    static func chat(mode: CorrectionAnswerMode, images: Int, context: String = "", extra: String, task: String?,
                     code: String, short: Bool = false) -> String {
        if short, mode != .text {
            var text = AppLanguage.prompt("Weitere Anfrage in diesem Chat: Die vollständigen Regeln und das Antwortformat stehen in der ersten Anfrage weiter oben; sie gelten unverändert.", EnglishPrompts.shortRequest)
            if mode == .mode { text += " " + proseShort }
            text += "\n\n"
            if !context.isEmpty { text += context + "\n\n" }
            text += pictures(images)
            text += " " + (task ?? AppLanguage.prompt("Korrigiere die Handschrift darin.", "Correct the handwriting in it."))
            if !extra.isEmpty { text += "\n\n" + extra }
            return text + "\n\n" + formatReminder(code: code) + "\n\n\(ClipboardAnswer.requestMarker) \(code)"
        }
        var text = mode == .text ? system(mode) : conversation + "\n\n" + system(mode, code: code)
        text += "\n\n"
        if !context.isEmpty { text += context + "\n\n" }
        text += pictures(images)
        text += " " + (task ?? AppLanguage.prompt("Korrigiere die Handschrift darin.", "Correct the handwriting in it."))
        if !extra.isEmpty { text += "\n\n" + extra }
        if mode == .text {
            text += "\n\n" + AppLanguage.prompt("""
            Antworte ausschließlich mit einem JSON-Objekt in einem Codeblock, weil die Antwort von einem Programm \
            gelesen wird. Form:

            {"code": "\(code)", "feedback": "…", "marks": [{"image": 0, "x": 0, "y": 0, "width": 0, "height": 0, "kind": "error", "text": "…"}]}
            """, EnglishPrompts.textForm(code: code))
            // The request's own mark keeps the app from taking the request, still in the clipboard, for the answer.
            return text + ClipboardAnswer.promptSuffix(code)
        }
        // The code is in the block; the request's own mark keeps it from being taken for its answer.
        return text + "\n\n\(ClipboardAnswer.requestMarker) \(code)"
    }
}

/// "Chat-Anfragen" (Einstellungen › Claude): how much a copied correction request carries. The API's requests always
/// carry everything (the API remembers nothing).
enum ChatRequestStyle: String, CaseIterable, Sendable {
    /// Everything, as up to 1.1.0.
    case full
    /// The earlier answers only pointed at (the chat has them).
    case noHistory
    /// Follow-ups also without the format's rules (ChatFormatMemory); the first request of a document stays complete.
    case short

    /// UserDefaults; the 1.1.1 test builds had a switch (`legacyKey`, a Bool) in its place.
    static let key = "chatRequestStyle"
    static let legacyKey = "chatSendsHistory"

    var title: String {
        switch self {
        case .full: return tr("Vollständig")
        case .noHistory: return tr("Ohne frühere Antworten")
        case .short: return tr("Kurz – auch ohne Formatbeschreibung")
        }
    }

    var sendsHistory: Bool { self == .full }

    /// From a stored choice, else from the old switch (off: without earlier answers), else complete.
    static func stored(_ value: Any?, legacy: Any?) -> ChatRequestStyle {
        if let raw = value as? String, let style = ChatRequestStyle(rawValue: raw) { return style }
        return legacy as? Bool == false ? .noHistory : .full
    }

    static func current(_ defaults: UserDefaults = .standard) -> ChatRequestStyle {
        stored(defaults.object(forKey: key), legacy: defaults.object(forKey: legacyKey))
    }

    /// The configuration file carries the choice (`settings.chat_requests`) and, for the 1.1.1 test builds, the old
    /// switch beside it (`settings.chat_sends_history`, true only for "Vollständig"). Such a build changes the switch
    /// only (it keeps the other key as it was), so a switch that does not match the choice wins: on → complete, off
    /// with the choice still complete → without earlier answers.
    static func fromConfig(_ value: Any?, legacy: Any?) -> ChatRequestStyle {
        let style = stored(value, legacy: legacy)
        guard let switchOn = legacy as? Bool else { return style }
        if switchOn, style != .full { return .full }
        if !switchOn, style == .full { return .noHistory }
        return style
    }
}

/// Per document, on this iPad only (UserDefaults, never in the configuration): the format a chat demonstrably knows —
/// a complete request of it was copied and a readable answer to it taken. Only then is a follow-up short; an answer
/// that could not be read, deleting the corrections or a change of the format (an update, another answer mode)
/// mean a complete request again.
enum ChatFormatMemory {
    static let key = "chatFormatKnown"

    static func known(doc: String, defaults: UserDefaults = .standard) -> String? {
        (defaults.dictionary(forKey: key) as? [String: String])?[doc]
    }

    /// The next copied request of `doc` may be short.
    static func allowsShort(doc: String, mode: CorrectionAnswerMode, style: ChatRequestStyle, defaults: UserDefaults = .standard) -> Bool {
        style == .short && mode != .text && known(doc: doc, defaults: defaults) == CorrectionPrompt.formatHash(mode)
    }

    /// What the next copied request of `doc` looks like: `short` without the format's rules, `brief` without the
    /// earlier answers, `formatHash` the format a complete one tells the chat (nil for a short one and "Nur Text").
    /// `complete`: everything, whatever the setting.
    struct Plan: Equatable, Sendable {
        var short: Bool
        var brief: Bool
        var formatHash: String?
    }

    static func plan(doc: String, mode: CorrectionAnswerMode, style: ChatRequestStyle, complete: Bool = false,
                     defaults: UserDefaults = .standard) -> Plan {
        let style = complete ? ChatRequestStyle.full : style
        let short = allowsShort(doc: doc, mode: mode, style: style, defaults: defaults)
        return Plan(short: short, brief: !style.sendsHistory, formatHash: short || mode == .text ? nil : CorrectionPrompt.formatHash(mode))
    }

    /// A readable answer to `request` was taken: a complete request's format is known from now on (a short one's
    /// leaves things as they are).
    static func accepted(_ request: CorrectionChatRequest, defaults: UserDefaults = .standard) {
        guard let format = request.formatHash else { return }
        set(format, doc: request.doc, defaults: defaults)
    }

    /// After an answer to `request` (one with a block asked for): `block` whether its correction block was read.
    /// Read: the format counts as known (`accepted`). Not read (no block, a broken one, no text): complete requests
    /// again; true when the request was a short one — then the complete request is offered.
    @discardableResult
    static func answered(_ request: CorrectionChatRequest, block: Bool, defaults: UserDefaults = .standard) -> Bool {
        guard request.formatHash != nil || request.short == true else { return false }
        if block {
            accepted(request, defaults: defaults)
            return false
        }
        forget(doc: request.doc, defaults: defaults)
        return request.short == true
    }

    /// Complete requests again for `doc`.
    static func forget(doc: String, defaults: UserDefaults = .standard) { set(nil, doc: doc, defaults: defaults) }

    private static func set(_ value: String?, doc: String, defaults: UserDefaults) {
        var all = (defaults.dictionary(forKey: key) as? [String: String]) ?? [:]
        all[doc] = value
        defaults.set(all, forKey: key)
    }
}

/// What a chat's picture carries on top (ReaderReviewImageRenderer.chatJPEG): its number in the upper left corner
/// ("Bild 0" …: a chat may show pasted pictures in another order, and its own count starts at 1) and a scale of the
/// 0…1000 coordinates along its edges, for a chat model that only guesses positions on an uploaded picture. Drawn
/// over the picture, so its coordinates stay the same; the API's pictures stay clean (labelled in the message).
enum CorrectionChatPicture {
    struct Tick: Equatable {
        /// 0…1000 along the edge.
        var value: Int
        /// Pixels from the edge's start.
        var position: Double
        /// With its number (not at the corners, where the label and the other edge's numbers are).
        var labelled: Bool
    }

    /// A tick every 100 along an edge of `length` pixels.
    static func ticks(length: Double) -> [Tick] {
        guard length.isFinite, length > 0 else { return [] }
        return stride(from: 0, through: 1000, by: 100).map { value in
            Tick(value: value, position: Double(value) / 1000 * length, labelled: value > 0 && value < 1000)
        }
    }

    static func label(_ index: Int) -> String { AppLanguage.prompt("Bild \(index)", "Image \(index)") }

    /// Size of the scale's numbers and the label (pixels), from the picture's shorter edge.
    static func fontSize(width: Double, height: Double) -> Double { max(11, min(width, height) * 0.018) }
}

/// Where one picture of a request lies, anchored to a sheet (not to the document's coordinates, which shift when a
/// sheet is inserted or moved): its area relative to the sheet it starts on, and every sheet it shows. Made again
/// only while all of those sheets are still there.
struct CorrectionPictureAnchor: Codable, Equatable {
    /// The sheet the area is measured from (the first one in the picture).
    var sheet: String
    /// The picture's area, relative to that sheet's frame (layout coordinates).
    var rect: CGRect
    /// All sheets the picture shows.
    var sheets: [String]

    /// From a picture's capture; nil when it shows no sheet.
    init?(capture: ReaderReviewCapture) {
        guard let first = capture.regions.first else { return nil }
        sheet = first.sheetID
        rect = capture.shown.offsetBy(dx: -first.frame.minX, dy: -first.frame.minY)
        sheets = capture.regions.map(\.sheetID)
    }

    init(sheet: String, rect: CGRect, sheets: [String]) {
        self.sheet = sheet
        self.rect = rect
        self.sheets = sheets
    }

    /// The pictures' areas in the document as it is now (`frame`: a sheet's frame by id, nil when it is gone); nil
    /// when a sheet of any picture is gone, so no picture is made of something else.
    static func areas(_ anchors: [CorrectionPictureAnchor], frame: (String) -> CGRect?) -> [CGRect]? {
        var areas: [CGRect] = []
        for anchor in anchors {
            guard let origin = frame(anchor.sheet), anchor.sheets.allSatisfy({ frame($0) != nil }) else { return nil }
            areas.append(anchor.rect.offsetBy(dx: origin.minX, dy: origin.minY))
        }
        return areas
    }
}

/// A copied correction request whose answer is awaited: kept in the defaults (not in a view's state), so the answer
/// is taken even after the reader was rebuilt or the app was closed meanwhile. `areas` are the pictures' areas
/// (document layout coordinates) to map the answer's boxes; the pictures are made again from them (from `anchors`
/// when the request has them) when needed.
struct CorrectionChatRequest: Codable, Equatable {
    /// The document's id.
    var doc: String
    var code: String
    /// The examples of a re-check; nil for a new review.
    var recheck: [String]?
    var areas: [CGRect]
    /// The whole document was sent.
    var document: Bool
    /// The document's name when the request was made (for the notice when its answer comes while it is closed).
    var name: String? = nil
    /// The active round (ReviewRound.id) when the request was made: a re-check's answer belongs to that round only.
    var round: UUID? = nil
    /// The pictures anchored to their sheets (nil in requests from before).
    var anchors: [CorrectionPictureAnchor]? = nil
    /// A complete request: the format it told the chat (CorrectionPrompt.formatHash); nil for a short one and "Nur Text".
    var formatHash: String? = nil
    /// A short request ("Kurz"): an answer that cannot be read offers the complete one.
    var short: Bool? = nil

    /// How many pictures went out.
    var pictureCount: Int { anchors?.count ?? areas.count }

    private static let key = "correctionChatRequest"
    private static let answerKey = "correctionChatAnswer"

    /// A new request replaces the old one; an answer kept for the old one goes with it.
    func save(in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
        defaults.removeObject(forKey: Self.answerKey)
    }

    static func load(in defaults: UserDefaults = .standard) -> CorrectionChatRequest? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(CorrectionChatRequest.self, from: $0) }
    }

    static func clear(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: answerKey)
    }

    /// An answer kept for one request (its document and code).
    private struct Kept: Codable {
        var doc: String
        var code: String
        var text: String
    }

    /// An answer that came while this request's document was not open: taken when it opens.
    func keep(answer text: String, in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(Kept(doc: doc, code: code, text: text)) { defaults.set(data, forKey: Self.answerKey) }
    }

    /// The answer kept for this request; nil when none is, or the one kept belongs to another request.
    func keptAnswer(in defaults: UserDefaults = .standard) -> String? {
        guard let data = defaults.data(forKey: Self.answerKey), let kept = try? JSONDecoder().decode(Kept.self, from: data),
              kept.doc == doc, kept.code == code else { return nil }
        return kept.text
    }

    /// The kept answer was tried (taken or failed): it is not tried again on the next opening.
    static func dropKeptAnswer(in defaults: UserDefaults = .standard) { defaults.removeObject(forKey: answerKey) }

    /// A re-check's answer fits the round it is to be merged into (`active`: the active round's id now). Requests
    /// from before the round was stored are taken as they always were.
    func fits(activeRound active: UUID?) -> Bool {
        guard recheck != nil, let round else { return true }
        return round == active
    }

    /// A text without the awaited code while a correction answer is awaited: offered quietly ("Trotzdem einsetzen").
    static func offersPaste(_ verdict: ClipboardAnswer.Verdict, waiting: [String: ClipboardAnswer.Waiting]) -> Bool {
        verdict == .noCode && waiting[CorrectionPrompt.clipboardKind] != nil
    }
}

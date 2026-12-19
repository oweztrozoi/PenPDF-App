import Foundation

//  What an AI is told when the app does not speak German (AppLanguage): the same requests as in CorrectionPrompt,
//  ClaudeReview, LibrarySorting, TemplateSpec, TemplateAI, StickerAI, RewriteFormat, Transcription and LanguageAI, in
//  English. Also for a language of one's own: the request is in English then and asks for the answer in that language
//  (AppLanguage.answerRule). Field names, the fence and the codes are the same in both, the app reads them.
//  A change to a German request belongs here, too.

enum EnglishPrompts {
    // MARK: Correction

    static let intro = """
    You give feedback on handwritten work. You get numbered pictures of pages: often printed text (a task, a \
    template, lecture notes) with the handwriting on it or beside it. You work out yourself what it is about and what \
    the work is to be measured by. What is judged is the handwriting; the printed part is its context.

    How you give feedback is up to you, by what helps this person most in learning: how detailed, how many findings \
    and steps, whether a nudge is enough or the whole way is shown, which tone. Use the means of the app where they \
    help: structured explanations, typeset formulas, step-by-step explanations, sketches.
    """

    static let prose = """
    First answer quite normally with your feedback as text. It stays for reading again and copying, also without the \
    sheet; so name the places in a way that they can be found again. No Markdown: the app shows the text unformatted.
    """

    static let proseShort = "Before the block, write only one short sentence with the overall impression; everything else is in the block."

    static func block(code: String?) -> String {
        let codeField = code.map { #""code": "\#($0)", "# } ?? ""
        let codeRule = code.map { "\n- code: exactly \"\($0)\"; by it the app knows that the answer belongs to this request." } ?? ""
        let chat = code != nil
        func b(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> String {
            chat ? #"{"left": \#(x), "top": \#(y), "right": \#(x + width), "bottom": \#(y + height)}"# : "[\(x), \(y), \(width), \(height)]"
        }
        let imageRule = chat
            ? """
            - image: the number of the picture that the frames of the example refer to, as written at the top left of the \
            picture ("Image 0", "Image 1" …; this number counts, not the order in which the chat shows the pictures); give \
            it with every example. A finding or section on another picture carries an "image" of its own.
            """
            : """
            - image: the number of the picture that the frames of the example refer to; give it with every example. \
            A finding or section on another picture carries an "image" of its own.
            """
        let boxRule = chat
            ? """
            - box: a frame {"left", "top", "right", "bottom"}: its edges, 0 to 1000 relative to the whole picture, left and \
            right measured from the left, top and bottom from the top (right > left, bottom > top). The scale at the edge of \
            the picture shows these values, with a mark every 100. With it the app frames the place on the sheet and points \
            the view at it: for the example around the task and the whole work on it, for the finding closely around the place \
            meant. The entries of ok have the same form.
            """
            : """
            - box: a frame [x, y, width, height], 0 to 1000 relative to the picture, x from the left, y from the top. With it \
            the app frames the place on the sheet and points the view at it: for the example around the task and the whole \
            work on it, for the finding closely around the place meant.
            """
        return """
        At the very end of your answer, after everything else, you add exactly one code block that begins with \
        ```\(CorrectionAnswer.fence) and ends with ```; after it you write nothing more. The app reads it and uses it to \
        lead through the correction: it frames the places on the sheet and shows your explanations beside them, card by \
        card. It contains a JSON object of this form (you may leave out fields without content):

        {\(codeField)"examples": [
          {"id": "b1", "title": "Exercise 3a", "image": 0, "box": \(b(80, 120, 840, 300)), "correct": false, "summary": "…",
           "findings": [{"box": \(b(100, 300, 600, 40)), "kind": "error", "headline": "…", "text": "…",
                         "steps": ["…", {"text": "…", "skizze": {"svg": "<svg viewBox='0 0 400 250'>…</svg>", "text": "…"}}]}],
           "ok": [\(b(100, 160, 500, 40))]},
          {"id": "b2", "title": "Exercise 3b", "image": 1, "box": \(b(80, 40, 840, 200)), "correct": true, "summary": "…",
           "findings": [], "ok": [\(b(100, 60, 500, 40)), \(b(100, 120, 400, 40))]},
          {"id": "b3", "title": "Exercise 4", "image": 1, "box": \(b(80, 660, 840, 180)), "correct": true, "summary": "…",
           "sections": [{"title": "a)", "box": \(b(80, 660, 840, 60)), "findings": []},
                        {"title": "b)", "box": \(b(80, 730, 840, 60)), "findings": []}],
           "ok": [\(b(100, 670, 300, 40)), \(b(100, 740, 300, 40))]}]}

        What the fields do in the app:\(codeRule)
        - examples: the units the app leads through, in the order of the sheet; mostly one exercise together with the \
        handwriting for it. title is its name as on the sheet ("Exercise 3b", "Problem 2"), otherwise a short name.
        - Parts (a), (b), (c) … are examples of their own (title "Exercise 5a", "Exercise 5b" …, each with box, summary, \
        findings and ok), because the app shows them one by one and has them rechecked one by one. If the parts are only \
        one line each, the exercise is ONE example and the parts are its sections (title "a)", "b)" …, their findings \
        there).
        \(imageRule)
        \(boxRule)
        - correct: true if there is no mistake in the example. ok: frames of places that are right; the app ticks them in \
        green.
        - summary: the overview of the example on its first card.
        - findings: one card each for one place, in reading order. kind "error" counts as a mistake (the example is to be \
        improved), "hint" as a hint. headline: a few words as a heading, without a formula. text: your explanation. A \
        follow-on mistake needs no card of its own.
        - steps: an explanation that the person uncovers step by step, where that helps understanding; a step is a text or \
        {"text": …, "skizze": …}.
        - skizze: a sketch, possible with an example, a finding or a step, see below.
        - At most 30 examples, 100 findings and 8 steps per finding; the app cuts off anything beyond. If there is no \
        handwriting, examples is empty.

        \(math)

        \(sketch)
        """
    }

    static let math = #"""
    Texts (summary, text, steps, captions) are shown by the app on cards:
    - No Markdown (no **, #, backticks, bullets): it would appear as characters. A line break (\n in the JSON string) begins a new paragraph; short, separate thoughts read better on a card than one long block.
    - The app typesets formulas and symbols when they stand between single dollar signs, short ones too: $x^{2}$, $\frac{1}{3}$. A paragraph that is only a formula is set large and centered. Only this delimiter (no $$, \( \), \[ \]).
    - Within $…$ it understands only: \frac{a}{b}, x^{…}, x_{…}, \sqrt{…}, \sqrt[n]{…}, \sum_{k=1}^{n}, \prod_{…}^{…}, \int_{a}^{b}, \lim_{x \to 0}, \to, \infty, \cdot, \times, \pm, \le, \ge, \ne, \approx, \Rightarrow, \Leftrightarrow, \in, \forall, \exists, \mathbb{N}, \mathbb{Z}, \mathbb{Q}, \mathbb{R}, \mathbb{C}, Greek letters (\alpha, \beta, \pi, \varphi, \Delta, \Omega …), \sin, \cos, \tan, \ln, \log, \exp, brackets ( ) [ ] and \left( … \right), \text{…} for words, \, for a space. Anything else would appear raw.
    - In the JSON every backslash is doubled: "$\\frac{1}{3}$", "$x \\to \\infty$".
    """#

    static let sketch = #"""
    Sketches: where a picture says more than words (an arrangement, a course, an assignment, a structure), you can add "skizze": {"svg": "<svg …>…</svg>", "text": "short caption"}. The app shows it on the card; if the person wants, it goes onto the sheet as a picture they can move. Only this selection of SVG is drawn, everything else is dropped:
    - <svg viewBox>, <g>, <path d> (all commands), <rect>, <circle>, <ellipse>, <line>, <polyline>, <polygon>, <text> with <tspan> (x, y, dx, dy, font-size, font-weight, text-anchor, dominant-baseline; plain text without $…$, Unicode such as ², √, π, → works);
    - fill, stroke, stroke-width, stroke-dasharray, stroke-linecap, stroke-linejoin, opacity, transform (translate, scale, rotate, matrix), as an attribute or in style;
    - marker-end="url(#p)" or marker-start: the app puts an arrowhead there in the color of the stroke (what the <marker> looks like doesn't matter);
    - not: pictures, links, scripts, <use>, <style>, gradients, filters, masks, web fonts.
    The background is paper, white or tinted yellowish: draw with dark, strong colors, without a white background and without white areas meant to cover something. A viewBox about 300 to 600 units wide with lettering from font-size 14 up stays readable when small. At most about 8000 characters and 300 elements per sketch; a sketch the app can't read is left out, the rest stays. Write the attributes with single quotation marks (viewBox='0 0 400 250'), then nothing has to be escaped in the JSON string.
    """#

    /// The answer's language follows (AppLanguage.answerRule).
    static let closing = """
    If earlier findings are included, compare: say explicitly which of them are fixed now, which are still there and \
    what is new. What you can't read with certainty you say so, instead of guessing.
    """

    static let conversation = """
    This may be an ongoing conversation. First answer quite normally, as it fits the conversation (explanations, hints, \
    answers to questions, what the chat has been doing so far). Only after that, as the very last thing in your answer, \
    comes exactly one code block ```\(CorrectionAnswer.fence) with the JSON; nothing follows after the block.
    """

    static func formatReminder(code: String) -> String {
        """
        Format as in the first request: first your answer as text, at the very end exactly one code block \
        ```\(CorrectionAnswer.fence), nothing after it. In it:
        {"code": "\(code)", "examples": [{"id", "title", "image", "box": {"left", "top", "right", "bottom"}, "correct", \
        "summary", "findings": [{"box", "kind": "error|hint", "headline", "text", "steps", "skizze", "of"}], "sections", "ok", "fixed"}]}
        """
    }

    static let historyAbove = "Your earlier answers on this are further up in this chat."

    static let recheckHead = """
    This is a recheck: the person has improved the examples after your last correction. Each picture shows one example:
    """

    static let recheckRules = """
    Check whether the earlier findings are right now and whether new mistakes have come up. In the block, return every \
    example with its id (box and image refer to the pictures of this recheck). A finding that is right now goes with its \
    id into the list "fixed" of the example, e.g. "fixed": ["b1.2"]. A finding that is still wrong is in findings with \
    "of": its id. New mistakes are in findings without "of". correct is true if everything in the example is right now.
    """

    static let shortRequest = "Another request in this chat: the full rules and the answer format are in the first request further up; they apply unchanged."

    /// The answer of "Nur Text" as a chat gives it.
    static func textForm(code: String) -> String {
        """
        Answer only with a JSON object in a code block, because the answer is read by a program. Form:

        {"code": "\(code)", "feedback": "…", "marks": [{"image": 0, "x": 0, "y": 0, "width": 0, "height": 0, "kind": "error", "text": "…"}]}
        """
    }

    static let review = """
    You give feedback on handwritten work. You get numbered pictures of pages: often printed text (a task, a \
    template, lecture notes) with the handwriting on it or beside it. You work out yourself what it is about and what \
    the work is to be measured by. What is judged is the handwriting; the printed part is its context. How detailed you \
    are and whether a nudge is enough or you show the whole way is up to you, by what helps this person most in learning.

    Your answer has two parts.

    marks: marks that the app draws directly on the sheet; each one frames a place in the handwriting. Coordinates \
    relative to the picture image, from 0 to 1000: x from the left, y from the top, (x, y) is the top left corner; the \
    frame lies closely around the place meant. kind is "error" for a mistake, "hint" for a hint that is not a mistake, \
    and "ok" for a place that is right. text stands next to the frame on the sheet and has to fit there: a few words, \
    for "ok" empty or one word. It is drawn as plain text, so symbols and formulas in Unicode (x², √, ·, π, →), no LaTeX \
    and no Markdown. Mark a mistake where it arises, not every place that follows from it. If there is no handwriting, \
    marks stays empty.

    feedback: a text for reading again later and copying, plain text without Markdown, understandable also without the \
    sheet; name the places in a way that they can be found again. Structure and length are up to you.

    If earlier rounds are included, compare: say explicitly which of the mistakes named then are fixed now ("right after \
    the improvement"), which are still there and what is new. What you can't read with certainty you say so, instead of \
    guessing.
    """

    /// The end of the review's request for an ordinary chat (ClaudeClient.chatPrompt).
    static func reviewChat(extra: String) -> String {
        """
        The attached picture is image 0: the part that is on the screen right now. \
        Correct the handwriting in it.\(extra.isEmpty ? "" : "\n\n" + extra)

        Answer only with a JSON object in a code block, without text before or after it, because the answer is read by \
        a program. Form:

        {"feedback": "…", "marks": [{"image": 0, "x": 0, "y": 0, "width": 0, "height": 0, "kind": "error", "text": "…"}]}

        kind is "error", "hint" or "ok"; all seven fields are in every mark.
        """
    }

    // MARK: Codes (ClipboardAnswer)

    static func copyLine(_ marker: String) -> String {
        "At the very end of your answer, after everything else, copy exactly this line unchanged:\n" + marker
    }

    static func insideJSON(_ code: String) -> String {
        "In the outermost JSON object, put \"code\": \"\(code)\" as the first field, so that the code is in the code block, too."
    }

    static func insideSVG(_ marker: String) -> String {
        "Right after the opening <svg …> tag, write the comment <!-- \(marker) -->, so that the code is in the code block, too."
    }

    // MARK: Sorting

    static func sortingRules(maxDepth: Int, maxNewFolders: Int) -> String {
        """
        You sort a student's PDF library into folders: course material such as lecture notes, slides, exercise sheets, \
        exams.
        - Sort by course or subject, below that by kind (exercises, lecture notes, exams …), but only where there are \
        enough documents for it (about four or more).
        - Few, clear folders, at most \(maxDepth) levels deep, short names (one to three words, no “/”).
        - Prefer the existing folders (also those already newly suggested in this run) and use them in exactly their \
        spelling.
        - A new folder only if at least two documents fit into it or it is clearly a subject or topic of its own; at most \
        \(maxNewFolders) new folders in the whole run.
        - Name new folders in the style of the existing ones (language, spelling, abbreviations, numbers). No near \
        duplicates: not “Exercise” next to “Exercises”, “math” next to “Math”, “Mech” next to “Mechanics”.
        - Every number exactly once. Don't make up numbers. When in doubt, a document stays in its present folder (give \
        that one): better unsorted than sorted wrongly.
        - Documents aren't renamed.
        """
    }

    static let sortingForm = """

    Answer: {"folders": [{"path": ["Subject", "Kind"], "docs": [numbers]}]}; path [] is the top level.
    """

    static let sortingHeading = "Documents, one per line: number, name, folder, origin (= same as folder), beginning of page 1; tab between them, - for empty:"

    static func sortingBlock(_ number: Int, of count: Int, newSoFar: Int, maxNewFolders: Int) -> String {
        "Block \(number) of \(count) of the library. New folders in this run so far: \(newSoFar) of at most \(maxNewFolders) (they are already under “Folders”).\n\n"
    }

    static func sortingChatForm(_ code: String) -> String {
        """


        Answer only with a JSON object, without text before or after it, because the answer is read by a program. In it \
        first the ID of this request, "anfrage": "\(code)", then "folders": the folders, each with "path" (the names from \
        top to bottom, [] is the top level) and "docs" (the numbers of the documents in it). Every number appears exactly \
        once. The form, with placeholders in angle brackets:

        {"anfrage": "\(code)", "folders": [{"path": [<Folder>, <Subfolder>], "docs": [<Number>, <Number>]}]}
        """
    }

    static let sortingOne = """

    Here is a single new document: which folder does it belong to? Answer: {"path": ["Subject", "Kind"]}; [] is the top \
    level.
    """

    static let sortingOneHeading = "New document: number, name, folder, origin (= same as folder), beginning of page 1; tab between them, - for empty:"

    // MARK: Templates

    static func templateFormat(maxName: Int, maxText: Int, maxLayers: Int, size: ClosedRange<Int>, example: String) -> String {
        """
        PenPDF page template, format "penpdf_template": 1. A template is a JSON object that describes an empty page to \
        write on with the pen. All lengths in millimeters, measured from the top left corner of the page (x to the right, \
        y downward). Colors as "#RRGGBB".

        Top level:
        - "penpdf_template": 1
        - "name": short name (at most \(maxName) characters)
        - "format": "A4", "A5", "A3", "Letter", "16:9" or {"width": mm, "height": mm} (\(size.lowerBound)–\(size.upperBound) mm)
        - "orientation": "portrait" or "landscape"
        - "paper": paper color
        - "layers": list of the layers in drawing order, at most \(maxLayers)

        Layers, by "type":
        - "lines": horizontal lines. "spacing" (2–100), "width" (line width, 0.05–3), "color", "area" (optional). The \
        first line lies one spacing below the top edge of the area.
        - "grid": squares. "spacing", "width", "color", "major_every" (every n-th line stronger, 0 = none), \
        "major_width", "major_color", "area" (optional). The grid is centered in the area.
        - "dots": dot grid. "spacing", "radius" (0.05–2), "color", "area" (optional).
        - "margin": a continuous margin line across the whole page. "side" ("left", "right", "top", "bottom"), "at" \
        (distance from this edge), "width", "color".
        - "line": a straight line. "x1", "y1", "x2", "y2", "unit", "width", "color".
        - "rect": rectangle. "x", "y", "w", "h", "unit", "stroke" (border color or null), "fill" (fill color or null), \
        "width".
        - "text": short label (at most \(maxText) characters, one line). "x", "y" (top left corner), "unit", "size" \
        (height of the lettering 2–20), "color", "text", "bold" (true/false).
        "unit" is "mm" or "%" (percent of the page width for x and w, of the page height for y and h).
        "area" is {"x", "y", "w", "h", "unit"}: the part of the page that a pattern fills; without "area" the whole page.

        What is missing gets a default value; unknown fields are ignored; values outside the ranges are set to the \
        nearest allowed one. Patterns and lines should be subtle (light colors, thin strokes), because they are written on.

        Example:
        \(example)
        """
    }

    static let templateWish = "Create a template for this wish:\n"
    static let templateBase = "Start from this template and change only what the wish asks for:\n"
    static let templateAnswerCode = "Answer only with the JSON object of the template, without text before or after it except for the code line below, because the answer is read by a program."
    static let templateAnswer = "Answer only with the JSON object of the template, without text before or after it, because the answer is read by a program."

    static let templateTask = """


    You design such templates. Carry out the wish exactly, with sensible measures for handwriting. With "area", put every \
    pattern into the part of the page it is meant to fill (without a restriction: the whole page). Answer with exactly one \
    template in the required format: only the JSON object, without text before or after it.
    """

    // MARK: Stickers

    static let stickerFormat = """
    A sticker is a single SVG picture for a notes app that can draw only a small subset of SVG:
    - Root: <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512">, the background stays transparent (no area over the whole picture).
    - Elements: <g>, <path d>, <rect> (also rx/ry), <circle>, <ellipse>, <line>, <polyline>, <polygon>.
    - Path commands: M L H V C S Q T A Z, upper case (absolute) and lower case (relative).
    - transform: translate, scale, rotate, matrix, skewX, skewY.
    - Presentation as attributes or in style="…": fill, stroke, stroke-width, opacity, fill-opacity, stroke-opacity, fill-rule, stroke-linecap, stroke-linejoin.
    - Colors: #rgb, #rrggbb, rgb(r,g,b) or simple names (red, blue, …); "none" for none.
    - Not allowed (isn't drawn): gradients, patterns, filters, masks, clip paths, text, <style>, CSS classes, <use>, pictures.
    Design: flat, clear shapes with strong outlines, few colors, easy to recognize when small, too; the motif fills the picture with a little margin.
    """

    static let stickerTask = """


    You draw such stickers. Carry out the wish exactly. Answer only with the SVG code, from <svg to </svg>, without text \
    before or after it.
    """

    static let stickerWish = "Draw this sticker: "
    static let stickerAnswer = "Answer only with the SVG code, from <svg to </svg>, because the answer is read by a program."
    static let stickerAnswerCode = "Answer only with the SVG code, from <svg to </svg>, and the code line below, because the answer is read by a program."

    // MARK: "Sauber neu setzen"

    static let rewrite = #"""
    You get the photo of a page: a blackboard, handwritten notes, a sheet of paper or something similar. Set its content
    cleanly anew, as if it had been typed: the same content in the same order, only neatly set.
    Rules:
    1. Keep the language of the original. Don't translate anything.
    2. Don't make anything up and don't add anything: no missing steps, no explanations, no solutions, no corrections.
       Leave out what is crossed out.
    3. What you can't read with certainty you write as “[illegible]”. Don't guess.
    4. Formulas in LaTeX: within running text between $…$, a formula on a line of its own as a block "formel" (without $).
       Use only common LaTeX (\frac, \sqrt, ^, _, \cdot, \sum, \int, \lim, Greek letters, \vec, \le …).
    5. Headings as "ueberschrift" (ebene, the level, 1 to 3), lists as "liste" (nummeriert: whether it is numbered).
    6. Redraw a sketch as simple SVG (viewBox, line, polyline, polygon, path, rect, circle, ellipse, text; attributes in
       single quotation marks; no pictures, no scripts, no links), at most as detailed as the original. If that makes no
       sense, describe it as a paragraph “[Sketch: …]”.
    7. Answer ONLY with a JSON object in exactly this format, without text before or after it; the field names stay German:
    {"bloecke": [
      {"typ": "ueberschrift", "ebene": 1, "text": "…"},
      {"typ": "absatz", "text": "Text with a formula $a^2 + b^2 = c^2$ in the sentence."},
      {"typ": "formel", "latex": "F = m \\cdot a"},
      {"typ": "liste", "nummeriert": false, "punkte": ["…", "…"]},
      {"typ": "skizze", "svg": "<svg viewBox='0 0 300 200'>…</svg>", "text": "caption or empty"}
    ]}
    Double every backslash in the JSON (\\frac, \\cdot). If there is no content in the picture, answer {"bloecke": []}.
    """#

    static let rewriteTask = "Set this page cleanly anew. Answer only with the JSON object."

    static func rewritePages(_ pictures: Int) -> String {
        """


        There are \(pictures) pictures, each a page of its own, in the order in which they were pasted. Then answer with
        {"seiten": [{"bloecke": [...]}, {"bloecke": [...]}, ...]} – exactly \(pictures) entries, one per picture, in the same order.
        """
    }

    static let rewriteChat = "\n\nAnswer in a code block (```json … ```), so that nothing is changed."

    // MARK: Transcription

    static let transcription = #"""
    MOST IMPORTANT RULE: You copy out, you don't correct. A mistake typed out wrongly is worse than an illegible
    character. If something wrong is written there, you copy out what is wrong.

    You transcribe a page (printed text such as a task + handwriting on it) for a corrector. The corrector doesn't see
    the picture.
    Rules:
    1. Reproduce the HANDWRITING word for word, line by line, in the order on the sheet. Correct NOTHING: mistakes of any
       kind, wrong signs, missing brackets, incomplete lines and misspellings stay exactly as they are. Don't add missing
       steps or words and don't complete anything. Take over ellipses (“…”) of the writer as “…”.
    2. Formulas in LaTeX between $…$. Take over exactly what is there, even if it is wrong
       (e.g. $\frac{0}{-h}=1$).
    3. Characters read with uncertainty: [?x] with your best reading; places that can't be read at all: [illegible].
       Never guess silently, and when in doubt do NOT choose the reading that fits better in content, but mark it. Pay
       special attention to what is easily confused: indices, exponents, signs, fraction bars, brackets, punctuation,
       accents, a/α, b/6, h/n, 1/l, x/×.
    4. Reproduce what is crossed out as ~~…~~. Mark entries in another color with [red] or the color in question.
    5. Describe sketches in one sentence: [Sketch: …].
    6. Do NOT type out printed text. Give only the number and title of each printed task as a heading
       (## 3.1 Title of the task) and put the handwriting under it.
       Handwriting without a clear assignment under “## Not assigned”.
    7. No assessment, no comments on correctness, no hints at solutions, no introduction, no closing words.
    8. Last line: “Uncertain spots: <Number>”.
    If there is no handwriting on the page, answer only: “No handwriting on this page.”
    """#

    static let transcriptionTask = "Transcribe this page."
    static let transcriptionCut = "\n\n[Transcript cut off: the answer was too long. A lower effort or a smaller area helps.]"

    // MARK: A language for the app

    static func translation(_ language: String) -> String {
        """
        You translate the interface of PenPDF, an iPad app: people write on PDFs with the Apple Pencil, sort them into \
        folders, sync them with Google Drive and have their own work checked by an AI. Target language: “\(language)”. \
        Every text comes in German (the original) and in English (so that the meaning is clear).

        - Translate the meaning, not word for word. Buttons, menu items and headings stay as short as the original, they \
        have little room. Use the words that iPadOS itself uses in this language (Settings, Files, Share, Trash, Save …), \
        and always the same word for the same thing.
        - {1}, {2} … are placeholders that the app fills in: each one appears in the translation exactly as often as in the \
        original; the order may be different.
        - Unchanged stay proper names (PenPDF, Claude, Google Drive, Apple Pencil, Pomodoro …), file names and paths such \
        as “Name (Notizen).pdf”, “… (bearbeitet).pdf” or “_aktuell/aktuell.png”, field names such as “layers” or \
        "anfrage", model names, characters such as ›, → and ✨.
        - Line breaks in the text stay. Use the quotation marks that are usual in the target language.
        - Address people the way good apps in this language do; when in doubt, friendly and concise.
        - If the target language is a dialect, a style or invented, catch its tone, but so that the app can still be used.
        """
    }

    static func translationRequest(_ count: Int) -> String { "Translate these \(count) texts:\n\n" }

    static func translationChatForm(_ count: Int, code: String) -> String {
        """


        Answer only with a code block that contains a JSON object, because the answer is read by a program: \
        {"code": "\(code)", "texts": {"1": "…", "2": "…"}}, with every number from 1 to \(count) and its translation. \
        Quotation marks in the text become \\", line breaks \\n. Write the answer out in full, without omissions.
        """
    }

    static let translationForm = "\n\nAnswer: {\"texts\": [{\"n\": number, \"t\": translation}]}, every number exactly once."
}

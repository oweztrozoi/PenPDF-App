//
//  CorrectionSession.swift
//  PenPDF
//
//  The correction mode's state on the device: the round's CorrectionSet from feedback.json, the card the user is
//  at, the explanation article and the correcting phase; every move is written back at once, so leaving the mode
//  (or the app) and coming back starts at the same place. Also what the reader is told (CorrectionFocus) and the
//  stage it reports back (CorrectionStage), and the adapter for answers that come back through the clipboard.
//

import Foundation
import SwiftUI

/// What the reader reports while locked: the watched regions on screen and the stage/card it planned, and which
/// regions are on the sheets at all.
final class CorrectionStage: ObservableObject {
    @Published private(set) var frames: [String: CGRect] = [:]
    /// The example and everything drawn over it, on screen (CorrectionStageGeometry).
    @Published private(set) var area: CGRect?
    @Published private(set) var plan: CorrectionLayout.Plan?
    /// The example's sketches laid on the sheet, on screen: the card lets touches through to them there.
    @Published private(set) var sketches: [CGRect] = []
    /// Bumped when the regions changed (an edit, undo, a new review).
    @Published private(set) var regionsVersion = 0
    /// The regions on the sheets; nil before the reader reported any.
    private(set) var regionIDs: Set<String>?

    func update(frames: [String: CGRect], area: CGRect?, plan: CorrectionLayout.Plan?) {
        if self.frames != frames { self.frames = frames }
        if self.area != area { self.area = area }
        if self.plan != plan { self.plan = plan }
    }

    func update(sketches: [CGRect]) {
        if self.sketches != sketches { self.sketches = sketches }
    }

    func regionsChanged(_ ids: Set<String>) {
        regionIDs = ids
        regionsVersion += 1
    }
}

@MainActor
final class CorrectionSession: ObservableObject {
    typealias Phase = CorrectionWalk.Phase

    let directory: URL
    /// Identifies this session to the reader (which session holds the mode open).
    let token = UUID().uuidString
    /// Where the user is (Foundation only: CorrectionWalk).
    @Published private(set) var walk: CorrectionWalk
    /// Bumped to fire the confetti.
    @Published private(set) var confetti = 0
    /// A re-check is under way.
    @Published var checking = false

    /// The active round's set, nil if there is none.
    init?(directory: URL) {
        let rounds = ReviewHistory.load(from: directory)
        guard let active = ReviewHistory.activeIndex(rounds), let set = rounds[active].correction, !set.examples.isEmpty else { return nil }
        self.directory = directory
        walk = CorrectionWalk(set: set)
        celebrateIfDue()
    }

    var set: CorrectionSet { walk.set }
    var index: Int { walk.index }
    var phase: Phase {
        get { walk.phase }
        set { walk.phase = newValue }
    }

    var cards: [CorrectionCard] { walk.cards }
    var card: CorrectionCard { walk.card }
    var summary: CorrectionFlow.Summary { CorrectionFlow.summary(set) }
    var example: CorrectionExample? { walk.example }
    var finding: CorrectionFinding? { walk.finding }

    /// Unfinished: not at the end yet, or something left to correct.
    static func isUnfinished(_ set: CorrectionSet) -> Bool { !set.progress.finished || !CorrectionFlow.allCorrect(set) }

    /// The document in `directory` has an unfinished round (read only, nothing changed).
    nonisolated static func hasUnfinished(in directory: URL) -> Bool {
        let rounds = ReviewHistory.load(from: directory)
        guard let active = ReviewHistory.activeIndex(rounds), let set = rounds[active].correction, !set.examples.isEmpty else { return false }
        return !set.progress.finished || !CorrectionFlow.allCorrect(set)
    }

    // MARK: Moving

    func go(to newIndex: Int) {
        walk.go(to: newIndex)
        save()
    }

    func next() { go(to: index + 1) }
    func back() { go(to: index - 1) }

    /// The first card of an example.
    func show(example id: String) {
        guard cards.contains(where: { $0.exampleID == id }) else { return }
        walk.show(example: id)
        save()
    }

    func openArticle() { walk.openArticle() }
    func nextStep() { walk.nextStep() }
    func correct(example: String, finding: String?) { walk.correct(example: example, finding: finding) }

    /// "Fertig" after correcting: the finding (or every open one of the example) counts as corrected.
    func finishCorrecting() {
        if walk.finishCorrecting() { save() }
    }

    /// The regions on the sheets (from the reader): examples whose region is gone are left out of the walk.
    func setAvailable(_ ids: Set<String>?) {
        guard ids != walk.available else { return }
        if walk.setAvailable(ids) { save() }
    }

    /// The examples a re-check sends: those corrected; if none, those with errors (only examples still on the sheets).
    var examplesToCheck: [CorrectionExample] {
        let examples = set.examples.filter(walk.reachable)
        let improved = examples.filter { $0.allFindings.contains { $0.status == .improved } }
        return improved.isEmpty ? examples.filter { !$0.isCorrect } : improved
    }

    /// After a re-check (or a new review) the set comes from the file again; `available`: the regions on the sheets
    /// now (CorrectionStage.regionIDs), nil while not known.
    func reload(available: Set<String>?) {
        let rounds = ReviewHistory.load(from: directory)
        guard let active = ReviewHistory.activeIndex(rounds), let set = rounds[active].correction else { return }
        walk.reload(set, available: available)
        celebrateIfDue()
    }

    private func celebrateIfDue() {
        guard walk.celebrateIfDue() else { return }
        confetti += 1
        save()
    }

    /// Into the active round of feedback.json.
    func save() {
        var rounds = ReviewHistory.load(from: directory)
        guard let active = ReviewHistory.activeIndex(rounds) else { return }
        rounds[active].correction = set
        ReviewHistory.save(rounds, to: directory)
    }

    // MARK: The reader

    /// What the reader is locked onto now.
    var focus: CorrectionFocus? { walk.focus }
}

/// Answers that come back through the clipboard (ClipboardAnswer, kind "review"), registered at app start. The waiting
/// request is stored (CorrectionChatRequest): the reader of its document takes the answer; with that document closed
/// the answer is kept and taken when it opens.
enum CorrectionClipboard {
    static let kind = CorrectionPrompt.clipboardKind
    /// The open reader: its document's id and how it takes an answer.
    @MainActor static var reader: (doc: String, take: @MainActor (String) -> Void, offer: @MainActor (String) -> Void)?
    @MainActor private static var registered = false

    @MainActor static func take(_ text: String) -> Bool {
        guard let request = CorrectionChatRequest.load() else { return false }
        if let reader, reader.doc == request.doc {
            reader.take(text)
        } else {
            // Kept for exactly this request (document and code); the user is told where it waits.
            request.keep(answer: text)
            let notice = request.name.map { tr("Antwort für „\($0)“ liegt bereit – öffne das Dokument") }
                ?? tr("Antwort der KI liegt bereit – öffne das Dokument der Anfrage")
            StickerNotices.shared.show(StickerImportReport.Message(text: notice, detail: nil, failed: false, pack: nil))
        }
        return true
    }

    /// A text without the code while an answer is awaited: the open reader offers "Trotzdem einsetzen".
    @MainActor static func offer(_ text: String) {
        guard let request = CorrectionChatRequest.load(), let reader, reader.doc == request.doc else { return }
        reader.offer(text)
    }

    @MainActor static func register() {
        guard !registered else { return }
        registered = true
        ClipboardAnswer.register(kind) { CorrectionClipboard.take($0) }
    }
}

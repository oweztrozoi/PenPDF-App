import Foundation

//  Sorting in blocks (LibrarySorting.propose): more than 15 documents go in blocks of at most 15, evenly (never a
//  last block of one or two), Apple Intelligence's in smaller ones (its context is small). Each block is told the
//  folders there are, those the blocks before it proposed included, and may propose more, within the guidelines of
//  the prompt (LibrarySorting.rules) and two held in code: a folder name that nearly repeats one there (case,
//  singular and plural, abbreviation and the word written out, ä and ae) is read as that folder (`FolderMerge`), and
//  at most `LibrarySorting.maxNewFolders` folders are new in one run. Foundation only, checked off the device.

/// Folder names that mean the same folder although spelt differently.
enum FolderMerge {
    /// A name folded for comparing: lower case, umlauts as two letters, accents and punctuation gone, single spaces.
    static func fold(_ name: String) -> String {
        var text = FolderName.key(name)
        for (from, to) in [("ä", "ae"), ("ö", "oe"), ("ü", "ue"), ("ß", "ss")] { text = text.replacingOccurrences(of: from, with: to) }
        text = text.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "de"))
        let kept = text.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// German and English plural and case endings, longest first.
    private static let endings = ["innen", "ern", "en", "er", "es", "n", "e", "s"]

    private static func stem(_ word: String) -> String {
        guard !word.allSatisfy(\.isNumber) else { return word }
        for ending in endings where word.count - ending.count >= 3 && word.hasSuffix(ending) {
            return String(word.dropLast(ending.count))
        }
        return word
    }

    /// Two words for the same thing: equal, the same but for a plural or case ending, or one the abbreviation of
    /// the other (its start, three letters or more). Numbers only when equal.
    private static func sameWord(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        if a.allSatisfy(\.isNumber) || b.allSatisfy(\.isNumber) { return false }
        if stem(a) == stem(b) { return true }
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        return short.count >= 3 && long.hasPrefix(short)
    }

    /// Whether two folder names nearly repeat each other: word by word the same (`sameWord`), or one the initials
    /// of the other ("LA" and "Lineare Algebra", a number at the end alike).
    static func similar(_ a: String, _ b: String) -> Bool {
        let x = fold(a).split(separator: " ").map(String.init), y = fold(b).split(separator: " ").map(String.init)
        guard !x.isEmpty, !y.isEmpty else { return false }
        if x.count == y.count { return zip(x, y).allSatisfy(sameWord) }
        return acronym(x, y) || acronym(y, x)
    }

    private static func acronym(_ short: [String], _ long: [String]) -> Bool {
        var short = short, long = long
        if let last = short.last, last.allSatisfy(\.isNumber) {
            guard long.last == last else { return false }
            short.removeLast()
            long.removeLast()
        }
        guard short.count == 1, let letters = short.first, letters.count >= 2, long.count == letters.count else { return false }
        return String(long.compactMap(\.first)) == letters
    }

    /// `path` with each name that nearly repeats a folder beside it there (in `known`, the folders above as
    /// spelt there) spelt as that folder; an exact match (case aside) first.
    static func canonical(_ path: [String], among known: [[String]]) -> [String] {
        var result: [String] = []
        for (depth, name) in path.enumerated() {
            let parent = FolderName.keys(result)
            var siblings: [String] = []
            for other in known where other.count > depth && FolderName.keys(Array(other[..<depth])) == parent {
                if !siblings.contains(where: { FolderName.key($0) == FolderName.key(other[depth]) }) { siblings.append(other[depth]) }
            }
            if let same = siblings.first(where: { FolderName.key($0) == FolderName.key(name) }) {
                result.append(same)
            } else if let near = siblings.first(where: { similar($0, name) }) {
                result.append(near)
            } else {
                result.append(name)
            }
        }
        return result
    }
}

extension LibrarySorting {
    /// Documents per block for Claude.
    static let blockSize = 15
    /// Documents per block for Apple Intelligence: its context (4096 tokens on iOS 26) holds the rules, the
    /// folders, about eight lines and the answer; a block that still does not fit is halved.
    static let appleBlockSize = 8
    /// Characters of the start of page 1 sent to Apple Intelligence (Claude gets `textLength`).
    static let appleTextLength = 150
    static let appleNameLength = 80
    /// At most this many folders are new in one run (each level of a new path counts).
    static let maxNewFolders = 8

    static func blockSize(for choice: ClaudeChoice) -> Int { choice.provider == .apple ? appleBlockSize : blockSize }

    /// The entries as Apple Intelligence is sent them: shorter names and page text.
    static func compact(_ entries: [Entry]) -> [Entry] {
        entries.map { entry in
            var short = entry
            short.name = String(entry.name.prefix(appleNameLength))
            short.text = String(entry.text.prefix(appleTextLength))
            return short
        }
    }

    /// The answer's form for Apple Intelligence's guided generation (the same as the API's schema).
    static let answerShape = AnswerShape.object("Sortierung", [
        .init(name: "folders", shape: .array(.object("Ordner", [
            .init(name: "path", shape: .array(.string)),
            .init(name: "docs", shape: .array(.integer)),
        ]))),
    ])

    /// How many folder levels of `paths` are not among `folders`, each counted once.
    static func newFolderCount(_ paths: [[String]], among folders: [[String]]) -> Int {
        var known = folders
        var count = 0
        for path in paths {
            count += newLevels(path, among: known)
            known.append(path)
        }
        return count
    }

    /// A block's proposal held to the folder limit: the new folders it proposes, the fullest first, while `used`
    /// and they stay within `maxNewFolders`; the documents for the others keep their folder (`folderLimit`).
    static func limitNewFolders(_ proposal: Proposal, folders: [[String]], used: Int) -> (proposal: Proposal, accepted: [[String]]) {
        var proposal = proposal
        let ranked = proposal.newFolders.sorted { a, b in
            let x = proposal.moves.filter { OwnFolders.path($0.to, isIn: a) }.count
            let y = proposal.moves.filter { OwnFolders.path($0.to, isIn: b) }.count
            return x > y
        }
        var known = folders
        var used = used
        var accepted: [[String]] = []
        var refused: [[String]] = []
        for path in ranked {
            let cost = newLevels(path, among: known)
            if used + cost <= maxNewFolders {
                used += cost
                known.append(path)
                accepted.append(path)
            } else {
                refused.append(path)
            }
        }
        guard !refused.isEmpty else { return (proposal, accepted) }
        let over = { (move: Move) in newLevels(move.to, among: known) > 0 }
        for move in proposal.moves where over(move) {
            proposal.kept.append(Kept(id: move.id, name: move.name, reason: .folderLimit))
        }
        proposal.moves.removeAll(where: over)
        proposal.newFolders = accepted.filter { path in proposal.moves.contains { OwnFolders.path($0.to, isIn: path) } }
        return (proposal, accepted)
    }

    /// Failures after which no further block is asked: every one would fail the same.
    static func endsRun(_ failure: Failure) -> Bool {
        switch failure {
        case .noKey, .invalidKey, .noCredit: return true
        case let .onDevice(reason):
            if case .unavailable = reason { return true }
            return false
        default: return false
        }
    }
}

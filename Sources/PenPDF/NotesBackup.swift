import Foundation

/// Copies of a document's notes (ink, layout, corrections) kept on the device, with the time they
/// were taken: the last ten. One is taken before the notes go to Drive, when a document is opened
/// and before a copy is put back, so a state that got lost can be fetched again.
enum NotesBackup {
    static let limit = 10
    static let folderName = "backups"
    /// A copy this young is replaced by the next one, as long as nothing was lost in between.
    static let mergeInterval: TimeInterval = 300
    private static let layoutName = "layout.json"
    private static let inkName = "ink.drawing"
    private static let reviewName = "review.json"

    struct Entry: Identifiable, Equatable {
        let url: URL
        let date: Date
        /// Number of strokes, as far as the copy tells.
        let strokes: Int?
        var id: String { url.lastPathComponent }
    }

    static func folder(in directory: URL) -> URL { directory.appendingPathComponent(folderName, isDirectory: true) }

    /// The copies, oldest first.
    static func entries(in directory: URL) -> [Entry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder(in: directory).path)) ?? []
        return names.compactMap { name -> Entry? in
            guard let date = date(of: name) else { return nil }
            let url = folder(in: directory).appendingPathComponent(name, isDirectory: true)
            guard let layout = try? Data(contentsOf: url.appendingPathComponent(layoutName)) else { return nil }
            return Entry(url: url, date: date, strokes: strokes(in: layout))
        }.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
    }

    /// Keeps the notes as they are on disk now. False when there is nothing to keep or the newest
    /// copy already holds exactly this state.
    ///
    /// Copies in quick succession do not push the older ones out: a copy younger than
    /// `mergeInterval` is replaced, but only by a state with at least as many strokes. A state that
    /// lost strokes always gets a place of its own, and the fuller one before it stays.
    @discardableResult
    static func keep(in directory: URL, now: Date = Date(), always: Bool = false) -> Bool {
        guard let state = read(directory) else { return false }
        let fileManager = FileManager.default
        let existing = entries(in: directory)
        var replaced: Entry?
        if let newest = existing.last {
            let kept = read(newest.url)
            if kept?.layout == state.layout, kept?.ink == state.ink, kept?.review == state.review { return false }
            if !always, now.timeIntervalSince(newest.date) < mergeInterval, now >= newest.date,
               let before = newest.strokes, let after = strokes(in: state.layout), after >= before {
                replaced = newest
            }
        }
        let base = folder(in: directory)
        let work = base.appendingPathComponent(".new-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
            try state.layout.write(to: work.appendingPathComponent(layoutName))
            try state.ink?.write(to: work.appendingPathComponent(inkName))
            try state.review?.write(to: work.appendingPathComponent(reviewName))
            // The old copy goes only once the new one is complete.
            if let replaced { try? fileManager.removeItem(at: replaced.url) }
            var target = base.appendingPathComponent(name(for: now), isDirectory: true)
            var counter = 2
            while fileManager.fileExists(atPath: target.path) {
                target = base.appendingPathComponent("\(name(for: now))-\(counter)", isDirectory: true)
                counter += 1
            }
            try fileManager.moveItem(at: work, to: target)
        } catch {
            try? fileManager.removeItem(at: work)
            return false
        }
        for old in surplus(entries(in: directory)) { try? fileManager.removeItem(at: old.url) }
        return true
    }

    /// The copies beyond the newest `limit` that may go: never the one with the most strokes (the fullest state there
    /// was stays, however many lighter ones came after it).
    static func surplus(_ all: [Entry]) -> [Entry] {
        let fullest = all.filter { $0.strokes != nil }.max { ($0.strokes ?? 0, $0.date, $0.id) < ($1.strokes ?? 0, $1.date, $1.id) }?.id
        return all.dropLast(limit).filter { $0.id != fullest }
    }

    enum RestoreError: Error { case unreadable }

    /// Puts a copy back in place of the notes on disk. What is there now is kept as a copy first.
    /// Only for a document that is not open in the reader.
    static func restore(_ entry: Entry, in directory: URL, now: Date = Date()) throws {
        guard let state = read(entry.url) else { throw RestoreError.unreadable }
        keep(in: directory, now: now, always: true)
        let fileManager = FileManager.default
        // Ink first, then the layout that names it: as the reader writes them.
        let ink = directory.appendingPathComponent(inkName)
        if let data = state.ink {
            try data.write(to: ink, options: .atomic)
        } else if fileManager.fileExists(atPath: ink.path) {
            try fileManager.removeItem(at: ink)
        }
        try state.layout.write(to: directory.appendingPathComponent(layoutName), options: .atomic)
        // Ink a failed write of the reader left behind belongs to the state that is replaced here.
        try? fileManager.removeItem(at: directory.appendingPathComponent("ink.rescue.drawing"))
        let review = directory.appendingPathComponent(reviewName)
        if let data = state.review {
            try data.write(to: review, options: .atomic)
        } else if fileManager.fileExists(atPath: review.path) {
            try fileManager.removeItem(at: review)
        }
    }

    // MARK: Files

    private struct State {
        var layout: Data
        var ink: Data?
        var review: Data?
    }

    /// Layout and ink as they belong together: read again if the reader wrote in between.
    private static func read(_ directory: URL) -> State? {
        let layoutURL = directory.appendingPathComponent(layoutName)
        let inkURL = directory.appendingPathComponent(inkName)
        for attempt in 0..<5 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.05) }
            guard let layout = try? Data(contentsOf: layoutURL) else { return nil }
            let ink = try? Data(contentsOf: inkURL)
            guard (try? Data(contentsOf: layoutURL)) == layout, (try? Data(contentsOf: inkURL)) == ink else { continue }
            return State(layout: layout, ink: ink, review: try? Data(contentsOf: directory.appendingPathComponent(reviewName)))
        }
        return nil
    }

    private static func strokes(in layout: Data) -> Int? {
        guard let json = try? JSONSerialization.jsonObject(with: layout) as? [String: Any] else { return nil }
        return (json["strokeCount"] as? NSNumber)?.intValue
    }

    private static let format: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    private static func name(for date: Date) -> String { format.string(from: date) }

    private static func date(of name: String) -> Date? {
        guard !name.hasPrefix("."), name.count >= 15 else { return nil }
        return format.date(from: String(name.prefix(15)))
    }
}

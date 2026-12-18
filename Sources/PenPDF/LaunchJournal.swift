import Foundation

//  The start journal ("Startprotokoll", Einstellungen › Ablage › Speicher): one line per start of the app, and one per
//  PDF taken in from outside Drive, in `launch-log.txt` in the library's root, the newest 300 lines. It tells which
//  library (data container) a start saw: its ID, the home directory and the app's bundle (LiveContainer may start the
//  app in another container), LiveContainer's LC_* variables, whether Google was signed in, how many documents there
//  were and how many of them lie only on this iPad, and what the start's check of the library found. No names of
//  documents, no file contents, no tokens or keys. Foundation only.

extension Doc {
    /// Its original or its notes have not reached Drive yet: they are lost with the iPad's data until they do.
    var onlyOnThisDevice: Bool {
        originalPending == true || driveFileID.hasPrefix("local-") || (annotatedFileID == nil && changeCounter != syncedCounter)
    }
}

enum LaunchJournal {
    static let fileName = "launch-log.txt"
    static let maxLines = 300
    /// A value longer than this is cut (an environment variable could be long).
    static let maxValue = 200

    struct Start: Sendable {
        var date: Date
        var libraryID: String
        var home: String
        var bundle: String
        var environment: [String: String]
        var signedIn: Bool
        var documents: Int
        var localOnly: Int
        var trash: Int
        var orphans: Int
        var report: LibraryStore.Report
    }

    static func url(in root: URL) -> URL { root.appendingPathComponent(fileName) }

    /// LiveContainer's variables (LC_*), by name, values cut to `maxValue`; nothing else of the environment.
    static func liveContainerVariables(_ environment: [String: String]) -> [(name: String, value: String)] {
        environment.filter { $0.key.hasPrefix("LC_") }.sorted { $0.key < $1.key }.map { ($0.key, cut($0.value)) }
    }

    static func line(_ start: Start) -> String {
        let report = start.report
        var parts = ["\(stamp(start.date)) Start", "Ablage \(start.libraryID)", "home \(cut(start.home))", "bundle \(cut(start.bundle))",
                     start.signedIn ? "angemeldet" : "nicht angemeldet",
                     "\(start.documents) Dokumente", "\(start.localOnly) nur hier", "\(start.trash) im Papierkorb"]
        var check = ["Verzeichnis: \(report.source.rawValue)"]
        if !report.recovered.isEmpty { check.append("\(report.recovered.count) wieder aufgenommen") }
        if !report.recreated.isEmpty { check.append("\(report.recreated.count) ohne Ordner") }
        if report.metaWritten > 0 { check.append("\(report.metaWritten) meta.json geschrieben") }
        if report.keptUnreadable { check.append("unlesbares Verzeichnis beiseitegelegt") }
        if !report.finished.isEmpty { check.append("\(report.finished.count) Löschungen beendet") }
        if !report.expired.isEmpty { check.append("\(report.expired.count) aus dem Papierkorb gelöscht") }
        if start.orphans > 0 { check.append("\(start.orphans) Ordner ohne Dokument") }
        parts.append(check.joined(separator: ", "))
        let variables = liveContainerVariables(start.environment)
        parts.append(variables.isEmpty ? "keine LC_-Variablen" : variables.map { "\($0.name)=\($0.value)" }.joined(separator: " "))
        return parts.joined(separator: " | ")
    }

    /// A line for something after the start (a PDF taken in from outside), with the seconds since the start.
    static func eventLine(_ text: String, date: Date, sinceStart: TimeInterval) -> String {
        "\(stamp(date)) \(cut(text)) (\(Int(sinceStart.rounded())) s nach dem Start)"
    }

    /// Adds a line; only the newest `maxLines` stay. Never throws: a journal that cannot be written is no reason to stop.
    static func append(_ line: String, in root: URL) {
        let url = url(in: root)
        let flat = line.replacingOccurrences(of: "\n", with: " ")
        var lines = read(in: root).split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        lines.append(flat)
        let kept = lines.suffix(maxLines).joined(separator: "\n") + "\n"
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? Data(kept.utf8).write(to: url, options: .atomic)
    }

    static func read(in root: URL) -> String {
        (try? String(contentsOf: url(in: root), encoding: .utf8)) ?? ""
    }

    private static func cut(_ text: String) -> String {
        text.count > maxValue ? String(text.prefix(maxValue)) + "…" : text
    }

    private static func stamp(_ date: Date) -> String {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime]
        return format.string(from: date)
    }
}

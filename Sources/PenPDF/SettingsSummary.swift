import Foundation

//  The one line under each topic of the settings (SettingsView.swift): what is set there now, from the stored
//  values. Foundation only, so it can be checked off the device.

enum SettingsSummary {
    /// What a double tap with two or three fingers does in the reader, as the settings offer it.
    static let tapActions: [(id: String, name: String)] = [
        ("none", "Nichts"), ("undo", "Rückgängig"), ("redo", "Wiederholen"), ("eraser", "Radierer und zurück"),
        ("ruler", "Lineal ein/aus"), ("screenshot", "Screenshot"), ("toolbar", "Stiftleiste ein/aus"),
    ]

    /// Anything unknown does nothing in the reader.
    static func tapName(_ id: String) -> String { tapActions.first { $0.id == id }?.name ?? "Nichts" }

    /// "name@gmail.com · zuletzt vor 3 Min.", "Nicht angemeldet". `lastSync` as the library words it.
    static func account(signedIn: Bool, email: String?, lastSync: String?) -> String {
        guard signedIn else { return "Nicht angemeldet" }
        let who = email.flatMap { $0.isEmpty ? nil : $0 } ?? "Angemeldet"
        return "\(who) · \(lastSync.map { "zuletzt \($0)" } ?? "noch nicht synchronisiert")"
    }

    /// "2 Finger: Rückgängig · 3 Finger: Wiederholen · Handballen ignoriert".
    static func writing(twoFingers: String, threeFingers: String, palmRejection: Bool) -> String {
        "2 Finger: \(tapName(twoFingers)) · 3 Finger: \(tapName(threeFingers)) · Handballen \(palmRejection ? "ignoriert" : "nicht ignoriert")"
    }

    /// "Papier 30 % wärmer · Hintergrund Leuchten · Leisten farbig".
    static func look(paperTint: Double, background: ReaderBackground.Kind, chromeTint: String) -> String {
        let strength = PaperTint.clamp(paperTint)
        var parts = [strength == 0 ? "Papier weiß" : "Papier \(Int((strength * 100).rounded())) % wärmer"]
        switch background {
        case .black: parts.append("Hintergrund Schwarz")
        case .color: parts.append("Hintergrund Farbe")
        case .image: parts.append("Hintergrund Bild")
        case .glow: parts.append("Hintergrund Leuchten")
        }
        if !chromeTint.isEmpty { parts.append("Leisten farbig") }
        return parts.joined(separator: " · ")
    }

    /// "Zwischenablage und Drive · Bildschirm". Values the reader does not know count as their defaults.
    static func screenshot(target: String, crop: String) -> String {
        let cropName: String
        switch crop {
        case "handwriting": cropName = "Handschrift"
        case "page": cropName = "Ganze Seite"
        default: cropName = "Bildschirm"
        }
        switch target {
        case "clipboard": return "Zwischenablage"
        case "drive": return "Google Drive · \(cropName)"
        default: return "Zwischenablage und Drive · \(cropName)"
        }
    }

    /// "Sonnet 5.5 · niedrig"; a model without strengths by its name alone.
    static func choice(_ choice: ClaudeChoice) -> String {
        let name = ClaudeModels.model(choice.model)?.name ?? choice.model
        return choice.effort.map { "\(name) · \(ClaudeModels.effortName($0))" } ?? name
    }

    /// "Review: Opus 5.5 · hoch, Transkription: Sonnet 5.5 · niedrig"; `transcription` nil when it is switched off.
    static func claude(hasKey: Bool, review: ClaudeChoice, transcription: ClaudeChoice?) -> String {
        guard hasKey else { return "Kein API-Key" }
        return "Review: \(choice(review)), Transkription: \(transcription.map(choice) ?? "aus")"
    }

    /// "Ring · Pomodoro 25/5/15 min".
    static func timer(display: TimerSettings.Display, work: Int, shortBreak: Int, longBreak: Int) -> String {
        let shown: String
        switch display {
        case .ring: shown = "Ring"
        case .ringMinutes: shown = "Ring mit Minuten"
        case .off: shown = "Keine Anzeige"
        }
        return "\(shown) · Pomodoro \(work)/\(shortBreak)/\(longBreak) min"
    }

    /// "12 Dokumente · 3 im Papierkorb"; " · Drive-Ordner nicht abgeglichen" after a failed run of the folders in Drive.
    static func storage(documents: Int, trash: Int, driveProblem: Bool = false) -> String {
        let count = documents == 1 ? "1 Dokument" : "\(documents) Dokumente"
        return "\(count) · \(trash == 0 ? "Papierkorb leer" : "\(trash) im Papierkorb")" + (driveProblem ? " · Drive-Ordner nicht abgeglichen" : "")
    }
}

import Foundation

enum Config {
    /// OAuth client ID of type "iOS" from the Google Cloud Console. When empty, the app asks for it
    /// in its settings, so it can be pasted on the iPad without rebuilding.
    static let googleClientID = ""

    /// How often changed documents are uploaded while the app is open.
    static let syncInterval: TimeInterval = 600

    /// Folder in My Drive for everything the app uploads: the copies with notes and pasted PDFs.
    static let appFolderName = "PenPDF"

    /// Written into the files the app leaves in Drive; raised with every release.
    /// Also in Info.plist (CFBundleShortVersionString): what the system and LiveContainer show.
    static let appVersion = "1.1.1"

    /// The copy with notes is stored under this name.
    static func annotatedName(for name: String) -> String { "\(name) (Notizen).pdf" }
}

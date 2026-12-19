import Foundation

//  The library's grid, worked out from the width alone: every tile the same size, the same spacing between columns
//  and between rows, at least two columns. The library lays its tiles out with exactly these numbers (fixed columns,
//  LibraryPages.swift), so what the tests check is what the iPad shows. The text below a picture is a fixed number
//  of lines of its font (the font follows Dynamic Type), so it is no part of these numbers; what the status line of a
//  document's tile says is worked out here too (TileStatus). Foundation only.

/// The tiles of the library at one width.
struct LibraryGrid: Equatable, Sendable {
    /// A tile is at least this wide, unless two columns are the least.
    static let minimumTile = 155.0
    /// Between columns, between rows, and at least at each side.
    static let gap = 20.0
    /// Height to width of the picture box (3 : 4, as the page pictures are drawn).
    static let pictureRatio = 4.0 / 3.0
    static let minimumColumns = 2
    /// For a window wider than any iPad (an external display).
    static let maximumColumns = 20

    var width: Double
    var columns: Int
    /// Whole points; what the columns leave over goes to the margins.
    var tileWidth: Double
    var pictureHeight: Double
    /// Between columns and between rows.
    var spacing: Double
    /// Left and right of the grid: `gap` and half of what is left over (less than a point per column).
    var margin: Double

    init(width: Double) {
        let width = width.isFinite ? max(width, 0) : 0
        let gap = Self.gap
        let room = width - 2 * gap
        let fits = ((room + gap) / (Self.minimumTile + gap)).rounded(.down)
        let columns = max(Self.minimumColumns, Int(min(max(fits, 0), Double(Self.maximumColumns))))
        let tile = max(1, ((room - Double(columns - 1) * gap) / Double(columns)).rounded(.down))
        self.width = width
        self.columns = columns
        tileWidth = tile
        pictureHeight = (tile * Self.pictureRatio).rounded()
        spacing = gap
        margin = max(0, (width - Double(columns) * tile - Double(columns - 1) * gap) / 2)
    }

    /// Margins, tiles and the spacing between them: the width itself, unless the width is too small for two tiles.
    var used: Double { 2 * margin + Double(columns) * tileWidth + Double(columns - 1) * spacing }
}

// MARK: - The line below a document's tile

/// What the line below a document's tile says; LibraryPages.swift draws it with its symbol and colour.
enum TileStatus: Equatable, Sendable {
    /// Another device wrote these notes too, not looked at yet: both are kept in Drive (NotesSync.swift).
    case conflict
    /// The last upload failed.
    case failed
    /// Its original or its notes are not in Drive yet: lost with the iPad's data until they are.
    case onlyHere
    /// Changed here, the upload still to come.
    case waiting
    /// This library last uploaded it then.
    case uploaded(Date)
    /// Its notes are those of its copy with notes in Drive (brought back from there, by a new library or another iPad),
    /// nothing written here since: in Drive, though this library uploaded nothing yet.
    case notesInDrive
    /// There are no notes: none written here, no copy with notes known.
    case noNotes

    init(_ doc: Doc) {
        if let conflict = doc.notesConflict, conflict.seen != true { self = .conflict }
        else if doc.lastError != nil { self = .failed }
        else if doc.onlyOnThisDevice { self = .onlyHere }
        else if doc.needsSync { self = .waiting }
        else if let date = doc.lastSynced { self = .uploaded(date) }
        else if doc.annotatedFileID != nil { self = .notesInDrive }
        else { self = .noNotes }
    }

    /// The words; `relative` says how long ago a date was ("vor 3 Min.").
    func text(relative: (Date) -> String) -> String {
        switch self {
        case .conflict: return tr("Notizen-Konflikt")
        case .failed: return tr("Upload fehlgeschlagen")
        case .onlyHere: return tr("Nur auf diesem iPad")
        case .waiting: return tr("Wartet auf Upload")
        case let .uploaded(date): return tr("Hochgeladen \(relative(date))")
        case .notesInDrive: return tr("Notizen aus Drive")
        case .noNotes: return tr("Noch keine Notizen")
        }
    }
}

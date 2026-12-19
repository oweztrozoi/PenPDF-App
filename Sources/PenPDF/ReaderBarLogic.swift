import Foundation

//  The reader's bars as data, Foundation only (checked off the device: Tests/DriveSync, phases "reader-bar" and
//  "ai-routes"): every function of the reader as an action, where each lies (in the bar, in the "Mehr" menu, hidden),
//  which one is the highlighted main button, what slides into "Mehr" when the bar has no room, where the pen bar sits
//  and how much room the bars take from the sheet, and which of the two ways to the AI are offered.
//
//  The arrangement as it is stored (UserDefaults "readerBar", as Data; in the configuration file `settings.reader_bar`):
//    {"v":1,"bar":["more","undo",…],"more":["splitSpace",…],"hidden":["ruler",…],"primary":"screenshot"}
//  `primary` left out: no main button. Unknown names (a newer version's) are dropped, actions the list lacks (added
//  by a later version) go to the end of "more"; anything that is no such object reads as the default arrangement.

/// One function of the reader that can be a button in the bar or an entry of its "Mehr" menu.
enum ReaderAction: String, CaseIterable, Codable, Hashable {
    /// Back to the library. Always the first thing of the navigation; not arranged.
    case close
    /// The "Mehr" menu (…) itself: always in the bar, never hidden.
    case more
    case undo, redo, review, sync, screenshot
    case splitSpace, blankPage, templatePage, repeatTemplate, breakPage, stickers, stickerEdit, pages, outline
    case timer
    /// "Ansicht": scrolling or the book (ReaderBookLogic.swift), remembered per document.
    case viewMode
    case fingerDraws, toolBarToggle, applePicker
    case ruler, export, settings
    /// "Seite(n) scannen …" and "Seite(n) aus Fotos …" (ScanViews.swift).
    case scanPages, photoPages
    /// "Bild einfügen": a photo or picture straight onto the sheet one is on, as a sticker to move and resize.
    case placePicture
    /// "Leisten anpassen …": never hidden, so the way back to everything hidden stays.
    case customize

    var title: String {
        switch self {
        case .close: return tr("Zurück")
        case .more: return tr("Mehr")
        case .undo: return tr("Rückgängig")
        case .redo: return tr("Wiederholen")
        case .review: return tr("Review von Claude")
        case .sync: return tr("Sync")
        case .screenshot: return tr("Screenshot")
        case .splitSpace: return tr("Platz schaffen")
        case .blankPage: return tr("Leere Seite einfügen")
        case .templatePage: return tr("Seite aus Vorlage …")
        case .scanPages: return tr("Seite(n) scannen …")
        case .photoPages: return tr("Seite(n) aus Fotos …")
        case .placePicture: return tr("Bild einfügen …")
        case .repeatTemplate: return tr("Noch eine Seite aus der letzten Vorlage")
        case .breakPage: return tr("Seite trennen")
        case .stickers: return tr("Sticker …")
        case .stickerEdit: return tr("Sticker bearbeiten")
        case .pages: return tr("Seiten")
        case .outline: return tr("Inhaltsverzeichnis")
        case .timer: return tr("Prüfungs-Timer und Pomodoro")
        case .viewMode: return tr("Ansicht: Buch")
        case .fingerDraws: return tr("Mit dem Finger zeichnen")
        case .toolBarToggle: return tr("Stiftleiste zeigen")
        case .applePicker: return tr("Stiftleiste von Apple")
        case .ruler: return tr("Lineal")
        case .export: return tr("Exportieren …")
        case .settings: return tr("Einstellungen")
        case .customize: return tr("Leisten anpassen …")
        }
    }

    var icon: String {
        switch self {
        case .close: return "chevron.left"
        case .more: return "ellipsis"
        case .undo: return "arrow.uturn.backward"
        case .redo: return "arrow.uturn.forward"
        case .review: return "sparkles"
        case .sync: return "checkmark.icloud"
        case .screenshot: return "camera.viewfinder"
        case .splitSpace: return "arrow.up.and.down"
        case .blankPage: return "doc.badge.plus"
        case .templatePage: return "square.grid.3x3"
        case .scanPages: return "doc.viewfinder"
        case .photoPages: return "photo.on.rectangle"
        case .placePicture: return "photo.badge.plus"
        case .repeatTemplate: return "plus.rectangle.on.rectangle"
        case .breakPage: return "scissors"
        case .stickers: return Self.stickerIcon
        case .stickerEdit: return "hand.point.up.left"
        case .pages: return "square.grid.2x2"
        case .outline: return "list.bullet.indent"
        case .timer: return "timer"
        case .viewMode: return "book"
        case .fingerDraws: return "hand.draw"
        case .toolBarToggle: return "pencil.tip.crop.circle"
        case .applePicker: return "applepencil"
        case .ruler: return "ruler"
        case .export: return "square.and.arrow.up"
        case .settings: return "gearshape"
        case .customize: return "slider.horizontal.below.rectangle"
        }
    }

    /// The stickers' own symbol (StickerGlyph.swift draws it; no SF Symbol): every place that shows an action's icon
    /// goes through ReaderIcon, which knows this name.
    static let stickerIcon = "penpdf.sticker"

    /// Entries of one group stand together in a section of the "Mehr" menu.
    enum Group { case bar, pages, timer, switches, other }

    var group: Group {
        switch self {
        case .close, .more, .undo, .redo, .review, .sync, .screenshot: return .bar
        case .splitSpace, .blankPage, .templatePage, .repeatTemplate, .breakPage, .stickers, .stickerEdit, .pages, .scanPages, .photoPages, .placePicture, .outline: return .pages
        case .timer: return .timer
        case .viewMode, .fingerDraws, .toolBarToggle, .applePicker, .ruler: return .switches
        case .export, .settings, .customize: return .other
        }
    }

    /// Placed by the arrangement at all (the back button is not).
    var arranged: Bool { self != .close }
    /// Can go to "Ausgeblendet".
    var hideable: Bool { self != .close && self != .more && self != .customize }
    /// Can go into the "Mehr" menu.
    var fitsInMore: Bool { self != .close && self != .more }
    /// Can be the highlighted main button.
    var canBePrimary: Bool { self != .close && self != .more && self != .customize }
}

/// Where an action lies.
enum ReaderBarPlace: String, CaseIterable, Codable, Hashable {
    case bar, more, hidden

    var title: String {
        switch self {
        case .bar: return tr("In der Leiste")
        case .more: return tr("Im Mehr-Menü")
        case .hidden: return tr("Ausgeblendet")
        }
    }
}

/// One line of the list "Leisten anpassen" edits: the three places as headers, each followed by its actions.
enum ReaderBarRow: Hashable, Identifiable {
    case header(ReaderBarPlace)
    case action(ReaderAction)

    var id: String {
        switch self {
        case let .header(place): return "header-" + place.rawValue
        case let .action(action): return action.rawValue
        }
    }
}

/// What lies where: the bar in its order, the "Mehr" menu in its order, the hidden ones, and the main button.
struct ReaderBarArrangement: Equatable {
    static let key = "readerBar"

    var bar: [ReaderAction]
    var more: [ReaderAction]
    var hidden: [ReaderAction]
    /// The highlighted button (on the accent colour); nil: none. Always one of `bar` (normalized).
    var primary: ReaderAction?

    /// The reader as it always looked: the menu, undo, redo, Claude, sync and the screenshot on the accent colour; the
    /// rest in the menu, in its sections ("Inhaltsverzeichnis" and "Exportieren …" too); the ruler and the settings
    /// hidden; "Leisten anpassen" at the end of the menu.
    static let standard = ReaderBarArrangement(
        bar: [.more, .undo, .redo, .review, .sync, .screenshot],
        more: [.splitSpace, .blankPage, .templatePage, .repeatTemplate, .breakPage, .stickers, .stickerEdit, .pages, .outline,
               .scanPages, .photoPages, .placePicture,
               .timer, .viewMode, .fingerDraws, .toolBarToggle, .applePicker, .export, .customize],
        hidden: [.ruler, .settings],
        primary: .screenshot)

    func place(of action: ReaderAction) -> ReaderBarPlace? {
        if bar.contains(action) { return .bar }
        if more.contains(action) { return .more }
        if hidden.contains(action) { return .hidden }
        return nil
    }

    /// Every action exactly once and where it may be: duplicates go (the first counts), the back button goes, "Mehr"
    /// stands in the bar (at its end if it was elsewhere), "Leisten anpassen" is not hidden (it goes to the end of the
    /// menu), what is missing goes to the end of the menu; the main button is one of the bar or none.
    func normalized() -> ReaderBarArrangement {
        var seen = Set<ReaderAction>()
        func clean(_ list: [ReaderAction]) -> [ReaderAction] {
            list.filter { $0.arranged && seen.insert($0).inserted }
        }
        var bar = clean(self.bar), more = clean(self.more), hidden = clean(self.hidden)
        if let index = more.firstIndex(of: .more) { more.remove(at: index); bar.append(.more) }
        if let index = hidden.firstIndex(of: .more) { hidden.remove(at: index); bar.append(.more) }
        if !bar.contains(.more) { bar.append(.more) }
        for action in hidden where !action.hideable && action != .more { more.append(action) }
        hidden.removeAll { !$0.hideable }
        for action in ReaderAction.allCases where action.arranged && !bar.contains(action) && !more.contains(action) && !hidden.contains(action) {
            more.append(action)
        }
        let primary = self.primary.flatMap { $0.canBePrimary && bar.contains($0) ? $0 : nil }
        return ReaderBarArrangement(bar: bar, more: more, hidden: hidden, primary: primary)
    }

    // MARK: Changing

    /// `action` moved to `place`, at `index` there (nil: the end). What may not go there stays where it was.
    func moving(_ action: ReaderAction, to place: ReaderBarPlace, at index: Int? = nil) -> ReaderBarArrangement {
        guard action.arranged else { return self }
        if place == .hidden, !action.hideable { return self }
        if place == .more, !action.fitsInMore { return self }
        var result = self
        result.bar.removeAll { $0 == action }
        result.more.removeAll { $0 == action }
        result.hidden.removeAll { $0 == action }
        func insert(_ list: inout [ReaderAction]) {
            let at = min(max(index ?? list.count, 0), list.count)
            list.insert(action, at: at)
        }
        switch place {
        case .bar: insert(&result.bar)
        case .more: insert(&result.more)
        case .hidden: insert(&result.hidden)
        }
        return result.normalized()
    }

    /// `action` made the main button. It takes the old one's place in the bar, and the old one goes to the front of
    /// the "Mehr" menu ("Hauptknopf: …"); with no old one in the bar it goes to the bar's end. Nil: no main button
    /// (the old one stays where it is, without the highlight).
    func withPrimary(_ action: ReaderAction?) -> ReaderBarArrangement {
        let current = normalized()
        guard let action else {
            var result = current
            result.primary = nil
            return result
        }
        guard action.canBePrimary, action != current.primary else { return current }
        var result = current
        result.bar.removeAll { $0 == action }
        result.more.removeAll { $0 == action }
        result.hidden.removeAll { $0 == action }
        if let old = current.primary, let index = result.bar.firstIndex(of: old) {
            result.bar[index] = action
            result.more.insert(old, at: 0)
        } else {
            result.bar.append(action)
        }
        result.primary = action
        return result.normalized()
    }

    // MARK: The list that edits it

    var rows: [ReaderBarRow] {
        [.header(.bar)] + bar.map(ReaderBarRow.action) + [.header(.more)] + more.map(ReaderBarRow.action)
            + [.header(.hidden)] + hidden.map(ReaderBarRow.action)
    }

    /// The arrangement a list of rows shows (after the user dragged in it): each action belongs to the header above it
    /// (one above all headers to the bar), the headers in whatever order they ended up in.
    static func from(rows: [ReaderBarRow], primary: ReaderAction?) -> ReaderBarArrangement {
        var result = ReaderBarArrangement(bar: [], more: [], hidden: [], primary: primary)
        var place = ReaderBarPlace.bar
        for row in rows {
            switch row {
            case let .header(header): place = header
            case let .action(action):
                switch place {
                case .bar: result.bar.append(action)
                case .more: result.more.append(action)
                case .hidden: result.hidden.append(action)
                }
            }
        }
        return result.normalized()
    }

    // MARK: Stored form

    var object: [String: Any] {
        var object: [String: Any] = ["v": 1, "bar": bar.map(\.rawValue), "more": more.map(\.rawValue), "hidden": hidden.map(\.rawValue)]
        if let primary { object["primary"] = primary.rawValue }
        return object
    }

    var data: Data { (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data() }

    /// From the stored object; nil when it is none (then the standard holds).
    static func from(object value: Any?) -> ReaderBarArrangement? {
        guard let object = value as? [String: Any] else { return nil }
        func list(_ key: String) -> [ReaderAction]? {
            guard let names = object[key] as? [Any] else { return nil }
            return names.compactMap { ($0 as? String).flatMap(ReaderAction.init(rawValue:)) }
        }
        guard let bar = list("bar"), let more = list("more"), let hidden = list("hidden") else { return nil }
        let primary = (object["primary"] as? String).flatMap(ReaderAction.init(rawValue:))
        return ReaderBarArrangement(bar: bar, more: more, hidden: hidden, primary: primary).normalized()
    }

    /// What is stored, or the standard when nothing (or nothing readable) is.
    static func load(_ data: Data?) -> ReaderBarArrangement {
        guard let data, !data.isEmpty, let object = try? JSONSerialization.jsonObject(with: data) else { return standard }
        return from(object: object) ?? standard
    }
}

// MARK: - No room

/// What of the bar's buttons stays in the bar when it has room for only some, and what slides into "Mehr".
enum ReaderBarOverflow {
    struct Result: Equatable {
        var shown: [ReaderAction]
        var overflow: [ReaderAction]
    }

    /// The buttons of `bar` (each `width` wide) that fit into `available`: "Mehr" always; the main button as long as
    /// one more fits; then the others from the front. The overflow keeps the bar's order and goes to the top of the menu.
    static func fit(_ bar: [ReaderAction], primary: ReaderAction?, available: Double, width: Double) -> Result {
        guard width > 0, available.isFinite else { return Result(shown: bar, overflow: []) }
        let room = Int((max(available, 0) + 0.5) / width)
        if room >= bar.count { return Result(shown: bar, overflow: []) }
        var keep: Set<ReaderAction> = []
        var left = room
        if bar.contains(.more) { keep.insert(.more); left -= 1 }
        if let primary, bar.contains(primary), left > 0 { keep.insert(primary); left -= 1 }
        for action in bar where !keep.contains(action) && left > 0 {
            keep.insert(action)
            left -= 1
        }
        return Result(shown: bar.filter(keep.contains), overflow: bar.filter { !keep.contains($0) })
    }
}

// MARK: - The pen bar's place

/// Where the app's own pen bar sits: free to move (as always), along one edge of the screen, or merged with the
/// other two bars into one at the top or the bottom (UserDefaults "penBarPlacement", configuration
/// `settings.pen_bar_placement`).
enum PenBarPlacement: String, CaseIterable, Codable {
    case floating, top, bottom, left, right
    case mergedTop = "merged-top"
    case mergedBottom = "merged-bottom"

    static let key = "penBarPlacement"

    static func stored(_ value: Any?) -> PenBarPlacement {
        (value as? String).flatMap(PenBarPlacement.init(rawValue:)) ?? .floating
    }

    var title: String {
        switch self {
        case .floating: return tr("Frei verschiebbar")
        case .top: return tr("Fest oben")
        case .bottom: return tr("Fest unten")
        case .left: return tr("Fest links")
        case .right: return tr("Fest rechts")
        case .mergedTop: return tr("Eine Leiste oben")
        case .mergedBottom: return tr("Eine Leiste unten")
        }
    }

    var isMerged: Bool { self == .mergedTop || self == .mergedBottom }
    /// A long bar along one edge (merged or not).
    var isEdge: Bool { self != .floating }
    var isVertical: Bool { self == .left || self == .right }
    /// At the top edge (the bars at the top then sit below it).
    var atTop: Bool { self == .top || self == .mergedTop }
    var atBottom: Bool { self == .bottom || self == .mergedBottom }
}

/// The room the bars take: thicknesses, the merged bar's rows, and the insets the sheet gets so that no bar lies over
/// it for good.
enum ReaderBarGeometry {
    /// A tool button is 44 points square; a bar along an edge has 4 points above and below (or on either side).
    static let tool: Double = 44
    static let edgeThickness: Double = 52
    static let verticalThickness: Double = 56
    /// One row of the merged bar, and the space between two.
    static let row: Double = 48
    static let rowPadding: Double = 4
    /// A button of the top bar.
    static let action: Double = 40
    /// The pens and their settings in one line: six tools, a divider, six colours and three widths (ToolBar.swift).
    static let pensWidth: Double = 6 * 44 + 17 + 6 * 29 + 9 + 3 * 27
    /// The least the back button and the tabs take in the merged bar.
    static let navigationMinimum: Double = 40 + 110
    static let spacing: Double = 8
    static let sidePadding: Double = 6

    struct Insets: Equatable {
        var top: Double = 0, leading: Double = 0, bottom: Double = 0, trailing: Double = 0
    }

    /// How the merged bar is laid out at `width`: one row (navigation, pens, buttons) or two (navigation and buttons,
    /// then the pens), and which buttons it shows. `pens`: the pen bar is switched on. `extra`: room taken besides
    /// (the timer ring while it runs).
    struct MergedPlan: Equatable {
        var rows: Int
        var buttons: ReaderBarOverflow.Result
        var height: Double { Double(rows) * row + rowPadding }
    }

    static func merged(width: Double, bar: [ReaderAction], primary: ReaderAction?, pens: Bool, extra: Double = 0) -> MergedPlan {
        let width = width.isFinite ? max(width, 0) : 0
        let buttons = Double(bar.count) * action
        let pensPart = pens ? pensWidth + spacing : 0
        let oneRow = 2 * sidePadding + navigationMinimum + spacing + pensPart + extra + buttons
        if !pens || oneRow <= width {
            let available = width - 2 * sidePadding - navigationMinimum - spacing - pensPart - extra
            return MergedPlan(rows: 1, buttons: ReaderBarOverflow.fit(bar, primary: primary, available: available, width: action))
        }
        let available = width - 2 * sidePadding - navigationMinimum - spacing - extra
        return MergedPlan(rows: 2, buttons: ReaderBarOverflow.fit(bar, primary: primary, available: available, width: action))
    }

    /// What the sheet leaves free: the bar's thickness on its edge. Floating, or a pen bar along an edge that is
    /// switched off: nothing (the floating bars lie over the page as always). The merged bar is there with the pens off too.
    static func insets(_ placement: PenBarPlacement, pens: Bool, mergedHeight: Double) -> Insets {
        switch placement {
        case .floating: return Insets()
        case .top: return pens ? Insets(top: edgeThickness) : Insets()
        case .bottom: return pens ? Insets(bottom: edgeThickness) : Insets()
        case .left: return pens ? Insets(leading: verticalThickness) : Insets()
        case .right: return pens ? Insets(trailing: verticalThickness) : Insets()
        case .mergedTop: return Insets(top: mergedHeight)
        case .mergedBottom: return Insets(bottom: mergedHeight)
        }
    }

    /// The room the top bars have beside the back button and the tabs (the classic bars): the screen's width less the
    /// margins, the least the tabs need, and the timer ring.
    static func classicRoom(width: Double, margin: Double, extra: Double) -> Double {
        width - 2 * margin - spacing - 40 - extra
    }
}

// MARK: - The ways to the AI

/// Which of the two ways to Claude the app offers: through the API (a key of one's own) and by copy and paste with an
/// ordinary chat. Hiding one only takes it off the screen; nothing stored is lost (UserDefaults "aiRoutes",
/// configuration `settings.ai_routes`). Decided here for every place that offers them.
enum AIRoutes: String, CaseIterable {
    case both, api, chat

    static let key = "aiRoutes"

    static func stored(_ value: Any?) -> AIRoutes {
        (value as? String).flatMap(AIRoutes.init(rawValue:)) ?? .both
    }

    /// The setting as it is now.
    static var current: AIRoutes { stored(UserDefaults.standard.object(forKey: key)) }

    var title: String {
        switch self {
        case .both: return tr("Beide")
        case .api: return tr("Nur Claude-API")
        case .chat: return tr("Nur Copy-and-paste")
        }
    }

    var offersAPI: Bool { self != .chat }
    var offersChat: Bool { self != .api }
    /// Only one way: a button that would ask which one does it at once.
    var single: Bool { self != .both }

    /// The way a button that offers both takes when only one is left; nil while both are (it asks, or shows both).
    var only: Route? {
        switch self {
        case .both: return nil
        case .api: return .api
        case .chat: return .chat
        }
    }

    enum Route: Equatable { case api, chat }
}

// MARK: - Long-press menus of the bar's buttons

/// Which buttons of the reader's bar have a small menu when held (ReaderScreen `barMenu`): more of what the button
/// does, from functions the app has anyway. A tap does what it always did. None where a tap is all there is to it
/// (undo, sync, scanning …) or where the button opens a menu already (Claude's review, the timer, "Mehr").
enum ReaderBarMenus {
    static let actions: Set<ReaderAction> = [
        .stickers, .stickerEdit, .pages, .outline, .export, .viewMode, .blankPage, .templatePage, .repeatTemplate,
        .ruler, .screenshot, .placePicture,
    ]

    static func has(_ action: ReaderAction) -> Bool { actions.contains(action) }

    /// How many recently used stickers the stickers button's menu offers.
    static let recentStickers = 5

    /// The recently used stickers ("pack/file", newest first) to offer: those that `exists` says are there, at most
    /// `recentStickers`, each as pack and file name.
    static func recent(_ list: [String], exists: (String, String) -> Bool) -> [(pack: String, name: String)] {
        var found: [(pack: String, name: String)] = []
        for key in list {
            let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty, exists(parts[0], parts[1]) else { continue }
            found.append((parts[0], parts[1]))
            if found.count == recentStickers { break }
        }
        return found
    }

    /// A sticker's name as shown: its file name without the extension.
    static func stickerTitle(_ file: String) -> String {
        let base = (file as NSString).deletingPathExtension
        return base.isEmpty ? file : base
    }

    /// The default sizes offered for stickers (shares of the sheet's area, ReaderStickerGeometry.sizeKey), with names.
    static var stickerSizes: [(share: Double, title: String)] { [
        (0.015, tr("Klein")), (0.03, tr("Normal")), (0.06, tr("Groß")), (0.12, tr("Sehr groß")),
    ] }
}

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//  The reader's bars as data (ReaderBarLogic.swift): the arrangement of "Leisten anpassen" and its rules, what slides
//  into "Mehr" without room, the merged bar's rows, the room the bars take from the sheet, the pixel eraser's size
//  (ToolBarState.swift), and the two ways to the AI. Each phase a function of its own, called from main.swift.

// MARK: The bars
@MainActor
func phaseReaderBar() async throws {
    typealias A = ReaderBarArrangement
    let standard = A.standard

    // The standard is the reader as it always looked, and already in order.
    check(standard.bar == [.more, .undo, .redo, .review, .sync, .screenshot] && standard.primary == .screenshot,
          "standard: menu, undo, redo, Claude, sync, screenshot as the main button")
    check(standard.more.prefix(8) == [.splitSpace, .blankPage, .templatePage, .repeatTemplate, .breakPage, .stickers, .stickerEdit, .pages]
          && standard.more.last == .customize && Set(standard.hidden) == [.ruler, .settings]
          && standard.more.contains(.outline) && standard.more.contains(.export),
          "standard: the menu's entries as before, \"Leisten anpassen\" at its end, the new ones hidden")
    check(standard.normalized() == standard, "the standard is normalized")
    let all = Set(standard.bar + standard.more + standard.hidden)
    check(all.count == standard.bar.count + standard.more.count + standard.hidden.count
          && all == Set(ReaderAction.allCases.filter(\.arranged)), "standard: every action but the back button exactly once")

    // Stored and read back; anything else reads as the standard.
    var custom = standard.moving(.sync, to: .hidden).moving(.ruler, to: .bar, at: 1)
    check(A.load(custom.data) == custom, "an arrangement comes back as it was stored")
    check(A.load(nil) == standard && A.load(Data()) == standard && A.load(Data("kaputt".utf8)) == standard
          && A.load(Data("[1,2]".utf8)) == standard && A.load(Data(#"{"bar":"x","more":[],"hidden":[]}"#.utf8)) == standard
          && A.load(Data(#"{"bar":[],"more":[]}"#.utf8)) == standard, "broken data: the standard")

    // Unknown names go, missing actions land in "Mehr", duplicates and the back button go, "Mehr" stays in the bar.
    let odd = A.load(Data(#"{"v":3,"bar":["undo","laser","undo","close","sync"],"more":["more","redo"],"hidden":["customize","screenshot"],"primary":"laser"}"#.utf8))
    check(odd.bar == [.undo, .sync, .more], "unknown and doubled names and the back button leave the bar; \"Mehr\" joins it at its end")
    check(odd.hidden == [.screenshot] && odd.more.first == .redo && odd.more.contains(.customize),
          "\"Leisten anpassen\" cannot be hidden: it goes to the menu")
    check(Set(odd.bar + odd.more + odd.hidden) == Set(ReaderAction.allCases.filter(\.arranged))
          && odd.more.suffix(4).contains(.settings) && odd.more.contains(.placePicture), "actions the stored list lacks (new ones) go to the end of the menu")
    check(odd.primary == nil, "an unknown main button: none")
    check(A.from(object: ["bar": ["undo"], "more": [], "hidden": [], "primary": "undo"])?.primary == .undo
          && A.from(object: ["bar": ["undo"], "more": ["sync"], "hidden": [], "primary": "sync"])?.primary == nil
          && A.from(object: ["bar": ["more"], "more": [], "hidden": [], "primary": "more"])?.primary == nil,
          "the main button is one of the bar, and not \"Mehr\"")

    // Moving: what may not go somewhere stays.
    check(standard.moving(.more, to: .hidden) == standard && standard.moving(.more, to: .more) == standard
          && standard.moving(.customize, to: .hidden) == standard && standard.moving(.close, to: .bar) == standard,
          "\"Mehr\" and \"Leisten anpassen\" are not hidden, \"Mehr\" not put into itself, the back button not arranged")
    let moved = standard.moving(.screenshot, to: .more, at: 0)
    check(moved.more.first == .screenshot && !moved.bar.contains(.screenshot) && moved.primary == nil,
          "the main button moved into the menu: no main button any more")
    let pages = standard.moving(.pages, to: .bar, at: 99)
    check(pages.bar.last == .pages && !pages.more.contains(.pages), "an index past the end: at the end")
    custom = standard.moving(.ruler, to: .bar, at: 2)
    check(custom.bar == [.more, .undo, .ruler, .redo, .review, .sync, .screenshot] && !custom.hidden.contains(.ruler),
          "a hidden action into the bar at its place")

    // "Hauptknopf: …": the new one takes the old one's place, the old one goes to the front of the menu.
    let review = standard.withPrimary(.review)
    check(review.bar == [.more, .undo, .redo, .sync, .review] && review.more.first == .screenshot && review.primary == .review,
          "another main button: in the screenshot's place, the screenshot first in the menu")
    let ruler = standard.withPrimary(.ruler)
    check(ruler.bar.last == .ruler && !ruler.hidden.contains(.ruler) && ruler.more.first == .screenshot && ruler.primary == .ruler,
          "a hidden action as the main button comes into the bar")
    check(standard.withPrimary(nil).bar == standard.bar && standard.withPrimary(nil).primary == nil, "no main button: the old one stays, plain")
    check(standard.withPrimary(.more) == standard && standard.withPrimary(.customize) == standard
          && standard.withPrimary(.screenshot) == standard, "\"Mehr\", \"Leisten anpassen\" and the same one again change nothing")
    let none = standard.withPrimary(nil).withPrimary(.pages)
    check(none.bar.last == .pages && none.bar.contains(.screenshot) && none.primary == .pages,
          "without a main button the new one goes to the bar's end")

    // The list "Leisten anpassen" edits: headers and actions; a dragged action belongs to the header above it.
    check(A.from(rows: standard.rows, primary: .screenshot) == standard, "the list as shown gives the arrangement back")
    var rows = standard.rows
    let sync = rows.firstIndex(of: .action(.sync))!
    rows.remove(at: sync)
    rows.append(.action(.sync))
    check(A.from(rows: rows, primary: .screenshot).hidden.last == .sync, "dragged below \"Ausgeblendet\": hidden")
    rows = standard.rows
    rows.removeAll { $0 == .action(.pages) }
    rows.insert(.action(.pages), at: 0)
    check(A.from(rows: rows, primary: .screenshot).bar.first == .pages, "dragged above all headers: into the bar")
    rows = standard.rows
    rows.removeAll { $0 == .action(.more) }
    rows.append(.action(.more))
    check(A.from(rows: rows, primary: .screenshot).bar.contains(.more), "\"Mehr\" dragged into the hidden ones comes back to the bar")
    rows = [.header(.hidden), .action(.undo), .header(.bar), .action(.redo), .header(.more), .action(.sync)]
    let shuffled = A.from(rows: rows, primary: nil)
    check(shuffled.hidden == [.undo] && shuffled.bar.first == .redo && shuffled.more.first == .sync, "headers in another order")
    check(standard.rows.count == ReaderAction.allCases.count - 1 + 3 && Set(standard.rows.map(\.id)).count == standard.rows.count,
          "one line per action and header, each with an id of its own")

    // No room: "Mehr" always, the main button as long as one more fits, then from the front; the rest in order.
    typealias O = ReaderBarOverflow
    check(O.fit(standard.bar, primary: .screenshot, available: 240, width: 40) == O.Result(shown: standard.bar, overflow: []),
          "room for all: all")
    check(O.fit(standard.bar, primary: .screenshot, available: 160, width: 40)
          == O.Result(shown: [.more, .undo, .redo, .screenshot], overflow: [.review, .sync]), "room for four: Mehr, the main button, the first two")
    check(O.fit(standard.bar, primary: .screenshot, available: 80, width: 40) == O.Result(shown: [.more, .screenshot], overflow: [.undo, .redo, .review, .sync]),
          "room for less than two: Mehr and the main button")
    check(O.fit(standard.bar, primary: .screenshot, available: 10, width: 40).shown == [.more]
          && O.fit(standard.bar, primary: nil, available: -50, width: 40).shown == [.more], "no room at all: Mehr alone")
    check(O.fit(standard.bar, primary: nil, available: .nan, width: 40).shown == standard.bar
          && O.fit(standard.bar, primary: nil, available: 0, width: 0).shown == standard.bar, "nothing known: all")

    // The merged bar: one row where everything fits, else the pens below; buttons without room into "Mehr".
    typealias G = ReaderBarGeometry
    check(G.pensWidth == 545, "the pens in a line: six tools, the divider, the 264 points of settings")
    let wide = G.merged(width: 1180, bar: standard.bar, primary: .screenshot, pens: true)
    check(wide.rows == 1 && wide.buttons.overflow.isEmpty && wide.height == 52, "11-inch landscape: one row with everything")
    let portrait = G.merged(width: 820, bar: standard.bar, primary: .screenshot, pens: true)
    check(portrait.rows == 2 && portrait.buttons.overflow.isEmpty && portrait.height == 100, "portrait: two rows, all buttons")
    let narrow = G.merged(width: 320, bar: standard.bar, primary: .screenshot, pens: true, extra: 48)
    check(narrow.rows == 2 && narrow.buttons.shown == [.more, .screenshot] && narrow.buttons.overflow == [.undo, .redo, .review, .sync],
          "Slide Over with a timer: two rows, Mehr and the main button")
    check(G.merged(width: 820, bar: standard.bar, primary: .screenshot, pens: false).rows == 1, "without pens: one row")
    check(G.merged(width: .infinity, bar: standard.bar, primary: nil, pens: true).buttons.shown == [.more]
          || G.merged(width: .infinity, bar: standard.bar, primary: nil, pens: true).rows == 2, "a width that is no number does not crash")
    check(G.merged(width: 0, bar: standard.bar, primary: .screenshot, pens: true).buttons.shown == [.more], "width 0: Mehr alone")

    // The room the sheet leaves: none while floating (as always), the bar's thickness on its edge.
    typealias I = ReaderBarGeometry.Insets
    check(G.insets(.floating, pens: true, mergedHeight: 52) == I(), "floating: the sheet as always")
    check(G.insets(.top, pens: true, mergedHeight: 0) == I(top: 52) && G.insets(.bottom, pens: true, mergedHeight: 0) == I(bottom: 52)
          && G.insets(.left, pens: true, mergedHeight: 0) == I(leading: 56) && G.insets(.right, pens: true, mergedHeight: 0) == I(trailing: 56),
          "a bar along an edge: its thickness there")
    check(G.insets(.top, pens: false, mergedHeight: 0) == I() && G.insets(.left, pens: false, mergedHeight: 0) == I(),
          "the pen bar switched off: no room taken")
    check(G.insets(.mergedTop, pens: false, mergedHeight: 52) == I(top: 52) && G.insets(.mergedBottom, pens: true, mergedHeight: 100) == I(bottom: 100),
          "the merged bar takes its height, with the pens off too")
    check(G.classicRoom(width: 820, margin: 8, extra: 0) >= Double(standard.bar.count) * G.action
          && G.classicRoom(width: 1366, margin: 8, extra: 48) >= Double(standard.bar.count) * G.action,
          "the usual bars have room for all their buttons on every iPad in full screen")

    typealias P = PenBarPlacement
    check(P.stored(nil) == .floating && P.stored("seitlich") == .floating && P.stored(3) == .floating
          && P.stored("merged-top") == .mergedTop && P.stored("left") == .left, "the placement as stored; anything else floats")
    check(P.mergedTop.isMerged && P.mergedBottom.isEdge && !P.floating.isEdge && P.left.isVertical && !P.top.isVertical
          && P.top.atTop && P.mergedBottom.atBottom, "what each placement is")

    // In the configuration file: written and read back, an older file leaves this iPad's, garbage reads as none.
    var values = ConfigValues()
    values.penBarPlacement = .mergedBottom
    values.aiRoutes = .chat
    values.readerBar = review
    let raw = ConfigLogic.compose(raw: [:], values: values, updatedAt: Date(), appVersion: "test")
    let settings = raw["settings"] as? [String: Any] ?? [:]
    check(settings["pen_bar_placement"] as? String == "merged-bottom" && settings["ai_routes"] as? String == "chat"
          && (settings["reader_bar"] as? [String: Any])?["primary"] as? String == "review", "written into settings")
    let back = ConfigLogic.values(from: raw)
    check(back.penBarPlacement == .mergedBottom && back.aiRoutes == .chat && back.readerBar == review, "read back as written")
    let empty = ConfigLogic.values(from: ["settings": [String: Any]()])
    check(empty.penBarPlacement == .floating && empty.aiRoutes == .both && empty.readerBar == nil, "a file without them: the defaults")
    let broken = ConfigLogic.values(from: ["settings": ["pen_bar_placement": "diagonal", "ai_routes": 1, "reader_bar": "kaputt"] as [String: Any]])
    check(broken.penBarPlacement == .floating && broken.aiRoutes == .both && broken.readerBar == nil, "values of the wrong kind: the defaults")
    var older = raw
    var olderSettings = settings
    for key in ["pen_bar_placement", "ai_routes", "reader_bar"] { olderSettings[key] = nil }
    older["settings"] = olderSettings
    let kept = ConfigLogic.values(from: older, over: values)
    check(kept.penBarPlacement == .mergedBottom && kept.aiRoutes == .chat && kept.readerBar == review,
          "a file of an older version leaves this iPad's settings as they are")
    check(ConfigLogic.baseline(older) == ConfigLogic.baseline(ConfigLogic.compose(raw: older, values: ConfigLogic.values(from: older),
                                                                                   updatedAt: Date(), appVersion: "")),
          "the new keys with their defaults are no change of their own")

    // The long-press menus of the bar's buttons.
    typealias M = ReaderBarMenus
    check(M.has(.stickers) && M.has(.pages) && M.has(.export) && M.has(.viewMode) && M.has(.templatePage) && M.has(.ruler),
          "stickers, pages, export, the view, new pages and the ruler have a menu")
    check(!M.has(.scanPages) && !M.has(.photoPages) && !M.has(.undo) && !M.has(.review) && !M.has(.timer) && !M.has(.more)
          && !M.has(.close), "none for scanning, undo, and buttons that open a menu already")
    let recent = M.recent(["a/1.png", "kaputt", "b/2.png", "a/gone.png", "/x.png", "c/3.png", "d/4.png", "e/5.png", "f/6.png"]) { _, name in
        name != "gone.png"
    }
    check(recent.map { $0.pack + "/" + $0.name } == ["a/1.png", "b/2.png", "c/3.png", "d/4.png", "e/5.png"],
          "recent stickers: those that are there, newest first, at most five")
    check(M.stickerTitle("Katze.png") == "Katze" && M.stickerTitle("ohne") == "ohne" && M.stickerTitle("a/b.c.gif") == "a/b.c",
          "a sticker's name without its extension")
    check(M.stickerSizes.allSatisfy { ReaderStickerGeometry.shareRange.contains($0.share) }
          && M.stickerSizes.contains { $0.share == ReaderStickerGeometry.defaultShare }, "the sizes offered lie in the range, the usual one among them")

    // The pixel eraser's size.
    typealias E = EraserWidthLogic
    check(E.range(nil) == 2...100 && E.range(1...200) == 2...100 && E.range(5...50) == 5...50,
          "the sizes offered: what PencilKit allows, within 2 to 100 points")
    check(E.range(0...1) == 2...100 && E.range(0...0) == 2...100 && E.range(1...5) == 2...100,
          "a range too narrow to choose from (as PencilKit reports for the pixel eraser on some systems): 2 to 100")
    // The reader hands back what the bar gave it, or another number PencilKit makes of it: the size set stays.
    check(E.adopted(1, current: 40, fromSystemBar: false, in: 2...100) == 40
          && E.adopted(0, current: 40, fromSystemBar: true, in: 2...100) == 40
          && E.adopted(2, current: 40, fromSystemBar: false, in: 2...100) == 40
          && E.adopted(.nan, current: 40, fromSystemBar: true, in: 2...100) == 40
          && E.adopted(nil, current: 40, fromSystemBar: true, in: 2...100) == 40
          && E.adopted(40.02, current: 40, fromSystemBar: true, in: 2...100) == 40, "an echo or nonsense keeps the size set")
    check(E.adopted(60, current: 40, fromSystemBar: true, in: 2...100) == 60 && E.adopted(25, current: 40, fromSystemBar: true, in: 2...100) == nil
          && E.adopted(2, current: nil, fromSystemBar: true, in: 2...100) == 2, "a size chosen in the system's bar is taken")
    check(E.resolved(nil, in: 2...100) == 25 && E.resolved(.nan, in: 2...100) == 25 && E.resolved(500, in: 2...100) == 100
          && E.resolved(40, in: 2...100) == 40 && E.resolved(nil, in: 30...60) == 30, "the size drawn: 25 unless set, inside the range")
    check(E.stored(25.02, in: 2...100) == nil && E.stored(40.04, in: 2...100) == 40 && E.stored(.nan, in: 2...100) == nil
          && E.stored(300, in: 2...100) == 100, "stored: nil for the usual size, to a tenth otherwise")
    check(E.dotDiameter(for: 2, in: 2...100) == 6 && E.dotDiameter(for: 100, in: 2...100) == 22
          && E.dotDiameter(for: 25, in: 2...100) > 6 && E.dotDiameter(for: 25, in: 2...100) < 22, "the circle in the bar: 6 to 22 points")
    let old = try JSONDecoder().decode(ToolBarState.self, from: Data(#"{"kind":"eraser","pixelEraser":true,"inks":{}}"#.utf8))
    check(old.eraserWidth == nil && old.pixelEraser, "a state from before the size: the usual one")
    var sized = ToolBarState()
    sized.eraserWidth = 40
    let encoded = try JSONEncoder().encode(sized)
    check(try JSONDecoder().decode(ToolBarState.self, from: encoded).eraserWidth == 40, "the size comes back")
    check(!(String(data: try JSONEncoder().encode(ToolBarState()), encoding: .utf8) ?? "").contains("eraserWidth"),
          "the usual size is not written")
}

// MARK: The ways to the AI
@MainActor
func phaseAIRoutes() async throws {
    typealias R = AIRoutes
    check(R.stored(nil) == .both && R.stored("api") == .api && R.stored("chat") == .chat && R.stored("beides") == .both
          && R.stored(1) == .both, "as stored; anything else: both")
    check(R.both.offersAPI && R.both.offersChat && !R.both.single && R.both.only == nil, "both: both offered, a choice")
    check(R.api.offersAPI && !R.api.offersChat && R.api.single && R.api.only == .api, "only the API")
    check(!R.chat.offersAPI && R.chat.offersChat && R.chat.single && R.chat.only == .chat, "only copy and paste")
    let defaults = UserDefaults.standard
    defaults.removeObject(forKey: R.key)
    check(R.current == .both, "nothing set: both")
    defaults.set("chat", forKey: R.key)
    check(R.current == .chat, "the setting as it is now")
    defaults.set("anders", forKey: R.key)
    check(R.current == .both, "an unknown value: both")
    defaults.removeObject(forKey: R.key)
}

//
//  Reader.swift
//  PenPDF
//
//  The PDF reader with Apple Pencil ink: the SwiftUI entry point (`ReaderView`), the handle the SwiftUI
//  side keeps (`ReaderController`) and the view controller behind them.
//
//  Architecture: ONE PKCanvasView for the whole document, used the way PencilKit intends — it is the
//  scroll view (vertical scrolling, pinch zoom from the setting "Weitestes Herauszoomen" — at least 0.5× — to 6× of
//  fit width; ReaderNavigation.swift), so PencilKit renders
//  the ink sharply at every zoom level and separates Pencil drawing from finger scrolling itself (a hand that
//  rests on or brushes the page while writing is kept from scrolling: ReaderPalm.swift). The
//  sheets are drawn in a sibling view behind the transparent canvas (ReaderUnderlayView), moved and
//  scaled in step with the canvas's zoom and offset; each visible sheet is a CATiledLayer that renders
//  the PDF as vectors at the resolution the zoom needs. Layout, ink and storage conventions: see
//  ReaderModel.swift.
//

import PDFKit
import PencilKit
import SwiftUI
import UIKit

// MARK: - Public API

/// One sheet as the reader shows it; a part of a split sheet is a sheet of its own.
struct ReaderSheetInfo: Identifiable, Equatable {
    let id: String
    let index: Int
    /// A blank sheet (also a part of a split blank sheet); can be deleted. A part of a PDF page is not
    /// blank, even if it holds only inserted room.
    let isBlank: Bool
    /// width / height
    let aspect: CGFloat
    let pdfPageIndex: Int?
    /// Parts of a divided sheet share this; parts standing next to each other move together (ReaderReorder.swift).
    var group: String? = nil
    /// A blank sheet's template, by name.
    var template: String? = nil
}

/// Handle the SwiftUI side keeps (as @StateObject) to talk to the reader.
@MainActor
final class ReaderController: ObservableObject {
    /// 0-based index of the sheet at the viewport centre.
    @Published private(set) var currentPage: Int = 0
    /// Number of sheets.
    @Published private(set) var pageCount: Int = 0
    @Published private(set) var sheets: [ReaderSheetInfo] = []
    @Published private(set) var canUndo: Bool = false
    @Published private(set) var canRedo: Bool = false

    /// false (default): only Pencil draws, fingers scroll/zoom. true: one finger draws too, two scroll.
    @Published var fingerDraws: Bool = false {
        didSet { if fingerDraws != oldValue { engine?.setFingerDraws(fingerDraws) } }
    }

    /// How far a bar floating over the sheet reaches in from the top and the bottom of the reader (the merged bar,
    /// ReaderScreen): the first and the last sheet can be scrolled clear of it. Zero: none.
    var chromeInsets: UIEdgeInsets = .zero {
        didSet { if chromeInsets != oldValue { engine?.chromeInsetsChanged() } }
    }

    /// The reader is shown light (SwiftUI's appearance where the reader stands; nil: the view controller's own trait).
    /// Known before the reader's view exists, so its very first frame has the right ground: a view controller not yet
    /// in a window may still carry another appearance, which drew the glow black for a moment on a change of tab.
    var appearanceLight: Bool? {
        didSet { if appearanceLight != oldValue { engine?.appearanceChanged() } }
    }

    /// Whether the system tool picker is shown (default true).
    @Published var toolPickerVisible: Bool = true {
        didSet { if toolPickerVisible != oldValue { engine?.setToolPickerVisible(toolPickerVisible) } }
    }

    /// While on, touches (finger or Pencil) cut sheets open instead of drawing; switches itself off
    /// after a cut or resize has been applied. Excludes `breakMode`.
    @Published var splitMode: Bool = false {
        didSet {
            guard splitMode != oldValue else { return }
            if splitMode, breakMode { breakMode = false }
            if splitMode, stickerEditing { stickerEditing = false }
            engine?.setSplitMode(splitMode)
        }
    }

    /// "Seite trennen": while on, a tap (finger or Pencil) on a sheet divides it at that height into two
    /// sheets, which then stand one below the other with the usual gap; holding and dragging shows the
    /// line first, lifting divides. Each part keeps its ink and corrections (a stroke across the line goes
    /// with the part that holds its middle); neither part gets lower than about 1 cm of an A4 page. Then
    /// the mode switches itself off. Undoable ("Seite trennen"), saved at once. Excludes `splitMode`.
    /// Two parts of one sheet that stand next to each other are joined again by the button in the gap
    /// between them — a tap with a finger or the Pencil, no mode needed (undoable, "Seiten zusammenfügen").
    /// In the export every part becomes a page of its own.
    @Published var breakMode: Bool = false {
        didSet {
            guard breakMode != oldValue else { return }
            if breakMode, splitMode { splitMode = false }
            if breakMode, stickerEditing { stickerEditing = false }
            engine?.setDivideMode(breakMode)
        }
    }

    /// "Sticker bearbeiten": every sticker is outlined, a tap (finger or Pencil) on one selects it, its frame moves it,
    /// the corner resizes it; the Pencil does not write on a sticker meanwhile, fingers still scroll and zoom. Ends with
    /// "Fertig" or when the document goes. Excludes `splitMode` and `breakMode`.
    @Published var stickerEditing: Bool = false {
        didSet {
            guard stickerEditing != oldValue else { return }
            if stickerEditing { splitMode = false; breakMode = false }
            engine?.setStickerEditing(stickerEditing)
        }
    }

    /// Claude's corrections are shown (reader, screenshot, PDF export). Stored with the document.
    @Published var reviewVisible: Bool = false {
        didSet { if reviewVisible != oldValue { engine?.setReviewVisible(reviewVisible) } }
    }

    /// The document has correction marks.
    @Published private(set) var hasReviewMarks: Bool = false

    /// The zoom relative to fit width: 1 = the sheet fills the width (how a document opens), up to 6; the smallest
    /// is 0.5 or less ("Weitestes Herauszoomen", ReaderNavigation.swift).
    /// Device independent. Published when a zoom gesture ends and after the document was positioned —
    /// not on every frame.
    @Published private(set) var zoom: Double = 1

    /// The pen bar's selected tool as JSON (format: ReaderTools.swift): kind, ink type, colour, width;
    /// eraser type and width; lasso. Without the ruler. Nil until a reader was shown or a state applied.
    var toolState: Data? { engine?.toolState ?? lastToolState }

    /// Selects the tool described by `data` (as `toolState` gives it) in the pen bar and on the page;
    /// invalid data is ignored. Before the reader exists, it is kept and applied when it appears.
    func applyToolState(_ data: Data) {
        guard ReaderToolState(data: data)?.tool != nil else { return }
        if let engine {
            engine.applyToolState(data)
        } else {
            pendingToolState = data
        }
    }

    /// Called (with `toolState`) when the user changes the tool — in the system pen bar, or by a double tap
    /// or squeeze of the Pencil while that bar is hidden — not for `applyToolState`. Debounced for the bar.
    var onToolChange: ((Data) -> Void)?

    /// Called with 2 or 3 after a double tap with exactly that many fingers (not the Pencil) anywhere on the
    /// reader, the black margin included. Not in the split and break ("Seite trennen") modes. A three-finger
    /// double tap is never also reported as a two-finger one. The system's own three-finger editing gestures
    /// (undo/redo, copy HUD) are off in the reader.
    var onMultiFingerDoubleTap: ((_ fingers: Int) -> Void)?

    /// "Ansicht: Buch" (ReaderBook.swift): one sheet at a time, fitted into the screen, turned like the pages of a book
    /// with a finger (swiped, or tapped at the screen's edge); false (default): the sheets scroll one below the other.
    /// Writing and everything else stay as in the scroll view. Suspended while the correction mode is open (which
    /// moves through the document itself), and back when it closes.
    @Published var bookMode: Bool = false {
        didSet { if bookMode != oldValue { engine?.setBookMode(bookMode) } }
    }

    /// PencilKit's ruler on the page; settable, also while the system pen bar is hidden. Follows changes
    /// made in the system bar. Off in the split and break modes (setting it there has no effect) and when
    /// a document opens.
    @Published var rulerActive: Bool = false {
        didSet { if rulerActive != oldValue { engine?.setRulerActive(rulerActive) } }
    }

    // Tools for an own pen bar (formats: ReaderTools.swift).

    /// The widths PencilKit allows (points) and its usual width, for an ink ("pen", "marker", "pencil",
    /// "monoline", "fountainPen", "watercolor", "crayon") or an eraser ("vector", "bitmap",
    /// "fixedWidthBitmap"). Nil for anything else.
    static func toolWidths(for kind: String) -> (range: ClosedRange<Double>, standard: Double)? {
        ReaderToolState.widths(for: kind)
    }

    /// Three widths (thin, normal, thick) inside the allowed range of an ink or eraser.
    static func toolWidthSteps(for kind: String) -> [Double]? {
        ReaderToolState.widthSteps(for: kind)
    }

    /// A tool state for `applyToolState`: ink of a colour (sRGB 0…1 as on a light page) and width (nil: usual).
    static func inkToolState(_ ink: String, red: Double, green: Double, blue: Double, alpha: Double = 1,
                             width: Double? = nil) -> Data? {
        ReaderToolState.ink(ink, red: red, green: green, blue: blue, alpha: alpha, width: width)
    }

    /// A tool state for an eraser: "vector" (whole strokes), "bitmap" or "fixedWidthBitmap" (parts of strokes).
    static func eraserToolState(_ kind: String = "vector", width: Double? = nil) -> Data? {
        ReaderToolState.eraser(kind, width: width)
    }

    static var lassoToolState: Data? { ReaderToolState.lasso }

    /// Ink, layout or review marks changed and were persisted (or handed to the writer). Called at once
    /// for the first change, then at most every 2 s while changes go on, and on `flush()` for whatever is
    /// still pending — so continuous writing does not touch the library on every save.
    var onChange: (() -> Void)?

    fileprivate weak var engine: ReaderViewController?
    fileprivate var pendingPage: Int?
    fileprivate var pendingToolState: Data?
    fileprivate var lastToolState: Data?

    init() {}

    func undo() { engine?.undo() }

    func redo() { engine?.redo() }

    func goToPage(_ index: Int) {
        if let engine {
            engine.goToPage(index)
        } else {
            pendingPage = index
        }
    }

    /// Inserts a blank sheet after `index` (nil = after the current sheet, -1 = before the first one)
    /// and scrolls to it. Undoable.
    func addBlankPage(after index: Int?) { engine?.addBlankPage(after: index) }

    /// Inserts a sheet from a template after `index` (as `addBlankPage`): the template's format, or with `matchFormat`
    /// the format of the sheet before it, in the template's paper colour. Undoable, saved at once.
    func addTemplatePage(after index: Int?, spec: TemplateSpec, matchFormat: Bool) {
        engine?.addTemplatePage(after: index, spec: spec, matchFormat: matchFormat)
    }

    /// Inserts sheets after `index` (nil: the current one), each a blank sheet of `size` with the picture `png`
    /// covering `picture` on it (y down, points), as stickers; one undoable step, saved at once. Scans and photos
    /// (ScanViews.swift). The number of sheets inserted: all of them or none.
    @discardableResult
    func insertPictureSheets(_ sheets: [(png: URL, size: CGSize, picture: CGRect)], after index: Int?) -> Int {
        engine?.insertPictureSheets(sheets, after: index) ?? 0
    }

    /// Deletes a blank sheet with its ink (other sheets cannot be deleted; a part of a PDF page is joined
    /// again instead). Undoable.
    func deleteSheet(at index: Int) { engine?.deleteSheet(at: index) }

    /// Puts the sticker picture at `url` (a PNG) in the middle of the visible part of the current sheet, at the default
    /// size, and selects it. Undoable, saved at once. False if it could not be placed.
    @discardableResult
    func placeSticker(at url: URL) -> Bool {
        engine?.placeSticker(at: url) ?? false
    }

    /// Lays the pictures at `urls` (PNGs: photos and scans, "Auf dieses Blatt") onto the current sheet as stickers to
    /// write over, move and resize: in the middle of its visible part, each fitting into most of it
    /// (ScanGeometry.onSheetRect), the last one selected. One undoable step, saved at once; they sync and export like
    /// every sticker. The number laid: all of them or none.
    @discardableResult
    func placePictures(_ urls: [URL]) -> Int {
        engine?.placePictures(urls) ?? 0
    }

    /// The correction mode's sketches lying on the sheets (CorrectionSketch.key of their stickers), as the layout has
    /// them now — after undo and redo too, and without the ones deleted by other means.
    let placedSketches = CorrectionSketchShelf()

    /// Lays the sketch picture at `url` (a PNG) on the sheet as a sticker linked to the sketch `key`: sized and placed
    /// from what is on screen (CorrectionSketchPlacement) — beside `region` (the spot it explains) inside the clear
    /// part of the correction mode, never under its card — and selected. Never a second one for the same sketch.
    /// Undoable, saved at once. False if it could not be laid.
    func placeSketch(at url: URL, key: String, beside region: String?) -> Bool {
        engine?.placeSketch(at: url, key: key, beside: region) ?? false
    }

    /// Takes the sketch `key` off the sheets again (every sticker laid from it). Undoable, saved at once.
    func removeSketch(_ key: String) { engine?.removeSketch(key) }

    /// The frame of the sheet `id` in document layout coordinates as it is now; nil when it is gone (or nothing is
    /// laid out yet).
    func sheetFrame(id: String) -> CGRect? { engine?.sheetFrame(id: id) }

    /// Moves the sheets `ids` — each with the parts of its divided page standing next to it — to `target`, in their
    /// order (ReaderReorder.swift): ink and corrections go with their sheets. One undo step ("Seiten verschieben"),
    /// saved at once; the sheet shown stays on screen. Nothing happens if nothing would move.
    func moveSheets(_ ids: [String], to target: ReaderReorder.Target) { engine?.moveSheets(ids, to: target) }

    /// A PDF of just the sheets `ids`, in the document's order, with their ink and the corrections if they are
    /// shown (the export's own rendering: text stays text), in a folder of its own in the temporary directory, named
    /// "<documentName> – Seiten 3–5.pdf". The document is not changed. Nil if it cannot be made.
    func exportSheets(_ ids: [String], documentName: String) async -> URL? {
        guard let engine else { return nil }
        return await engine.exportSheets(ids, documentName: documentName)
    }

    /// Writes all unsaved ink and layout changes to disk now (synchronously).
    func flush() { engine?.flush() }

    /// What is visible of the document right now: sheets + ink at screen scale, black where there is no
    /// sheet, without scrubber, tool picker or other controls. Nil if no document is shown.
    func snapshotVisibleArea() -> UIImage? { engine?.snapshotVisibleArea() }

    /// The sheet incl. ink, `width` points wide, for the overview grid (rendered off the main thread).
    func thumbnail(forSheet index: Int, width: CGFloat) async -> UIImage? {
        guard let engine else { return nil }
        return await engine.thumbnail(forSheet: index, width: width)
    }

    /// Pictures for a review: PDF and ink on white (no marks or controls), JPEG, longest edge
    /// at most 2000 px. `.visible`: the visible area as one picture; `.document`: every sheet, cut into
    /// pages of its format like the export. Rendered off the main thread.
    func reviewImages(scope: ReviewScope) async -> [ReviewImage] {
        guard let engine else { return [] }
        return await engine.reviewImages(scope: scope)
    }

    /// Puts Claude's marks on the sheets: they replace the marks in the area the pictures show (marks
    /// elsewhere stay); invalid marks are dropped. Shows the corrections. Undoable, saved at once.
    func applyReview(_ marks: [ReviewMark], to images: [ReviewImage]) { engine?.applyReview(marks, to: images) }

    /// Removes all correction marks. Undoable.
    func clearReviewMarks() { engine?.clearReviewMarks() }

    // Correction mode (CorrectionMode.swift)

    /// The frames of the mode's regions on screen and the stage, kept apart so their per-frame updates do not
    /// re-render the whole reader screen.
    let correctionStage = CorrectionStage()

    /// Picture boxes → sheet places of the current layout, for the pictures `images` (as review marks are placed).
    func correctionLocator(for images: [ReviewImage]) -> CorrectionBuilder.Locate {
        engine?.correctionLocator(for: images) ?? { _ in nil }
    }

    /// Like `applyReview`, also setting the correction mode's regions (`replaceRegions`: instead of all others; else
    /// added; `keep`: of the others only these) in the same undo step. `show` switches the corrections on (only "Nur
    /// Text" does; the mode shows them).
    func applyReview(_ marks: [ReviewMark], to images: [ReviewImage], show: Bool, regions: [CorrectionRegion], replaceRegions: Bool,
                     keep: Set<String>? = nil) {
        engine?.applyReview(marks, to: images, show: show, regions: regions, replaceRegions: replaceRegions, keep: keep)
    }

    /// The correction mode is on screen: blur around the example, the marks hidden. `owner` is the session's token:
    /// only the session that holds the mode open closes it (one leaving late after a new one opened is ignored);
    /// closing also ends the lock.
    func setCorrectionMode(_ open: Bool, owner: String) { engine?.setCorrectionMode(open, owner: owner) }

    /// Locks the reader onto the example (no scrolling, no zooming; size changes and edits re-fit it) and reports the
    /// watched regions' frames to `correctionStage`; nil ends the lock. Animated unless motion is reduced.
    func setCorrectionFocus(_ focus: CorrectionFocus?) { engine?.setCorrectionFocus(focus) }

    /// One picture per region (padded a little), numbered in this order, for a re-check.
    func reviewImages(regions: [String]) async -> [ReviewImage] {
        guard let engine else { return [] }
        return await engine.reviewImages(regions: regions)
    }

    /// The ids of the regions the document has.
    var correctionRegionIDs: Set<String> { engine?.correctionRegionIDs ?? [] }

    /// The regions the pictures show (what earlier rounds found there goes along with a request).
    func correctionRegionIDs(within images: [ReviewImage]) -> Set<String> { engine?.correctionRegionIDs(within: images) ?? [] }

    /// Pictures of these areas (document layout coordinates), as a waiting copied request's pictures again.
    func reviewImages(areas: [CGRect]) async -> [ReviewImage] {
        guard let engine else { return [] }
        return await engine.reviewImages(areas: areas)
    }

    /// The sheet that takes most of the screen and the rows of it that are visible (shares of its
    /// height, 0 = top). Nil if no sheet is visible.
    func visibleSheetRows() -> (index: Int, rows: ClosedRange<Double>)? { engine?.visibleSheetRows() }

    /// The whole sheet `index` (not just what is visible) as a PNG, `longEdge` pixels on its longer side:
    /// page content, all ink (as it is on the page now, saved or not) and the corrections if they are
    /// shown; opaque white, square corners, no controls. Rendered off the main
    /// thread. Nil without a document or for an invalid index.
    func sheetPNG(at index: Int, longEdge: Int) async -> Data? {
        await sheetPNG(at: index, rows: 0...1, longEdge: longEdge)
    }

    /// Like `sheetPNG(at:longEdge:)`, but only the rows `rows` (shares of the sheet's height, 0 = top) in
    /// full width; `longEdge` is the longer side of that part. Repeated calls for the same sheet reuse what
    /// they share (ink, placed corrections). Nil without a document, for an invalid index or empty rows.
    func sheetPNG(at index: Int, rows: ClosedRange<Double>, longEdge: Int) async -> Data? {
        guard let engine else { return nil }
        return await engine.sheetPNG(at: index, rows: rows, longEdge: longEdge)
    }

    /// The rows of sheet `index` that show its handwriting, as shares of the sheet's height (0 = top,
    /// 1 = bottom), for cutting a picture to it: from the task heading printed above the ink (looked for at
    /// most 35 % of the sheet's height above it; the cut starts 10 px above the heading) or else 150 px above
    /// the ink, to 40 px below it — px of the sheet drawn 2000 px on its long edge. The ink is all strokes on
    /// the sheet as they are now (saved or not). Nil if the sheet has no ink.
    func handwritingRows(at index: Int) async -> ClosedRange<Double>? {
        guard let engine else { return nil }
        return await engine.handwritingRows(at: index)
    }

    // MARK: Updates from the reader (this file only)

    fileprivate func attach(_ engine: ReaderViewController) -> Int? {
        self.engine = engine
        defer { pendingPage = nil }
        return pendingPage
    }

    fileprivate func detach(_ engine: ReaderViewController) {
        if self.engine === engine { self.engine = nil }
    }

    fileprivate func publish(currentPage: Int) {
        if self.currentPage != currentPage { self.currentPage = currentPage }
    }

    fileprivate func publish(sheets: [ReaderSheetInfo]) {
        if self.sheets != sheets { self.sheets = sheets }
        if pageCount != sheets.count { pageCount = sheets.count }
    }

    fileprivate func publish(canUndo: Bool, canRedo: Bool) {
        if self.canUndo != canUndo { self.canUndo = canUndo }
        if self.canRedo != canRedo { self.canRedo = canRedo }
    }

    fileprivate func splitModeEnded() {
        if splitMode { splitMode = false }
    }

    fileprivate func breakModeEnded() {
        if breakMode { breakMode = false }
    }

    fileprivate func stickerEditingEnded() {
        if stickerEditing { stickerEditing = false }
    }

    fileprivate func publish(reviewVisible: Bool, hasReviewMarks: Bool) {
        if self.reviewVisible != reviewVisible { self.reviewVisible = reviewVisible }
        if self.hasReviewMarks != hasReviewMarks { self.hasReviewMarks = hasReviewMarks }
    }

    fileprivate func publish(zoom: Double) {
        if self.zoom != zoom { self.zoom = zoom }
    }

    fileprivate func publish(rulerActive: Bool) {
        if self.rulerActive != rulerActive { self.rulerActive = rulerActive }
    }

    fileprivate func toolDidChange(_ data: Data) {
        lastToolState = data
        onToolChange?(data)
    }

    fileprivate func takePendingToolState() -> Data? {
        defer { pendingToolState = nil }
        return pendingToolState
    }
}

struct ReaderView: UIViewControllerRepresentable {
    let pdfURL: URL
    let directory: URL
    let initialPage: Int
    /// Zoom to open with, relative to fit width (see `ReaderController.zoom`), clamped to the zoom range; nil or
    /// invalid: fit width. Applied once, when the document is first positioned.
    let initialZoom: Double?
    /// Tool to select when the reader appears (`ReaderController.toolState` format); nil or invalid:
    /// the pen bar's own remembered state.
    let initialToolState: Data?
    let controller: ReaderController

    init(pdfURL: URL, directory: URL, initialPage: Int, controller: ReaderController,
         initialZoom: Double? = nil, initialToolState: Data? = nil) {
        self.pdfURL = pdfURL
        self.directory = directory
        self.initialPage = initialPage
        self.controller = controller
        self.initialZoom = initialZoom
        self.initialToolState = initialToolState
    }

    func makeUIViewController(context: Context) -> ReaderViewController {
        ReaderViewController(pdfURL: pdfURL, directory: directory, initialPage: initialPage, initialZoom: initialZoom,
                             initialToolState: initialToolState, controller: controller)
    }

    func updateUIViewController(_ viewController: ReaderViewController, context: Context) {
        viewController.update(pdfURL: pdfURL, directory: directory, initialPage: initialPage, controller: controller)
    }

    static func dismantleUIViewController(_ viewController: ReaderViewController, coordinator: ()) {
        viewController.tearDown()
    }
}

// MARK: - View controller

final class ReaderViewController: UIViewController {
    private var pdfURL: URL
    private var directory: URL
    private weak var controller: ReaderController?
    private var targetPage: Int
    /// Applied at the first positioning (relative to fit width), then forgotten.
    private var initialZoom: Double?
    private var initialToolState: Data?
    /// Last zoom given to the controller (relative to fit width).
    private var publishedZoom: Double = 1
    /// Last tool state applied or reported: a report only goes out for something new.
    private var reportedToolState: Data?
    /// The tool in use, the one before it and the last eraser, for the Pencil's double tap / squeeze.
    private var currentTool: ReaderToolState?
    private var previousTool: ReaderToolState?
    private var lastEraser: ReaderToolState?
    /// Double tap and squeeze of the Pencil while the system pen bar is hidden (it handles them itself).
    private let pencilInteraction = UIPencilInteraction()
    /// Double taps with two and with three fingers (onMultiFingerDoubleTap).
    private let twoFingerDoubleTap = UITapGestureRecognizer()
    private let threeFingerDoubleTap = UITapGestureRecognizer()
    /// When the taps began and how many strokes there were then (finger drawing can leave dots).
    private var multiTapStart: (time: TimeInterval, strokeCount: Int)?
    /// Keeps the hand that holds the Pencil from moving the document (ReaderPalm.swift).
    private let palmGuard = ReaderPalmGuard()
    /// The app's own ruler and set square, with a scale (ReaderRuler.swift), in place of PencilKit's.
    private let ruler = ReaderRulerTool()
    /// A stroke held still at its end becomes a clean shape (ReaderInkShapes.swift).
    private let shapeHold = ReaderShapeHold()

    // Document
    private var source: ReaderPDFSource?
    private var storage: ReaderStorage?
    private var layout = ReaderLayout(sheets: [])
    private var geometry = ReaderGeometry(layout: ReaderLayout(sheets: []), pageSize: { _ in ReaderLayoutMetrics.a4 })
    private var pageSizes: [CGSize] = []
    /// The stored ink could not be read; nothing may be changed (it would overwrite the stored data).
    private var isReadOnly = false
    /// Bumped on every ink or layout change (thumbnail cache key).
    private var revision = 0
    private var layoutVersion = 0

    // Views
    private let underlay = ReaderUnderlayView()
    /// The background around the sheets ("Hintergrund"): at the bottom of the underlay, fixed to the screen.
    private let backdrop = ReaderBackdropView()
    private var backgroundSettings = ReaderBackground.Settings.load(from: .standard)
    /// The glow: what the one on screen was made from, when the view last moved, a check already planned, a
    /// render under way.
    private var glowShown: ReaderBackground.Glow.View?
    private var lastViewMotion: TimeInterval = 0
    private var isGlowCheckPlanned = false
    private var isGlowRendering = false
    private let glowQueue = DispatchQueue(label: "PenPDF.ReaderGlow", qos: .utility)
    private let canvas = ReaderCanvasView()
    /// Corrections and the buttons that join parts, above the ink; takes no touches.
    private let overlay = ReaderOverlayView()
    private let splitOverlay = ReaderSplitOverlayView()
    private let scrubber = ReaderScrubberView()
    private var messageLabel: UILabel?
    private let toolPicker = PKToolPicker()
    private var sheetViews: [String: ReaderSheetView] = [:]
    private var sheetViewVersions: [String: Int] = [:]
    private var overlayViews: [String: ReaderSheetOverlayView] = [:]
    private var overlayVersions: [String: OverlayVersion] = [:]

    private struct OverlayVersion: Equatable {
        var layout: Int
        var review: Int
        var labels: Int
        /// The sheet shows the button that joins it with the part above it.
        var mergeButton: Bool
    }

    // Review: Claude's marks, anchored to sheets (see ReaderReview.swift)
    private var reviewMarks: [ReaderReviewMark] = []
    private var reviewVisible = false
    private var reviewVersion = 0
    private let reviewQueue = DispatchQueue(label: "PenPDF.ReaderReview", qos: .userInitiated)
    /// Printed content of sheets with marks, for placing labels: sheet id → the grid and the sheet it was made for.
    private var contentGrids: [String: (kind: ReaderSheetKind, grid: ReaderOccupancyGrid)] = [:]
    private var pendingContentGrids = Set<String>()
    private let labelQueue = DispatchQueue(label: "PenPDF.ReaderLabels", qos: .utility)
    /// Bumped when labels are to be placed again (new ink, printed content now known).
    private var labelVersion = 0

    /// What one undo step restores: the structure, the ink and the marks and regions that move with them.
    private struct DocumentState {
        var layout: ReaderLayout
        var drawing: PKDrawing
        var marks: [ReaderReviewMark]
        var regions: [CorrectionRegion]
    }

    // Correction mode: its regions (anchored like the marks), the lock and its animation
    private var correctionRegions: [CorrectionRegion] = []
    /// Who holds the mode open, the focus and the least zoom of "verbessern" (CorrectionLockState, tested on Linux).
    private var correctionLock = CorrectionLockState()
    private var correctionFocus: CorrectionFocus? { correctionLock.focus }
    private var correctionAnimation: (link: CADisplayLink, start: CFTimeInterval, from: (zoom: CGFloat, center: CGPoint),
                                      to: CorrectionLayout.Lock, stage: CGRect)?
    /// "Jetzt verbessern": pinch and scroll within the example; the fitted lock zoom is the least zoom then.
    private var correctionFreeZoom: CGFloat? { correctionLock.freeZoom }
    /// The blur around the example (or over everything at the end of the mode); above the sheets, below the scrubber.
    private let correctionBlur = CorrectionBlurView()
    /// While the mode is open: the example's paper all around the sheets (over the chosen background), so the blur
    /// pulls in no dark edge and no sheet edge shows.
    private let correctionPaper = UIView()

    // State
    private var fingerDraws: Bool
    private var toolPickerVisible: Bool
    /// "Ansicht: Buch" as the controller asks; shown (`bookActive`) while no correction mode holds the reader.
    private var bookWanted: Bool
    /// The book is shown: sheet `bookSheet` alone (held across, with the other page of its spread beside it), fitted
    /// into the screen (zoom range and insets), the others behind the curtain; pages turn with `bookTurner`
    /// (ReaderBook.swift).
    private var bookActive = false
    /// The sheet that takes the pen (the canvas's), the one the book shows.
    private(set) var bookSheet = 0
    /// Two pages side by side (ReaderBook.showsSpread), as the last showBookSheet found.
    private var bookSpreadShown = false
    private let bookTurner = ReaderBookTurner()
    private let bookCurtain = ReaderBookCurtain()
    /// The other page of a spread, over the curtain.
    private let bookMirror = ReaderBookMirrorView()
    /// The pictures of the sheets a turn shows (ReaderBookTurner), by sheet id: paper (off the main thread) and ink.
    private struct BookPicture {
        var paperKey: String?
        var paper: UIImage?
        var pendingPaper: String?
        var inkKey: String?
        var ink: UIImage?
    }
    private var bookPictures: [String: BookPicture] = [:]
    private let bookQueue = DispatchQueue(label: "PenPDF.ReaderBook", qos: .userInitiated)
    /// Ink pictures asked for without hurry (sheet id, width on screen), made one per turn of the run loop.
    private var bookInkQueue: [(id: String, width: CGFloat)] = []
    private var isBookInkScheduled = false
    private var isBookMirrorInkScheduled = false
    /// The curtain covers the sheets too while the pictures of a turn are up (bookTurningChanged).
    private var bookCurtainClosed = false
    /// The latest prefetch asked for (scheduleBookPrefetch); earlier ones still waiting do nothing.
    private var bookPrefetchTicket = 0
    private var fitScale: CGFloat = 0
    private var lastViewSize: CGSize = .zero
    private var lastSyncedZoom: CGFloat = 0
    private var lastSyncedOffset: CGPoint = .zero
    private var hasAppeared = false
    /// Corner radius of the sheets in layout units: about 18 points on screen at fit width.
    private var sheetCornerRadius: CGFloat = 0
    /// "Papierfarbe wärmer" as the sheets are shown now (PaperTint; the screen only).
    private var paperTint = PaperTint.strength(from: UserDefaults.standard.object(forKey: PaperTint.key))
    /// The sheets are shown dark ("Dunkles Blatt im Dunkelmodus" on and the iPad dark; ReaderInvertLogic.swift), the ink
    /// with them (the canvas then runs dark, so PencilKit shows black ink light). Screen only; set by applyPaperTint.
    private var darkPaper = false
    /// The soft light around dark sheets, on screen at fit width (points).
    private static let darkHaloOnScreen: CGFloat = 14
    /// "Weitestes Herauszoomen" and "Frei bewegen" as the reader applies them now (ReaderNavigation.swift).
    private var maxZoomOut = ReaderZoomOut.pages(from: UserDefaults.standard.object(forKey: ConfigStore.Key.maxZoomOut))
    private var freeMove = UserDefaults.standard.bool(forKey: ConfigStore.Key.freeMove)
    /// The typical sheet height the zoom limit is worked out with, and the layout version it is for.
    private var typicalSheetHeight: (version: Int, height: CGFloat)?
    private var isPositioned = false
    private var currentSheet = 0
    private var publishedSheet = -1
    private var isPublishScheduled = false
    private var isUndoUpdateScheduled = false
    private var needsSave = false
    private var isSaveScheduled = false
    private var lastChangeReport = Date.distantPast
    private var isChangeReportScheduled = false
    private var isAssigningDrawing = false
    private var assignedDrawing: PKDrawing?
    /// When a stroke with a writing tool began ("Kritzeln zum Löschen", ReaderScribble.swift); cleared when its end
    /// is seen, by the next stroke and by undo and redo.
    private var scribbleStrokeBegan: Date?
    /// Bumped by the app's own drawing assignments, undo, redo and the start of a stroke: a scribble is looked at
    /// only if none of these came between its end and the check.
    private var scribbleEpoch = 0
    /// When the last stroke (any tool) began: a scribble is not erased once a stroke began after it ended.
    private var lastStrokeBegan = Date.distantPast
    /// The drawing last handed to the canvas. What was written since is what PencilKit's own undo steps cover, and
    /// the next assignment drops them (eraseScribble puts steps of the app's own in their place).
    private var inkBase: PKDrawing?
    /// The names of the app's own undo steps; PencilKit's steps for strokes bear none of them.
    private var ownUndoNames: Set<String> = []
    /// The loaded ink, handed to the canvas only once it has its size and zoom (PencilKit has been seen
    /// to leave parts of a drawing unrendered when zoom and content size change after it was set).
    private var pendingDrawing: PKDrawing?

    /// The document's ink: the canvas's drawing, or the loaded one not yet handed to the canvas.
    private var documentDrawing: PKDrawing { pendingDrawing ?? canvas.drawing }
    private var isTornDown = false
    /// Animated stickers may play (the app in front); ReaderSheetView.setStickerFrames.
    private var stickerAnimationActive = true
    /// The animation beside each sticker picture of the document (nil: a still).
    private var stickerAnimationURLs: [String: URL?] = [:]
    private var toolPickerObscuredHeight: CGFloat = 0

    // Split mode
    private var isSplitModeActive = false
    private var splitRecognizer: UILongPressGestureRecognizer?
    /// PencilKit's own pan setting while split mode or the ruler asks for two-finger scrolling.
    private var basePanMinimumTouches: Int?
    private var splitDrag: SplitDrag?

    private struct SplitDrag {
        enum Mode {
            case insert
            /// Resizing inserted room `segment` that is `originalHeight` points high.
            case resize(segment: Int, originalHeight: CGFloat)
        }
        var sheet: Int
        var mode: Mode
        /// Cut position (insert) or top of the room (resize), in layout coordinates.
        var lineY: CGFloat
        /// Touch-down position, layout coordinates.
        var startY: CGFloat
        var currentY: CGFloat
        var fill: ReaderColor
    }

    // Dividing sheets ("Seite trennen", ReaderController.breakMode) and joining their parts
    private var isDivideModeActive = false
    private var divideRecognizer: UILongPressGestureRecognizer?
    private var divideDrag: DivideDrag?

    private struct DivideDrag {
        /// The sheet the touch began on; the line stays on it.
        var sheet: Int
        /// The touch, layout coordinates.
        var y: CGFloat
    }

    /// A tap (finger or Pencil) on a join button joins the two parts it stands between.
    private let mergeTapRecognizer = UITapGestureRecognizer()
    /// Stickers: a finger's long press on one selects it, a tap elsewhere lets go of it (ReaderStickers.swift).
    private let stickerPress = UILongPressGestureRecognizer()
    private let stickerTap = UITapGestureRecognizer()
    private let stickerEditor = ReaderStickerEditorView()
    private var selectedSticker: (sheet: String, sticker: String)?
    /// The sticker as it was when a move or resize began; shown by the editor, left out by its sheet meanwhile.
    private var stickerDrag: ReaderSticker?
    /// The sticker as the drag in progress makes it.
    private var stickerDragCurrent: ReaderSticker?
    /// Where the long press that drags a sticker began (the reader's view).
    private var stickerPressStart: CGPoint?
    /// "Sticker bearbeiten" (ReaderController.stickerEditing).
    private var isStickerEditing = false
    /// Sees every touch on a join button from its very start: nothing is drawn there (no ink dot from a tap).
    private let mergeTouchObserver = ReaderTouchObserver()
    /// The touch on a join button now: how many strokes there were when it began and where the button is
    /// (document layout coordinates), to take back a dot PencilKit might still have laid down.
    private var mergeTouch: (strokeCount: Int, zone: CGRect)?

    // Thumbnails
    private let thumbnailCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        // Bounded by bytes: the overview of a document of hundreds of pages would otherwise keep every picture it showed.
        cache.totalCostLimit = ReaderThumbnailCost.limit
        return cache
    }()
    /// The strokes of each sheet for one state of the ink and layout (sheetStrokes).
    private var inkBuckets: (revision: Int, layout: Int, strokes: [PKStroke], buckets: [[Int]])?
    private let thumbnailQueue = DispatchQueue(label: "PenPDF.ReaderThumbnails", qos: .utility)

    private static let sideMargin: CGFloat = 8
    /// Sheet corner radius on screen at fit width, echoing the iPad's display corners.
    private static let sheetCornerRadiusOnScreen: CGFloat = 18
    private static let topInset: CGFloat = 64
    private static let bottomMargin: CGFloat = 16
    private static let maximumZoomRelativeToFit: CGFloat = 6
    /// Smallest room a split inserts, in layout units (≈ points on screen at fit width).
    private static let minimumSplitHeight: CGFloat = 12
    private static let saveDelay: TimeInterval = 0.8
    private static let changeReportInterval: TimeInterval = 2

    init(pdfURL: URL, directory: URL, initialPage: Int, initialZoom: Double? = nil, initialToolState: Data? = nil,
         controller: ReaderController) {
        self.pdfURL = pdfURL
        self.directory = directory
        self.controller = controller
        self.targetPage = max(0, initialPage)
        self.initialZoom = initialZoom
        self.initialToolState = initialToolState
        self.fingerDraws = controller.fingerDraws
        self.toolPickerVisible = controller.toolPickerVisible
        self.bookWanted = controller.bookMode
        super.init(nibName: nil, bundle: nil)
        if let pending = controller.attach(self) { targetPage = max(0, pending) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Lifecycle

    /// The system's three-finger editing gestures (undo/redo, copy HUD) would act together with the
    /// reader's own multi-finger taps.
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    override func loadView() {
        let root = UIView()
        // The ground from the first frame on (applyBackground keeps it up to date).
        let ground = ReaderBackground.ground(ReaderBackground.Settings.load(from: .standard), light: shownLight)
        root.backgroundColor = UIColor(red: ground.red, green: ground.green, blue: ground.blue, alpha: 1)
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // The sticker frame above the correction mode's blur: a sketch laid there is moved in the clear, and nothing of
        // a sticker's controls lies half under the blur.
        for subview in [underlay, canvas, overlay, splitOverlay, correctionBlur, stickerEditor, scrubber] as [UIView] {
            subview.frame = view.bounds
            subview.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(subview)
        }
        view.insertSubview(ruler.view, aboveSubview: splitOverlay)
        backdrop.frame = underlay.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        underlay.insertSubview(backdrop, at: 0)
        correctionPaper.frame = underlay.bounds
        correctionPaper.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        correctionPaper.isUserInteractionEnabled = false
        correctionPaper.isHidden = true
        underlay.insertSubview(correctionPaper, aboveSubview: backdrop)
        // The book's curtain over the canvas and the sheets' marks, below everything that is laid over the sheet.
        bookCurtain.frame = view.bounds
        bookCurtain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        bookCurtain.isHidden = true
        view.insertSubview(bookCurtain, aboveSubview: overlay)
        // The other page of a spread over it, and the pictures of a turn over both.
        bookMirror.frame = view.bounds
        bookMirror.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        bookMirror.isHidden = true
        view.insertSubview(bookMirror, aboveSubview: bookCurtain)
        bookTurner.overlay.frame = view.bounds
        bookTurner.overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(bookTurner.overlay, aboveSubview: bookMirror)
        bookTurner.host = self
        bookTurner.attach(to: view)
        applyBackground()
        // Light or dark (the iPad's appearance): the glow lies on white or black.
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (controller: ReaderViewController, _: UITraitCollection) in
            controller.applyBackground()
            // A dark sheet only while the iPad is dark.
            controller.applyPaperTint()
        }
        configureCanvas()
        // The sheets dark or light as the setting and the iPad's appearance say (again when the appearance changes).
        applyPaperTint()
        applyInkAppearance()
        configureStickers()
        configureMultiFingerTaps()
        configureToolPicker()
        configureScrubber()

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(applicationWillResignActive(_:)),
                           name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(applicationDidEnterBackground(_:)),
                           name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(applicationDidBecomeActive(_:)),
                           name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardDidHide(_:)),
                           name: UIResponder.keyboardDidHideNotification, object: nil)
        center.addObserver(self, selector: #selector(defaultsDidChange(_:)),
                           name: UserDefaults.didChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(reduceMotionDidChange(_:)),
                           name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            center.addObserver(self, selector: #selector(undoManagerDidChange(_:)), name: name,
                               object: canvas.documentUndoManager)
        }
        for name in [Notification.Name.NSUndoManagerWillUndoChange, .NSUndoManagerWillRedoChange] {
            center.addObserver(self, selector: #selector(undoManagerWillChange(_:)), name: name,
                               object: canvas.documentUndoManager)
        }
        loadDocument()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if ruler.isVisible { ruler.layout() }
        guard source != nil, view.bounds.width >= 1, view.bounds.height >= 1 else { return }
        if view.bounds.size != lastViewSize {
            lastViewSize = view.bounds.size
            configureZoom()
            if correctionFocus != nil, isPositioned { applyCorrectionLock(animated: false) }
        } else {
            // Idempotent; restores the limits should anything have changed them.
            applyZoomLimits()
        }
        if !isPositioned, fitScale > 0, let zoom = initialZoom {
            // Before the ink is handed to the canvas (PencilKit has left parts of a drawing unrendered
            // when the zoom changed after it was set).
            initialZoom = nil
            if zoom.isFinite, zoom > 0 {
                let target = min(max(fitScale * CGFloat(zoom), canvas.minimumZoomScale), canvas.maximumZoomScale)
                if abs(canvas.zoomScale - target) > 0.0001 { canvas.zoomScale = target }
                updateContentSize()
                updateInsets()
            }
        }
        // The book takes its zoom when it is set up: the ink is handed over after that (as with initialZoom above).
        let bookFirst = !isPositioned && bookWanted
        if !bookFirst { assignPendingDrawing() }
        if !isPositioned {
            isPositioned = true
            centerColumnIfNarrow()
            scrollToSheet(targetPage, animated: false)
            updateBookState(at: targetPage)
            publishZoom()
            schedulePublish()
        }
        if bookFirst { assignPendingDrawing() }
    }

    /// The loaded ink goes to the canvas, once there is a zoom.
    private func assignPendingDrawing() {
        guard let pending = pendingDrawing, fitScale > 0 else { return }
        pendingDrawing = nil
        assignDrawing(pending)
        canvas.documentUndoManager.removeAllActions()
        applyZoomLimits()
    }

    /// Gives the controller the zoom relative to fit width (only when it changed).
    private func publishZoom() {
        // The book's zoom fits a sheet into the screen: the document's zoom of the scroll view stays as it was.
        guard fitScale > 0, !bookActive else { return }
        let value = (Double(canvas.zoomScale / fitScale) * 1000).rounded() / 1000
        guard value != publishedZoom else { return }
        publishedZoom = value
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isTornDown else { return }
            self.controller?.publish(zoom: self.publishedZoom)
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateInsets()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applyZoomLimits()
        focusCanvas(force: false)
        if !hasAppeared {
            hasAppeared = true
            // Again once the picker is up for the canvas, in case PencilKit restores its saved state only now.
            dismissRuler()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        flush()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        thumbnailCache.removeAllObjects()
        inkBuckets = nil
        // The book's pictures are made again when a turn needs them.
        bookPictures.removeAll()
        bookInkQueue.removeAll()
        // What Core Graphics keeps of the pages drawn so far goes; the pages on screen are opened again as they draw.
        source?.releasePages()
        // The animations stop and their frames go; the next scroll brings back those on screen.
        for view in sheetViews.values { view.setStickerFrames([:]) }
        StickerPageFrames.shared.clear()
    }

    /// Also for a mere glance at another app or the Control Center: the unsaved state goes to disk off the
    /// main thread, so the switch is not held up; leaving for the background then waits for it (flush).
    @objc private func applicationWillResignActive(_ notification: Notification) {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(performScheduledSave), object: nil)
        isSaveScheduled = false
        save(synchronously: false)
        resetInteraction()
        stickerAnimationActive = false
        updateStickerAnimations()
    }

    @objc private func applicationDidEnterBackground(_ notification: Notification) { flush() }

    @objc private func applicationDidBecomeActive(_ notification: Notification) {
        resetInteraction()
        applyZoomLimits()
        stickerAnimationActive = true
        updateStickerAnimations()
    }

    @objc private func reduceMotionDidChange(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.updateStickerAnimations()
            // The book cross-fades instead of curling (or curls again).
            self?.bookTurner.updateGestures()
        }
    }

    /// A setting changed (posted on the thread that changed it): a new paper tint re-renders the visible sheets.
    @objc private func defaultsDidChange(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.applyPaperTint()
            self?.applyBackground()
            self?.applyNavigationSettings()
            self?.updateStickerAnimations()
        }
    }

    /// "Weitestes Herauszoomen" or "Frei bewegen" changed: the new range and insets at once; a zoom beyond the new
    /// range is brought into it, a column moved aside comes back within the new bounds.
    private func applyNavigationSettings() {
        let pages = ReaderZoomOut.pages(from: UserDefaults.standard.object(forKey: ConfigStore.Key.maxZoomOut))
        let free = UserDefaults.standard.bool(forKey: ConfigStore.Key.freeMove)
        guard pages != maxZoomOut || free != freeMove, !isTornDown else { return }
        maxZoomOut = pages
        freeMove = free
        applyScrollingStyle()
        guard source != nil, isViewLoaded else { return }
        applyZoomLimits()
        updateContentSize()
        updateInsets()
        setOffsetY(canvas.contentOffset.y)
        syncViews()
        publishZoom()
    }

    /// Free movement: no directional lock, and the page bounces sideways too.
    private func applyScrollingStyle() {
        // The book holds the page in place: no bounce beyond it either way.
        let free = freeMove && !bookActive
        if canvas.alwaysBounceHorizontal != free { canvas.alwaysBounceHorizontal = free }
        if canvas.alwaysBounceVertical == bookActive { canvas.alwaysBounceVertical = !bookActive }
        if canvas.isDirectionalLockEnabled == free { canvas.isDirectionalLockEnabled = !free }
    }

    private func applyPaperTint() {
        let strength = PaperTint.strength(from: UserDefaults.standard.object(forKey: PaperTint.key))
        let dark = ReaderInvert.isActive(setting: ReaderInvert.setting(from: UserDefaults.standard.object(forKey: ReaderInvert.key)),
                                         light: shownLight)
        guard strength != paperTint || dark != darkPaper else { return }
        let darkChanged = dark != darkPaper
        paperTint = strength
        darkPaper = dark
        applyInkAppearance()
        updateCorrectionPaper()
        if darkChanged {
            for view in sheetViews.values { applySheetEdges(to: view) }
            thumbnailCache.removeAllObjects()
            if backdrop.shownKind == .glow {
                glowShown = nil
                checkGlow()
            }
            // The book's curtain has the dark sheet's soft light around its hole, or none.
            if bookActive { updateBookCurtain() }
        }
        // The pictures of the book's pages are made in the new look.
        bookLookChanged()
        // The sheet views make new tiles for the new strength; sheets out of view are made anew anyway.
        sheetViewVersions.removeAll()
        if source != nil { updateVisibleSheets() }
        noteViewMotion()
    }

    /// The ink as the sheets are shown: PencilKit adapts its colours to the canvas's appearance (black ink light on a
    /// dark canvas); the stored strokes never change. Light unless the sheets are dark.
    private func applyInkAppearance() {
        let style: UIUserInterfaceStyle = darkPaper ? .dark : .light
        if canvas.overrideUserInterfaceStyle != style { canvas.overrideUserInterfaceStyle = style }
    }

    /// A sheet's corners, fine edge and (for dark sheets on a flat ground) soft light, as the background and mode ask.
    private func applySheetEdges(to view: ReaderSheetView) {
        view.setCornerFill(sheetCornerFill, outline: sheetOutline)
        view.setHalo(sheetHalo, radius: Self.darkHaloOnScreen / max(fitScale, 0.05))
    }

    // MARK: Background

    private var backgroundImageStamp: String? {
        UserDefaults.standard.string(forKey: ReaderBackground.Key.imageStamp)
    }

    /// Shows the background as set (cheap when nothing changed): the backdrop, and the sheets' corners to match.
    private func applyBackground() {
        let settings = ReaderBackground.Settings.load(from: .standard)
        let wasGlow = backdrop.shownKind == .glow, wasLight = backdrop.shownLight
        backgroundSettings = settings
        backdrop.apply(settings, stamp: backgroundImageStamp, light: shownLight)
        // Under the backdrop the same ground (seen only before it has drawn): no black flash in a light reader.
        let ground = ReaderBackground.ground(settings, light: shownLight)
        view.backgroundColor = UIColor(red: ground.red, green: ground.green, blue: ground.blue, alpha: 1)
        for view in sheetViews.values { applySheetEdges(to: view) }
        if backdrop.shownKind == .glow, !wasGlow || backdrop.shownLight != wasLight {
            glowShown = nil
            checkGlow()
        }
    }

    /// The view moved or changed (scrolling, zooming, layout): the glow is looked at again once it has come to rest.
    private func noteViewMotion() {
        guard backdrop.shownKind == .glow else { return }
        lastViewMotion = ProcessInfo.processInfo.systemUptime
        planGlowCheck(after: ReaderBackground.Glow.restDelay)
    }

    private func planGlowCheck(after delay: TimeInterval) {
        guard !isGlowCheckPlanned else { return }
        isGlowCheckPlanned = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.isGlowCheckPlanned = false
            self.checkGlow()
        }
    }

    /// What is on screen, as far as the glow cares.
    private func glowView() -> (view: ReaderBackground.Glow.View, visible: CGRect, sheets: [Int]) {
        let zoom = max(canvas.zoomScale, 0.01)
        let offset = visibleOffset
        let visible = CGRect(x: offset.x / zoom, y: offset.y / zoom, width: canvas.bounds.width / zoom,
                             height: canvas.bounds.height / zoom)
        let range = geometry.frames.isEmpty ? 0..<0 : geometry.sheets(intersecting: visible.minY, visible.maxY)
        let indices = range.filter { $0 < layout.sheets.count && $0 < geometry.frames.count }
        let view = ReaderBackground.Glow.View(sheets: indices.map { layout.sheets[$0].id }, top: Double(visible.minY),
                                              height: Double(visible.height), zoom: Double(zoom), tint: paperTint,
                                              version: layoutVersion, light: backdrop.shownLight, dark: darkPaper)
        return (view, visible, indices)
    }

    /// Makes a new glow when the view has come to rest and shows something else; never while a stroke is drawn.
    private func checkGlow() {
        guard backdrop.shownKind == .glow, source != nil, isViewLoaded, view.window != nil,
              canvas.bounds.width >= 1, canvas.bounds.height >= 1 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if canvas.isDragging || canvas.isDecelerating || canvas.isZooming { lastViewMotion = now }
        let state = canvas.drawingGestureRecognizer.state
        let stroke = state == .began || state == .changed
        let current = glowView()
        switch ReaderBackground.Glow.decide(shown: glowShown, now: current.view, sinceMotion: now - lastViewMotion,
                                            stroke: stroke) {
        case .keep:
            return
        case let .wait(delay):
            planGlowCheck(after: delay)
        case .refresh:
            guard !isGlowRendering else { return }
            isGlowRendering = true
            glowShown = current.view
            let sheets = current.sheets.map { (painter: painter(for: $0), frame: geometry.frames[$0].frame) }
            let visible = current.visible, tint = paperTint, light = current.view.light, dark = current.view.dark
            glowQueue.async { [weak self] in
                let image = ReaderBackdropView.renderGlow(sheets: sheets, visible: visible, paperTint: tint, light: light, dark: dark)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isGlowRendering = false
                    if let image { self.backdrop.showGlow(image) }
                    // The view may have moved on meanwhile.
                    self.checkGlow()
                }
            }
        }
    }

    /// No touch survives the app losing or getting back the focus: whatever a touch was doing (dividing a
    /// sheet, inserting room, tapping a join button) ends without effect, and the gestures are set from the
    /// facts.
    private func resetInteraction() {
        guard !isTornDown else { return }
        if divideDrag != nil { divideDrag = nil }
        if splitDrag != nil { splitDrag = nil }
        if splitOverlay.preview != nil { splitOverlay.preview = nil }
        mergeTouch = nil
        palmGuard.reset()
        applyGestureState()
        if source != nil { syncViews() }
    }

    @objc private func keyboardDidHide(_ notification: Notification) {
        // A text field had the focus (and the tool picker went away with it); give it back to the page.
        DispatchQueue.main.async { [weak self] in self?.focusCanvas(force: false) }
    }

    // MARK: SwiftUI updates

    func update(pdfURL: URL, directory: URL, initialPage: Int, controller: ReaderController) {
        guard !isTornDown else { return }
        if controller !== self.controller {
            self.controller?.detach(self)
            self.controller = controller
            if let pending = controller.attach(self) { goToPage(pending) }
            if let state = controller.takePendingToolState() { applyToolState(state) }
            if controller.fingerDraws != fingerDraws { setFingerDraws(controller.fingerDraws) }
            if controller.toolPickerVisible != toolPickerVisible { setToolPickerVisible(controller.toolPickerVisible) }
            if controller.splitMode != isSplitModeActive { setSplitMode(controller.splitMode) }
            if controller.breakMode != isDivideModeActive { setDivideMode(controller.breakMode) }
            if controller.stickerEditing != isStickerEditing { setStickerEditing(controller.stickerEditing) }
            if controller.bookMode != bookWanted { setBookMode(controller.bookMode) }
            schedulePublish()
        }
        if pdfURL.standardizedFileURL != self.pdfURL.standardizedFileURL
            || directory.standardizedFileURL != self.directory.standardizedFileURL {
            flush()
            deselectSticker()
            if isStickerEditing {
                setStickerEditing(false)
                DispatchQueue.main.async { [weak self] in self?.controller?.stickerEditingEnded() }
            }
            self.pdfURL = pdfURL
            self.directory = directory
            targetPage = max(0, initialPage)
            if isViewLoaded { loadDocument() }
        }
    }

    /// Called when SwiftUI removes the reader.
    func tearDown() {
        guard !isTornDown else { return }
        flush()
        setSplitMode(false)
        setDivideMode(false)
        setStickerEditing(false)
        toolPicker.setVisible(false, forFirstResponder: canvas)
        toolPicker.removeObserver(canvas)
        toolPicker.removeObserver(self)
        if canvas.isFirstResponder { canvas.resignFirstResponder() }
        controller?.detach(self)
        bookTurner.isEnabled = false
        // Nothing the palm guard knew of touches outlives the reader.
        palmGuard.reset()
        ruler.setVisible(false)
        shapeHold.disarm()
        isTornDown = true
        updateStickerAnimations()
        StickerPageFrames.shared.clear()
    }

    // MARK: Setup

    private func configureCanvas() {
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        // PencilKit shows ink in dark mode with inverted lightness (black turns white); the sheets stay
        // paper-coloured, so the ink is shown as in light mode — unless the sheets are shown dark (applyInkAppearance).
        canvas.overrideUserInterfaceStyle = .light
        canvas.drawingPolicy = fingerDraws ? .anyInput : .pencilOnly
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.automaticallyAdjustsScrollIndicatorInsets = false
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.alwaysBounceVertical = true
        // Locked to vertical unless "Frei bewegen" is on (applyScrollingStyle).
        canvas.alwaysBounceHorizontal = false
        canvas.isDirectionalLockEnabled = true
        applyScrollingStyle()
        // No animated zoom bounce: the underlay follows the canvas from scroll/zoom callbacks, which an
        // implicit zoom animation would not deliver frame by frame.
        canvas.bouncesZoom = false
        canvas.delegate = self
        canvas.onLayout = { [weak self] in self?.canvasDidLayout() }
        canvas.allowsGestureToBegin = { [weak self] gesture in self?.allowsCanvasGesture(gesture) ?? true }
        // Both only ever receive touches that land on a join button (gestureRecognizer(_:shouldReceive:)).
        mergeTapRecognizer.addTarget(self, action: #selector(handleMergeTap(_:)))
        mergeTapRecognizer.delegate = self
        canvas.addGestureRecognizer(mergeTapRecognizer)
        mergeTouchObserver.delegate = self
        mergeTouchObserver.onBegan = { [weak self] touch in self?.mergeTouchBegan(touch) }
        mergeTouchObserver.onEnded = { [weak self] in self?.mergeTouchEnded() }
        canvas.addGestureRecognizer(mergeTouchObserver)
        pencilInteraction.delegate = self
        canvas.addInteraction(pencilInteraction)
        pencilInteraction.isEnabled = !toolPickerVisible
        // A palm, or a hand brushing the page while it writes, does not scroll; see ReaderPalm.swift.
        palmGuard.attach(to: canvas)
        configureRulerAndShapes()
    }

    /// The ruler (finger touches on it are its own, the palm guard tells finger from hand) and the shapes held still.
    private func configureRulerAndShapes() {
        ruler.attach(to: canvas, host: view)
        ruler.scale = { [weak self] point in self?.rulerPointsPerMillimeter(at: point) }
        ruler.toLayout = { [weak self] point in self?.layoutPoint(point) ?? point }
        ruler.zoom = { [weak self] in self?.canvas.zoomScale ?? 1 }
        ruler.previewContainer = { [weak self] in self?.overlay.content }
        ruler.mayMove = { [weak self] touch in self?.palmGuard.mayMoveTool(with: touch) ?? false }
        ruler.inkingTool = { [weak self] in self?.canvas.tool as? PKInkingTool }
        ruler.mayDraw = { [weak self] location in
            guard let self else { return false }
            return self.canvas.drawingGestureRecognizer.isEnabled && !self.isReadOnly && self.source != nil
                && self.penMayBegin(at: location)
        }
        ruler.commit = { [weak self] points, tool in self?.addRulerStroke(points, tool: tool) }
        palmGuard.claimsFingerTouch = { [weak self] touch in self?.ruler.claims(touch) ?? false }
        shapeHold.attach(to: canvas)
        shapeHold.toLayout = { [weak self] point in
            guard let self else { return point }
            return self.layoutPoint(self.canvas.convert(point, to: self.view))
        }
        shapeHold.zoom = { [weak self] in self?.canvas.zoomScale ?? 1 }
        shapeHold.previewContainer = { [weak self] in self?.overlay.content }
        shapeHold.watches = { [weak self] point in
            // Where PencilKit draws (allowsCanvasGesture), with a pen, pencil and the like: never the marker (lines
            // marked would turn into shapes).
            guard let self, !self.isReadOnly, self.source != nil, self.canvas.drawingGestureRecognizer.isEnabled,
                  let tool = self.canvas.tool as? PKInkingTool, tool.inkType != .marker else { return false }
            let location = self.canvas.convert(point, to: self.view)
            return self.penMayBegin(at: location) && self.ruler.edge(at: location) == nil
        }
    }

    /// Screen points per millimetre on the sheet under `point` (the reader's view), nil on a sheet of no known format.
    private func rulerPointsPerMillimeter(at point: CGPoint) -> CGFloat? {
        guard source != nil, !layout.sheets.isEmpty, geometry.frames.count == layout.sheets.count else { return nil }
        let index = min(max(geometry.nearestSheet(to: layoutPoint(point).y), 0), layout.sheets.count - 1)
        return PaperFormat.pointsPerMillimeter(format: layout.sheets[index].formatSize(pageSize: { self.pageSize($0) }),
                                               zoom: canvas.zoomScale)
    }

    private func configureToolPicker() {
        // Colours are picked for a light canvas (see overrideUserInterfaceStyle above).
        toolPicker.colorUserInterfaceStyle = .light
        // The reader's own fingerDraws setting decides; the picker's switch would do nothing here.
        toolPicker.showsDrawingPolicyControls = false
        toolPicker.stateAutosaveName = "PenPDFReaderToolPicker"
        // The autosaved picker state may bring back an active ruler from the last session. Every document
        // opens without it: an active ruler takes finger touches (see applyRulerState).
        toolPicker.isRulerActive = false
        canvas.isRulerActive = false
        // As an observer the canvas follows the picker's tool and ruler.
        toolPicker.addObserver(canvas)
        toolPicker.addObserver(self)
        // A tool kept by the app wins over the picker's own memory; one set on the controller before the
        // reader existed is newer still.
        for state in [initialToolState, controller?.takePendingToolState()].compactMap({ $0 }) {
            applyToolState(state)
        }
        initialToolState = nil
        toolPicker.setVisible(toolPickerVisible, forFirstResponder: canvas)
        reportedToolState = toolState
        noteTool(ReaderToolState(canvas.tool))
    }

    // MARK: Tool state

    /// The canvas's tool (it follows the picker) as JSON; see ReaderTools.swift.
    var toolState: Data? {
        ReaderToolState(canvas.tool)?.data
    }

    /// Selects the described tool in the picker and on the canvas. Invalid data is ignored.
    func applyToolState(_ data: Data) {
        guard let state = ReaderToolState(data: data) else { return }
        // What is set now is not a change by the user.
        select(state, byUser: false)
    }

    /// Puts a tool on the canvas (and into the system pen bar, shown or not); with `byUser` the app is told.
    private func select(_ state: ReaderToolState, byUser: Bool) {
        guard let tool = state.tool else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(reportToolChange), object: nil)
        toolPicker.selectedTool = tool
        canvas.tool = tool
        // A tool item of the system bar without a tool (iOS 18+) may have switched drawing off.
        if #available(iOS 18.0, *), !canvas.isDrawingEnabled { canvas.isDrawingEnabled = true }
        applyGestureState()
        noteTool(ReaderToolState(canvas.tool))
        reportedToolState = toolState
        if byUser, let data = reportedToolState { controller?.toolDidChange(data) }
    }

    private func noteTool(_ state: ReaderToolState?) {
        guard let state, state != currentTool else { return }
        if let currentTool { previousTool = currentTool }
        currentTool = state
        if state.kind == "eraser" { lastEraser = state }
    }

    /// What the Pencil's double tap or squeeze asks for, as the user set it up in Settings: "switch to the
    /// eraser" and "switch to the previous tool" are carried out; anything else (palettes, shortcuts, off)
    /// is left alone. Only while the system pen bar is hidden.
    private func performPencilAction(_ action: UIPencilPreferredAction) {
        guard !toolPickerVisible, !isTornDown, source != nil else { return }
        switch action {
        case .switchEraser:
            if currentTool?.kind == "eraser" {
                // Back to what was used before the eraser (a pen if there is nothing).
                let back = previousTool.flatMap { $0.kind == "eraser" ? nil : $0 }
                    ?? ReaderToolState(PKInkingTool(.pen, color: .black))
                if let back { select(back, byUser: true) }
            } else if let eraser = lastEraser ?? ReaderToolState(PKEraserTool(.vector)) {
                select(eraser, byUser: true)
            }
        case .switchPrevious:
            if let previousTool { select(previousTool, byUser: true) }
        default:
            break
        }
    }

    /// The user picked another tool, colour or width: told once things have settled.
    private func scheduleToolReport() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(reportToolChange), object: nil)
        perform(#selector(reportToolChange), with: nil, afterDelay: 0.4)
    }

    @objc private func reportToolChange() {
        noteTool(ReaderToolState(canvas.tool))
        guard !isTornDown, let state = toolState, state != reportedToolState else { return }
        reportedToolState = state
        controller?.toolDidChange(state)
    }

    // MARK: Ruler

    func setRulerActive(_ on: Bool) {
        // Not in the split and divide modes, which need every finger.
        if on, isSplitModeActive || isDivideModeActive {
            schedulePublish()
            return
        }
        // PencilKit's ruler has no scale: the app's own lies on the page instead (ReaderRuler.swift).
        if toolPicker.isRulerActive { toolPicker.isRulerActive = false }
        if canvas.isRulerActive { canvas.isRulerActive = false }
        ruler.setVisible(on)
        applyRulerState()
    }

    /// The ruler changed (picker callback): the page's gestures follow. Its state is read from the canvas
    /// itself every time (`isRulerShown`), never cached.
    private func applyRulerState() {
        applyGestureState()
        schedulePublish()
    }

    /// PencilKit's ruler is on the canvas right now. Read fresh: a cached flag once outlived the ruler
    /// (PencilKit can switch it off without telling the picker's observers) and left the page locked.
    private var isRulerShown: Bool { canvas.isRulerActive }

    /// The canvas's own gestures, set from the facts each time — no counters, no remembered states that a
    /// lost touch could leave behind:
    /// • zooming and scrolling are always on;
    /// • drawing is off in the split and divide modes, for a read-only document and while a touch is on a
    ///   join button (a tap there must not leave a dot);
    /// • in the split and divide modes and while the ruler is shown, one finger belongs to them, so the
    ///   page scrolls with two (otherwise PencilKit's own setting for the drawing policy applies).
    /// Called wherever any of this may have changed: gesture ends, modes, the ruler, app activity, layout.
    private func applyGestureState() {
        healStaleGestures()
        let modal = isSplitModeActive || isDivideModeActive
        // PencilKit's own say (a tool picker item without a tool switches drawing off) is a fact too.
        var pencilKitDraws = true
        if #available(iOS 18.0, *) { pencilKitDraws = canvas.isDrawingEnabled }
        let drawing = pencilKitDraws && !isReadOnly && !modal && !isMergeTouchActive && stickerDrag == nil
        if canvas.drawingGestureRecognizer.isEnabled != drawing { canvas.drawingGestureRecognizer.isEnabled = drawing }
        // Scrolling as the scroll view itself has it.
        let scrolling = canvas.isScrollEnabled
        if canvas.panGestureRecognizer.isEnabled != scrolling { canvas.panGestureRecognizer.isEnabled = scrolling }
        if let pinch = canvas.pinchGestureRecognizer, !pinch.isEnabled { pinch.isEnabled = true }
        let pan = canvas.panGestureRecognizer
        if modal || isRulerShown {
            if basePanMinimumTouches == nil { basePanMinimumTouches = pan.minimumNumberOfTouches }
            if pan.minimumNumberOfTouches < 2 { pan.minimumNumberOfTouches = 2 }
        } else if let base = basePanMinimumTouches {
            basePanMinimumTouches = nil
            if pan.minimumNumberOfTouches != base { pan.minimumNumberOfTouches = base }
        }
        // The book's gestures: one finger or two (finger drawing, the ruler), the curl or a cross-fade.
        bookTurner.updateGestures()
    }

    /// Ends what a lost touch could have left behind: a dividing touch the divide recogniser no longer
    /// tracks.
    private func healStaleGestures() {
        if divideDrag != nil, !(divideRecognizer.map(isTracking) ?? false) {
            divideDrag = nil
            if splitOverlay.preview != nil, splitDrag == nil { splitOverlay.preview = nil }
        }
    }

    private func isTracking(_ recognizer: UIGestureRecognizer) -> Bool {
        recognizer.state == .began || recognizer.state == .changed || recognizer.state == .ended
    }

    /// A touch is on a join button right now (as the observer's recogniser counts it, not as we remember).
    private var isMergeTouchActive: Bool {
        mergeTouchObserver.state == .possible && mergeTouchObserver.numberOfTouches > 0
    }

    /// Hides the ruler (when the picker goes away or a split starts, nothing would be left to remove it).
    private func dismissRuler() {
        if toolPicker.isRulerActive { toolPicker.isRulerActive = false }
        if canvas.isRulerActive { canvas.isRulerActive = false }
        ruler.setVisible(false)
        applyRulerState()
    }

    /// On the root view, so the black margin counts too. Fingers only; they neither wait for nor hold back
    /// scrolling, zooming or drawing (a tap does not move), and touches reach everything else undelayed.
    private func configureMultiFingerTaps() {
        for (recognizer, fingers) in [(twoFingerDoubleTap, 2), (threeFingerDoubleTap, 3)] {
            recognizer.addTarget(self, action: #selector(handleMultiFingerDoubleTap(_:)))
            recognizer.numberOfTapsRequired = 2
            recognizer.numberOfTouchesRequired = fingers
            recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesBegan = false
            recognizer.delaysTouchesEnded = false
            recognizer.delegate = self
            view.addGestureRecognizer(recognizer)
        }
        // Three fingers are not also two: decided when the three-finger tap fails (two fingers lifting).
        twoFingerDoubleTap.require(toFail: threeFingerDoubleTap)
    }

    private var isMultiFingerTapAllowed: Bool {
        source != nil && !isSplitModeActive && !isDivideModeActive
    }

    @objc private func handleMultiFingerDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, isMultiFingerTapAllowed else { return }
        let fingers = recognizer === threeFingerDoubleTap ? 3 : 2
        let start = multiTapStart
        multiTapStart = nil
        // In the next turn, when PencilKit is done with the touches: dots a drawing finger left go first.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isTornDown else { return }
            if let start { self.discardTapDots(since: start.strokeCount) }
            self.controller?.onMultiFingerDoubleTap?(fingers)
        }
    }

    /// Takes back what drawing fingers left while tapping with several fingers: strokes added since the taps
    /// began, but only if they are all tiny dots (at most a few) — never anything written.
    private func discardTapDots(since count: Int) {
        let drawing = documentDrawing
        guard pendingDrawing == nil, drawing.strokes.count > count else { return }
        let added = drawing.strokes[count...]
        guard added.count <= 6, added.allSatisfy({ stroke in
            let bounds = stroke.renderBounds
            return !bounds.isNull && bounds.width <= 12 && bounds.height <= 12
        }) else { return }
        var cleaned = drawing
        cleaned.strokes.removeLast(added.count)
        assignDrawing(cleaned)
        revision += 1
        scheduleSave()
    }

    private func configureScrubber() {
        scrubber.onScrub = { [weak self] fraction in self?.scrub(to: fraction) }
        scrubber.labelForFraction = { [weak self] fraction in
            guard let self else { return "" }
            return "\(self.sheetIndex(forScrubFraction: fraction) + 1) / \(max(self.layout.sheets.count, 1))"
        }
    }

    // MARK: Document

    private func loadDocument() {
        resetDocument()
        let source: ReaderPDFSource
        do {
            source = try ReaderPDFSource(url: pdfURL)
        } catch ReaderPDFSource.OpenError.locked {
            showMessage(tr("Diese PDF-Datei ist mit einem Passwort geschützt und kann nicht geöffnet werden."))
            return
        } catch {
            showMessage(tr("Diese PDF-Datei konnte nicht geöffnet werden."))
            return
        }
        let sizes = (0..<source.pageCount).map { source.displaySize(ofPage: $0) }
        let pageSize: (Int) -> CGSize = { index in index >= 0 && index < sizes.count ? sizes[index] : ReaderLayoutMetrics.a4 }
        let storage = ReaderStorage(directory: directory)
        var layout = ReaderLayout.original(pageCount: source.pageCount, pageSize: pageSize)
        var drawing = PKDrawing()
        var readOnly = false
        var needsRepair = false
        do {
            let snapshot = try ReaderStorage.read(directory: directory, pageCount: source.pageCount,
                                                  pageSize: pageSize, requireConsistency: false)
            layout = snapshot.layout
            if let rescued = ReaderStorage.rescuedDrawing(in: directory) {
                // The last write failed and left the newest ink in a file of its own: that is what was
                // on screen. It is written back as a pair right away (below).
                drawing = rescued
                needsRepair = true
            } else if let stored = snapshot.drawing {
                drawing = stored
                // Killed between writing ink.drawing and layout.json: write the pair again so the
                // digest matches and exports accept it.
                needsRepair = !snapshot.isConsistent
            } else {
                readOnly = true
            }
            if snapshot.isLegacy {
                // First open in the new format: write it, then move the old per-page ink aside.
                if storage.writeNow(layout: layout, drawing: drawing, pageCount: source.pageCount, pageSizes: sizes),
                   snapshot.hasLegacyInk {
                    ReaderStorage.retireLegacyFolder(in: directory)
                }
            }
        } catch {
            readOnly = true
        }
        // Page breaks of an older version become divided sheets (written back right away, below).
        var legacySplits: [ReaderSheetSplit] = []
        var convertedBreaks = false
        if let conversion = ReaderStructure.convertingLegacyBreaks(layout: layout, drawing: drawing, pageSize: pageSize) {
            layout = conversion.result.layout
            drawing = conversion.result.drawing
            legacySplits = conversion.splits
            convertedBreaks = true
        }

        self.source = source
        self.storage = storage
        self.pageSizes = sizes
        self.isReadOnly = readOnly
        self.layout = layout
        geometry = ReaderGeometry(layout: layout, pageSize: pageSize)
        layoutVersion += 1
        revision += 1
        // Marks of sheets that no longer exist are dropped (they are not written back unless changed); marks
        // on a sheet divided from page breaks go with their part.
        let review = ReaderReviewStore.read(directory: directory) ?? ReaderReviewState()
        let sheetIDs = Set(layout.sheets.map(\.id))
        let storedMarks = review.marks.map { mark in legacySplits.reduce(mark) { $0.split(by: $1) } }
        reviewMarks = storedMarks.filter { sheetIDs.contains($0.sheetID) }
        reviewVisible = review.visible
        reviewVersion += 1
        correctionRegions = review.regions.map { region in
            legacySplits.reduce(region) { $0.following(CorrectionEdit(split: .init(sheetID: $1.sheetID, newSheetID: $1.newSheetID, at: $1.at))) }
        }.filter { sheetIDs.contains($0.sheetID) }
        controller?.correctionStage.regionsChanged(Set(correctionRegions.map(\.id)))
        // The canvas gets the ink after its first zoom set-up (viewDidLayoutSubviews).
        assignDrawing(PKDrawing())
        pendingDrawing = drawing
        canvas.documentUndoManager.removeAllActions()
        canvas.isHidden = false
        applyGestureState()
        if readOnly {
            showBanner(tr("Die Notizen dieses Dokuments konnten nicht gelesen werden. Bearbeiten ist deshalb gesperrt."))
        }
        lastViewSize = .zero
        isPositioned = false
        view.setNeedsLayout()
        schedulePublish()
        scheduleUndoStateUpdate()
        if needsRepair || convertedBreaks, !readOnly {
            // Written from the loaded state (documentDrawing covers the not yet assigned ink).
            needsSave = true
            save(synchronously: false)
            if storedMarks != review.marks { saveReview() }
        }
    }

    private func resetDocument() {
        if isDivideModeActive { endDivideMode() }
        // The book is set up again once the new document is positioned (updateBookState).
        if bookActive { leaveBook() }
        for view in sheetViews.values { view.removeFromSuperview() }
        sheetViews.removeAll()
        sheetViewVersions.removeAll()
        stickerAnimationURLs.removeAll()
        StickerPageFrames.shared.clear()
        for view in overlayViews.values { view.removeFromSuperview() }
        overlayViews.removeAll()
        overlayVersions.removeAll()
        reviewMarks = []
        reviewVisible = false
        reviewVersion += 1
        correctionRegions = []
        endCorrectionAnimation()
        // The lock goes with the document (the mode, if open, locks again once the regions are read: regionsChanged).
        _ = correctionLock.setFocus(nil, animate: false)
        correctionBlur.setHole(nil)
        controller?.correctionStage.update(frames: [:], area: nil, plan: nil)
        contentGrids.removeAll()
        mergeTouch = nil
        messageLabel?.removeFromSuperview()
        messageLabel = nil
        source = nil
        storage = nil
        layout = ReaderLayout(sheets: [])
        geometry = ReaderGeometry(layout: layout, pageSize: { _ in ReaderLayoutMetrics.a4 })
        pageSizes = []
        isReadOnly = false
        needsSave = false
        saveFailureLabel?.removeFromSuperview()
        saveFailureLabel = nil
        pendingDrawing = nil
        fitScale = 0
        lastSyncedZoom = 0
        thumbnailCache.removeAllObjects()
        inkBuckets = nil
        canvas.isHidden = true
        scrubber.update(fraction: 0)
        scrubber.hideImmediately()
        dismissRuler()
    }

    private func pageSize(_ index: Int) -> CGSize {
        index >= 0 && index < pageSizes.count ? pageSizes[index] : ReaderLayoutMetrics.a4
    }

    private func showMessage(_ text: String) {
        canvas.isHidden = true
        let label = makeLabel(text)
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 32),
            label.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -32),
        ])
        messageLabel = label
        schedulePublish()
    }

    private func showBanner(_ text: String) {
        let label = makeLabel(text)
        label.font = UIFont.preferredFont(forTextStyle: .footnote)
        label.backgroundColor = UIColor(white: 0.1, alpha: 0.85)
        label.layer.cornerRadius = 10
        label.layer.masksToBounds = true
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: Self.topInset + 8),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
        ])
        messageLabel = label
    }

    /// A short word at the top that goes away by itself.
    private func showNotice(_ text: String) {
        let label = makeLabel(text)
        label.font = UIFont.preferredFont(forTextStyle: .footnote)
        label.backgroundColor = UIColor(white: 0.1, alpha: 0.85)
        label.layer.cornerRadius = 10
        label.layer.masksToBounds = true
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: Self.topInset + 8),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
        ])
        UIView.animate(withDuration: 0.3, delay: 4, options: [.allowUserInteraction]) {
            label.alpha = 0
        } completion: { _ in
            label.removeFromSuperview()
        }
    }

    private func makeLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = text
        label.textAlignment = .center
        label.numberOfLines = 0
        label.font = UIFont.preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = UIColor(white: 0.85, alpha: 1)
        return label
    }

    /// Shows a drawing without it counting as a user change or as an undoable action.
    private func assignDrawing(_ drawing: PKDrawing) {
        let manager = canvas.documentUndoManager
        manager.disableUndoRegistration()
        isAssigningDrawing = true
        canvas.drawing = drawing
        isAssigningDrawing = false
        scribbleEpoch += 1
        manager.enableUndoRegistration()
        assignedDrawing = drawing
        inkBase = drawing
        bookInkChanged()
    }

    // MARK: Zoom, insets, offsets

    /// The zoom range as a pure function of the view's size, the setting and the sheets: from 0.5× of fit width or
    /// as far out as "Weitestes Herauszoomen" asks (ReaderNavigation.swift) to 6×.
    private func zoomLimits() -> (fit: CGFloat, minimum: CGFloat, maximum: CGFloat)? {
        let width = view.bounds.width
        guard width > 1 else { return nil }
        let fit = max((width - 2 * Self.sideMargin) / ReaderLayoutMetrics.contentWidth, 0.05)
        // The screen's height less the top inset and the bottom margin; not less the pen bar, so showing it does
        // not change the range.
        let top = max(Self.topInset, view.safeAreaInsets.top + 40)
        let viewport = view.bounds.height - top - view.safeAreaInsets.bottom - Self.bottomMargin
        let minimum = ReaderZoomOut.minimumZoom(fit: fit, pages: maxZoomOut, sheetHeight: typicalHeight(),
                                                viewportHeight: viewport, gap: ReaderLayoutMetrics.sheetGap)
        return (fit, minimum, fit * Self.maximumZoomRelativeToFit)
    }

    /// The median sheet height (layout units), worked out once per layout version.
    private func typicalHeight() -> CGFloat {
        if let cached = typicalSheetHeight, cached.version == layoutVersion { return cached.height }
        let height = ReaderZoomOut.typicalHeight(geometry.frames.map(\.frame.height))
        typicalSheetHeight = (layoutVersion, height)
        return height
    }

    /// (Re)applies the zoom range for the current width. Idempotent; called on every layout pass, before
    /// every pinch and after the ink is loaded, so nothing (restored state, PencilKit) can leave a
    /// narrower range behind. A zoom outside the range is moved into it — the range is never adapted to
    /// the zoom. Returns false while there is no width yet.
    @discardableResult
    private func applyZoomLimits() -> Bool {
        guard source != nil, var limits = zoomLimits() else { return false }
        if let free = correctionFreeZoom { limits.minimum = min(max(limits.minimum, free), limits.maximum) }
        // The book: no further out than the whole sheet in the screen.
        if bookActive, let fit = bookFitZoom() { limits.minimum = min(fit, limits.maximum) }
        fitScale = limits.fit
        if limits.minimum > canvas.maximumZoomScale {
            canvas.maximumZoomScale = limits.maximum
            canvas.minimumZoomScale = limits.minimum
        } else {
            if canvas.minimumZoomScale != limits.minimum { canvas.minimumZoomScale = limits.minimum }
            if canvas.maximumZoomScale != limits.maximum { canvas.maximumZoomScale = limits.maximum }
        }
        // The scroll view creates its pinch recogniser with a non-empty range; the gestures as the facts say.
        applyGestureState()
        let zoom = canvas.zoomScale
        let clamped = min(max(zoom, limits.minimum), limits.maximum)
        if abs(clamped - zoom) > 0.0001 {
            // The range moved under the zoom (an edit changed the typical sheet height, a setting changed): the sheet
            // at the top of the screen stays there, as on a size change. Not under a pinch, which UIKit settles itself.
            let anchor = !bookActive && isPositioned && !canvas.isZooming && !canvas.isZoomBouncing ? viewportAnchor() : nil
            canvas.zoomScale = clamped
            if bookActive, isPositioned, !canvas.isZooming {
                updateContentSize()
                updateInsets()
                setOffsetY(canvas.contentOffset.y)
                syncViews()
            } else if let anchor {
                updateContentSize()
                updateInsets()
                restore(anchor)
                if freeMove { centerColumnIfNarrow() }
                syncViews()
                publishZoom()
            }
        }
        let radius = Self.sheetCornerRadiusOnScreen / limits.fit
        if abs(radius - sheetCornerRadius) > 0.01 {
            sheetCornerRadius = radius
            for view in sheetViews.values {
                view.setCornerRadius(radius)
                if darkPaper { applySheetEdges(to: view) }
            }
        }
        return true
    }

    /// Called on every size change (rotation, split view): the sheet at the top of the viewport stays
    /// there; a zoom at fit width stays at fit width, any other zoom keeps its ratio to fit width.
    private func configureZoom() {
        guard !geometry.frames.isEmpty else { return }
        // The book fits the sheet into the new size.
        if bookActive {
            bookTurner.finishNow()
            showBookSheet(bookSheet)
            return
        }
        let anchor = isPositioned ? viewportAnchor() : nil
        let relative = fitScale > 0 ? canvas.zoomScale / fitScale : 1
        guard applyZoomLimits() else { return }
        let target = abs(relative - 1) < 0.02
            ? fitScale
            : min(max(fitScale * relative, canvas.minimumZoomScale), canvas.maximumZoomScale)
        if abs(canvas.zoomScale - target) > 0.0001 { canvas.zoomScale = target }
        updateContentSize()
        updateInsets()
        if let anchor { restore(anchor) }
        if freeMove { centerColumnIfNarrow() }
        syncViews()
        // A zoom close to fit width snaps to it on a size change.
        if isPositioned { publishZoom() }
    }

    private func updateContentSize() {
        let zoom = canvas.zoomScale
        let size = CGSize(width: ReaderLayoutMetrics.contentWidth * zoom, height: geometry.contentHeight * zoom)
        if abs(canvas.contentSize.width - size.width) > 0.5 || abs(canvas.contentSize.height - size.height) > 0.5 {
            canvas.contentSize = size
        }
    }

    private func updateInsets() {
        guard isViewLoaded else { return }
        let zoom = canvas.zoomScale
        let contentWidth = ReaderLayoutMetrics.contentWidth * zoom
        // Centred while narrower than the view; with "Frei bewegen" a narrow column may move sideways too.
        let horizontal = ReaderFreeMove.horizontalInset(viewWidth: view.bounds.width, columnWidth: contentWidth,
                                                        margin: Self.sideMargin, free: freeMove)
        let chrome = controller?.chromeInsets ?? .zero
        let top = max(Self.topInset, view.safeAreaInsets.top + 40, chrome.top)
        let bottom = max(view.safeAreaInsets.bottom, toolPickerObscuredHeight, chrome.bottom) + Self.bottomMargin
        var insets = UIEdgeInsets(top: top, left: horizontal, bottom: bottom, right: horizontal)
        if bookActive, correctionFocus == nil, let book = bookInsets() { insets = book }
        if let correctionFocus {
            // Locked: any example may stand anywhere on the screen, at the top of the document too. While correcting
            // (pinch and scroll allowed) only as far as the example and a margin reach.
            let room = max(view.bounds.width, view.bounds.height) * 3
            insets = UIEdgeInsets(top: room, left: room, bottom: room, right: room)
            if correctionFreeZoom != nil, correctionAnimation == nil,
               let example = CorrectionStageGeometry.area(focus: correctionFocus, rects: correctionRects(for: correctionFocus))?.area,
               let stage = controller?.correctionStage.plan?.stage {
                let range = CorrectionLayout.scrollRange(example: example, stage: stage, zoom: zoom)
                let origin = contentOrigin, size = canvas.contentSize, bounds = view.bounds.size
                insets = UIEdgeInsets(top: -(range.minY + origin.y), left: -(range.minX + origin.x),
                                      bottom: range.maxY + origin.y + bounds.height - size.height,
                                      right: range.maxX + origin.x + bounds.width - size.width)
            }
        }
        if canvas.contentInset != insets { canvas.contentInset = insets }
        scrubber.trackInsets = UIEdgeInsets(top: top + 8, left: 0, bottom: bottom + 8, right: 0)
    }

    private struct Anchor {
        var sheet: Int
        /// Position of the viewport's top edge within the sheet, 0…1 of its height.
        var fraction: CGFloat
    }

    private func viewportAnchor() -> Anchor? {
        guard !geometry.frames.isEmpty, canvas.zoomScale > 0 else { return nil }
        let topY = (visibleOffset.y + canvas.contentInset.top) / canvas.zoomScale
        let index = geometry.nearestSheet(to: topY)
        let frame = geometry.frames[index].frame
        return Anchor(sheet: index, fraction: frame.height > 0 ? (topY - frame.minY) / frame.height : 0)
    }

    private func restore(_ anchor: Anchor) {
        guard anchor.sheet < geometry.frames.count else { return }
        let frame = geometry.frames[anchor.sheet].frame
        let y = (frame.minY + anchor.fraction * frame.height) * canvas.zoomScale - canvas.contentInset.top
        setOffsetY(y + contentOrigin.y)
    }

    private func setOffsetY(_ y: CGFloat, animated: Bool = false) {
        let minimum = -canvas.contentInset.top
        let maximum = max(minimum, canvas.contentSize.height + canvas.contentInset.bottom - canvas.bounds.height)
        let clamped = min(max(y, minimum), maximum)
        let minimumX = -canvas.contentInset.left
        let maximumX = max(minimumX, canvas.contentSize.width + canvas.contentInset.right - canvas.bounds.width)
        let x = min(max(canvas.contentOffset.x, minimumX), maximumX)
        canvas.setContentOffset(CGPoint(x: x, y: clamped), animated: animated)
    }

    /// Where PencilKit's zoomed content (whose coordinates are the layout coordinates) starts, in the
    /// canvas's bounds coordinates. A plain UIScrollView keeps it at (0, 0); it is measured from the
    /// zoomed content view anyway, so ink and sheets stay together should PencilKit ever place it
    /// differently (for instance centred when it is narrower than the view). Falls back to (0, 0).
    private var contentOrigin: CGPoint {
        let zoom = canvas.zoomScale
        let size = canvas.contentSize
        for subview in canvas.subviews {
            let transform = subview.transform
            guard abs(transform.a - zoom) < 0.0005, abs(transform.d - zoom) < 0.0005,
                  abs(transform.b) < 0.0001, abs(transform.c) < 0.0001 else { continue }
            let frame = subview.frame
            if abs(frame.width - size.width) < 1, abs(frame.height - size.height) < 1 { return frame.origin }
        }
        return .zero
    }

    /// The content offset relative to the layout origin: layout point p is on screen at p · zoom − visibleOffset.
    private var visibleOffset: CGPoint {
        let origin = contentOrigin
        return CGPoint(x: canvas.contentOffset.x - origin.x, y: canvas.contentOffset.y - origin.y)
    }

    /// Puts a column narrower than fit width in the middle of the screen (with "Frei bewegen" it may stand aside).
    private func centerColumnIfNarrow() {
        let width = ReaderLayoutMetrics.contentWidth * canvas.zoomScale
        guard ReaderFreeMove.isNarrow(viewWidth: view.bounds.width, columnWidth: width, margin: Self.sideMargin) else { return }
        let x = ReaderFreeMove.centredOffset(viewWidth: view.bounds.width, columnWidth: width) + contentOrigin.x
        if abs(canvas.contentOffset.x - x) > 0.5 { canvas.setContentOffset(CGPoint(x: x, y: canvas.contentOffset.y), animated: false) }
    }

    private func scrollToSheet(_ index: Int, animated: Bool) {
        guard !geometry.frames.isEmpty else { return }
        // The book shows one sheet: that one, at its fit zoom.
        if bookActive {
            showBookSheet(index)
            return
        }
        let clamped = min(max(index, 0), geometry.frames.count - 1)
        let frame = geometry.frames[clamped].frame
        setOffsetY(frame.minY * canvas.zoomScale - canvas.contentInset.top + contentOrigin.y, animated: animated)
        syncViews()
    }

    // MARK: Following the canvas

    private func canvasDidLayout() {
        // Cheap enough for every frame: a range that collapsed (or never got set) is put back at once.
        if source != nil, canvas.minimumZoomScale >= canvas.maximumZoomScale { applyZoomLimits() }
        syncViews()
    }

    /// Keeps underlay, visible sheets, scrubber, split preview and current page in step with the canvas.
    private func syncViews() {
        guard source != nil, isViewLoaded else { return }
        let zoom = canvas.zoomScale
        let zoomChanged = abs(zoom - lastSyncedZoom) > 0.000_01
        if zoomChanged {
            lastSyncedZoom = zoom
            // Zooming: keep the sheets centred while they are narrower than the view.
            updateInsets()
        }
        // The scroll view sizes its content itself while a pinch is in progress; correct it afterwards.
        if !canvas.isZooming { updateContentSize() }
        let offset = canvas.contentOffset
        let offsetChanged = abs(offset.x - lastSyncedOffset.x) > 0.5 || abs(offset.y - lastSyncedOffset.y) > 0.5
        lastSyncedOffset = offset
        let contentOffset = visibleOffset
        underlay.sync(zoomScale: zoom, contentOffset: contentOffset, contentHeight: geometry.contentHeight)
        overlay.sync(zoomScale: zoom, contentOffset: contentOffset, contentHeight: geometry.contentHeight)
        // Join buttons keep their size on screen.
        if zoomChanged { for view in overlayViews.values { view.updateZoom(zoom) } }
        updateVisibleSheets()
        updateCurrentSheet()
        scrubber.update(fraction: scrollFraction())
        // Only real scrolling or zooming by the user shows the scrubber — not drawing (a touch on the
        // canvas, `isTracking`), not layout passes and not programmatic jumps.
        if offsetChanged || zoomChanged, correctionFocus == nil, canvas.isDragging || canvas.isDecelerating || canvas.isZooming {
            scrubber.reveal()
        }
        if isDivideModeActive || divideDrag != nil { updateDividePreview() } else { updateSplitPreview() }
        updateStickerEditor()
        ruler.refresh()
        noteViewMotion()
        if bookActive {
            if zoomChanged { applyBookScrolling() }
            updateBookCurtain()
        }
        if correctionFocus != nil || correctionBlur.isActive { reportCorrectionFrames() }
    }

    private func updateVisibleSheets() {
        let zoom = max(canvas.zoomScale, 0.01)
        let top = visibleOffset.y / zoom
        let height = canvas.bounds.height / zoom
        let range = geometry.sheets(intersecting: top - height * 0.5, top + height * 1.5)
        let displayScale = max(traitCollection.displayScale, 1)
        var keep = Set<String>()
        // The other page of a spread lies beside the sheet on screen, wherever it is in the document: its views go to
        // the page beside it (ReaderBookMirrorView), all others under and over the canvas.
        let partner = bookPartner
        let arrangement = bookArrangement
        var indices = Array(range)
        if let partner, !range.contains(partner) { indices.append(partner) }
        for index in indices where index < layout.sheets.count {
            let sheet = layout.sheets[index]
            let frame = geometry.frames[index]
            keep.insert(sheet.id)
            if let view = sheetViews[sheet.id] {
                if sheetViewVersions[sheet.id] != layoutVersion {
                    view.configure(kind: sheet.kind, size: frame.size, frame: frame.frame, source: source,
                                   displayScale: displayScale, paperTint: paperTint, dark: darkPaper)
                    sheetViewVersions[sheet.id] = layoutVersion
                }
            } else {
                let view = ReaderSheetView(kind: sheet.kind, size: frame.size, frame: frame.frame, source: source,
                                           displayScale: displayScale, paperTint: paperTint, dark: darkPaper)
                view.setCornerRadius(sheetCornerRadius)
                applySheetEdges(to: view)
                underlay.content.addSubview(view)
                sheetViews[sheet.id] = view
                sheetViewVersions[sheet.id] = layoutVersion
            }
            sheetViews[sheet.id]?.setStickers(sheet.stickers, directory: directory,
                                              hidden: selectedSticker?.sheet == sheet.id ? stickerDrag?.id : nil,
                                              darkTint: darkPaper ? paperTint : nil)
            let version = OverlayVersion(layout: layoutVersion, review: reviewVersion, labels: labelVersion,
                                         mergeButton: showsMergeButton(above: index))
            if let view = overlayViews[sheet.id] {
                if overlayVersions[sheet.id] != version {
                    configureOverlay(view, sheet: sheet, frame: frame, mergeButton: version.mergeButton)
                    overlayVersions[sheet.id] = version
                }
            } else {
                let view = ReaderSheetOverlayView(frame: frame.frame)
                configureOverlay(view, sheet: sheet, frame: frame, mergeButton: version.mergeButton)
                overlay.content.addSubview(view)
                overlayViews[sheet.id] = view
                overlayVersions[sheet.id] = version
            }
            let besides = index == partner
            if let view = sheetViews[sheet.id] {
                let host = besides ? bookMirror.sheets : underlay.content
                if view.superview !== host { host.addSubview(view) }
                // The two pages of a spread meet at the spine with square corners there.
                view.setSpineEdge(arrangement.map { ReaderBook.spineEdge(of: index, in: $0) } ?? .none)
            }
            if let view = overlayViews[sheet.id] {
                let host = besides ? bookMirror.marks : overlay.content
                if view.superview !== host { host.addSubview(view) }
            }
        }
        for (id, view) in sheetViews where !keep.contains(id) {
            view.removeFromSuperview()
            sheetViews[id] = nil
            sheetViewVersions[id] = nil
        }
        for (id, view) in overlayViews where !keep.contains(id) {
            view.removeFromSuperview()
            overlayViews[id] = nil
            overlayVersions[id] = nil
        }
        updateStickerAnimations()
    }

    /// Animated stickers play on the sheets on screen (their layers, below the ink), while "Animierte Sticker
    /// abspielen" is on, Reduce Motion off and the app in front; everywhere else the first frame stands. A sticker
    /// being dragged is hidden on its sheet (the editor shows its picture): its animation pauses meanwhile.
    private func updateStickerAnimations() {
        let zoom = max(canvas.zoomScale, 0.01)
        let top = visibleOffset.y / zoom
        let visible = geometry.sheets(intersecting: top, top + canvas.bounds.height / zoom)
        let enabled = UserDefaults.standard.object(forKey: StickerAnimation.enabledKey) as? Bool ?? true
        let playing = StickerAnimation.playing(layout.sheets, visible: visible, enabled: enabled,
                                               reduceMotion: UIAccessibility.isReduceMotionEnabled,
                                               active: stickerAnimationActive && !isTornDown && source != nil,
                                               hasAnimation: { self.stickerAnimationURL($0) != nil })
        var urls: [URL] = []
        for index in visible where index < layout.sheets.count {
            guard let ids = playing[layout.sheets[index].id] else { continue }
            for sticker in layout.sheets[index].stickers where ids.contains(sticker.id) {
                if let url = stickerAnimationURL(sticker.image), !urls.contains(url) { urls.append(url) }
            }
        }
        let frames = urls.isEmpty && playing.isEmpty ? [:]
            : StickerPageFrames.shared.request(urls) { [weak self] in self?.updateStickerAnimations() }
        for (id, view) in sheetViews {
            var shown: [String: StickerFrames] = [:]
            if let ids = playing[id], let index = visible.first(where: { $0 < layout.sheets.count && layout.sheets[$0].id == id }) {
                for sticker in layout.sheets[index].stickers where ids.contains(sticker.id) {
                    if let url = stickerAnimationURL(sticker.image), let hit = frames[url.path] { shown[sticker.id] = hit }
                }
            }
            view.setStickerFrames(shown)
        }
    }

    /// The animation beside a sticker picture (`<hex>.gif`), nil for a still; looked up once per document.
    private func stickerAnimationURL(_ image: String) -> URL? {
        if let known = stickerAnimationURLs[image] { return known }
        var found: URL?
        if let name = StickerAnimation.name(forPNG: image) {
            let url = ReaderStickerFiles.url(name, in: directory)
            if FileManager.default.fileExists(atPath: url.path) { found = url }
        }
        stickerAnimationURLs[image] = found
        return found
    }

    private func configureOverlay(_ view: ReaderSheetOverlayView, sheet: ReaderSheet, frame: ReaderSheetFrame,
                                  mergeButton: Bool) {
        if view.frame != frame.frame { view.frame = frame.frame }
        view.setMergeButton(mergeButton, zoom: canvas.zoomScale)
        let marks = reviewMarks.filter { $0.sheetID == sheet.id }
        let occupied = marks.isEmpty ? nil : labelObstacles(for: sheet, frame: frame, waitForContent: false)
        view.setReview(ReaderReviewPainter.figures(for: marks, sheetSize: frame.frame.size, occupied: occupied),
                       visible: reviewShown)
    }

    /// What review labels on a sheet should keep off: its ink and its printed content. The printed content
    /// is rendered once per sheet — off the main thread unless `waitForContent`; until it is known only the
    /// ink counts, and the labels are placed again when it arrives.
    private func labelObstacles(for sheet: ReaderSheet, frame: ReaderSheetFrame, waitForContent: Bool) -> ReaderOccupancyGrid {
        var grid = ReaderOccupancyGrid.ink(of: ReaderInkEditor.strokes(of: documentDrawing, intersecting: frame.frame),
                                           sheetFrame: frame.frame)
        if let cached = contentGrids[sheet.id], cached.kind == sheet.kind {
            grid.formUnion(cached.grid)
        } else if waitForContent {
            let content = ReaderSheetPainter(kind: sheet.kind, size: frame.size, source: source)
                .contentGrid(layoutSize: frame.frame.size)
            contentGrids[sheet.id] = (sheet.kind, content)
            grid.formUnion(content)
        } else if !pendingContentGrids.contains(sheet.id) {
            pendingContentGrids.insert(sheet.id)
            let painter = ReaderSheetPainter(kind: sheet.kind, size: frame.size, source: source)
            let layoutSize = frame.frame.size
            let id = sheet.id
            let kind = sheet.kind
            labelQueue.async { [weak self] in
                let content = painter.contentGrid(layoutSize: layoutSize)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.pendingContentGrids.remove(id)
                    guard !self.isTornDown else { return }
                    self.contentGrids[id] = (kind, content)
                    self.labelVersion += 1
                    self.syncViews()
                }
            }
        }
        return grid
    }

    private func updateCurrentSheet() {
        guard isPositioned, !geometry.frames.isEmpty, canvas.zoomScale > 0 else { return }
        let centerY = (visibleOffset.y + canvas.bounds.height / 2) / canvas.zoomScale
        let index = geometry.nearestSheet(to: centerY)
        if index != currentSheet {
            currentSheet = index
            schedulePublish()
        }
    }

    /// Published one run loop turn later: this can run inside a SwiftUI update, where publishing is not allowed.
    private func schedulePublish() {
        guard !isPublishScheduled else { return }
        isPublishScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isPublishScheduled = false
            guard !self.isTornDown, let controller = self.controller else { return }
            let infos = self.layout.sheets.enumerated().map { index, sheet -> ReaderSheetInfo in
                let size = index < self.geometry.frames.count ? self.geometry.frames[index].size : ReaderLayoutMetrics.a4
                return ReaderSheetInfo(id: sheet.id, index: index, isBlank: sheet.isBlank,
                                       aspect: size.width / max(size.height, 1), pdfPageIndex: sheet.pdfPageIndex,
                                       group: sheet.group, template: sheet.pattern?.spec.name)
            }
            controller.publish(sheets: infos)
            let page = self.isPositioned ? self.currentSheet : min(self.targetPage, max(infos.count - 1, 0))
            controller.publish(currentPage: infos.isEmpty ? 0 : page)
            controller.publish(reviewVisible: self.reviewVisible, hasReviewMarks: !self.reviewMarks.isEmpty)
            controller.publish(zoom: self.publishedZoom)
            controller.publish(rulerActive: self.ruler.isVisible)
            controller.placedSketches.update(Set(self.layout.sheets.flatMap { $0.stickers.compactMap(\.sketch) }))
        }
    }

    // MARK: Scrubber

    private func scrollRange() -> (minimum: CGFloat, length: CGFloat) {
        let minimum = -canvas.contentInset.top
        let maximum = canvas.contentSize.height + canvas.contentInset.bottom - canvas.bounds.height
        return (minimum, max(maximum - minimum, 1))
    }

    private func scrollFraction() -> CGFloat {
        let range = scrollRange()
        return min(max((canvas.contentOffset.y - range.minimum) / range.length, 0), 1)
    }

    private func scrub(to fraction: CGFloat) {
        let range = scrollRange()
        setOffsetY(range.minimum + fraction * range.length)
    }

    private func sheetIndex(forScrubFraction fraction: CGFloat) -> Int {
        guard canvas.zoomScale > 0 else { return 0 }
        let range = scrollRange()
        let offset = range.minimum + fraction * range.length
        return geometry.nearestSheet(to: (offset - contentOrigin.y + canvas.bounds.height / 2) / canvas.zoomScale)
    }

    // MARK: Commands

    func goToPage(_ index: Int) {
        targetPage = max(0, index)
        guard isPositioned else { return }
        if bookActive {
            bookTurner.finishNow()
            showBookSheet(index)
            return
        }
        scrollToSheet(index, animated: false)
    }

    func undo() {
        let manager = canvas.documentUndoManager
        if manager.canUndo { manager.undo() }
        scheduleUndoStateUpdate()
    }

    func redo() {
        let manager = canvas.documentUndoManager
        if manager.canRedo { manager.redo() }
        scheduleUndoStateUpdate()
    }

    func chromeInsetsChanged() {
        updateInsets()
    }

    func appearanceChanged() {
        guard isViewLoaded else { return }
        applyBackground()
        applyPaperTint()
    }

    func setFingerDraws(_ value: Bool) {
        fingerDraws = value
        // PencilKit may configure its scrolling for the new policy: let it start from its own setting,
        // then put the two-finger override (split mode, ruler) back on top.
        if let base = basePanMinimumTouches {
            basePanMinimumTouches = nil
            canvas.panGestureRecognizer.minimumNumberOfTouches = base
        }
        canvas.drawingPolicy = value ? .anyInput : .pencilOnly
        applyGestureState()
    }

    func setToolPickerVisible(_ value: Bool) {
        toolPickerVisible = value
        // The ruler stays: the app's own pen bar switches it (ReaderController.rulerActive).
        toolPicker.setVisible(value, forFirstResponder: canvas)
        // The system bar handles the Pencil's double tap and squeeze itself while it is shown.
        pencilInteraction.isEnabled = !value
        if value { focusCanvas(force: true) }
    }

    private var canEditStructure: Bool { source != nil && !isReadOnly && !geometry.frames.isEmpty }

    func addBlankPage(after index: Int?) {
        guard canEditStructure else { return }
        let after = min(max(index ?? currentSheet, -1), layout.sheets.count - 1)
        var size = ReaderLayoutMetrics.a4
        var fill = ReaderColor.white
        if after >= 0 {
            let sheet = layout.sheets[after]
            let frame = geometry.frames[after]
            // The format of the sheet before it: its page, or a blank sheet's own size before room was
            // inserted or it was divided.
            size = sheet.formatSize(pageSize: { self.pageSize($0) })
            fill = painter(for: after, stickers: false).dominantColor(ofRowAbove: frame.size.height)
        }
        let (result, newIndex) = ReaderStructure.insertBlank(layout: layout, drawing: documentDrawing,
                                                             geometry: geometry, after: after, size: size, fill: fill)
        applyStructure(result, actionName: tr("Leere Seite einfügen"))
        scrollToSheet(newIndex, animated: false)
    }

    func addTemplatePage(after index: Int?, spec: TemplateSpec, matchFormat: Bool) {
        guard canEditStructure else { return }
        let after = min(max(index ?? currentSheet, -1), layout.sheets.count - 1)
        var size = CGSize(width: spec.pointSize.width, height: spec.pointSize.height)
        if matchFormat, after >= 0 {
            size = layout.sheets[after].formatSize(pageSize: { self.pageSize($0) })
        }
        let pattern = ReaderPattern(spec: spec, top: 0, pageHeight: size.height)
        let (result, newIndex) = ReaderStructure.insertBlank(layout: layout, drawing: documentDrawing, geometry: geometry,
                                                             after: after, size: size, fill: spec.paper, pattern: pattern)
        applyStructure(result, actionName: tr("Seite aus Vorlage einfügen"))
        scrollToSheet(newIndex, animated: false)
    }

    func insertPictureSheets(_ pictures: [(png: URL, size: CGSize, picture: CGRect)], after index: Int?) -> Int {
        guard canEditStructure, geometry.frames.count == layout.sheets.count else { return 0 }
        let after = min(max(index ?? currentSheet, -1), layout.sheets.count - 1)
        var sheets: [ReaderSheet] = []
        var height: CGFloat = 0
        for picture in pictures {
            // All or nothing: one page that cannot be stored and none goes in (the scan is kept, ScanFinish.insert).
            guard picture.size.width > 0, picture.size.height > 0, let stored = storeStickerPicture(at: picture.png) else { return 0 }
            let unit = Double(picture.size.width)
            var sheet = ReaderSheet(id: UUID().uuidString, kind: .blank(size: picture.size, fill: .white))
            sheet.stickers = [ReaderSticker(id: UUID().uuidString, image: stored.name, x: Double(picture.picture.midX) / unit,
                                            y: Double(picture.picture.midY) / unit, width: Double(picture.picture.width) / unit,
                                            height: Double(picture.picture.height) / unit)]
            sheets.append(sheet)
            height += picture.size.height * ReaderLayoutMetrics.contentWidth / picture.size.width + ReaderLayoutMetrics.sheetGap
        }
        guard !sheets.isEmpty else { return 0 }
        // As insertBlank, for all of them at once: the ink below moves down by their height.
        var changed = layout
        let position = after + 1
        changed.sheets.insert(contentsOf: sheets, at: position)
        let threshold = position == 0 ? -CGFloat.greatestFiniteMagnitude : geometry.frames[position - 1].frame.maxY + ReaderLayoutMetrics.sheetGap / 2
        let drawing = ReaderInkEditor.shiftingStrokes(of: documentDrawing, centeredAtOrBelow: threshold, by: height)
        applyStructure(ReaderStructure.Result(layout: changed, drawing: drawing), actionName: sheets.count == 1 ? tr("Seite einfügen") : tr("Seiten einfügen"))
        scrollToSheet(position, animated: false)
        return sheets.count
    }

    func deleteSheet(at index: Int) {
        guard canEditStructure,
              let result = ReaderStructure.deleteBlank(layout: layout, drawing: documentDrawing, geometry: geometry, at: index)
        else { return }
        applyStructure(result, actionName: tr("Seite löschen"))
    }

    func moveSheets(_ ids: [String], to target: ReaderReorder.Target) {
        guard canEditStructure,
              let result = ReaderStructure.moveSheets(layout: layout, drawing: documentDrawing, geometry: geometry,
                                                      ids: Set(ids), to: target) else { return }
        // The sheet at the top of the screen stays there, wherever it went.
        let anchor = viewportAnchor()
        let anchorID = anchor.flatMap { $0.sheet < layout.sheets.count ? layout.sheets[$0.sheet].id : nil }
        applyStructure(result, actionName: tr("Seiten verschieben"))
        // The book keeps its sheet wherever it went (setDocument).
        if !bookActive, var anchor, let anchorID, let index = layout.sheets.firstIndex(where: { $0.id == anchorID }) {
            anchor.sheet = index
            restore(anchor)
            syncViews()
        }
    }

    func exportSheets(_ ids: [String], documentName: String) async -> URL? {
        guard source != nil, !layout.sheets.isEmpty else { return nil }
        let chosen = Set(ids)
        let numbers = layout.sheets.indices.filter { chosen.contains(layout.sheets[$0].id) }.map { $0 + 1 }
        guard !numbers.isEmpty else { return nil }
        // The export reads the files: everything on screen goes there first.
        flush()
        let original = pdfURL, directory = self.directory
        let name = ReaderPageNames.exportFileName(document: documentName, numbers: numbers)
        return await Task.detached(priority: .userInitiated) { () -> URL? in
            let folder = ReaderSheetExport.newFolder()
            let url = folder.appendingPathComponent(name)
            do {
                try PDFExport.writeAnnotatedPDF(original: original, directory: directory, to: url, sheetIDs: chosen)
                return url
            } catch {
                try? FileManager.default.removeItem(at: folder)
                return nil
            }
        }.value
    }

    /// The sheet as it is exported: with its stickers unless `stickers` is false.
    private func painter(for index: Int, stickers: Bool = true) -> ReaderSheetPainter {
        stickers ? ReaderSheetPainter(sheet: layout.sheets[index], size: geometry.frames[index].size, source: source, directory: directory)
            : ReaderSheetPainter(kind: layout.sheets[index].kind, size: geometry.frames[index].size, source: source)
    }

    // MARK: Structural edits and undo

    private var documentState: DocumentState {
        DocumentState(layout: layout, drawing: documentDrawing, marks: reviewMarks, regions: correctionRegions)
    }

    /// Applies a new layout + drawing as one undoable step; review marks follow the edit like the ink (into
    /// the part they lie on when a sheet is divided, back when parts are joined), and marks of a deleted
    /// sheet go with it (undo brings them back).
    private func applyStructure(_ result: ReaderStructure.Result, actionName: String) {
        let sheetIDs = Set(result.layout.sheets.map(\.id))
        let marks = reviewMarks.map { $0.following(result) }.filter { sheetIDs.contains($0.sheetID) }
        // The correction mode's regions take the same path (CorrectionEdit), growing with room made inside them.
        let edit = CorrectionEdit(result)
        let regions = correctionRegions.map { $0.following(edit) }.filter { sheetIDs.contains($0.sheetID) }
        apply(DocumentState(layout: result.layout, drawing: result.drawing, marks: marks, regions: regions), drawingChanged: true,
              actionName: actionName)
    }

    /// One undoable step. `drawingChanged` false: the ink is not handed to the canvas again (review marks),
    /// which would make PencilKit redraw it.
    private func apply(_ state: DocumentState, drawingChanged: Bool, actionName: String) {
        let before = documentState
        setDocument(state, drawingChanged: drawingChanged)
        registerStructureUndo(restoring: before, reapplying: state, drawingChanged: drawingChanged, actionName: actionName)
        saveChanges(from: before, to: state, drawingChanged: drawingChanged)
    }

    /// The ink is still the given one: same number of strokes in the same place.
    private func inkMatches(_ drawing: PKDrawing) -> Bool {
        let current = documentDrawing
        guard current.strokes.count == drawing.strokes.count else { return false }
        let a = current.bounds, b = drawing.bounds
        if a.isNull || b.isNull { return a.isNull == b.isNull }
        return abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.maxX - b.maxX) < 1 && abs(a.maxY - b.maxY) < 1
    }

    /// Registers the inverse of a structural change; undoing registers the redo the same way.
    private func registerStructureUndo(restoring old: DocumentState, reapplying new: DocumentState,
                                       drawingChanged: Bool, actionName: String) {
        let manager = canvas.documentUndoManager
        manager.registerUndo(withTarget: self) { target in
            // The step carries the whole ink as it was before. It may only be put back while the ink is
            // still the one this step left: if anything was written since whose own undo entry is gone
            // (PencilKit drops its entries when a drawing is assigned), putting it back would wipe that.
            guard !drawingChanged || target.inkMatches(new.drawing) else {
                target.showNotice(tr("Dieser Schritt lässt sich nicht mehr zurücknehmen: seither wurde geschrieben."))
                return
            }
            // The correction mode's regions belong to the rounds in feedback.json, which undo does not touch: only
            // where this step moved them goes back; regions a review added stay (CorrectionRegionUndo).
            var restored = old
            restored.regions = CorrectionRegionUndo.restore(current: target.correctionRegions, after: new.regions, before: old.regions)
            var reapply = new
            reapply.regions = target.correctionRegions
            let current = target.documentState
            target.setDocument(restored, drawingChanged: drawingChanged)
            target.registerStructureUndo(restoring: reapply, reapplying: restored, drawingChanged: drawingChanged, actionName: actionName)
            target.saveChanges(from: current, to: restored, drawingChanged: drawingChanged)
        }
        manager.setActionName(actionName)
        ownUndoNames.insert(actionName)
        scheduleUndoStateUpdate()
    }

    /// Layout and ink are written right away (not throttled); the review file only if the marks changed.
    private func saveChanges(from old: DocumentState, to new: DocumentState, drawingChanged: Bool) {
        if drawingChanged || old.layout != new.layout {
            needsSave = true
            save(synchronously: false)
        }
        if old.marks != new.marks || old.regions != new.regions { saveReview() }
    }

    private func setDocument(_ state: DocumentState, drawingChanged: Bool) {
        // The book's sheet, by its ID: it stays the one shown wherever sheets are inserted, deleted or moved (undo too).
        // Only when the sheets changed: a zoom into the sheet stays through marks and ink.
        let bookID = bookActive && bookSheet >= 0 && bookSheet < layout.sheets.count ? layout.sheets[bookSheet].id : nil
        let bookSize = bookActive ? bookShownRect?.size : nil
        let sheetsChanged = bookActive && layout.sheets.map(\.id) != state.layout.sheets.map(\.id)
        layout = state.layout
        geometry = ReaderGeometry(layout: state.layout, pageSize: { [pageSizes] index in
            index >= 0 && index < pageSizes.count ? pageSizes[index] : ReaderLayoutMetrics.a4
        })
        layoutVersion += 1
        revision += 1
        if drawingChanged {
            pendingDrawing = nil
            assignDrawing(state.drawing)
        }
        if state.marks != reviewMarks {
            reviewMarks = state.marks
            reviewVersion += 1
        }
        let regionsChanged = state.regions != correctionRegions
        if regionsChanged { correctionRegions = state.regions }
        updateContentSize()
        updateInsets()
        // The offset stays: what is above the edit stays where it is on screen (clamped if the
        // document got shorter).
        setOffsetY(canvas.contentOffset.y)
        // Other sheet heights can narrow the zoom range ("Weitestes Herauszoomen"): applied now, the sheet at the top
        // of the screen kept in place.
        applyZoomLimits()
        syncViews()
        if bookActive {
            let index = layout.sheets.firstIndex { $0.id == bookID } ?? bookSheet
            let shownBefore = bookSheet
            // Its spread (two pages side by side) as it is now, to see whether its size changed.
            bookSheet = min(max(index, 0), max(geometry.frames.count - 1, 0))
            if sheetsChanged || index != shownBefore || bookShownRect?.size != bookSize {
                // A turn under way showed the sheets as they were.
                if sheetsChanged { bookTurner.finishNow() }
                showBookSheet(index)
            } else {
                // The pictures of the pages (stickers, sheets edited) and the other page's ink follow.
                updateBookMirrorInk(urgent: false)
                scheduleBookPrefetch()
            }
        }
        schedulePublish()
        if regionsChanged { controller?.correctionStage.regionsChanged(Set(correctionRegions.map(\.id))) }
        // The lock follows the example (room made in it, undo); while correcting a pinch's zoom stays unless the regions moved.
        if correctionFocus != nil, regionsChanged || correctionFreeZoom == nil {
            correctionLock.relock()
            applyCorrectionLock(animated: true)
        }
    }

    // MARK: Saving

    /// Every change reaches disk at most `saveDelay` after it happened: the first unsaved change starts
    /// the timer and later ones ride along (continuous writing does not postpone the save). Common run
    /// loop modes, so it also fires while a scroll is tracked; encoding and writing happen off the main thread.
    private func scheduleSave() {
        needsSave = true
        guard !isSaveScheduled else { return }
        isSaveScheduled = true
        perform(#selector(performScheduledSave), with: nil, afterDelay: Self.saveDelay, inModes: [.common])
    }

    @objc private func performScheduledSave() {
        isSaveScheduled = false
        save(synchronously: false)
    }

    private func save(synchronously: Bool) {
        guard needsSave, !isReadOnly, let storage, let source else { return }
        needsSave = false
        let layout = self.layout
        let drawing = documentDrawing
        if synchronously {
            saveEnded(storage.writeNow(layout: layout, drawing: drawing, pageCount: source.pageCount, pageSizes: pageSizes),
                      storage: storage)
        } else {
            storage.writeLater(layout: layout, drawing: drawing, pageCount: source.pageCount, pageSizes: pageSizes) { [weak self] ok in
                self?.saveEnded(ok, storage: storage)
            }
        }
        reportChange()
    }

    private var saveFailureLabel: UILabel?

    /// A write that failed is never silent: it is said on screen until one succeeds, and tried again
    /// every few seconds (the ink itself was put into a file of its own meanwhile, see ReaderStorage).
    private func saveEnded(_ ok: Bool, storage: ReaderStorage) {
        guard storage === self.storage, !isTornDown else { return }
        if ok {
            saveFailureLabel?.removeFromSuperview()
            saveFailureLabel = nil
            return
        }
        needsSave = true
        if !isSaveScheduled {
            isSaveScheduled = true
            perform(#selector(performScheduledSave), with: nil, afterDelay: 3, inModes: [.common])
        }
        guard saveFailureLabel == nil else { return }
        let reason = (try? String(contentsOf: ReaderStorage.failureURL(in: storage.directory), encoding: .utf8)) ?? ""
        let label = makeLabel(tr("Die Notizen konnten nicht gespeichert werden. Die App versucht es weiter – bitte nicht schließen.")
                              + (reason.isEmpty ? "" : "\n\(reason.prefix(300))"))
        label.font = UIFont.preferredFont(forTextStyle: .footnote)
        label.textColor = .white
        label.backgroundColor = UIColor(red: 0.75, green: 0.1, blue: 0.1, alpha: 0.95)
        label.layer.cornerRadius = 10
        label.layer.masksToBounds = true
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: Self.topInset + 8),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
        ])
        saveFailureLabel = label
    }

    /// Writes all unsaved changes now; returns when they are on disk.
    func flush() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(performScheduledSave), object: nil)
        isSaveScheduled = false
        save(synchronously: true)
        storage?.waitForPendingWrites()
        sendPendingChangeReport()
    }

    // MARK: Telling the app about changes

    /// The first change goes out at once (a sync that is running sees it), further ones at most every
    /// `changeReportInterval` (the end of a burst of writing is reported too); see `onChange`.
    private func reportChange() {
        guard !isChangeReportScheduled else { return }
        let elapsed = Date().timeIntervalSince(lastChangeReport)
        if elapsed >= Self.changeReportInterval {
            lastChangeReport = Date()
            controller?.onChange?()
        } else {
            isChangeReportScheduled = true
            perform(#selector(sendScheduledChangeReport), with: nil,
                    afterDelay: max(0.05, Self.changeReportInterval - elapsed), inModes: [.common])
        }
    }

    @objc private func sendScheduledChangeReport() {
        isChangeReportScheduled = false
        lastChangeReport = Date()
        controller?.onChange?()
    }

    private func sendPendingChangeReport() {
        guard isChangeReportScheduled else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(sendScheduledChangeReport), object: nil)
        sendScheduledChangeReport()
    }

    // MARK: Undo state

    @objc private func undoManagerDidChange(_ notification: Notification) {
        scheduleUndoStateUpdate()
    }

    /// What undo or redo brings back is never taken for a scribble just drawn.
    @objc private func undoManagerWillChange(_ notification: Notification) {
        scribbleStrokeBegan = nil
        scribbleEpoch += 1
        shapeHold.disarm()
    }

    /// Deferred: PencilKit's undo group for a stroke closes at the end of the run loop turn.
    private func scheduleUndoStateUpdate() {
        guard !isUndoUpdateScheduled else { return }
        isUndoUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isUndoUpdateScheduled = false
            let manager = self.canvas.documentUndoManager
            self.controller?.publish(canUndo: manager.canUndo, canRedo: manager.canRedo)
        }
    }

    // MARK: Focus / tool picker

    /// The canvas has to be first responder for the tool picker to show (and for system undo).
    /// Without `force` the focus is not taken away from a text field.
    private func focusCanvas(force: Bool) {
        guard !isTornDown, source != nil, canvas.window != nil else { return }
        if canvas.isFirstResponder { return }
        if !force, ReaderFirstResponder.isTextInputActive() { return }
        toolPicker.setVisible(toolPickerVisible, forFirstResponder: canvas)
        canvas.becomeFirstResponder()
    }

    /// The docked tool picker covers the bottom; keep the last sheet scrollable above it.
    private func updateToolPickerObscuredHeight() {
        var height: CGFloat = 0
        if toolPicker.isVisible {
            let obscured = toolPicker.frameObscured(in: view)
            if !obscured.isNull, obscured.height > 0 {
                height = max(0, view.bounds.maxY - obscured.minY)
            }
        }
        if height != toolPickerObscuredHeight {
            toolPickerObscuredHeight = height
            updateInsets()
            // The book's sheet fits into what the pen bar leaves free.
            if bookActive { showBookSheet(bookSheet) }
        }
    }

    // MARK: Split mode

    func setSplitMode(_ on: Bool) {
        guard on != isSplitModeActive else { return }
        if on, !canEditStructure {
            DispatchQueue.main.async { [weak self] in self?.controller?.splitModeEnded() }
            return
        }
        if on, isDivideModeActive { endDivideMode() }
        isSplitModeActive = on
        if on {
            // The ruler would take the fingers the split gesture and two-finger scrolling need.
            dismissRuler()
            // No drawing; one finger or the Pencil cuts, two fingers still scroll and zoom.
            applyGestureState()
            let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(handleSplit(_:)))
            recognizer.minimumPressDuration = 0.05
            recognizer.allowableMovement = .greatestFiniteMagnitude
            recognizer.delegate = self
            canvas.addGestureRecognizer(recognizer)
            splitRecognizer = recognizer
        } else {
            if let splitRecognizer { canvas.removeGestureRecognizer(splitRecognizer) }
            splitRecognizer = nil
            applyGestureState()
            splitDrag = nil
            splitOverlay.preview = nil
        }
        // The buttons that join parts are hidden in the mode.
        syncViews()
    }

    private func endSplitMode() {
        setSplitMode(false)
        DispatchQueue.main.async { [weak self] in self?.controller?.splitModeEnded() }
    }

    @objc private func handleSplit(_ recognizer: UILongPressGestureRecognizer) {
        let zoom = max(canvas.zoomScale, 0.01)
        // In the canvas's bounds coordinates, i.e. zoomed content coordinates.
        let location = recognizer.location(in: canvas)
        let y = (location.y - contentOrigin.y) / zoom
        switch recognizer.state {
        case .began:
            beginSplit(atLayoutY: y)
        case .changed:
            if recognizer.numberOfTouches > 1 {
                // A second finger: the user wants to scroll or zoom, not to cut.
                splitDrag = nil
                updateSplitPreview()
                return
            }
            splitDrag?.currentY = y
            updateSplitPreview()
        case .ended:
            splitDrag?.currentY = y
            commitSplit()
        default:
            splitDrag = nil
            updateSplitPreview()
        }
    }

    private func beginSplit(atLayoutY y: CGFloat) {
        guard let index = geometry.sheet(containing: y), index < layout.sheets.count else {
            splitDrag = nil
            return
        }
        let frame = geometry.frames[index]
        let yInSheet = (y - frame.frame.minY) / frame.scale
        if case let .page(_, segments) = layout.sheets[index].kind {
            var offset: CGFloat = 0
            for (position, segment) in segments.enumerated() {
                let height = segment.height
                if case let .space(spaceHeight, fill) = segment, yInSheet >= offset, yInSheet <= offset + height {
                    splitDrag = SplitDrag(sheet: index, mode: .resize(segment: position, originalHeight: spaceHeight),
                                          lineY: frame.frame.minY + offset * frame.scale, startY: y, currentY: y, fill: fill)
                    updateSplitPreview()
                    return
                }
                offset += height
            }
        }
        let fill = painter(for: index, stickers: false).dominantColor(ofRowAbove: yInSheet)
        splitDrag = SplitDrag(sheet: index, mode: .insert, lineY: y, startY: y, currentY: y, fill: fill)
        updateSplitPreview()
    }

    private func updateSplitPreview() {
        guard let drag = splitDrag, drag.sheet < geometry.frames.count else {
            if splitOverlay.preview != nil { splitOverlay.preview = nil }
            return
        }
        let zoom = canvas.zoomScale
        let offset = visibleOffset
        let frame = geometry.frames[drag.sheet]
        let sheetRect = CGRect(x: frame.frame.minX * zoom - offset.x, y: frame.frame.minY * zoom - offset.y,
                               width: frame.frame.width * zoom, height: frame.frame.height * zoom)
        let delta = drag.currentY - drag.startY
        let band: CGFloat
        let tooSmall: Bool
        switch drag.mode {
        case .insert:
            band = max(delta, 0)
            tooSmall = band < Self.minimumSplitHeight
        case let .resize(segment, originalHeight):
            // Room that is all a part of a divided page holds keeps the part's minimum height.
            let floor = isOnlySegment(segment, ofSheet: drag.sheet) ? ReaderStructure.minimumPartHeight : 0
            band = max(originalHeight * frame.scale + delta, floor)
            tooSmall = abs(delta) < 4
        }
        splitOverlay.preview = ReaderSplitOverlayView.Preview(sheetRect: sheetRect, cutY: drag.lineY * zoom - offset.y,
                                                              bandHeight: band * zoom, fill: drag.fill.uiColor,
                                                              isTooSmall: tooSmall)
    }

    /// Whether room `segment` is all that sheet `index` (then a part of a divided page) holds.
    private func isOnlySegment(_ segment: Int, ofSheet index: Int) -> Bool {
        guard index < layout.sheets.count, case let .page(_, segments) = layout.sheets[index].kind else { return false }
        return !segments.indices.contains { $0 != segment && segments[$0].height > 0.01 }
    }

    private func commitSplit() {
        guard let drag = splitDrag, drag.sheet < geometry.frames.count else {
            splitDrag = nil
            updateSplitPreview()
            return
        }
        splitDrag = nil
        splitOverlay.preview = nil
        let frame = geometry.frames[drag.sheet]
        let delta = drag.currentY - drag.startY
        switch drag.mode {
        case .insert:
            guard delta >= Self.minimumSplitHeight else { return }
            let result = ReaderStructure.insertSpace(layout: layout, drawing: documentDrawing, geometry: geometry,
                                                     sheet: drag.sheet,
                                                     at: (drag.lineY - frame.frame.minY) / frame.scale,
                                                     height: (delta / frame.scale).rounded(),
                                                     fill: drag.fill)
            applyStructure(result, actionName: tr("Platz einfügen"))
        case let .resize(segment, originalHeight):
            guard abs(delta) >= 4 else { return }
            let newHeight = max(0, originalHeight + delta / frame.scale)
            let result = ReaderStructure.resizeSpace(layout: layout, drawing: documentDrawing, geometry: geometry,
                                                     sheet: drag.sheet, segment: segment,
                                                     to: newHeight < 2 ? 0 : newHeight.rounded())
            applyStructure(result, actionName: tr("Platz ändern"))
        }
        endSplitMode()
    }

    // MARK: Dividing sheets ("Seite trennen")

    func setDivideMode(_ on: Bool) {
        guard on != isDivideModeActive else { return }
        if on, !canEditStructure {
            DispatchQueue.main.async { [weak self] in self?.controller?.breakModeEnded() }
            return
        }
        if on, isSplitModeActive { endSplitMode() }
        isDivideModeActive = on
        if on {
            // As in split mode: the ruler would take the touches, the Pencil must not draw, two fingers scroll.
            dismissRuler()
            applyGestureState()
            let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(handleDivide(_:)))
            // Begins on touch-down, so even the shortest tap counts; a second finger hands over to scrolling.
            recognizer.minimumPressDuration = 0
            recognizer.allowableMovement = .greatestFiniteMagnitude
            recognizer.delegate = self
            canvas.addGestureRecognizer(recognizer)
            divideRecognizer = recognizer
        } else {
            if let divideRecognizer { canvas.removeGestureRecognizer(divideRecognizer) }
            divideRecognizer = nil
            applyGestureState()
            divideDrag = nil
            splitOverlay.preview = nil
        }
        // The buttons that join parts are hidden in the mode.
        syncViews()
    }

    private func endDivideMode() {
        setDivideMode(false)
        DispatchQueue.main.async { [weak self] in self?.controller?.breakModeEnded() }
    }

    @objc private func handleDivide(_ recognizer: UILongPressGestureRecognizer) {
        let zoom = max(canvas.zoomScale, 0.01)
        let y = (recognizer.location(in: canvas).y - contentOrigin.y) / zoom
        switch recognizer.state {
        case .began:
            // One finger must not scroll here, whatever PencilKit did to the pan meanwhile (the line would not
            // stay under the finger). See allowsCanvasGesture.
            applyGestureState()
            if let index = geometry.sheet(containing: y), index < layout.sheets.count {
                divideDrag = DivideDrag(sheet: index, y: y)
            } else {
                divideDrag = nil
            }
            updateDividePreview()
        case .changed:
            if recognizer.numberOfTouches > 1 {
                // A second finger: the user scrolls or zooms.
                cancelDivide()
                return
            }
            divideDrag?.y = y
            updateDividePreview()
        case .ended:
            divideDrag?.y = y
            commitDivide()
        default:
            cancelDivide()
        }
    }

    private func cancelDivide() {
        divideDrag = nil
        updateDividePreview()
    }

    /// Where the touch divides its sheet (layout units from the sheet's top): at the touch, but leaving both
    /// parts at least `ReaderStructure.minimumPartHeight` high; nil if the sheet is too low to be divided.
    private func dividePosition(for drag: DivideDrag) -> CGFloat? {
        guard drag.sheet < geometry.frames.count else { return nil }
        let frame = geometry.frames[drag.sheet].frame
        let minimum = ReaderStructure.minimumPartHeight
        guard frame.height >= 2 * minimum else { return nil }
        return min(max(drag.y - frame.minY, minimum), frame.height - minimum)
    }

    private func updateDividePreview() {
        guard let drag = divideDrag, drag.sheet < geometry.frames.count else {
            if splitOverlay.preview != nil { splitOverlay.preview = nil }
            return
        }
        let zoom = canvas.zoomScale
        let offset = visibleOffset
        let frame = geometry.frames[drag.sheet].frame
        let position = dividePosition(for: drag)
        let y = frame.minY + (position ?? min(max(drag.y - frame.minY, 0), frame.height))
        let sheetRect = CGRect(x: frame.minX * zoom - offset.x, y: frame.minY * zoom - offset.y,
                               width: frame.width * zoom, height: frame.height * zoom)
        splitOverlay.preview = ReaderSplitOverlayView.Preview(sheetRect: sheetRect, cutY: y * zoom - offset.y,
                                                              bandHeight: 0, fill: .white, isTooSmall: position == nil,
                                                              style: .divide)
    }

    /// Divides the sheet where the touch was lifted, as one undoable step (saved at once); then the mode
    /// ends. A touch outside the sheets or on a sheet too low to be divided changes nothing (the mode stays).
    private func commitDivide() {
        guard let drag = divideDrag, drag.sheet < layout.sheets.count, drag.sheet < geometry.frames.count else {
            cancelDivide()
            return
        }
        divideDrag = nil
        splitOverlay.preview = nil
        let frame = geometry.frames[drag.sheet]
        guard let position = dividePosition(for: drag), frame.scale > 0,
              let (result, _) = ReaderStructure.splitSheet(layout: layout, drawing: documentDrawing, geometry: geometry,
                                                           sheet: drag.sheet, at: (position / frame.scale).rounded())
        else { return }
        applyStructure(result, actionName: tr("Seite trennen"))
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        endDivideMode()
    }

    // MARK: Joining parts

    /// The join buttons are shown and work outside the modes, on documents that can be changed.
    /// Not zoomed out beyond the old limit either: there the button (fixed in size on screen) would cover the sheets.
    private var isMergeActive: Bool {
        // In the book the gaps between the sheets lie under the curtain.
        !isSplitModeActive && !isDivideModeActive && canEditStructure && !bookActive
            && canvas.zoomScale >= fitScale * ReaderZoomOut.relativeToFit - 0.0001
    }

    /// Whether sheet `index` shows the button that joins it with the part right above it.
    private func showsMergeButton(above index: Int) -> Bool {
        isMergeActive && index > 0 && ReaderStructure.canMerge(layout, upper: index - 1)
    }

    /// The middle of the gap above sheet `index`, where its join button is (layout coordinates).
    private func mergeButtonCenter(above index: Int) -> CGPoint {
        let frame = geometry.frames[index].frame
        return CGPoint(x: frame.midX, y: frame.minY - ReaderLayoutMetrics.sheetGap / 2)
    }

    /// Where the join button above sheet `index` takes touches, in document layout coordinates.
    private func mergeZone(above index: Int) -> CGRect {
        let zoom = max(canvas.zoomScale, 0.01)
        let size = ReaderSheetOverlayView.mergeButtonTouchSize
        let center = mergeButtonCenter(above: index)
        return CGRect(x: center.x - size.width / 2 / zoom, y: center.y - size.height / 2 / zoom,
                      width: size.width / zoom, height: size.height / zoom)
    }

    /// The sheet whose join button (in the gap above it) is under `location` (canvas coordinates).
    private func mergeTarget(at location: CGPoint) -> Int? {
        guard isMergeActive, !geometry.frames.isEmpty else { return nil }
        let zoom = max(canvas.zoomScale, 0.01)
        let origin = contentOrigin
        let point = CGPoint(x: (location.x - origin.x) / zoom, y: (location.y - origin.y) / zoom)
        let reach = ReaderSheetOverlayView.mergeButtonTouchSize.height / zoom + ReaderLayoutMetrics.sheetGap
        for index in geometry.sheets(intersecting: point.y - reach, point.y + reach)
        where index > 0 && index < layout.sheets.count && index < geometry.frames.count {
            if showsMergeButton(above: index), mergeZone(above: index).contains(point) { return index }
        }
        return nil
    }

    /// A touch landed on a join button: from now on nothing is drawn under it (a tap must not leave a dot).
    private func mergeTouchBegan(_ touch: UITouch) {
        applyGestureState()
        if let index = mergeTarget(at: touch.location(in: canvas)) {
            mergeTouch = (documentDrawing.strokes.count, mergeZone(above: index))
        } else {
            mergeTouch = nil
        }
    }

    private func mergeTouchEnded() {
        // A join still pending in this turn looks at it first; by the next turn UIKit has let go of the touch,
        // and the facts give drawing back.
        let touch = mergeTouch
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.applyGestureState()
            guard let touch, self.mergeTouch.map({ $0.zone == touch.zone && $0.strokeCount == touch.strokeCount }) ?? false else { return }
            self.discardDot(beganBy: touch)
            self.mergeTouch = nil
        }
    }

    /// Takes back a stroke PencilKit laid down on a join button although the touch belonged to the button (it
    /// can begin a stroke before the button's recognisers see the touch): exactly one new, small stroke inside
    /// the button's area since the touch began. Not an undo step of its own; PencilKit's entry for it stays
    /// on the undo stack and does nothing when reached.
    private func discardDot(beganBy touch: (strokeCount: Int, zone: CGRect)) {
        let drawing = documentDrawing
        guard pendingDrawing == nil, drawing.strokes.count == touch.strokeCount + 1, let dot = drawing.strokes.last else { return }
        let bounds = dot.renderBounds
        guard !bounds.isNull, touch.zone.insetBy(dx: -4, dy: -4).contains(bounds) else { return }
        var cleaned = drawing
        cleaned.strokes.removeLast()
        assignDrawing(cleaned)
        revision += 1
        scheduleSave()
    }

    /// Joins the two parts the tapped button stands between, as one undoable step (saved at once).
    @objc private func handleMergeTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, let index = mergeTarget(at: recognizer.location(in: canvas)) else { return }
        let upperID = layout.sheets[index - 1].id
        let lowerID = layout.sheets[index].id
        let touch = mergeTouch
        // In the next turn, when PencilKit is done with the touch: a dot it may have left goes first.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let touch {
                self.discardDot(beganBy: touch)
                self.mergeTouch = nil
            }
            guard self.isMergeActive,
                  let upper = self.layout.sheets.firstIndex(where: { $0.id == upperID }),
                  upper + 1 < self.layout.sheets.count, self.layout.sheets[upper + 1].id == lowerID,
                  let result = ReaderStructure.mergeSheets(layout: self.layout, drawing: self.documentDrawing,
                                                           geometry: self.geometry, upper: upper) else { return }
            self.applyStructure(result, actionName: tr("Seiten zusammenfügen"))
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    /// Asked before the canvas's scrolling, zooming or drawing begins: no drawing from a touch on a join
    /// button; no scrolling or zooming while the Pencil touches the screen (a finger that was down already
    /// would move the page under the stroke; ReaderPalm.swift); and in the divide mode no scrolling under a
    /// one-finger touch (two fingers still scroll there). Only facts that are true right now count — a
    /// recogniser that no longer tracks a touch, or a Pencil touch that has ended, holds nothing back.
    private func allowsCanvasGesture(_ gesture: UIGestureRecognizer) -> Bool {
        let isPan = gesture === canvas.panGestureRecognizer
        let isPinch = gesture === canvas.pinchGestureRecognizer
        let isDrawing = gesture === canvas.drawingGestureRecognizer
        guard isPan || isPinch || isDrawing else { return true }
        if isDrawing { return penMayBegin(at: gesture.location(in: view)) }
        if !palmGuard.allowsScrolling() { return false }
        // Locked onto an example in the correction mode; while correcting, pinch and scroll stay within it.
        if !correctionLock.allowsGestures(animating: correctionAnimation != nil) { return false }
        if isPan, isDivideModeActive, divideDrag != nil, let divideRecognizer, isTracking(divideRecognizer),
           divideRecognizer.numberOfTouches < 2 { return false }
        return true
    }

    /// Whether a pen stroke may begin at `location` (the reader's view): PencilKit's and the ruler's (ReaderRuler).
    private func penMayBegin(at location: CGPoint) -> Bool {
        // A touch on a join button never draws (no ink dot from tapping it), nor one on a sticker in "Sticker bearbeiten".
        if isStickerEditing, sticker(atScreen: location) != nil { return false }
        // Under the correction mode's card only a laid sketch takes touches (to be moved), never the pen.
        if isCorrectionCardUp { return false }
        // In the book a stroke begins on the sheet shown (or just beside it), not on the curtain over the others; and
        // not while the pictures of a turn lie over the page (the stroke would be drawn unseen).
        if bookActive, !bookPageRect.insetBy(dx: -16, dy: -16).contains(location) || bookTurner.isTurning { return false }
        return !isMergeTouchActive && stickerDrag == nil
    }

    // MARK: Review

    func setReviewVisible(_ value: Bool) {
        guard value != reviewVisible else { return }
        reviewVisible = value
        for view in overlayViews.values { view.setReviewVisible(reviewShown) }
        saveReview()
        schedulePublish()
    }

    /// Writes review.json (visibility and marks) right away, after the layout writes started before.
    private func saveReview() {
        guard !isReadOnly, let storage, source != nil,
              let data = ReaderReviewStore.encode(ReaderReviewState(visible: reviewVisible, marks: reviewMarks, regions: correctionRegions)) else { return }
        storage.writeLater(data, to: ReaderReviewStore.url(in: directory))
        reportChange()
    }

    func reviewImages(scope: ReviewScope) async -> [ReviewImage] {
        guard let source, !layout.sheets.isEmpty, geometry.frames.count == layout.sheets.count else { return [] }
        let layout = self.layout
        let geometry = self.geometry
        let drawing = documentDrawing
        let pageSizes = self.pageSizes
        let path = directory.standardizedFileURL.path
        var visibleArea: CGRect?
        if scope == .visible {
            let zoom = canvas.zoomScale
            let size = canvas.bounds.size
            guard zoom > 0, size.width >= 1, size.height >= 1 else { return [] }
            let offset = visibleOffset
            var area = CGRect(x: offset.x / zoom, y: offset.y / zoom, width: size.width / zoom, height: size.height / zoom)
            // In the book only its sheet is seen (the curtain hides its neighbours), as in snapshotVisibleArea.
            if bookActive, let frame = bookFrame {
                area = area.intersection(frame)
                // Two pages side by side: both sheets, whole (they lie one below the other in the document).
                if let partner = bookPartner { area = frame.union(geometry.frames[partner].frame) }
            }
            guard !area.isNull, area.width >= 1, area.height >= 1 else { return [] }
            visibleArea = area
        }
        return await withCheckedContinuation { continuation in
            reviewQueue.async {
                let pageSize: (Int) -> CGSize = { index in
                    index >= 0 && index < pageSizes.count ? pageSizes[index] : ReaderLayoutMetrics.a4
                }
                let images: [ReviewImage]
                if let visibleArea {
                    images = Self.reviewImage(of: visibleArea, layout: layout, geometry: geometry, drawing: drawing,
                                              source: source, documentPath: path).map { [$0] } ?? []
                } else {
                    images = Self.reviewImagesOfDocument(layout: layout, geometry: geometry, drawing: drawing, source: source,
                                                         pageSize: pageSize, documentPath: path)
                }
                continuation.resume(returning: images)
            }
        }
    }

    /// One picture of a layout rect, with the mapping for every sheet in it. Any thread.
    private nonisolated static func reviewImage(of area: CGRect, layout: ReaderLayout, geometry: ReaderGeometry,
                                                drawing: PKDrawing, source: ReaderPDFSource,
                                                documentPath: String) -> ReviewImage? {
        let indices = geometry.sheets(intersecting: area.minY, area.maxY).filter { index in
            index < layout.sheets.count && geometry.frames[index].frame.intersects(area)
        }
        let sheets = indices.map { index in
            (painter: ReaderSheetPainter(sheet: layout.sheets[index], size: geometry.frames[index].size, source: source,
                                         directory: URL(fileURLWithPath: documentPath, isDirectory: true)),
             frame: geometry.frames[index])
        }
        let strokes = ReaderInkEditor.strokes(of: drawing, intersecting: area)
        guard let picture = ReaderReviewImageRenderer.jpeg(shown: area, sheets: sheets, strokes: strokes) else { return nil }
        let regions = indices.map { index -> ReaderReviewCapture.Region in
            let frame = geometry.frames[index]
            let covered = frame.frame.intersection(area).offsetBy(dx: -frame.frame.minX, dy: -frame.frame.minY)
            return ReaderReviewCapture.Region(layout: layout, geometry: geometry, index: index, covered: covered)
        }
        let middle = geometry.nearestSheet(to: area.midY)
        return ReviewImage(index: 0, sheetIndex: min(max(middle, 0), max(layout.sheets.count - 1, 0)), jpeg: picture.data,
                           pixelSize: picture.pixelSize,
                           capture: ReaderReviewCapture(documentPath: documentPath, shown: area, regions: regions))
    }

    /// Every sheet, cut into the pages the export makes of it. Any thread.
    private nonisolated static func reviewImagesOfDocument(layout: ReaderLayout, geometry: ReaderGeometry, drawing: PKDrawing,
                                                           source: ReaderPDFSource, pageSize: (Int) -> CGSize,
                                                           documentPath: String) -> [ReviewImage] {
        var images: [ReviewImage] = []
        for (index, sheet) in layout.sheets.enumerated() where index < geometry.frames.count {
            autoreleasepool {
                let frame = geometry.frames[index]
                let painter = ReaderSheetPainter(sheet: sheet, size: frame.size, source: source,
                                                 directory: URL(fileURLWithPath: documentPath, isDirectory: true))
                let strokes = ReaderInkEditor.strokes(of: drawing, intersecting: frame.frame)
                let pieces = ReaderPaginator.pieces(of: sheet, frame: frame, painter: painter,
                                                    formatHeight: sheet.formatSize(pageSize: pageSize).height * frame.scale,
                                                    strokes: strokes)
                for piece in pieces {
                    let area = CGRect(x: frame.frame.minX, y: frame.frame.minY + piece.lowerBound,
                                      width: frame.frame.width, height: piece.upperBound - piece.lowerBound)
                    let pieceStrokes = strokes.filter { $0.renderBounds.intersects(area) }
                    guard let picture = ReaderReviewImageRenderer.jpeg(shown: area, sheets: [(painter, frame)],
                                                                      strokes: pieceStrokes) else { continue }
                    let region = ReaderReviewCapture.Region(
                        layout: layout, geometry: geometry, index: index,
                        covered: CGRect(x: 0, y: piece.lowerBound, width: frame.frame.width,
                                        height: piece.upperBound - piece.lowerBound))
                    images.append(ReviewImage(index: images.count, sheetIndex: index, jpeg: picture.data,
                                              pixelSize: picture.pixelSize,
                                              capture: ReaderReviewCapture(documentPath: documentPath, shown: area, regions: [region])))
                }
            }
        }
        return images
    }

    func applyReview(_ marks: [ReviewMark], to images: [ReviewImage], show: Bool = true, regions: [CorrectionRegion] = [],
                     replaceRegions: Bool = false, keep: Set<String>? = nil) {
        guard source != nil, !isReadOnly, !images.isEmpty else { return }
        let outcome = ReaderReviewConverter.convert(marks, images: images, documentPath: directory.standardizedFileURL.path,
                                                    layout: layout, geometry: geometry)
        // Pictures of another document (or of sheets deleted meanwhile): nothing to do.
        guard !outcome.covered.isEmpty else { return }
        let kept = reviewMarks.filter { mark in
            guard let areas = outcome.covered[mark.sheetID] else { return true }
            let center = CGPoint(x: mark.rect.midX, y: mark.rect.midY)
            return !areas.contains { $0.insetBy(dx: -0.5, dy: -0.5).contains(center) }
        }
        if show, !reviewVisible {
            reviewVisible = true
            for view in overlayViews.values { view.setReviewVisible(reviewShown) }
        }
        let others = keep.map { ids in correctionRegions.filter { ids.contains($0.id) } } ?? correctionRegions
        let newRegions = replaceRegions ? regions : others + regions
        let marksChanged = kept + outcome.marks != reviewMarks || newRegions != correctionRegions
        if marksChanged {
            apply(DocumentState(layout: layout, drawing: documentDrawing, marks: kept + outcome.marks, regions: newRegions),
                  drawingChanged: false, actionName: tr("Korrekturen einfügen"))
        } else {
            // Only the visibility changed.
            saveReview()
        }
        schedulePublish()
    }

    func clearReviewMarks() {
        guard !reviewMarks.isEmpty || !correctionRegions.isEmpty, !isReadOnly, source != nil else { return }
        apply(DocumentState(layout: layout, drawing: documentDrawing, marks: [], regions: []), drawingChanged: false,
              actionName: tr("Korrekturen entfernen"))
    }

    // MARK: Snapshot

    /// Renders what is visible from the document data: sheets as vectors, ink with PencilKit at the
    /// on-screen resolution, the corrections if they are shown. Scrubber, tool picker, join buttons and
    /// split preview never appear in it.
    func snapshotVisibleArea() -> UIImage? {
        guard source != nil, view.window != nil, !geometry.frames.isEmpty else { return nil }
        let size = canvas.bounds.size
        guard size.width >= 1, size.height >= 1 else { return nil }
        let zoom = canvas.zoomScale
        let offset = visibleOffset
        let viewRect = CGRect(origin: .zero, size: size)
        let format = UIGraphicsImageRendererFormat(for: traitCollection)
        format.scale = max(traitCollection.displayScale, 1)
        format.opaque = true
        format.preferredRange = .standard
        let layoutRect = CGRect(x: offset.x / zoom, y: offset.y / zoom, width: size.width / zoom, height: size.height / zoom)
        // In the book only its sheet is seen (the curtain hides the others and their ink).
        let book = bookActive ? bookFrame.map { (frame: $0, index: min(max(bookSheet, 0), geometry.frames.count - 1)) } : nil
        let inkRect = book.map { layoutRect.intersection($0.frame) } ?? layoutRect
        let ink = inkRect.isNull || inkRect.isEmpty ? nil
            : ReaderInkImageRenderer.image(of: documentDrawing, from: inkRect, scale: format.scale * zoom)
        let inkScreen = CGRect(x: inkRect.minX * zoom - offset.x, y: inkRect.minY * zoom - offset.y,
                               width: inkRect.width * zoom, height: inkRect.height * zoom)
        let visible = book.map { $0.index..<($0.index + 1) } ?? geometry.sheets(intersecting: layoutRect.minY, layoutRect.maxY)
        let sheets = visible.map { (painter(for: $0), geometry.frames[$0]) }
        // Corrections as on screen: above the ink, not clipped to the rounded corners.
        let corrections: [(frame: ReaderSheetFrame, figures: [ReaderReviewFigure])] = reviewVisible
            ? visible.compactMap { index in
                guard index < layout.sheets.count else { return nil }
                let sheet = layout.sheets[index]
                let marks = reviewMarks.filter { $0.sheetID == sheet.id }
                guard !marks.isEmpty else { return nil }
                let frame = geometry.frames[index]
                let occupied = labelObstacles(for: sheet, frame: frame, waitForContent: true)
                return (frame, ReaderReviewPainter.figures(for: marks, sheetSize: frame.frame.size, occupied: occupied))
            }
            : []
        return UIGraphicsImageRenderer(size: size, format: format).image { rendererContext in
            let context = rendererContext.cgContext
            context.setFillColor(UIColor.black.cgColor)
            context.fill(viewRect)
            for (painter, frame) in sheets {
                let rect = CGRect(x: frame.frame.minX * zoom - offset.x, y: frame.frame.minY * zoom - offset.y,
                                  width: frame.frame.width * zoom, height: frame.frame.height * zoom)
                let shown = rect.intersection(viewRect)
                guard !shown.isNull, shown.width > 0, shown.height > 0 else { continue }
                let pointScale = zoom * frame.scale
                context.saveGState()
                context.clip(to: shown)
                // Rounded corners as on screen (the ink is drawn over everything afterwards, as there).
                let radius = min(sheetCornerRadius * zoom, rect.width / 2, rect.height / 2)
                if radius > 0.5 {
                    context.addPath(UIBezierPath(roundedRect: rect, cornerRadius: radius).cgPath)
                    context.clip()
                }
                context.translateBy(x: rect.minX, y: rect.minY)
                context.scaleBy(x: pointScale, y: pointScale)
                let clip = CGRect(x: (shown.minX - rect.minX) / pointScale, y: (shown.minY - rect.minY) / pointScale,
                                  width: shown.width / pointScale, height: shown.height / pointScale)
                painter.draw(in: context, clip: clip, annotations: true)
                context.restoreGState()
            }
            ink?.draw(in: book == nil ? viewRect : inkScreen)
            for (frame, figures) in corrections {
                context.saveGState()
                context.clip(to: viewRect)
                context.translateBy(x: frame.frame.minX * zoom - offset.x, y: frame.frame.minY * zoom - offset.y)
                context.scaleBy(x: zoom, y: zoom)
                ReaderReviewPainter.draw(figures, in: context)
                context.restoreGState()
            }
        }
    }

    func visibleSheetRows() -> (index: Int, rows: ClosedRange<Double>)? {
        guard source != nil, view.window != nil, !geometry.frames.isEmpty else { return nil }
        let zoom = canvas.zoomScale
        guard zoom > 0 else { return nil }
        let top = visibleOffset.y / zoom, bottom = top + canvas.bounds.height / zoom
        // Zoomed far out several sheets are wholly visible: the one nearest to the middle of the screen then.
        let middle = (top + bottom) / 2
        var best: (index: Int, rows: ClosedRange<Double>, height: CGFloat, distance: CGFloat)?
        for index in geometry.sheets(intersecting: top, bottom) {
            let frame = geometry.frames[index].frame
            let from = max(top, frame.minY), to = min(bottom, frame.maxY)
            guard frame.height > 0, to > from else { continue }
            let distance = abs(frame.midY - middle)
            if let best, to - from < best.height - 0.5 || (to - from <= best.height + 0.5 && distance >= best.distance) { continue }
            best = (index, Double((from - frame.minY) / frame.height)...Double((to - frame.minY) / frame.height), to - from, distance)
        }
        return best.map { ($0.index, $0.rows) }
    }

    // MARK: Sheet pictures

    /// What pictures of one sheet share, kept for the next call (the app asks for several cuts in a row).
    private struct PreparedSheet {
        let key: String
        let strokes: [PKStroke]
        let figures: [ReaderReviewFigure]
    }

    private var preparedSheet: PreparedSheet?

    /// The ink on sheet `index` as it is now, and its corrections laid out if they are shown.
    private func prepareSheet(_ index: Int) async -> PreparedSheet {
        let sheet = layout.sheets[index]
        let frame = geometry.frames[index]
        let key = "\(sheet.id)|\(revision)|\(layoutVersion)|\(reviewVersion)|\(reviewVisible)"
        if let preparedSheet, preparedSheet.key == key { return preparedSheet }
        let strokes = ReaderInkEditor.strokes(of: documentDrawing, intersecting: frame.frame)
        let marks = reviewVisible ? reviewMarks.filter { $0.sheetID == sheet.id } : []
        var figures: [ReaderReviewFigure] = []
        if !marks.isEmpty {
            let painter = ReaderSheetPainter(kind: sheet.kind, size: frame.size, source: source)
            let cached = contentGrids[sheet.id].flatMap { $0.kind == sheet.kind ? $0.grid : nil }
            let laidOut: (figures: [ReaderReviewFigure], content: ReaderOccupancyGrid) = await withCheckedContinuation { continuation in
                reviewQueue.async {
                    // Labels placed as on screen and in the screenshot: away from print and ink.
                    let content = cached ?? painter.contentGrid(layoutSize: frame.frame.size)
                    var occupied = content
                    occupied.formUnion(.ink(of: strokes, sheetFrame: frame.frame))
                    continuation.resume(returning: (ReaderReviewPainter.figures(for: marks, sheetSize: frame.frame.size,
                                                                                occupied: occupied), content))
                }
            }
            figures = laidOut.figures
            if cached == nil { contentGrids[sheet.id] = (sheet.kind, laidOut.content) }
        }
        let prepared = PreparedSheet(key: key, strokes: strokes, figures: figures)
        preparedSheet = prepared
        return prepared
    }

    func sheetPNG(at index: Int, rows: ClosedRange<Double>, longEdge: Int) async -> Data? {
        guard source != nil, longEdge > 0, index >= 0, index < layout.sheets.count, index < geometry.frames.count,
              rows.lowerBound.isFinite, rows.upperBound.isFinite else { return nil }
        let frame = geometry.frames[index]
        let top = CGFloat(min(max(rows.lowerBound, 0), 1)) * frame.frame.height
        let bottom = CGFloat(min(max(rows.upperBound, 0), 1)) * frame.frame.height
        guard bottom - top >= 1 else { return nil }
        let painter = self.painter(for: index)
        let prepared = await prepareSheet(index)
        return await withCheckedContinuation { continuation in
            reviewQueue.async {
                let data = autoreleasepool {
                    ReaderSheetImageRenderer.png(painter: painter, frame: frame, strokes: prepared.strokes,
                                                 figures: prepared.figures, rows: top...bottom, longEdge: longEdge)
                }
                continuation.resume(returning: data)
            }
        }
    }

    func handwritingRows(at index: Int) async -> ClosedRange<Double>? {
        guard let source, index >= 0, index < layout.sheets.count, index < geometry.frames.count else { return nil }
        let sheet = layout.sheets[index]
        let frame = geometry.frames[index].frame
        let scale = geometry.frames[index].scale
        // All ink on the sheet as it is now.
        let strokes = ReaderInkEditor.strokes(of: documentDrawing, intersecting: frame)
        let ink = strokes.reduce(CGRect.null) { $0.union($1.renderBounds) }.intersection(frame)
        guard !strokes.isEmpty, !ink.isNull else { return nil }
        let inkTop = ink.minY - frame.minY
        let inkBottom = ink.maxY - frame.minY
        let longEdge = max(frame.width, frame.height)
        // A blank sheet has no printed heading.
        guard case let .page(pageIndex, _) = sheet.kind, let segments = sheet.contentSegments else {
            return ReaderHandwritingCrop.rows(inkTop: inkTop, inkBottom: inkBottom, sheetHeight: frame.height,
                                              longEdge: longEdge, headingTops: [])
        }
        // A part of a divided page looks for the heading as far up as the whole page would.
        let searchHeight = max(frame.height, pageSize(pageIndex).height * scale)
        return await withCheckedContinuation { continuation in
            reviewQueue.async {
                // Heading lines of the page that this sheet shows (a part shows only some), moved to where
                // they are on the sheet (room inserted above them moves them down).
                let tops = source.textLines(ofPage: pageIndex)
                    .filter { ReaderContentMap.contains($0.top, in: segments) }
                    .filter { ReaderHandwritingCrop.isTaskHeading($0.text, emphasized: $0.emphasized) }
                    .map { ReaderContentMap.y(of: ReaderContentMap.Position(page: $0.top, room: 0), in: segments) * scale }
                continuation.resume(returning: ReaderHandwritingCrop.rows(inkTop: inkTop, inkBottom: inkBottom,
                                                                          sheetHeight: frame.height, longEdge: longEdge,
                                                                          headingTops: tops, searchHeight: searchHeight))
            }
        }
    }

    // MARK: Scribble to erase

    /// A stroke is being drawn, or the Pencil is on the glass: no scribble is erased then (the stroke underway would
    /// be cut short by the undo and the new drawing).
    private var isStrokeInProgress: Bool {
        let state = canvas.drawingGestureRecognizer.state
        return state == .began || state == .changed || palmGuard.isPencilDown
    }

    /// The stroke that began at `began` has ended (next run loop turn after PencilKit reported it): if it is a scribble
    /// over ink (ScribbleErase.swift), the ink under it goes, and the scribble with it. Cheap tests first; the strokes
    /// around it are read only once the stroke itself qualifies.
    private func checkScribble(strokeBegan began: Date) {
        guard ReaderScribble.isEnabled, !isTornDown, !isReadOnly, source != nil, pendingDrawing == nil, !isAssigningDrawing,
              !isSplitModeActive, !isDivideModeActive, mergeTouch == nil, !isStrokeInProgress else { return }
        let strokes = canvas.drawing.strokes
        // The last stroke is the one just drawn: made since the stroke began (one brought back by redo is older), and
        // no stroke began after it ended (it was reported late, the writing goes on: it stays as drawn).
        guard let scribble = strokes.last, ReaderScribble.mayBeScribble(scribble),
              scribble.path.creationDate.timeIntervalSince(began) > -1,
              scribble.path.creationDate.timeIntervalSinceNow < 1,
              lastStrokeBegan.timeIntervalSince(ReaderScribble.endDate(of: scribble)) <= 0.05 else { return }
        let erase = ReaderScribble.strokesToErase(in: strokes, zoom: canvas.zoomScale)
        guard !erase.isEmpty else { return }
        eraseScribble(erase, from: strokes)
    }

    /// The same stroke, as far as can be told: made at the same moment, as many points, in the same place.
    private static func sameStroke(_ a: PKStroke, _ b: PKStroke) -> Bool {
        guard a.path.count == b.path.count,
              abs(a.path.creationDate.timeIntervalSince(b.path.creationDate)) < 0.001 else { return false }
        let r = a.renderBounds, q = b.renderBounds
        if r.isNull || q.isNull { return r.isNull == q.isNull }
        return abs(r.minX - q.minX) < 0.01 && abs(r.minY - q.minY) < 0.01 && abs(r.maxX - q.maxX) < 0.01
            && abs(r.maxY - q.maxY) < 0.01
    }

    private static var scribbleActionName: String { tr("Kritzeln löschen") }
    private static var writingActionName: String { tr("Schreiben") }

    /// Erases as one undo step that brings back exactly what was erased, without the scribble. PencilKit first takes
    /// back its own step for the scribble (as the undo button would), then the drawing without the erased strokes is
    /// handed to the canvas. That assignment drops PencilKit's undo steps for everything written since the last one
    /// (`inkBase`); the app registers its own in their place, one per stroke, so undo goes on stroke by stroke as
    /// before, down to the state the older steps expect. All of these steps are differences (strokes and positions,
    /// InkDiff), not copies of the drawing. Saving, the change report and thumbnails follow as for any change.
    ///
    /// Only PencilKit's step for the scribble is ever taken back: not while a stroke is on the glass, not if the top
    /// step is one of the app's (its guard could refuse and lose it), not with a redo waiting (then the top step is
    /// not the scribble's). If what was taken back turns out not to be the scribble, exactly that is redone (the
    /// redo stack was empty before) and the scribble stays as drawn.
    private func eraseScribble(_ erase: [Int], from strokes: [PKStroke]) {
        let manager = canvas.documentUndoManager
        let count = strokes.count
        guard count >= 2, !isStrokeInProgress, !manager.isUndoing, !manager.isRedoing, manager.groupingLevel <= 1,
              manager.canUndo, !manager.canRedo, !ownUndoNames.contains(manager.undoActionName) else { return }
        manager.undo()
        let before = canvas.drawing
        let remaining = before.strokes
        let indices = Array(Set(erase)).sorted()
        guard remaining.count == count - 1, Self.sameStroke(remaining[count - 2], strokes[count - 2]),
              indices.allSatisfy({ $0 < count - 1 && Self.sameStroke(remaining[$0], strokes[$0]) }) else {
            if manager.canRedo { manager.redo() }
            return
        }
        let gone = Set(indices)
        var after = before
        after.strokes = remaining.enumerated().filter { !gone.contains($0.offset) }.map(\.element)
        let erased = indices.map { remaining[$0] }
        // Written since the last assignment, if the drawing then is still its unchanged beginning (no eraser or lasso
        // went over older ink since; then PencilKit's steps for that are lost and undo stops after the erasing).
        let written = inkBase.flatMap { InkDiff.appended(to: $0.strokes, in: remaining, same: Self.sameStroke) }
        ReaderScribble.fadeOut(erased + [strokes[count - 1]], in: overlay.content, zoom: canvas.zoomScale,
                               displayScale: max(traitCollection.displayScale, 1))
        let scribbleRedo = manager.canRedo
        setInk(after)
        // Should PencilKit's redo for the scribble still be there, it kept its steps through the assignment: they
        // still stand for what was written, and only the erasing is added (as before this was known).
        let kept = scribbleRedo && manager.canRedo
        registerScribbleUndo(erased: erased, at: indices, written: kept ? [] : written,
                             writtenFrom: remaining.count - (kept ? 0 : written?.count ?? 0))
        let center = strokes[count - 1].renderBounds
        let origin = contentOrigin
        ReaderScribble.feedback(in: canvas, at: CGPoint(x: center.midX * canvas.zoomScale + origin.x,
                                                         y: center.midY * canvas.zoomScale + origin.y))
    }

    /// Registers, each as an undo step of its own, the strokes `written` (at `writtenFrom`… in the drawing before the
    /// erasing; nil: unknown) going away, oldest first, then the erased strokes coming back. With more strokes than
    /// the undo history holds, or none known, everything older is cleared first: undo then simply stops (the button
    /// goes grey) instead of reaching a step that no longer fits the ink.
    private func registerScribbleUndo(erased: [PKStroke], at indices: [Int], written: [PKStroke]?, writtenFrom: Int) {
        registerOwnInkUndo(InkStep(strokes: erased, indices: indices, removes: false), actionName: Self.scribbleActionName,
                           written: written, writtenFrom: writtenFrom)
    }

    /// Registers `step` (named `actionName`) as an ink change of the app's own, after the strokes `written` since the
    /// last assignment, each as a step of its own (registerScribbleUndo).
    private func registerOwnInkUndo(_ final: InkStep, actionName: String, written: [PKStroke]?, writtenFrom: Int) {
        let manager = canvas.documentUndoManager
        let erasing = final
        // Separate top-level groups need automatic grouping off; with a group open they would be one step.
        guard manager.groupingLevel == 0 else {
            registerInkUndo(erasing, actionName: actionName)
            return
        }
        let levels = manager.levelsOfUndo > 0 ? manager.levelsOfUndo : 200
        let room = max(levels - 1, 0)
        let strokes = written ?? []
        let kept = strokes.count > room ? Array(strokes.suffix(room)) : strokes
        let grouped = manager.groupsByEvent
        manager.groupsByEvent = false
        if written == nil || kept.count < strokes.count { manager.removeAllActions() }
        let first = writtenFrom + strokes.count - kept.count
        for (offset, stroke) in kept.enumerated() {
            manager.beginUndoGrouping()
            registerInkUndo(InkStep(strokes: [stroke], indices: [first + offset], removes: true), actionName: Self.writingActionName)
            manager.endUndoGrouping()
        }
        manager.beginUndoGrouping()
        registerInkUndo(erasing, actionName: actionName)
        manager.endUndoGrouping()
        manager.groupsByEvent = grouped
    }

    private static var shapeActionName: String { tr("Form") }
    private static var rulerActionName: String { tr("Linie am Lineal") }

    /// The stroke just ended, held still at its end: PencilKit's step for it is taken back (as for a scribble, with the
    /// same care), and the clean shape goes in its place as one undo step of the app's own. If anything does not fit,
    /// the stroke stays as drawn.
    private func replaceStrokeWithShape() {
        let strokes = canvas.drawing.strokes
        guard ReaderShapeHold.isEnabled, !isTornDown, !isReadOnly, source != nil, pendingDrawing == nil, !isAssigningDrawing,
              !isSplitModeActive, !isDivideModeActive, !isStrokeInProgress, let last = strokes.last,
              let held = shapeHold.takeShape(forStrokeMadeAt: last.path.creationDate),
              last.path.creationDate.timeIntervalSinceNow < 1, lastStrokeBegan.timeIntervalSince(ReaderScribble.endDate(of: last)) <= 0.05
        else {
            shapeHold.disarm()
            return
        }
        let zoom = canvas.zoomScale
        let shape = InkShape.recognize(ReaderShapeHold.layoutPoints(of: last), pointsPerUnit: zoom) ?? held
        guard let replacement = ReaderShapeHold.stroke(shape, like: last, zoom: zoom) else { return }
        let manager = canvas.documentUndoManager
        let count = strokes.count
        guard !manager.isUndoing, !manager.isRedoing, manager.groupingLevel <= 1, manager.canUndo, !manager.canRedo,
              !ownUndoNames.contains(manager.undoActionName) else { return }
        manager.undo()
        let before = canvas.drawing
        let remaining = before.strokes
        guard remaining.count == count - 1, count < 2 || Self.sameStroke(remaining[count - 2], strokes[count - 2]) else {
            if manager.canRedo { manager.redo() }
            return
        }
        let written = inkBase.flatMap { InkDiff.appended(to: $0.strokes, in: remaining, same: Self.sameStroke) }
        let redoKept = manager.canRedo
        var after = before
        after.strokes.append(replacement)
        setInk(after)
        let kept = redoKept && manager.canRedo
        registerOwnInkUndo(InkStep(strokes: [replacement], indices: [remaining.count], removes: true), actionName: Self.shapeActionName,
                           written: kept ? [] : written, writtenFrom: remaining.count - (kept ? 0 : written?.count ?? 0))
    }

    /// A stroke drawn along the ruler's edge (ReaderRuler.swift): added as one undo step of the app's own.
    private func addRulerStroke(_ points: [CGPoint], tool: PKInkingTool) {
        guard points.count == 2, !isTornDown, !isReadOnly, source != nil, pendingDrawing == nil, !isAssigningDrawing,
              !isSplitModeActive, !isDivideModeActive else { return }
        let manager = canvas.documentUndoManager
        guard !manager.isUndoing, !manager.isRedoing else { return }
        let before = canvas.drawing
        let stroke = ReaderRulerTool.stroke(from: points[0], to: points[1], tool: tool)
        let written = inkBase.flatMap { InkDiff.appended(to: $0.strokes, in: before.strokes, same: Self.sameStroke) }
        var after = before
        after.strokes.append(stroke)
        setInk(after)
        registerOwnInkUndo(InkStep(strokes: [stroke], indices: [before.strokes.count], removes: true), actionName: Self.rulerActionName,
                           written: written, writtenFrom: before.strokes.count - (written?.count ?? 0))
    }

    /// An ink change the app undoes itself: `strokes` go out of the drawing (`removes`) or come back at `indices`.
    private struct InkStep {
        var strokes: [PKStroke]
        var indices: [Int]
        var removes: Bool
    }

    /// Registers `step` as what undo (or, while undoing, redo) does; doing it registers the opposite.
    private func registerInkUndo(_ step: InkStep, actionName: String) {
        let manager = canvas.documentUndoManager
        manager.registerUndo(withTarget: self) { target in target.performInkStep(step, actionName: actionName) }
        manager.setActionName(actionName)
        ownUndoNames.insert(actionName)
        scheduleUndoStateUpdate()
    }

    /// Applies an ink step to the drawing as it is now. Putting back never takes anything out; taking out takes only
    /// the very strokes the step names, wherever they are now, or nothing if one of them is gone (erased, moved).
    private func performInkStep(_ step: InkStep, actionName: String) {
        guard !isTornDown, !isReadOnly, source != nil else { return }
        var drawing = documentDrawing
        let inverse: InkStep
        if step.removes {
            guard let result = InkDiff.remove(step.strokes, at: step.indices, from: drawing.strokes, same: Self.sameStroke)
            else { return }
            drawing.strokes = result.rest
            inverse = InkStep(strokes: result.removed, indices: result.indices, removes: false)
        } else {
            let result = InkDiff.insert(step.strokes, at: step.indices, into: drawing.strokes)
            drawing.strokes = result.result
            inverse = InkStep(strokes: result.inserted, indices: result.indices, removes: true)
        }
        setInk(drawing)
        registerInkUndo(inverse, actionName: actionName)
    }

    /// Hands the canvas a changed drawing as a change of the user's: saved at once, reported, thumbnails redrawn.
    private func setInk(_ drawing: PKDrawing) {
        pendingDrawing = nil
        assignDrawing(drawing)
        revision += 1
        needsSave = true
        save(synchronously: false)
        scheduleUndoStateUpdate()
    }

    // MARK: Thumbnails

    /// The page overview's picture of a sheet: as on screen, dark too while the sheets are shown dark (the library's
    /// pictures, exports and the pictures for the AI stay light). Kept in a bounded cache.
    func thumbnail(forSheet index: Int, width: CGFloat) async -> UIImage? {
        guard source != nil, index >= 0, index < layout.sheets.count, index < geometry.frames.count,
              width >= 1, width.isFinite else { return nil }
        let sheet = layout.sheets[index]
        let dark = darkPaper, tint = paperTint
        let key = "\(sheet.id)-\(Int(saturating: width.rounded()))-\(revision)\(dark ? "-dark" : "")" as NSString
        if let cached = thumbnailCache.object(forKey: key) { return cached }
        let frame = geometry.frames[index]
        let strokes = sheetStrokes(index)
        let painter = self.painter(for: index)
        let scale = max(traitCollection.displayScale, 1)
        let queue = thumbnailQueue
        let image: UIImage? = await withCheckedContinuation { continuation in
            queue.async {
                var image = ReaderSheetImageRenderer.image(painter: painter, frame: frame, strokes: strokes, width: width, scale: scale)
                if dark, let shown = image, let cg = shown.cgImage, frame.size.width > 0 {
                    let factor = shown.size.width / frame.size.width
                    let photos = painter.keptPhotoRects().map {
                        CGRect(x: $0.minX * factor, y: $0.minY * factor, width: $0.width * factor, height: $0.height * factor)
                    }
                    if let darkened = ReaderInvertImage.darkened(cg, photos: photos, pointSize: shown.size, tint: tint) {
                        image = UIImage(cgImage: darkened, scale: shown.scale, orientation: .up)
                    }
                }
                continuation.resume(returning: image)
            }
        }
        if let image {
            thumbnailCache.setObject(image, forKey: key,
                                     cost: ReaderThumbnailCost.bytes(width: image.size.width, height: image.size.height, scale: image.scale))
        }
        return image
    }

    /// The strokes on sheet `index`, from an index of all sheets made once per state of the ink and the layout
    /// (ReaderInkBuckets): the page overview asks for hundreds of sheets, each of which took a pass over every stroke.
    private func sheetStrokes(_ index: Int) -> [PKStroke] {
        if inkBuckets?.revision != revision || inkBuckets?.layout != layoutVersion {
            let strokes = documentDrawing.strokes
            let buckets = ReaderInkBuckets.build(bounds: strokes.map(\.renderBounds), frames: geometry.frames.map(\.frame))
            inkBuckets = (revision, layoutVersion, strokes, buckets)
        }
        guard let cache = inkBuckets, index >= 0, index < cache.buckets.count else { return [] }
        return cache.buckets[index].compactMap { $0 < cache.strokes.count ? cache.strokes[$0] : nil }
    }
}

// MARK: - Canvas delegate

extension ReaderViewController: PKCanvasViewDelegate {
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        if isAssigningDrawing { return }
        if let assigned = assignedDrawing {
            // A late callback for our own assignment is not a user change.
            assignedDrawing = nil
            if canvas.drawing == assigned { return }
        }
        guard !isReadOnly, source != nil else { return }
        revision += 1
        scheduleSave()
        scheduleUndoStateUpdate()
        // The other page of a spread (undo may reach it) and the pictures of a turn follow.
        bookInkChanged()
        // A stroke with a writing tool has ended: looked at in the next turn, when PencilKit is done with it. Not while
        // the next stroke is on the glass already: then this is an earlier stroke reported late (it stays as drawn),
        // and the stroke underway keeps its start for its own check. A stroke too short to be a scribble (most
        // letters) is not looked at, without reading anything of the drawing.
        if shapeHold.armed != nil, !isStrokeInProgress {
            scribbleStrokeBegan = nil
            let epoch = scribbleEpoch
            DispatchQueue.main.async { [weak self] in
                guard let self, self.scribbleEpoch == epoch else { self?.shapeHold.disarm(); return }
                self.replaceStrokeWithShape()
            }
            return
        }
        if let began = scribbleStrokeBegan, !isStrokeInProgress {
            scribbleStrokeBegan = nil
            guard ScribbleErase.mayBeScribble(elapsed: Date().timeIntervalSince(began), tuning: ReaderScribble.tuning) else { return }
            let epoch = scribbleEpoch
            DispatchQueue.main.async { [weak self] in
                guard let self, self.scribbleEpoch == epoch else { return }
                self.checkScribble(strokeBegan: began)
            }
        }
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        // A stroke with a writing tool may be a scribble (checked once it has ended); the eraser and the lasso never.
        scribbleStrokeBegan = nil
        scribbleEpoch += 1
        lastStrokeBegan = Date()
        if ReaderScribble.isEnabled, pendingDrawing == nil, !isReadOnly, let tool = canvas.tool as? PKInkingTool,
           ReaderScribble.isWritingInk(tool.inkType) {
            scribbleStrokeBegan = Date()
        }
        // Writing has begun: a hand that got hold of the scroll handle lets go of it.
        scrubber.cancelDrag()
        // A drag or glide of the page stops (dealt with already when the Pencil was seen touching down).
        palmGuard.strokeBegan()
        focusCanvas(force: true)
        scheduleToolReport()
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        scheduleUndoStateUpdate()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        syncViews()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        syncViews()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        // Every scroll starts from the facts (cheap), in case anything was left behind.
        applyGestureState()
        // Where the page was, in case the hand that holds the Pencil moved it and the Pencil follows.
        palmGuard.dragBegan()
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        // No glide for a drag the palm guard has just stopped or taken back.
        palmGuard.willEndDragging(targetContentOffset: targetContentOffset)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        palmGuard.dragEnded()
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        // Make sure the full range is in place before the pinch starts.
        applyZoomLimits()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        updateContentSize()
        updateInsets()
        // A column moved aside comes back within the bounds of the new zoom (only if it is outside them).
        if freeMove {
            let inset = canvas.contentInset
            let range = (-inset.left)...max(-inset.left, canvas.contentSize.width + inset.right - canvas.bounds.width)
            let x = canvas.contentOffset.x
            if x < range.lowerBound - 0.5 || x > range.upperBound + 0.5 { setOffsetY(canvas.contentOffset.y, animated: true) }
        }
        if bookActive {
            // Back at the whole sheet: it settles in the middle again and turns; zoomed in it scrolls within itself.
            applyBookScrolling()
            setOffsetY(canvas.contentOffset.y, animated: true)
            // The other page's ink as sharp as the new zoom needs.
            updateBookMirrorInk(urgent: false)
            // The turner is free again (the pinch's fingers have lifted or will).
            bookTurner.updateGestures()
        }
        syncViews()
        publishZoom()
    }
}

extension ReaderViewController: PKToolPickerObserver {
    func toolPickerVisibilityDidChange(_ toolPicker: PKToolPicker) {
        updateToolPickerObscuredHeight()
    }

    func toolPickerFramesObscuredDidChange(_ toolPicker: PKToolPicker) {
        updateToolPickerObscuredHeight()
    }

    func toolPickerSelectedToolDidChange(_ toolPicker: PKToolPicker) {
        scheduleToolReport()
    }

    @available(iOS 18.0, *)
    func toolPickerSelectedToolItemDidChange(_ toolPicker: PKToolPicker) {
        scheduleToolReport()
    }

    func toolPickerIsRulerActiveDidChange(_ toolPicker: PKToolPicker) {
        // The system bar's ruler button switches the app's own ruler (PencilKit's has no scale); the canvas (also an
        // observer) may have shown PencilKit's already, so it goes once every observer has been told.
        let wanted = toolPicker.isRulerActive
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if wanted { self.setRulerActive(!self.ruler.isVisible) } else { self.applyRulerState() }
        }
    }
}

extension ReaderViewController: UIPencilInteractionDelegate {
    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        // Before iOS 17.5 only; later systems call the method below.
        if #available(iOS 17.5, *) { return }
        performPencilAction(UIPencilInteraction.preferredTapAction)
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        performPencilAction(UIPencilInteraction.preferredTapAction)
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        performPencilAction(UIPencilInteraction.preferredSqueezeAction)
    }
}

extension ReaderViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // The split and divide gestures let two-finger scrolling and zooming take over.
        if gestureRecognizer === splitRecognizer || gestureRecognizer === divideRecognizer {
            return otherGestureRecognizer === canvas.panGestureRecognizer || otherGestureRecognizer === canvas.pinchGestureRecognizer
        }
        // On a join button PencilKit may have begun a stroke before the button saw the touch; the tap still
        // counts (the stroke is cancelled when drawing is switched off).
        if gestureRecognizer === mergeTapRecognizer {
            return otherGestureRecognizer === canvas.drawingGestureRecognizer
        }
        // The observer, the multi-finger taps and the sticker tap never stand in anyone's way.
        if gestureRecognizer === mergeTouchObserver || gestureRecognizer === twoFingerDoubleTap
            || gestureRecognizer === threeFingerDoubleTap || gestureRecognizer === stickerTap { return true }
        // The press on a sticker is not held back by a stroke a drawing finger began (it drops that stroke) nor by the
        // touch observers; it does hold back scrolling once it has begun.
        if gestureRecognizer === stickerPress {
            return otherGestureRecognizer === canvas.drawingGestureRecognizer || otherGestureRecognizer is ReaderTouchStream
                || otherGestureRecognizer === stickerTap
        }
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === twoFingerDoubleTap || gestureRecognizer === threeFingerDoubleTap {
            guard isMultiFingerTapAllowed else { return false }
            // With finger drawing a tapping finger can leave a dot: note where the ink stood when the taps
            // began (once per pair of taps).
            if gestureRecognizer === twoFingerDoubleTap, fingerDraws,
               multiTapStart.map({ touch.timestamp - $0.time > 0.6 }) ?? true {
                multiTapStart = (touch.timestamp, documentDrawing.strokes.count)
            }
            return true
        }
        if gestureRecognizer === stickerPress { return stickerPressMayBegin(with: touch) }
        if gestureRecognizer === stickerTap { return stickerTapMayBegin(with: touch) }
        guard gestureRecognizer === mergeTapRecognizer || gestureRecognizer === mergeTouchObserver else { return true }
        // Only touches that land on a join button ever reach these; all others go on as if they did not exist.
        return mergeTarget(at: touch.location(in: canvas)) != nil
    }
}

// MARK: - Stickers

extension ReaderViewController {
    fileprivate func configureStickers() {
        stickerPress.addTarget(self, action: #selector(handleStickerPress(_:)))
        stickerPress.minimumPressDuration = 0.45
        // A finger held still trembles a little; the press is not lost to that (a real drag still scrolls first).
        stickerPress.allowableMovement = 16
        stickerPress.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        stickerPress.delegate = self
        canvas.addGestureRecognizer(stickerPress)
        stickerTap.addTarget(self, action: #selector(handleStickerTap(_:)))
        stickerTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        stickerTap.cancelsTouchesInView = false
        stickerTap.delaysTouchesEnded = false
        stickerTap.delegate = self
        canvas.addGestureRecognizer(stickerTap)
        stickerEditor.onMove = { [weak self] translation, state in self?.dragSticker(translation, state: state, resizing: false) }
        stickerEditor.onResize = { [weak self] translation, state in self?.dragSticker(translation, state: state, resizing: true) }
        stickerEditor.onAction = { [weak self] action in self?.stickerAction(action) }
        // "Sticker bearbeiten": touches on a sticker stop at the editor (above the canvas), so neither PencilKit nor
        // scrolling can take them. The editor fills the reader's view: its points are the view's.
        stickerEditor.isOnSticker = { [weak self] point in
            guard let self, self.stickersMayChange else { return false }
            return self.sticker(atScreen: point) != nil
        }
        stickerEditor.onTap = { [weak self] point in self?.selectSticker(atScreen: point) }
        stickerEditor.onPickUp = { [weak self] point in
            guard let self else { return false }
            self.selectSticker(atScreen: point)
            return self.selectedIndices != nil
        }
    }

    /// Selects the sticker under a point of the reader's view; none there: lets go.
    private func selectSticker(atScreen point: CGPoint) {
        guard stickersMayChange, let hit = sticker(atScreen: point) else {
            deselectSticker()
            return
        }
        let sheet = layout.sheets[hit.sheet].id, id = layout.sheets[hit.sheet].stickers[hit.sticker].id
        guard selectedSticker?.sheet != sheet || selectedSticker?.sticker != id else { return }
        selectedSticker = (sheet, id)
        UISelectionFeedbackGenerator().selectionChanged()
        updateStickerEditor()
    }

    /// "Sticker bearbeiten" on or off (ReaderController.stickerEditing).
    func setStickerEditing(_ on: Bool) {
        if on, !canEditStructure {
            DispatchQueue.main.async { [weak self] in self?.controller?.stickerEditingEnded() }
            return
        }
        guard on != isStickerEditing else { return }
        isStickerEditing = on
        if !on { deselectSticker() }
        stickerEditor.setEditing(on)
        applyGestureState()
        updateStickerEditor()
    }

    /// Layout point under a point of the reader's view.
    private func layoutPoint(_ point: CGPoint) -> CGPoint {
        ReaderStickerHit.layoutPoint(point, zoom: canvas.zoomScale, offset: visibleOffset)
    }

    /// The sticker under a point of the reader's view (with room around small ones): sheet index and sticker index.
    private func sticker(atScreen point: CGPoint) -> (sheet: Int, sticker: Int)? {
        let count = min(layout.sheets.count, geometry.frames.count)
        guard count > 0 else { return nil }
        let sheets = (0..<count).map { ReaderStickerHit.Sheet(frame: geometry.frames[$0].frame, stickers: layout.sheets[$0].stickers) }
        return ReaderStickerHit.sticker(at: layoutPoint(point), sheets: sheets, zoom: canvas.zoomScale)
    }

    /// Indices of the selected sticker, nil if it is gone (undone, deleted).
    private var selectedIndices: (sheet: Int, sticker: Int)? {
        guard let selected = selectedSticker,
              let sheet = layout.sheets.firstIndex(where: { $0.id == selected.sheet }), sheet < geometry.frames.count,
              let position = layout.sheets[sheet].stickers.firstIndex(where: { $0.id == selected.sticker }) else { return nil }
        return (sheet, position)
    }

    private var stickersMayChange: Bool { canEditStructure && !isSplitModeActive && !isDivideModeActive }

    fileprivate func stickerPressMayBegin(with touch: UITouch) -> Bool {
        guard touch.type == .direct, stickersMayChange else { return false }
        // A palm resting on the page is no press on a sticker. A fingertip reports 20–30 pt, give or take its
        // tolerance, a finger pressed flat up to about 45 pt (PalmLogic): compared at the low end, as the palm guard does.
        guard PalmLogic.lowEnd(radius: touch.majorRadius, tolerance: touch.majorRadiusTolerance) < PalmLogic.palmRadius else { return false }
        return sticker(atScreen: touch.location(in: view)) != nil
    }

    fileprivate func stickerTapMayBegin(with touch: UITouch) -> Bool {
        if isStickerEditing { return touch.type == .direct || touch.type == .pencil }
        return selectedSticker != nil && touch.type == .direct
    }

    /// Held on a sticker: selected, and it follows the finger at once (lifting without moving leaves it selected).
    @objc fileprivate func handleStickerPress(_ recognizer: UILongPressGestureRecognizer) {
        let location = recognizer.location(in: view)
        switch recognizer.state {
        case .began:
            guard stickersMayChange, let hit = sticker(atScreen: location) else { return }
            selectedSticker = (layout.sheets[hit.sheet].id, layout.sheets[hit.sheet].stickers[hit.sticker].id)
            stickerPressStart = location
            // With finger drawing the press may have begun a stroke: it is dropped (switching drawing off cancels it).
            let drawing = canvas.drawingGestureRecognizer
            if drawing.state == .began || drawing.state == .changed {
                drawing.isEnabled = false
                drawing.isEnabled = true
            }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            dragSticker(.zero, state: .began, resizing: false)
        case .changed:
            guard let start = stickerPressStart else { return }
            dragSticker(CGPoint(x: location.x - start.x, y: location.y - start.y), state: .changed, resizing: false)
        case .ended, .cancelled, .failed:
            guard stickerPressStart != nil else { return }
            stickerPressStart = nil
            dragSticker(.zero, state: recognizer.state == .ended ? .ended : .cancelled, resizing: false)
        default:
            break
        }
    }

    /// In "Sticker bearbeiten" a tap selects the sticker under it (or lets go); otherwise a tap beside the selected one
    /// lets go of it.
    @objc fileprivate func handleStickerTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let location = recognizer.location(in: view)
        if isStickerEditing {
            selectSticker(atScreen: location)
            return
        }
        guard let selected = selectedIndices else { return }
        let rect = layout.sheets[selected.sheet].stickers[selected.sticker].rect(in: geometry.frames[selected.sheet].frame)
        if !ReaderStickerHit.area(rect, zoom: canvas.zoomScale).contains(layoutPoint(location)) { deselectSticker() }
    }

    func deselectSticker() {
        guard selectedSticker != nil else { return }
        selectedSticker = nil
        let dragging = stickerDrag != nil
        stickerDrag = nil
        stickerDragCurrent = nil
        if dragging {
            applyGestureState()
            syncViews()
        }
        updateStickerEditor()
    }

    /// The editor on the selected sticker (as it is dragged: the drag's state), or hidden; in "Sticker bearbeiten" the
    /// outlines of every sticker on screen.
    fileprivate func updateStickerEditor() {
        let zoom = canvas.zoomScale
        let offset = visibleOffset
        if isStickerEditing {
            let visible = CGRect(x: offset.x / max(zoom, 0.0001), y: offset.y / max(zoom, 0.0001),
                                 width: canvas.bounds.width / max(zoom, 0.0001), height: canvas.bounds.height / max(zoom, 0.0001))
            var rects: [CGRect] = []
            let count = min(layout.sheets.count, geometry.frames.count)
            for index in geometry.sheets(intersecting: visible.minY - visible.height, visible.maxY + visible.height) where index < count {
                let frame = geometry.frames[index].frame
                for sticker in layout.sheets[index].stickers {
                    let rect = sticker.rect(in: frame)
                    if rect.intersects(visible) { rects.append(ReaderStickerHit.screenRect(rect, zoom: zoom, offset: offset)) }
                }
            }
            stickerEditor.showOutlines(rects)
        } else {
            stickerEditor.showOutlines([])
        }
        guard let selected = selectedIndices else {
            if selectedSticker != nil {
                selectedSticker = nil
                stickerDrag = nil
                stickerDragCurrent = nil
            }
            stickerEditor.show(nil, image: nil, dragging: false)
            return
        }
        let frame = geometry.frames[selected.sheet].frame
        let sticker = layout.sheets[selected.sheet].stickers[selected.sticker]
        let shown = stickerDragCurrent ?? sticker
        let screen = ReaderStickerHit.screenRect(shown.rect(in: frame), zoom: zoom, offset: offset)
        // In the correction mode a sketch is taken off by its card's button: no bar of its own (it would lie under the
        // card or beside the clear part). While a card is up the Pencil moves it too (it writes nothing then).
        stickerEditor.setPencilMoves(isCorrectionCardUp)
        stickerEditor.show(screen, image: stickerDrag != nil ? ReaderStickerArt.image(sticker.image, in: directory) : nil,
                           dragging: stickerDrag != nil, actions: !(correctionBlur.isActive && sticker.sketch != nil))
    }

    /// The correction mode shows a card (not correcting, not the end): nothing is written on the page then.
    var isCorrectionCardUp: Bool { correctionBlur.isActive && correctionFocus?.cardHeight != nil }

    fileprivate func dragSticker(_ translation: CGPoint, state: UIGestureRecognizer.State, resizing: Bool) {
        guard let selected = selectedIndices, canEditStructure else {
            if stickerDrag != nil {
                stickerDrag = nil
                stickerDragCurrent = nil
                applyGestureState()
                syncViews()
            }
            return
        }
        let sheetFrame = geometry.frames[selected.sheet].frame
        let unit = max(sheetFrame.width * canvas.zoomScale, 0.0001)
        let sheetHeight = Double(sheetFrame.height / max(sheetFrame.width, 0.0001))
        switch state {
        case .began:
            stickerDrag = layout.sheets[selected.sheet].stickers[selected.sticker]
            stickerDragCurrent = stickerDrag
            // No writing while a sticker is dragged.
            applyGestureState()
            syncViews()
        case .changed:
            guard let original = stickerDrag else { return }
            var moved = original
            if resizing {
                // Along the diagonal, aspect kept.
                let side = Double(translation.x + translation.y) / Double(unit)
                let factor = max(0.05, 1 + side / max(original.width + original.height, 0.0001))
                moved.width = original.width * factor
                moved.height = original.height * factor
                moved.x = original.x - original.width / 2 + moved.width / 2
                moved.y = original.y - original.height / 2 + moved.height / 2
            } else {
                moved.x = original.x + Double(translation.x) / Double(unit)
                moved.y = original.y + Double(translation.y) / Double(unit)
            }
            stickerDragCurrent = ReaderStickerGeometry.clamped(moved, sheetHeight: sheetHeight)
            updateStickerEditor()
            // A sketch moved in the correction mode stays in the clear.
            if correctionBlur.isActive, original.sketch != nil { reportCorrectionFrames() }
        case .ended:
            let final = stickerDragCurrent
            stickerDrag = nil
            stickerDragCurrent = nil
            applyGestureState()
            if let final, final != layout.sheets[selected.sheet].stickers[selected.sticker] {
                var changed = layout
                changed.sheets[selected.sheet].stickers[selected.sticker] = final
                applyStickers(changed, actionName: resizing ? tr("Stickergröße ändern") : tr("Sticker verschieben"))
            } else {
                syncViews()
            }
        default:
            stickerDrag = nil
            stickerDragCurrent = nil
            applyGestureState()
            syncViews()
        }
    }

    fileprivate func stickerAction(_ action: ReaderStickerEditorView.Action) {
        guard let selected = selectedIndices, canEditStructure else { return }
        var changed = layout
        var stickers = changed.sheets[selected.sheet].stickers
        let sticker = stickers[selected.sticker]
        let name: String
        switch action {
        case .delete:
            stickers.remove(at: selected.sticker)
            selectedSticker = nil
            name = tr("Sticker löschen")
        case .duplicate:
            guard stickers.count < ReaderStickerGeometry.maxPerSheet else { return }
            var copy = sticker
            copy.id = UUID().uuidString
            // A copy is the user's own picture: the sketch's button takes only the one it laid.
            copy.sketch = nil
            copy.x += 0.03
            copy.y += 0.03
            let frame = geometry.frames[selected.sheet].frame
            copy = ReaderStickerGeometry.clamped(copy, sheetHeight: Double(frame.height / max(frame.width, 0.0001)))
            stickers.append(copy)
            selectedSticker = (changed.sheets[selected.sheet].id, copy.id)
            name = tr("Sticker duplizieren")
        case .forward:
            guard selected.sticker < stickers.count - 1 else { return }
            stickers.append(stickers.remove(at: selected.sticker))
            name = tr("Sticker nach vorn")
        case .backward:
            guard selected.sticker > 0 else { return }
            stickers.insert(stickers.remove(at: selected.sticker), at: 0)
            name = tr("Sticker nach hinten")
        }
        changed.sheets[selected.sheet].stickers = stickers
        applyStickers(changed, actionName: name)
    }

    /// A sticker change as one undoable step, saved at once (the ink stays as it is).
    private func applyStickers(_ changed: ReaderLayout, actionName: String) {
        apply(DocumentState(layout: changed, drawing: documentDrawing, marks: reviewMarks, regions: correctionRegions),
              drawingChanged: false, actionName: actionName)
    }

    func placeSticker(at url: URL) -> Bool {
        guard canEditStructure, !layout.sheets.isEmpty, geometry.frames.count == layout.sheets.count,
              let stored = storeStickerPicture(at: url) else { return false }
        let viewport = visibleLayoutRect
        let index = min(max(currentSheet, 0), layout.sheets.count - 1)
        let frame = geometry.frames[index]
        let visible = viewport.intersection(frame.frame)
        let center = visible.isNull || visible.isEmpty ? CGPoint(x: frame.frame.midX, y: frame.frame.midY) : CGPoint(x: visible.midX, y: visible.midY)
        let share = ReaderStickerGeometry.clampShare(UserDefaults.standard.object(forKey: ReaderStickerGeometry.sizeKey))
        // A pack picture with a width of its own ("Größe auf dem Blatt") gets that, the others the default size.
        let size = ReaderStickerGeometry.newSize(fixedWidthMM: StickerStore.shared.fixedWidth(forPictureAt: url), share: share,
                                                 imageSize: stored.pixels,
                                                 format: layout.sheets[index].formatSize(pageSize: { self.pageSize($0) }))
        let width = Double(frame.frame.width)
        let sticker = ReaderSticker(id: UUID().uuidString, image: stored.name, x: Double(center.x - frame.frame.minX) / width,
                                    y: Double(center.y - frame.frame.minY) / width, width: size.width, height: size.height)
        return addSticker(sticker, on: index, actionName: tr("Sticker einfügen"))
    }

    func placePictures(_ urls: [URL]) -> Int {
        guard canEditStructure, !urls.isEmpty, !layout.sheets.isEmpty, geometry.frames.count == layout.sheets.count else { return 0 }
        let index = min(max(currentSheet, 0), layout.sheets.count - 1)
        guard layout.sheets[index].stickers.count + urls.count <= ReaderStickerGeometry.maxPerSheet else { return 0 }
        // All or nothing: one picture that cannot be stored and none is laid (the scan is kept, ScanFinish.placeOnSheet).
        var stored: [(name: String, pixels: CGSize)] = []
        for url in urls {
            guard let one = storeStickerPicture(at: url) else { return 0 }
            stored.append(one)
        }
        let frame = geometry.frames[index].frame
        let seen = visibleLayoutRect.intersection(frame)
        // Hardly any of the sheet on screen (scrolled to its very edge): its middle instead.
        let visible = seen.isNull || seen.width < frame.width * 0.15 || seen.height < 40 ? frame : seen
        let unit = Double(max(frame.width, 0.0001))
        let sheetHeight = Double(frame.height) / unit
        var changed = layout
        var last: String?
        for (offset, picture) in stored.enumerated() {
            let rect = ScanGeometry.onSheetRect(pixels: picture.pixels, visible: visible, index: offset)
            let sticker = ReaderSticker(id: UUID().uuidString, image: picture.name, x: Double(rect.midX - frame.minX) / unit,
                                        y: Double(rect.midY - frame.minY) / unit, width: Double(rect.width) / unit,
                                        height: Double(rect.height) / unit)
            let clamped = ReaderStickerGeometry.clamped(sticker, sheetHeight: sheetHeight)
            changed.sheets[index].stickers.append(clamped)
            last = clamped.id
        }
        if let last { selectedSticker = (changed.sheets[index].id, last) }
        applyStickers(changed, actionName: stored.count == 1 ? tr("Bild aufs Blatt legen") : tr("Bilder aufs Blatt legen"))
        return stored.count
    }

    /// The correction sketch's picture laid by CorrectionSketchPlacement: its size from the clear part on screen (not
    /// from the sheet or the sticker setting), beside the region it explains, never under the card.
    func placeSketch(at url: URL, key: String, beside region: String?) -> Bool {
        guard canEditStructure, !layout.sheets.isEmpty, geometry.frames.count == layout.sheets.count else { return false }
        // Never a second copy: it lies there already.
        if layout.sheets.contains(where: { $0.stickers.contains { $0.sketch == key } }) { return true }
        guard let stored = storeStickerPicture(at: url) else { return false }
        let viewport = visibleLayoutRect
        // The sheet of the spot while it is on screen, else that of the example, else the current one.
        var index = min(max(currentSheet, 0), layout.sheets.count - 1)
        var spot: CGRect?
        for id in [region, correctionFocus?.example] {
            guard let id, let found = correctionRegions.first(where: { $0.id == id }),
                  let at = layout.sheets.firstIndex(where: { $0.id == found.sheetID }), let rect = documentRect(ofRegion: id),
                  rect.intersects(viewport.intersection(geometry.frames[at].frame)) else { continue }
            index = at
            spot = rect
            break
        }
        let frame = geometry.frames[index].frame
        let plan = correctionFocus != nil ? controller?.correctionStage.plan : nil
        let stage = plan?.stage ?? view.bounds.inset(by: view.safeAreaInsets)
        var hole: CGRect?
        if correctionBlur.isActive, let focus = correctionFocus {
            hole = CorrectionStageGeometry.report(focus: focus, rects: correctionRects(for: focus), zoom: canvas.zoomScale,
                                                  visibleOffset: visibleOffset).hole
        }
        let ink = ReaderInkEditor.strokes(of: documentDrawing, intersecting: viewport.intersection(frame)).map(\.renderBounds)
        let scene = CorrectionSketchPlacement.Scene(zoom: canvas.zoomScale, visibleOffset: visibleOffset, stage: stage, card: plan?.card,
                                                    hole: hole, sheet: frame, spot: spot, ink: ink)
        guard let placed = CorrectionSketchPlacement.frame(imageSize: stored.pixels, in: scene) else { return false }
        let unit = Double(max(frame.width, 0.0001))
        let sticker = ReaderSticker(id: UUID().uuidString, image: stored.name, x: Double(placed.midX - frame.minX) / unit,
                                    y: Double(placed.midY - frame.minY) / unit, width: Double(placed.width) / unit,
                                    height: Double(placed.height) / unit, sketch: key)
        return addSticker(sticker, on: index, actionName: tr("Skizze aufs Blatt legen"))
    }

    /// Every sticker laid from the sketch `key` off the sheets, one undoable step.
    func removeSketch(_ key: String) {
        guard canEditStructure else { return }
        var changed = layout
        var removed = false
        for index in changed.sheets.indices {
            let before = changed.sheets[index].stickers.count
            changed.sheets[index].stickers.removeAll { $0.sketch == key }
            removed = removed || changed.sheets[index].stickers.count != before
        }
        guard removed else { return }
        if let selected = selectedSticker, !changed.sheets.contains(where: { $0.id == selected.sheet && $0.stickers.contains { $0.id == selected.sticker } }) {
            deselectSticker()
        }
        applyStickers(changed, actionName: tr("Skizze vom Blatt nehmen"))
    }

    /// The part of the document on screen (layout coordinates).
    private var visibleLayoutRect: CGRect {
        let zoom = max(canvas.zoomScale, 0.0001)
        let offset = visibleOffset
        return CGRect(x: offset.x / zoom, y: offset.y / zoom, width: canvas.bounds.width / zoom, height: canvas.bounds.height / zoom)
    }

    /// The PNG at `url` stored in the document's stickers folder: its name and pixel size (only its aspect is used).
    private func storeStickerPicture(at url: URL) -> (name: String, pixels: CGSize)? {
        guard let data = try? Data(contentsOf: url), ReaderStickerFiles.isPNG(data), data.count <= ReaderStickerFiles.maxBytes,
              let pixels = StickerImport.pixelSize(data), let name = try? ReaderStickerFiles.store(data, in: directory) else { return nil }
        return (name, pixels)
    }

    /// `sticker` (clamped to the sheet) added on sheet `index` and selected, one undoable step.
    private func addSticker(_ sticker: ReaderSticker, on index: Int, actionName: String) -> Bool {
        guard layout.sheets[index].stickers.count < ReaderStickerGeometry.maxPerSheet else { return false }
        let frame = geometry.frames[index].frame
        let clamped = ReaderStickerGeometry.clamped(sticker, sheetHeight: Double(frame.height / max(frame.width, 0.0001)))
        var changed = layout
        changed.sheets[index].stickers.append(clamped)
        selectedSticker = (changed.sheets[index].id, clamped.id)
        applyStickers(changed, actionName: actionName)
        return true
    }
}

// MARK: - Book ("Ansicht: Buch")

extension ReaderViewController: ReaderBookHost {
    /// From the controller: the book on or off (the sheet in the middle of the screen is the one it opens at).
    func setBookMode(_ on: Bool) {
        guard on != bookWanted else { return }
        bookWanted = on
        updateBookState()
    }

    /// Shows the book or the scroll view as asked and allowed: the book needs a positioned document and no correction
    /// mode. `index`: the sheet the book opens at (the one in the middle of the screen if nil).
    private func updateBookState(at index: Int? = nil) {
        let wanted = bookWanted && source != nil && isPositioned && !geometry.frames.isEmpty
            && !correctionBlur.isActive && correctionFocus == nil
        guard wanted != bookActive else { return }
        if wanted { enterBook(at: index ?? currentSheet) } else { leaveBook() }
    }

    private func enterBook(at index: Int) {
        bookActive = true
        bookSheet = min(max(index, 0), max(geometry.frames.count - 1, 0))
        deselectSticker()
        scrubber.hideImmediately()
        scrubber.isHidden = true
        applyScrollingStyle()
        // The background goes over the canvas, with a hole where the sheet is.
        backdrop.removeFromSuperview()
        backdrop.frame = bookCurtain.bounds
        bookCurtain.addSubview(backdrop)
        bookCurtain.isHidden = false
        bookTurner.isEnabled = true
        showBookSheet(bookSheet)
        schedulePublish()
    }

    /// Back to the scroll view at fit width, the sheet the book showed at the top.
    private func leaveBook() {
        bookTurner.isEnabled = false
        bookActive = false
        bookSpreadShown = false
        bookCurtain.isHidden = true
        bookMirror.isHidden = true
        bookMirror.setInk(nil, frame: .zero, key: nil)
        bookPictures.removeAll()
        bookInkQueue.removeAll()
        backdrop.removeFromSuperview()
        backdrop.frame = underlay.bounds
        underlay.insertSubview(backdrop, at: 0)
        scrubber.isHidden = false
        applyScrollingStyle()
        if !canvas.isScrollEnabled { canvas.isScrollEnabled = true }
        applyGestureState()
        guard source != nil, isPositioned, view.bounds.width > 1 else {
            // The other page's sheet view goes back under the canvas.
            if source != nil { syncViews() }
            return
        }
        let sheet = bookSheet
        guard applyZoomLimits() else { return }
        let target = min(max(fitScale, canvas.minimumZoomScale), canvas.maximumZoomScale)
        if abs(canvas.zoomScale - target) > 0.0001 { canvas.zoomScale = target }
        updateContentSize()
        updateInsets()
        centerColumnIfNarrow()
        scrollToSheet(sheet, animated: false)
        publishZoom()
    }

    /// Shows sheet `index` whole in the middle of the screen (the book's zoom for it) — held across, with the other
    /// page of its spread beside it — at once.
    private func showBookSheet(_ index: Int) {
        guard bookActive, !geometry.frames.isEmpty else { return }
        bookSheet = min(max(index, 0), geometry.frames.count - 1)
        let spread = ReaderBook.showsSpread(viewSize: view.bounds.size, count: geometry.frames.count)
        if spread != bookSpreadShown {
            bookSpreadShown = spread
            // One page or two: the page turner is made anew for it.
            bookTurner.reset()
        }
        guard applyZoomLimits(), let fit = bookFitZoom() else { return }
        if abs(canvas.zoomScale - fit) > 0.0001 { canvas.zoomScale = fit }
        updateContentSize()
        updateInsets()
        setOffsetY(canvas.contentOffset.y)
        applyBookScrolling()
        syncViews()
        // Under the pictures of a turn (a chain of turns may go on) the other page's ink comes a moment later; shown
        // as it is, at once.
        updateBookMirrorInk(urgent: !bookTurner.isTurning)
        scheduleBookPrefetch()
    }

    /// The screen around the book's sheet: below the bar at the top, above the pen bar of the system when it is docked.
    private func bookViewport() -> ReaderBook.Viewport {
        let chrome = controller?.chromeInsets ?? .zero
        let top = max(Self.topInset, view.safeAreaInsets.top + 40, chrome.top)
        let bottom = max(view.safeAreaInsets.bottom, toolPickerObscuredHeight, chrome.bottom) + Self.bottomMargin
        let side = max(12, view.safeAreaInsets.left, view.safeAreaInsets.right)
        return ReaderBook.Viewport(size: view.bounds.size, top: top, bottom: bottom, side: side)
    }

    /// The sheet that takes the pen, in the document.
    private var bookFrame: CGRect? {
        guard !geometry.frames.isEmpty else { return nil }
        return geometry.frames[min(max(bookSheet, 0), geometry.frames.count - 1)].frame
    }

    /// The spread shown (held across), nil for one page.
    private var bookSpread: ReaderBook.Spread? {
        guard bookActive, bookSpreadShown, !geometry.frames.isEmpty else { return nil }
        return ReaderBook.spread(of: bookSheet, count: geometry.frames.count)
    }

    /// The other page of the spread shown, nil without one (one page, or the empty page beside the first or last).
    private var bookPartner: Int? {
        guard let spread = bookSpread else { return nil }
        let other = spread.left == bookSheet ? spread.right : spread.left
        return other.flatMap { $0 >= 0 && $0 < geometry.frames.count && $0 != bookSheet ? $0 : nil }
    }

    /// Where the spread lies while the active sheet stays at its own frame (ReaderBook.spreadFrames).
    private var bookSpreadFrames: ReaderBook.SpreadFrames? {
        guard let spread = bookSpread, let frame = bookFrame else { return nil }
        let other = bookPartner.map { geometry.frames[$0].frame.size }
        return ReaderBook.spreadFrames(active: frame, other: other, activeOnLeft: spread.left == bookSheet)
    }

    /// What the book holds in the screen (layout coordinates): the sheet, or the spread with both pages.
    private var bookShownRect: CGRect? { bookSpreadFrames?.union ?? bookFrame }

    /// The zoom at which the book's sheet (or spread) fits the screen.
    private func bookFitZoom() -> CGFloat? {
        guard bookActive, view.bounds.width > 1, view.bounds.height > 1, let shown = bookShownRect else { return nil }
        return ReaderBook.fitZoom(sheet: shown.size, viewport: bookViewport())
    }

    /// Insets that hold the scroll view on the book's sheet (or spread): in the middle while it fits, from edge to edge
    /// zoomed in.
    private func bookInsets() -> UIEdgeInsets? {
        guard bookActive, let shown = bookShownRect, view.bounds.width > 1 else { return nil }
        let insets = ReaderBook.insets(sheet: shown, contentWidth: ReaderLayoutMetrics.contentWidth,
                                       contentHeight: geometry.contentHeight, zoom: canvas.zoomScale, viewport: bookViewport())
        return UIEdgeInsets(top: insets.top, left: insets.left, bottom: insets.bottom, right: insets.right)
    }

    /// Zoomed in, the page scrolls within the sheet (and does not turn); at the whole sheet a finger turns it.
    private func applyBookScrolling() {
        guard bookActive, let fit = bookFitZoom() else { return }
        let zoomedIn = ReaderBook.isZoomedIn(zoom: canvas.zoomScale, fit: fit)
        if canvas.isScrollEnabled != zoomedIn {
            canvas.isScrollEnabled = zoomedIn
            applyGestureState()
        }
    }

    /// The curtain's hole follows the sheet on screen (every scroll and zoom step: a path, no drawing), the other page
    /// of a spread lies beside it.
    private func updateBookCurtain() {
        // While the pictures of a turn are up the curtain is closed: an empty page of a spread (left of the first sheet,
        // right of the last) shows the background through the turning pictures, not the canvas's sheet underneath.
        let rect = bookCurtainClosed ? .null : bookPageRect
        let spine = bookArrangement.map { ReaderBook.spineEdge(of: bookSheet, in: $0) } ?? .none
        bookCurtain.setPage(rect, radius: bookPageCornerRadius, spine: spine,
                            halo: darkPaper ? ReaderBackdropView.darkSheetHalo : nil, haloRadius: Self.darkHaloOnScreen)
        updateBookMirror()
    }

    /// The other page of a spread: its sheet view, ink and marks shifted from the sheet's place in the document to its
    /// slot beside the active sheet; hidden without one.
    private func updateBookMirror() {
        guard !bookCurtainClosed, let frames = bookSpreadFrames, let partner = bookPartner else {
            if !bookMirror.isHidden { bookMirror.isHidden = true }
            return
        }
        let real = geometry.frames[partner].frame
        bookMirror.sync(zoom: canvas.zoomScale, offset: visibleOffset,
                        shift: CGPoint(x: frames.slot.minX - real.minX, y: frames.slot.minY - real.minY))
        bookMirror.exclude(bookPageRect.intersection(bookMirror.bounds))
        if bookMirror.isHidden { bookMirror.isHidden = false }
    }

    /// The ink of the other page as a picture, as sharp as the zoom needs (at most four pixels per layout unit and 16
    /// million pixels). `urgent`: now (the page has just come there); else in a later turn of the run loop.
    private func updateBookMirrorInk(urgent: Bool) {
        guard let partner = bookPartner, partner < layout.sheets.count else {
            if bookMirror.inkKey != nil { bookMirror.setInk(nil, frame: .zero, key: nil) }
            return
        }
        let frame = geometry.frames[partner].frame
        let displayScale = max(traitCollection.displayScale, 1)
        var scale = min(max(canvas.zoomScale, 0.05) * displayScale, 4)
        scale = min(scale, sqrt(16_000_000 / max(frame.width * frame.height, 1)))
        // Rendered again when the zoom needs a third more (or much less) than the picture has.
        let id = layout.sheets[partner].id
        let ink = bookInkStamp(partner)
        if let key = bookMirror.inkKey, key.hasPrefix("\(id)|\(ink)|\(darkPaper)|"), bookMirror.inkFrame == frame,
           let had = Double(key.split(separator: "|").last ?? ""), Double(scale) <= had * 1.34, Double(scale) >= had * 0.5 {
            return
        }
        let key = "\(id)|\(ink)|\(darkPaper)|\(Double(scale))"
        guard urgent else {
            guard !isBookMirrorInkScheduled else { return }
            isBookMirrorInkScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isBookMirrorInkScheduled = false
                guard !self.isTornDown, self.bookActive else { return }
                self.updateBookMirrorInk(urgent: true)
            }
            return
        }
        let strokes = sheetStrokes(partner)
        let image = strokes.isEmpty ? nil
            : ReaderInkImageRenderer.image(of: PKDrawing(strokes: strokes), from: frame, scale: scale, dark: darkPaper)
        bookMirror.setInk(image, frame: frame, key: key)
    }

    /// A Pencil (or a drawing finger) touches the other page of a spread: it takes the pen. The canvas moves so that
    /// its sheet stands exactly where it was shown and the one before is shown beside it — nothing moves on screen, and
    /// the stroke this touch begins lands on that sheet (UIKit asks this before PencilKit sees the touch). A lone finger
    /// does the same (a sticker there may then be held), never while anything else is under way.
    func bookTouchBegins(_ touch: UITouch) {
        guard bookActive, bookPartner != nil, touch.phase == .began, source != nil, correctionFocus == nil,
              !isSplitModeActive, !isDivideModeActive, stickerDrag == nil,
              !canvas.isZooming, !canvas.isDragging, !canvas.isDecelerating, !canvas.isZoomBouncing else { return }
        let location = touch.location(in: view)
        guard bookPartnerRect.contains(location), !bookPageRect.contains(location) else { return }
        // A stroke under way stays where it is.
        let drawing = canvas.drawingGestureRecognizer.state
        guard drawing != .began, drawing != .changed else { return }
        switch touch.type {
        case .pencil:
            break
        case .direct:
            // A finger: alone on the glass (not the hand beside a Pencil, not one of two fingers).
            guard bookTurner.touchesDown == 0, !palmGuard.isPencilDown else { return }
        default:
            return
        }
        swapBookPages()
    }

    /// The other page of the spread takes the pen (ReaderBook.swappedOffset).
    private func swapBookPages() {
        guard let frames = bookSpreadFrames, let partner = bookPartner else { return }
        let zoom = canvas.zoomScale
        let offset = ReaderBook.swappedOffset(canvas.contentOffset, slot: frames.slot, frame: geometry.frames[partner].frame, zoom: zoom)
        deselectSticker()
        bookSheet = partner
        // The scroll range moves along with it (ReaderBook.insets of the new spread), then the offset: exactly where the
        // sheet was shown, inside the new range.
        updateInsets()
        canvas.contentOffset = offset
        // The page that had the pen is drawn beside it now: its ink at once, its sheet view moves along (syncViews).
        updateBookMirrorInk(urgent: true)
        syncViews()
        scheduleBookPrefetch()
    }

    // ReaderBookHost

    var bookContainer: UIView { view }

    var bookParent: UIViewController { self }

    var bookSheetCount: Int { geometry.frames.count }

    var bookArrangement: ReaderBook.Arrangement? {
        guard bookActive, !geometry.frames.isEmpty else { return nil }
        return bookSpread.map(ReaderBook.Arrangement.spread) ?? .single(min(max(bookSheet, 0), geometry.frames.count - 1))
    }

    /// The sheet that takes the pen, on screen.
    var bookPageRect: CGRect {
        guard let frame = bookFrame else { return .null }
        return ReaderBook.screenRect(sheet: frame, zoom: canvas.zoomScale, offset: visibleOffset)
    }

    /// The other page of a spread on screen (.null without one).
    private var bookPartnerRect: CGRect {
        guard let frames = bookSpreadFrames, bookPartner != nil else { return .null }
        return ReaderBook.screenRect(sheet: frames.slot, zoom: canvas.zoomScale, offset: visibleOffset)
    }

    var bookPageCornerRadius: CGFloat { sheetCornerRadius * canvas.zoomScale }

    /// The app's own ruler (ReaderRuler) as PencilKit's: one finger belongs to it.
    var bookNeedsTwoFingers: Bool { fingerDraws || isRulerShown || ruler.isVisible }

    func bookMayTurn(_ touch: UITouch?) -> Bool {
        // A touch on the ruler moves the ruler, never the page (nor taps at the edge).
        if let touch, ruler.claims(touch) { return false }
        guard bookActive, source != nil, !isSplitModeActive, !isDivideModeActive, !isStickerEditing, stickerDrag == nil,
              correctionFocus == nil, !canvas.isZooming, !canvas.isDragging, !canvas.isDecelerating,
              let fit = bookFitZoom(), !ReaderBook.isZoomedIn(zoom: canvas.zoomScale, fit: fit) else { return false }
        if let touch { return palmGuard.allowsPageTurn(touch) }
        return !palmGuard.holdsPageTurn
    }

    func bookResting(_ arrangement: ReaderBook.Arrangement) -> ReaderBookResting? {
        let count = geometry.frames.count
        guard count > 0, view.bounds.width > 1, view.bounds.height > 1 else { return nil }
        let viewport = bookViewport()
        switch arrangement {
        case let .single(index):
            guard index >= 0, index < count else { return nil }
            let frame = geometry.frames[index].frame
            let resting = ReaderBook.restingRects([frame], shown: frame, viewport: viewport)
            return ReaderBookResting(pages: resting.rects[0], sheets: [index: resting.rects[0]],
                                     cornerRadius: sheetCornerRadius * resting.zoom)
        case let .spread(spread):
            guard let active = spread.first, active >= 0, active < count else { return nil }
            let other = spread.left == active ? spread.right : spread.left
            let frames = ReaderBook.spreadFrames(active: geometry.frames[active].frame,
                                                 other: other.flatMap { $0 < count ? geometry.frames[$0].frame.size : nil },
                                                 activeOnLeft: spread.left == active)
            let resting = ReaderBook.restingRects([frames.union, frames.active, frames.slot], shown: frames.union, viewport: viewport)
            var sheets = [active: resting.rects[1]]
            if let other, other < count { sheets[other] = resting.rects[2] }
            return ReaderBookResting(pages: resting.rects[0], sheets: sheets, cornerRadius: sheetCornerRadius * resting.zoom)
        }
    }

    func bookShow(_ arrangement: ReaderBook.Arrangement, active: Int) {
        guard bookActive else { return }
        let sheet = arrangement.sheets.contains(active) ? active : arrangement.sheets.first ?? bookSheet
        deselectSticker()
        showBookSheet(sheet)
        schedulePublish()
    }

    func bookCanvasDrawn(_ sheets: [Int]) -> Bool {
        sheets.allSatisfy { index in
            guard index >= 0, index < layout.sheets.count, let view = sheetViews[layout.sheets[index].id] else { return true }
            return view.tilesDrawn
        }
    }

    func bookTurningChanged(_ turning: Bool) {
        // A turn takes the selection with it (the sticker's frame would stay over the page that went).
        if turning { deselectSticker() }
        // Closed under the pictures, open again (with the canvas on its sheets) before they go.
        guard bookCurtainClosed != turning else { return }
        bookCurtainClosed = turning
        if bookActive { updateBookCurtain() }
    }

    // MARK: Pictures of the sheets for turning

    func bookPicture(_ index: Int, width: CGFloat, urgent: Bool) -> ReaderBookPicture {
        guard source != nil, index >= 0, index < layout.sheets.count, index < geometry.frames.count, width >= 1, width.isFinite else {
            return ReaderBookPicture(fill: .white)
        }
        let sheet = layout.sheets[index]
        let frame = geometry.frames[index]
        let fill = ReaderSheetPainter(kind: sheet.kind, size: frame.size, source: nil).baseColor.shown(tint: paperTint, dark: darkPaper).uiColor
        let displayScale = max(traitCollection.displayScale, 1)
        let pixels = max(1, Int((width * displayScale).rounded()))
        let paperKey = "\(layoutVersion)|\(pixels)|\(paperTint)|\(darkPaper)"
        let inkKey = "\(bookInkStamp(index))|\(pixels)|\(darkPaper)"
        var entry = bookPictures[sheet.id] ?? BookPicture()
        if entry.paperKey != paperKey {
            let painter = self.painter(for: index, stickers: false)
            let directory = self.directory, tint = paperTint, dark = darkPaper
            if urgent {
                entry.paper = ReaderBookPaper.image(painter: painter, sheet: sheet, directory: directory, pixelWidth: pixels,
                                                    scale: displayScale, tint: tint, dark: dark)
                entry.paperKey = paperKey
                entry.pendingPaper = nil
            } else if entry.pendingPaper != paperKey {
                entry.pendingPaper = paperKey
                let id = sheet.id
                bookQueue.async { [weak self] in
                    let image = ReaderBookPaper.image(painter: painter, sheet: sheet, directory: directory, pixelWidth: pixels,
                                                      scale: displayScale, tint: tint, dark: dark)
                    DispatchQueue.main.async {
                        guard let self, !self.isTornDown, var current = self.bookPictures[id], current.pendingPaper == paperKey else { return }
                        current.paper = image
                        current.paperKey = paperKey
                        current.pendingPaper = nil
                        self.bookPictures[id] = current
                        if let index = self.layout.sheets.firstIndex(where: { $0.id == id }) { self.bookTurner.pictureDidChange(index) }
                    }
                }
            }
        }
        if entry.inkKey != inkKey {
            if urgent {
                entry.ink = bookInkImage(index, pixelWidth: pixels)
                entry.inkKey = inkKey
            } else if !bookInkQueue.contains(where: { $0.id == sheet.id }) {
                bookInkQueue.append((sheet.id, width))
                scheduleBookInk()
            }
        }
        bookPictures[sheet.id] = entry
        return ReaderBookPicture(fill: fill, paper: entry.paperKey == paperKey ? entry.paper : nil,
                                 ink: entry.inkKey == inkKey ? entry.ink : nil)
    }

    /// The ink of sheet `index` as PencilKit draws it (dark sheets: light ink, as the canvas shows it), `pixelWidth`
    /// pixels wide; nil for a sheet without ink.
    private func bookInkImage(_ index: Int, pixelWidth: Int) -> UIImage? {
        let frame = geometry.frames[index].frame
        let strokes = sheetStrokes(index)
        guard !strokes.isEmpty, frame.width > 0 else { return nil }
        let scale = min(CGFloat(pixelWidth) / frame.width, sqrt(16_000_000 / max(frame.width * frame.height, 1)))
        return ReaderInkImageRenderer.image(of: PKDrawing(strokes: strokes), from: frame, scale: scale, dark: darkPaper)
    }

    /// Ink pictures asked for without hurry: one per turn of the run loop (PencilKit draws on the main thread).
    private func scheduleBookInk() {
        guard !isBookInkScheduled, !bookInkQueue.isEmpty else { return }
        isBookInkScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isBookInkScheduled = false
            guard !self.isTornDown, self.bookActive, !self.bookInkQueue.isEmpty else { return }
            let next = self.bookInkQueue.removeFirst()
            if let index = self.layout.sheets.firstIndex(where: { $0.id == next.id }), index < self.geometry.frames.count,
               var entry = self.bookPictures[next.id] {
                let pixels = max(1, Int((next.width * max(self.traitCollection.displayScale, 1)).rounded()))
                let key = "\(self.bookInkStamp(index))|\(pixels)|\(self.darkPaper)"
                if entry.inkKey != key {
                    entry.ink = self.bookInkImage(index, pixelWidth: pixels)
                    entry.inkKey = key
                    self.bookPictures[next.id] = entry
                    self.bookTurner.pictureDidChange(index)
                }
            }
            self.scheduleBookInk()
        }
    }

    /// What the ink on sheet `index` is now, cheaply (from the strokes of that sheet): its strokes, where they lie,
    /// their colours.
    private func bookInkStamp(_ index: Int) -> String {
        let strokes = sheetStrokes(index)
        var sum = 0.0
        for (position, stroke) in strokes.enumerated() {
            let bounds = stroke.renderBounds
            sum += Double(bounds.minX * 3 + bounds.minY * 5 + bounds.width * 7 + bounds.height * 11) * Double(position % 7 + 1)
            sum += Double(stroke.path.count)
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            stroke.ink.color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            sum += Double(red * 13 + green * 17 + blue * 19 + alpha * 23)
        }
        return "\(layoutVersion)-\(strokes.count)-\(sum)"
    }

    /// The pictures a turn may need soon — the sheets shown and those of the next and the last page (or spread) — are
    /// made without hurry; all others go (a large document never keeps more than six).
    private func scheduleBookPrefetch() {
        // Through the main queue, which also runs while a finger drags (a run loop timer would wait for it to let go,
        // and a fast chain of turns would find the pages after the next one not made).
        bookPrefetchTicket += 1
        let ticket = bookPrefetchTicket
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.bookPrefetchTicket == ticket else { return }
            self.prefetchBookPictures()
        }
    }

    private func prefetchBookPictures() {
        guard !isTornDown, bookActive, let arrangement = bookArrangement else { return }
        let count = geometry.frames.count
        var wanted: [Int: CGFloat] = [:]
        for shown in [arrangement, ReaderBook.target(of: arrangement, direction: 1, count: count),
                      ReaderBook.target(of: arrangement, direction: -1, count: count)].compactMap({ $0 }) {
            guard let resting = bookResting(shown) else { continue }
            for (index, rect) in resting.sheets where wanted[index] == nil { wanted[index] = rect.width }
        }
        let ids = Set(wanted.keys.compactMap { $0 < layout.sheets.count ? layout.sheets[$0].id : nil })
        bookPictures = bookPictures.filter { ids.contains($0.key) }
        bookInkQueue.removeAll { !ids.contains($0.id) }
        // The sheets shown first: they are the pages a turn lifts.
        for index in arrangement.sheets + wanted.keys.sorted() where wanted[index] != nil {
            _ = bookPicture(index, width: wanted[index] ?? 0, urgent: false)
        }
        // The page turner holds the pages shown now (made here, never inside a touch).
        bookTurner.preparePages()
    }

    /// The ink changed: the other page's picture and the turn's pictures follow (without hurry).
    private func bookInkChanged() {
        guard bookActive else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(refreshBookInk), object: nil)
        perform(#selector(refreshBookInk), with: nil, afterDelay: 0.4)
    }

    @objc private func refreshBookInk() {
        guard !isTornDown, bookActive else { return }
        updateBookMirrorInk(urgent: false)
        prefetchBookPictures()
    }

    /// The paper looks different now (tint, dark sheets): every picture is made again.
    private func bookLookChanged() {
        guard bookActive else { return }
        bookPictures.removeAll()
        bookInkQueue.removeAll()
        bookMirror.setInk(nil, frame: .zero, key: nil)
        updateBookMirrorInk(urgent: true)
        scheduleBookPrefetch()
    }
}

// MARK: - Correction mode

extension ReaderViewController {
    var correctionRegionIDs: Set<String> { Set(correctionRegions.map(\.id)) }

    func correctionLocator(for images: [ReviewImage]) -> CorrectionBuilder.Locate {
        let path = directory.standardizedFileURL.path
        let layout = self.layout, geometry = self.geometry
        return { box in
            let mark = ReviewMark(image: box.image, x: box.x, y: box.y, width: box.width, height: box.height, kind: "ok", text: "")
            guard let placed = ReaderReviewConverter.convert([mark], images: images, documentPath: path, layout: layout,
                                                              geometry: geometry).marks.first else { return nil }
            return (placed.sheetID, placed.rect)
        }
    }

    func sheetFrame(id: String) -> CGRect? {
        guard let index = layout.sheets.firstIndex(where: { $0.id == id }), index < geometry.frames.count else { return nil }
        return geometry.frames[index].frame
    }

    /// A region in document layout coordinates (nil: unknown or its sheet is gone).
    private func documentRect(ofRegion id: String?) -> CGRect? {
        guard let id, let region = correctionRegions.first(where: { $0.id == id }),
              let index = layout.sheets.firstIndex(where: { $0.id == region.sheetID }), index < geometry.frames.count else { return nil }
        return region.rect.offsetBy(dx: geometry.frames[index].frame.minX, dy: geometry.frames[index].frame.minY)
    }

    /// The mode is on screen: the blur is shown (with a hole over the example while locked) and the marks are hidden
    /// (the mode draws its own). Held by the session `owner`; its close (only its own) ends the lock as well and takes
    /// blur, paper and frames away, so nothing of the mode stays behind.
    func setCorrectionMode(_ open: Bool, owner: String) {
        if open {
            guard correctionLock.open(owner: owner) else { return }
        } else {
            let focused = correctionFocus != nil
            guard correctionLock.close(owner: owner) else { return }
            if focused { unlockCorrection() }
        }
        correctionBlur.setActive(open, animated: view.window != nil && !UIAccessibility.isReduceMotionEnabled)
        if !open { correctionBlur.setHole(nil) }
        correctionPaper.isHidden = !open
        updateCorrectionPaper()
        for view in sheetViews.values { applySheetEdges(to: view) }
        for view in overlayViews.values { view.setReviewVisible(reviewShown) }
        reportCorrectionFrames()
        // The correction mode moves through the document in the scroll view; the book comes back when it closes.
        updateBookState()
    }

    /// The sheets' corners: filled like what lies around them (the paper while the mode is open).
    private var sheetCornerFill: UIColor? { correctionBlur.isActive ? correctionPaper.backgroundColor : backdrop.cornerFill }
    /// The fine edge of the sheets on the light glow, and of dark sheets on any ground (none while the correction mode
    /// lies its paper around them).
    private var sheetOutline: UIColor? {
        correctionBlur.isActive ? nil : darkPaper ? ReaderBackdropView.darkSheetOutline : backdrop.sheetOutline
    }
    /// The soft light around dark sheets on a flat ground (black or a colour; a picture or the glow clips the corners,
    /// which leaves no room for it), not in the correction mode.
    private var sheetHalo: UIColor? {
        darkPaper && !correctionBlur.isActive && backdrop.cornerFill != nil ? ReaderBackdropView.darkSheetHalo : nil
    }
    /// The reader is shown light: the iPad's appearance, which the reader follows (ReaderScreen sets none of its own).
    private var shownLight: Bool { controller?.appearanceLight ?? (traitCollection.userInterfaceStyle != .dark) }

    /// The paper around the sheets: that of the example's sheet (the first sheet's before one is chosen).
    private func updateCorrectionPaper() {
        guard correctionBlur.isActive else { return }
        let region = correctionFocus.flatMap { focus in correctionRegions.first { $0.id == focus.example } }
        let sheet = region.flatMap { region in layout.sheets.first { $0.id == region.sheetID } } ?? layout.sheets.first
        var fill: ReaderColor?
        if case let .blank(_, color, _)? = sheet?.kind { fill = color }
        // Dark sheets: the paper around them is as dark as theirs.
        let paper = darkPaper ? (fill ?? .white).shown(tint: paperTint, dark: true)
            : CorrectionLayout.modeBackdrop(fill: fill, paperTint: paperTint)
        let color = UIColor(red: paper.red, green: paper.green, blue: paper.blue, alpha: 1)
        guard correctionPaper.backgroundColor != color else { return }
        correctionPaper.backgroundColor = color
        for view in sheetViews.values { view.setCornerFill(color) }
    }

    /// Marks are drawn: switched on and the correction mode not open.
    var reviewShown: Bool { reviewVisible && !correctionBlur.isActive }

    /// A new focus starts from scratch (CorrectionLockState): the zoom range of "verbessern" goes, the frames of the
    /// example before are dropped, the lock is worked out for the new example wherever it is (another sheet too).
    func setCorrectionFocus(_ focus: CorrectionFocus?) {
        let step = correctionLock.setFocus(focus, animate: true)
        // The frame of a selected sticker lies above the blur: only this example's sketch stays selected.
        if step != .none, correctionBlur.isActive, let selected = selectedIndices,
           !(focus?.sketches.contains(layout.sheets[selected.sheet].stickers[selected.sticker].sketch ?? "") ?? false) {
            deselectSticker()
        }
        switch step {
        case .none:
            return
        case .unlock:
            unlockCorrection()
        case let .lock(animated):
            endCorrectionAnimation()
            scrubber.hideImmediately()
            // The zoom range and insets of the example before go first, so the lock may zoom out again.
            applyZoomLimits()
            updateInsets()
            applyGestureState()
            // Nothing of the example before is drawn while the lock moves to the new one.
            controller?.correctionStage.update(frames: [:], area: nil, plan: controller?.correctionStage.plan)
            applyCorrectionLock(animated: animated)
            updateInsets()
        }
    }

    /// Back to the usual zoom range, insets and gestures, clamped where the lock left the page; no frames.
    private func unlockCorrection() {
        endCorrectionAnimation()
        applyZoomLimits()
        updateInsets()
        setOffsetY(canvas.contentOffset.y)
        applyGestureState()
        controller?.correctionStage.update(frames: [:], area: nil, plan: nil)
        controller?.correctionStage.update(sketches: [])
        syncViews()
        publishZoom()
    }

    /// Puts the example into the stage (CorrectionLayout); animated along the way (zoom and centre eased), at once
    /// when motion is reduced or the reader is not on screen.
    func applyCorrectionLock(animated: Bool) {
        guard let focus = correctionFocus, view.bounds.width > 1 else {
            reportCorrectionFrames()
            return
        }
        let rects = correctionRects(for: focus)
        guard let found = CorrectionStageGeometry.area(focus: focus, rects: rects) else {
            reportCorrectionFrames()
            return
        }
        let safe = view.safeAreaInsets
        let plan = CorrectionLayout.plan(view: view.bounds.size,
                                         safe: .init(top: safe.top, left: safe.left, bottom: safe.bottom, right: safe.right),
                                         cardHeight: focus.cardHeight)
        // The least zoom of "verbessern" goes first, so that the lock may zoom out again.
        if correctionFreeZoom != nil {
            correctionLock.relock()
            applyZoomLimits()
            updateInsets()
        }
        let lock = CorrectionLayout.lock(example: found.area, spot: CorrectionStageGeometry.spot(focus: focus, rects: rects),
                                         stage: plan.stage, minZoom: canvas.minimumZoomScale,
                                         maxZoom: min(canvas.maximumZoomScale, fitScale * 2.5))
        controller?.correctionStage.update(frames: controller?.correctionStage.frames ?? [:],
                                           area: controller?.correctionStage.area, plan: plan)
        endCorrectionAnimation()
        let zoom = max(canvas.zoomScale, 0.0001)
        let from = (zoom: zoom, center: CGPoint(x: (visibleOffset.x + plan.stage.midX) / zoom, y: (visibleOffset.y + plan.stage.midY) / zoom))
        let distance = hypot(from.center.x - lock.shown.midX, from.center.y - lock.shown.midY) * lock.zoom
        guard animated, view.window != nil, !UIAccessibility.isReduceMotionEnabled,
              abs(log(lock.zoom / zoom)) > 0.01 || distance > 2 else {
            setCorrectionView(zoom: lock.zoom, center: CGPoint(x: lock.shown.midX, y: lock.shown.midY), stage: plan.stage)
            settleCorrectionLock(lock)
            return
        }
        let link = CADisplayLink(target: self, selector: #selector(stepCorrectionAnimation))
        correctionAnimation = (link, CACurrentMediaTime(), from, lock, plan.stage)
        link.add(to: .main, forMode: .common)
    }

    @objc private func stepCorrectionAnimation() {
        guard let animation = correctionAnimation else { return }
        let duration = 0.55
        let t = min((CACurrentMediaTime() - animation.start) / duration, 1)
        // A spring-like ease: fast start, soft landing.
        let e = CGFloat(1 - pow(1 - t, 3) * (1 - 0.6 * t))
        let zoom = exp(log(animation.from.zoom) + (log(animation.to.zoom) - log(animation.from.zoom)) * e)
        let target = CGPoint(x: animation.to.shown.midX, y: animation.to.shown.midY)
        let center = CGPoint(x: animation.from.center.x + (target.x - animation.from.center.x) * e,
                             y: animation.from.center.y + (target.y - animation.from.center.y) * e)
        setCorrectionView(zoom: zoom, center: center, stage: animation.stage)
        if t >= 1 {
            endCorrectionAnimation()
            settleCorrectionLock(animation.to)
        }
    }

    /// The lock is reached: while correcting, pinch (down to the lock's zoom) and scrolling within the example open up.
    private func settleCorrectionLock(_ lock: CorrectionLayout.Lock) {
        correctionLock.settle(zoom: lock.zoom)
        guard correctionFreeZoom != nil else { return }
        applyZoomLimits()
        updateInsets()
        applyGestureState()
    }

    func endCorrectionAnimation() {
        correctionAnimation?.link.invalidate()
        correctionAnimation = nil
    }

    /// Zoom and position so that the layout point `center` is in the middle of `stage`.
    private func setCorrectionView(zoom: CGFloat, center: CGPoint, stage: CGRect) {
        let z = min(max(zoom, canvas.minimumZoomScale), canvas.maximumZoomScale)
        if abs(canvas.zoomScale - z) > 0.00001 { canvas.zoomScale = z }
        updateContentSize()
        let origin = contentOrigin
        let offset = CGPoint(x: center.x * z - stage.midX + origin.x, y: center.y * z - stage.midY + origin.y)
        if abs(canvas.contentOffset.x - offset.x) > 0.01 || abs(canvas.contentOffset.y - offset.y) > 0.01 {
            canvas.contentOffset = offset
        }
        syncViews()
    }

    /// The regions of `focus` in document layout coordinates.
    private func correctionRects(for focus: CorrectionFocus) -> [String: CGRect] {
        var rects: [String: CGRect] = [:]
        for id in [focus.example] + focus.watch + (focus.spot.map { [$0] } ?? []) where rects[id] == nil {
            if let rect = documentRect(ofRegion: id) { rects[id] = rect }
        }
        return rects
    }

    /// The example and the regions drawn over it on screen (view coordinates), and the blur's clear part around them
    /// (CorrectionStageGeometry: regions lying elsewhere are not drawn, so nothing plays under the blur).
    func reportCorrectionFrames() {
        guard correctionBlur.isActive || correctionFocus != nil else { return }
        let focus = correctionBlur.isActive ? correctionFocus : nil
        let report = CorrectionStageGeometry.report(focus: focus, rects: focus.map(correctionRects) ?? [:],
                                                    zoom: canvas.zoomScale, visibleOffset: visibleOffset)
        // The example's sketches laid on the sheet are drawn sharp wherever they lie (also while one is moved).
        let sketches = focus.map(correctionSketchFrames) ?? []
        correctionBlur.setHole(report.hole.map { hole in sketches.reduce(hole) { $0.union($1) } })
        updateCorrectionPaper()
        guard let stage = controller?.correctionStage, correctionFocus != nil else {
            controller?.correctionStage.update(sketches: [])
            return
        }
        stage.update(frames: report.frames, area: report.area, plan: stage.plan)
        stage.update(sketches: sketches)
    }

    /// The stickers laid from the focus's sketches, on screen (a dragged one where the drag has it), as far as they
    /// are on screen.
    private func correctionSketchFrames(_ focus: CorrectionFocus) -> [CGRect] {
        guard !focus.sketches.isEmpty else { return [] }
        let keys = Set(focus.sketches)
        let zoom = canvas.zoomScale, offset = visibleOffset
        var rects: [CGRect] = []
        for (index, sheet) in layout.sheets.enumerated() where index < geometry.frames.count {
            for sticker in sheet.stickers {
                guard let key = sticker.sketch, keys.contains(key) else { continue }
                let shown = selectedSticker?.sheet == sheet.id && selectedSticker?.sticker == sticker.id ? (stickerDragCurrent ?? sticker) : sticker
                let screen = ReaderStickerHit.screenRect(shown.rect(in: geometry.frames[index].frame), zoom: zoom, offset: offset)
                    .intersection(view.bounds)
                if !screen.isNull, screen.width > 1, screen.height > 1 { rects.append(screen) }
            }
        }
        return rects
    }

    func reviewImages(regions ids: [String]) async -> [ReviewImage] {
        guard source != nil, !layout.sheets.isEmpty, geometry.frames.count == layout.sheets.count else { return [] }
        let areas = ids.compactMap { id -> CGRect? in
            guard let rect = documentRect(ofRegion: id) else { return nil }
            return rect.insetBy(dx: -16, dy: -16).intersection(CGRect(x: 0, y: 0, width: ReaderLayoutMetrics.contentWidth,
                                                                       height: geometry.contentHeight))
        }
        return await reviewImages(areas: areas)
    }

    /// The correction mode's regions (ids) that pictures show: their middle inside a picture's area.
    func correctionRegionIDs(within images: [ReviewImage]) -> Set<String> {
        let path = directory.standardizedFileURL.path
        let shown = images.filter { $0.capture.documentPath == path }.map(\.capture.shown)
        return Set(correctionRegions.compactMap { region in
            guard let rect = documentRect(ofRegion: region.id) else { return nil }
            return shown.contains { $0.insetBy(dx: -1, dy: -1).contains(CGPoint(x: rect.midX, y: rect.midY)) } ? region.id : nil
        })
    }

    /// One picture per area (document layout coordinates), numbered in this order.
    func reviewImages(areas: [CGRect]) async -> [ReviewImage] {
        guard let source, !layout.sheets.isEmpty, geometry.frames.count == layout.sheets.count else { return [] }
        let areas = areas.filter { !$0.isNull && $0.width > 1 && $0.height > 1 }
        let layout = self.layout, geometry = self.geometry, drawing = documentDrawing
        let path = directory.standardizedFileURL.path
        return await withCheckedContinuation { continuation in
            reviewQueue.async {
                var images: [ReviewImage] = []
                for area in areas {
                    autoreleasepool {
                        guard let image = Self.reviewImage(of: area, layout: layout, geometry: geometry, drawing: drawing,
                                                           source: source, documentPath: path) else { return }
                        images.append(ReviewImage(index: images.count, sheetIndex: image.sheetIndex, jpeg: image.jpeg,
                                                  pixelSize: image.pixelSize, capture: image.capture))
                    }
                }
                continuation.resume(returning: images)
            }
        }
    }
}

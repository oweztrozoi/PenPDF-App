import CoreGraphics
import Foundation
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

//  The export sheet's work (ExportSheetView.swift): the files written in the background, one document after the other,
//  page by page (PDFExport.writeAnnotatedPDF; pictures drawn from that PDF one page at a time), with progress and a
//  way to stop; and where they go: the share sheet, the Files app, the photo library, the printer. Everything lies in a
//  folder of its own under the temporary directory and is removed once it has gone (and any left over from before when
//  the sheet opens). The export only reads the documents: notes, files and sync state stay as they are.

/// One document to export.
struct ExportSource: Identifiable, Sendable {
    var id: UUID
    var name: String
    var original: URL
    var directory: URL
    /// Sheets as the reader last counted them (0: not known yet; ExportJob.sheetCount reads it).
    var sheetCount: Int
    /// The sheet shown in the reader (0-based), for "aktuelle Seite".
    var currentSheet: Int?
    /// The sheets' ids in order (known in the reader), for "ausgewählte Seiten".
    var sheetIDs: [String] = []
}

/// Progress and the way to stop, shared with the background work.
final class ExportProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var share: Double = 0

    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    var fraction: Double { lock.lock(); defer { lock.unlock() }; return share }

    func cancel() { lock.lock(); stopped = true; lock.unlock() }

    /// False once stopped.
    func report(_ value: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        share = min(max(value, 0), 1)
        return !stopped
    }
}

enum ExportJob {
    /// All exports of the sheet live under this folder.
    static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("PenPDF-Export", isDirectory: true) }

    static func newFolder() throws -> URL {
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Removes the folder `files` lie in (only below `root`).
    static func remove(_ files: [URL]) {
        let base = root.standardizedFileURL.path + "/"
        for folder in Set(files.map { $0.deletingLastPathComponent().standardizedFileURL }) where folder.path.hasPrefix(base) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    static func cleanUp() { try? FileManager.default.removeItem(at: root) }

    /// The number of sheets of a document as stored (the reader's count is not always known). Any thread.
    static func sheetCount(original: URL, directory: URL) -> Int {
        guard let source = try? ReaderPDFSource(url: original) else { return 0 }
        let sizes = (0..<source.pageCount).map { source.displaySize(ofPage: $0) }
        let pageSize: (Int) -> CGSize = { index in index >= 0 && index < sizes.count ? sizes[index] : ReaderLayoutMetrics.a4 }
        let snapshot = try? ReaderStorage.read(directory: directory, pageCount: source.pageCount, pageSize: pageSize, requireConsistency: false)
        return snapshot?.layout.sheets.count ?? source.pageCount
    }

    /// Writes the files of `sources` (several documents: each whole) into one new folder. Any thread; throws
    /// `PDFExport.ExportError.cancelled` when stopped (and leaves nothing behind).
    static func run(_ sources: [ExportSource], scope: ExportScope, settings: ExportSettings, fileName: String?,
                    progress: ExportProgress) throws -> [URL] {
        let folder = try newFolder()
        var written: [URL] = []
        var taken = Set<String>()
        do {
            for (position, source) in sources.enumerated() {
                let part = 1 / Double(max(sources.count, 1))
                let base = Double(position) * part
                func report(_ value: Double) -> Bool { progress.report(base + value * part) }
                guard report(0) else { throw PDFExport.ExportError.cancelled }
                let useScope: ExportScope = sources.count > 1 ? .all : scope
                var sheetIDs: Set<String>?
                var range: ClosedRange<Int>?
                var numbers: [Int]?
                let count = source.sheetCount > 0 ? source.sheetCount : sheetCount(original: source.original, directory: source.directory)
                switch useScope {
                case .all: break
                case let .range(chosen):
                    guard let positions = ExportRangeLogic.positions(.range(chosen), count: max(count, 1)),
                          let first = positions.first, let last = positions.last else { throw PDFExport.ExportError.unreadable }
                    range = first...last
                    numbers = positions.map { $0 + 1 }
                case let .selection(ids):
                    sheetIDs = Set(ids)
                    numbers = ExportRangeLogic.positions(.selection(ids), count: source.sheetIDs.count, ids: source.sheetIDs)?.map { $0 + 1 }
                }
                let proposed = ExportNaming.suggested(document: source.name, numbers: numbers, total: count, format: settings.format)
                let typed = sources.count == 1 ? (fileName ?? proposed) : proposed
                let options = settings.options(sheetRange: range)
                if settings.format.isPDF {
                    let name = ExportNaming.unique(ExportNaming.pdfName(typed, fallback: proposed), taken: taken)
                    taken.insert(name)
                    let url = folder.appendingPathComponent(name)
                    try PDFExport.writeAnnotatedPDF(original: source.original, directory: source.directory, to: url,
                                                    sheetIDs: sheetIDs, options: options, progress: report)
                    written.append(url)
                } else {
                    // The pictures are drawn from a PDF with the same parts, one page at a time.
                    let pdf = folder.appendingPathComponent(".bilder-\(UUID().uuidString).pdf")
                    defer { try? FileManager.default.removeItem(at: pdf) }
                    try PDFExport.writeAnnotatedPDF(original: source.original, directory: source.directory, to: pdf,
                                                    sheetIDs: sheetIDs, options: options, progress: { report($0 * 0.5) })
                    let stem = ExportNaming.base(typed).isEmpty ? proposed : typed
                    written += try images(of: pdf, into: folder, name: stem, settings: settings, taken: &taken) { report(0.5 + $0 * 0.5) }
                }
            }
            guard progress.report(1) else { throw PDFExport.ExportError.cancelled }
            return written
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// Every page of `pdf` as a picture (PNG keeps transparency, JPEG is on white), at `settings.resolution` dpi; the
    /// longest edge at most 8000 pixels.
    private static func images(of pdf: URL, into folder: URL, name: String, settings: ExportSettings, taken: inout Set<String>,
                               report: (Double) -> Bool) throws -> [URL] {
        guard let document = CGPDFDocument(pdf as CFURL), document.numberOfPages > 0 else { throw PDFExport.ExportError.cannotWrite }
        let pages = document.numberOfPages
        let type = settings.imageType
        let opaque = type == .jpeg
        var result: [URL] = []
        for number in 1...pages {
            guard report(Double(number - 1) / Double(pages)) else { throw PDFExport.ExportError.cancelled }
            try autoreleasepool {
                guard let page = document.page(at: number) else { throw PDFExport.ExportError.cannotWrite }
                let box = page.getBoxRect(.mediaBox)
                var scale = CGFloat(settings.resolution) / 72
                scale = min(scale, 8000 / max(box.width, box.height, 1))
                let width = max(1, Int((box.width * scale).rounded())), height = max(1, Int((box.height * scale).rounded()))
                guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw PDFExport.ExportError.cannotWrite }
                if opaque {
                    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                }
                context.interpolationQuality = .high
                context.scaleBy(x: CGFloat(width) / box.width, y: CGFloat(height) / box.height)
                context.translateBy(x: -box.minX, y: -box.minY)
                context.drawPDFPage(page)
                guard let image = context.makeImage() else { throw PDFExport.ExportError.cannotWrite }
                let file = ExportNaming.unique(ExportNaming.imageName(name, page: number, pages: pages, type: type), taken: taken)
                taken.insert(file)
                let url = folder.appendingPathComponent(file)
                let uti = (type == .png ? UTType.png : UTType.jpeg).identifier as CFString
                guard let destination = CGImageDestinationCreateWithURL(url as CFURL, uti, 1, nil) else { throw PDFExport.ExportError.cannotWrite }
                let dpi = Double(settings.resolution)
                var properties: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
                if type == .jpeg { properties[kCGImageDestinationLossyCompressionQuality] = 0.9 }
                CGImageDestinationAddImage(destination, image, properties as CFDictionary)
                guard CGImageDestinationFinalize(destination) else { throw PDFExport.ExportError.cannotWrite }
                result.append(url)
            }
        }
        return result
    }
}

// MARK: - Where the files go

@MainActor
enum ExportDelivery {
    /// The view controller on top of everything (the export sheet itself).
    static func topController() -> UIViewController? {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows).first(where: \.isKeyWindow), var top = window.rootViewController else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }

    private static func anchor(_ controller: UIViewController, popover: UIPopoverPresentationController?) {
        guard let popover else { return }
        popover.sourceView = controller.view
        popover.sourceRect = CGRect(x: controller.view.bounds.midX, y: controller.view.bounds.maxY - 80, width: 1, height: 1)
        popover.permittedArrowDirections = [.down, .up]
    }

    /// The share sheet; `done` once it is closed.
    static func share(_ files: [URL], done: @escaping () -> Void) {
        guard let top = topController() else { return done() }
        let activity = UIActivityViewController(activityItems: files, applicationActivities: nil)
        activity.completionWithItemsHandler = { _, _, _, _ in done() }
        anchor(top, popover: activity.popoverPresentationController)
        top.present(activity, animated: true)
    }

    /// "In Dateien sichern": the system's picker for a place (copies).
    static func saveToFiles(_ files: [URL], done: @escaping (Bool) -> Void) {
        guard let top = topController() else { return done(false) }
        let picker = UIDocumentPickerViewController(forExporting: files, asCopy: true)
        let delegate = PickerDelegate(done: done)
        picker.delegate = delegate
        objc_setAssociatedObject(picker, &PickerDelegate.key, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        top.present(picker, animated: true)
    }

    /// "In Fotos sichern": asks for adding only (NSPhotoLibraryAddUsageDescription).
    nonisolated static func saveToPhotos(_ files: [URL], done: @escaping @MainActor (String?) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in done(tr("PenPDF darf keine Bilder in Fotos sichern (Einstellungen › PenPDF › Fotos).")) }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                for file in files { PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: file) }
            }, completionHandler: { ok, error in
                Task { @MainActor in done(ok ? nil : (error?.localizedDescription ?? tr("Die Bilder konnten nicht gesichert werden."))) }
            })
        }
    }

    /// "Drucken": the system's print dialog with the files.
    static func print(_ files: [URL], jobName: String, done: @escaping () -> Void) {
        guard let top = topController() else { return done() }
        let printer = UIPrintInteractionController.shared
        let info = UIPrintInfo.printInfo()
        info.jobName = jobName
        info.outputType = .general
        printer.printInfo = info
        printer.printingItems = files
        let view = top.view!
        let rect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 80, width: 1, height: 1)
        let shown = printer.present(from: rect, in: view, animated: true) { _, _, _ in done() }
        if !shown { done() }
    }

    static var canPrint: Bool { UIPrintInteractionController.isPrintingAvailable }

    private final class PickerDelegate: NSObject, UIDocumentPickerDelegate {
        static var key = 0
        let done: (Bool) -> Void
        init(done: @escaping (Bool) -> Void) { self.done = done }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { done(true) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { done(false) }
    }
}

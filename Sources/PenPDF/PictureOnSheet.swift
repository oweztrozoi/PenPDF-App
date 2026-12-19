import ImageIO
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

//  "Bild einfügen": photos or pictures from the Files app straight onto the sheet one is on, as stickers to write
//  over, move and resize (ReaderController.placePictures) — no scan screen in between. Each picture is taken in
//  upright, at most ScanGeometry.onSheetLongEdge (never the camera's size), as a PNG (transparency kept).

enum PictureOnSheet {
    enum Problem: LocalizedError {
        case unreadable
        var errorDescription: String? { tr("Das Bild ließ sich nicht lesen.") }
    }

    /// The picture file at `url` as a PNG in `folder`.
    static func png(fromFileAt url: URL, into folder: URL, longEdge: Int = ScanGeometry.onSheetLongEdge(for: .color)) throws -> URL {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { throw Problem.unreadable }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: longEdge]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let data = StickerImport.png(of: image) else { throw Problem.unreadable }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let out = folder.appendingPathComponent(UUID().uuidString + ".png")
        try data.write(to: out, options: .atomic)
        return out
    }

    /// A photo from the picker as a PNG in `folder` (its file exists only while it is read).
    static func png(from provider: NSItemProvider, into folder: URL) async throws -> URL {
        let type = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true } ?? UTType.image.identifier
        return try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                guard let url else {
                    continuation.resume(throwing: error ?? Problem.unreadable)
                    return
                }
                continuation.resume(with: Result { try autoreleasepool { try png(fromFileAt: url, into: folder) } })
            }
        }
    }

    /// Photos or files onto the current sheet; what to tell afterwards.
    @MainActor
    static func place(photos providers: [NSItemProvider] = [], files urls: [URL] = [], controller: ReaderController) async -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bild-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var made: [URL] = []
        var failed = 0
        for provider in providers {
            if let url = try? await png(from: provider, into: folder) { made.append(url) } else { failed += 1 }
        }
        for url in urls {
            let result = await Task.detached(priority: .userInitiated) { () -> URL? in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try? png(fromFileAt: url, into: folder)
            }.value
            if let result { made.append(result) } else { failed += 1 }
        }
        guard !made.isEmpty else { return failed > 0 ? tr("Das Bild ließ sich nicht lesen.") : "" }
        let placed = controller.placePictures(made)
        guard placed == made.count else {
            return tr("Das Bild ließ sich hier nicht einfügen (Dokument schreibgeschützt, noch nicht geladen oder schon \(ReaderStickerGeometry.maxPerSheet) Sticker auf dem Blatt).")
        }
        let what = placed == 1 ? tr("Bild eingefügt – ziehen zum Verschieben, Ecke für die Größe") : tr("\(placed) Bilder eingefügt")
        return failed > 0 ? what + tr(" (\(failed) nicht lesbar)") : what
    }
}

/// Where a picture for the sheet comes from.
enum PictureSource: String, Identifiable {
    case photos, files
    var id: String { rawValue }
}

extension View {
    /// The photo picker or the Files app for "Bild einfügen", the pictures placed on the current sheet; `tell` gets
    /// what happened.
    func pictureOnSheetPicker(_ source: Binding<PictureSource?>, controller: ReaderController, tell: @escaping (String) -> Void) -> some View {
        sheet(isPresented: Binding(get: { source.wrappedValue == .photos }, set: { if !$0, source.wrappedValue == .photos { source.wrappedValue = nil } })) {
            PhotoPickerView { providers in
                source.wrappedValue = nil
                guard !providers.isEmpty else { return }
                Task { @MainActor in
                    let message = await PictureOnSheet.place(photos: providers, controller: controller)
                    if !message.isEmpty { tell(message) }
                }
            }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: Binding(get: { source.wrappedValue == .files }, set: { if !$0, source.wrappedValue == .files { source.wrappedValue = nil } }),
                      allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            source.wrappedValue = nil
            guard case let .success(urls) = result, !urls.isEmpty else { return }
            Task { @MainActor in
                let message = await PictureOnSheet.place(files: urls, controller: controller)
                if !message.isEmpty { tell(message) }
            }
        }
    }
}

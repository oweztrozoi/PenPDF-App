import Foundation
import UIKit
import UniformTypeIdentifiers

//  The ways in for PDFs from outside Drive: picked in the Files app (`.fileImporter`), handed over by another app
//  ("Öffnen mit", "Teilen", and files opened from the Files app; `onOpenURL`) and dropped on the library. Each
//  copies the file in and ends in `AppModel.importStaged` (Sync.swift; the checks: LibraryImport.swift).
//
//  With LSSupportsOpeningDocumentsInPlace the app is handed the file where it lies, not a copy: the URL is
//  security-scoped, access is asked for while it is read and given back after, and the file is read through a
//  file coordinator (a file another app is still writing, or one not downloaded from iCloud yet, is read whole).
//  The file itself stays where it is; PenPDF keeps a copy of its own. What iOS still puts into Documents/Inbox
//  is removed once it is a document.

extension AppModel {
    /// One file from the Files app or from another app. What iOS put into the Inbox goes only once the document is
    /// in: a PDF that could not be taken (a password, a full disk) stays there, to be tried again.
    func importFile(at url: URL) async throws -> Doc {
        let folder = library.store.incomingURL
        let name = url.lastPathComponent
        let staged = try await Task.detached(priority: .userInitiated) { try Self.copyIn(url, to: folder) }.value
        let doc = try await importStaged(staged, name: name, fallback: tr("Importiert \(ImportLogic.stamp(Date()))"))
        Self.clearInbox(url)
        return doc
    }

    /// Files picked in the Files app, one after the other. The documents that came in, and what went wrong.
    func importFiles(_ urls: [URL]) async -> (docs: [Doc], errors: [String]) {
        var docs: [Doc] = [], errors: [String] = []
        for url in urls {
            do {
                docs.append(try await importFile(at: url))
            } catch {
                errors.append(error.localizedDescription)
            }
        }
        return (docs, errors)
    }

    /// A file handed over by another app, or opened from the Files app: taken in and opened.
    func openIncoming(_ url: URL) {
        guard url.isFileURL else { return }
        // Pictures, ZIPs and WhatsApp packs are stickers; a PDF stays a document.
        if url.pathExtension.lowercased() != "pdf", StickerImport.isStickerFile(url) {
            openIncomingStickers(url)
            return
        }
        Task {
            do {
                let doc = try await importFile(at: url)
                openRequest = doc.id
            } catch {
                syncError = error.localizedDescription
            }
        }
    }

    /// PDFs dropped on the library. False when there is none among them.
    func importDropped(_ providers: [NSItemProvider]) -> Bool {
        let pdfs = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) }
        guard !pdfs.isEmpty else { return false }
        let folder = library.store.incomingURL
        for provider in pdfs {
            let suggested = provider.suggestedName
            _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.pdf.identifier) { url, error in
                // The file exists only while this runs: it is copied right here, off the main thread.
                let staged = url.flatMap { try? ImportLogic.stage($0, in: folder) }
                let name = suggested ?? url?.deletingPathExtension().lastPathComponent
                Task { @MainActor in
                    guard let staged else {
                        self.syncError = error?.localizedDescription ?? tr("Das PDF konnte nicht übernommen werden.")
                        return
                    }
                    do {
                        let doc = try await self.importStaged(staged, name: name, fallback: tr("Importiert \(ImportLogic.stamp(Date()))"))
                        self.openRequest = doc.id
                    } catch {
                        self.syncError = error.localizedDescription
                    }
                }
            }
        }
        return true
    }

    /// Copies a file handed over into `folder`, with its access asked for and the read coordinated.
    nonisolated static func copyIn(_ url: URL, to folder: URL) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var coordination: NSError?
        var result: Result<URL, Error> = .failure(ImportProblem.unreadable(url.deletingPathExtension().lastPathComponent))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordination) { readable in
            result = Result { try ImportLogic.stage(readable, in: folder) }
        }
        if let coordination { throw coordination }
        return try result.get()
    }

    /// Removes a file iOS put into Documents/Inbox for the app (it would show in the Files app).
    nonisolated static func clearInbox(_ url: URL) {
        // Compared with symbolic links resolved: iOS hands out /private/var/… for what the app calls /var/….
        let inbox = FilesMirror.defaultDocuments.appendingPathComponent("Inbox", isDirectory: true).resolvingSymlinksInPath().path
        if url.resolvingSymlinksInPath().path.hasPrefix(inbox + "/") { try? FileManager.default.removeItem(at: url) }
    }
}

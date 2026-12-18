//
//  ReaderPageExport.swift
//  PenPDF
//
//  Where an export of some sheets ("Seiten" → "Exportieren") is written and how it is handed out: a folder of its own
//  in the temporary directory, shown in the system's share sheet, removed when the share sheet closes (and any left
//  over from before at the next export or the next start of the overview).
//

import UIKit

enum ReaderSheetExport {
    /// All exports of sheets live under this folder.
    static var root: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("PenPDF-Seiten", isDirectory: true)
    }

    /// A new, empty folder for one export; what earlier exports left is removed first. Any thread.
    static func newFolder() -> URL {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: root)
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Removes an exported file together with its folder (only below `root`).
    static func remove(_ file: URL) {
        let folder = file.deletingLastPathComponent().standardizedFileURL
        guard folder.path.hasPrefix(root.standardizedFileURL.path + "/") else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Removes every export left over.
    static func cleanUp() {
        try? FileManager.default.removeItem(at: root)
    }

    /// Shows the share sheet for `file` above whatever is presented on top (the page overview), as a popover from
    /// its top right corner; the file goes once the sheet is closed, whatever was done with it. While something is
    /// still coming or going (the context menu "Seite exportieren" was chosen from closes as this is called) it waits,
    /// and UIKit refusing the presentation is tried again: for about 3 seconds, then the file is removed.
    @MainActor
    static func share(_ file: URL, completion: @escaping () -> Void = {}) {
        present(file, attempt: 0, completion: completion)
    }

    private static let attempts = 15
    private static let retryDelay: TimeInterval = 0.2

    @MainActor
    private static func present(_ file: URL, attempt: Int, completion: @escaping () -> Void) {
        func giveUp() {
            remove(file)
            completion()
        }
        func retry() {
            guard attempt + 1 < attempts else { return giveUp() }
            DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay) {
                MainActor.assumeIsolated { present(file, attempt: attempt + 1, completion: completion) }
            }
        }
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows).first(where: \.isKeyWindow),
              var top = window.rootViewController else {
            // The key window can be the menu's own for a moment.
            return retry()
        }
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        // Not while a presentation or dismissal is under way (UIKit would refuse with only a line in the log).
        if top.transitionCoordinator != nil || top.isBeingPresented || top.isBeingDismissed
            || top.presentedViewController != nil || top.view.window == nil {
            return retry()
        }
        let activity = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        let closed = Flag()
        activity.completionWithItemsHandler = { _, _, _, _ in
            closed.value = true
            remove(file)
            completion()
        }
        if let popover = activity.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.maxX - 60, y: top.view.safeAreaInsets.top + 8, width: 1, height: 1)
            popover.permittedArrowDirections = [.up]
        }
        top.present(activity, animated: true)
        // A presentation UIKit took has its presenter at once; one it refused never gets one.
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay) {
            MainActor.assumeIsolated {
                guard !closed.value, activity.presentingViewController == nil, !activity.isBeingPresented else { return }
                activity.completionWithItemsHandler = nil
                retry()
            }
        }
    }

    private final class Flag {
        var value = false
    }
}

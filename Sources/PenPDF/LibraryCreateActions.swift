import Foundation
#if canImport(UIKit)
import SwiftUI
#endif

//  Everything new comes in through one "+" in the library: the entries of its menu, in their order and groups.
//  An entry that is not ready yet (`isAvailable` false) is not shown at all.
//
//  To add "Scannen" or "Fotos": make `isAvailable` true for it and fill in its screen in `LibraryCreateSheet` below:
//  the library brings that sheet up with the folder the page shows (where the new document goes; [] the top) and,
//  once the screen hands over a new document, opens it (`opened`). Nothing else in the library needs to change. The
//  other entries are handled by the library itself (LibraryView.create).

enum LibraryCreateAction: String, CaseIterable, Identifiable, Sendable {
    /// From a template, a blank page among them (TemplateListView, `.document(folder:)`).
    case newDocument
    case newFolder
    /// Pages scanned with the camera, as a new PDF (ScanViews.swift).
    case scan
    /// Pictures from the photo library (or the Files app), as a new PDF (ScanViews.swift).
    case photos
    case importFiles
    case importDrive
    /// The templates, to keep them in order.
    case templates

    var id: String { rawValue }

    /// Shown in the menu.
    var isAvailable: Bool {
        switch self {
        case .newDocument, .newFolder, .scan, .photos, .importFiles, .importDrive, .templates: return true
        }
    }

    /// Brings up a screen of its own (`LibraryCreateSheet`) instead of being handled by the library.
    var hasOwnSheet: Bool { self == .scan || self == .photos }

    var title: String {
        switch self {
        case .newDocument: return tr("Neues Dokument …")
        case .newFolder: return tr("Neuer Ordner")
        case .scan: return tr("Dokument scannen")
        case .photos: return tr("Aus Fotos")
        case .importFiles: return tr("PDF aus Dateien")
        case .importDrive: return tr("Aus Google Drive")
        case .templates: return tr("Vorlagen verwalten …")
        }
    }

    var subtitle: String {
        switch self {
        case .newDocument: return tr("Leeres Blatt, kariert, liniert oder eigene Vorlage")
        case .newFolder: return tr("Für eine Lehrveranstaltung oder ein Thema")
        case .scan: return tr("Seiten mit der Kamera aufnehmen")
        case .photos: return tr("Bilder aus Fotos oder der Dateien-App, zum Drüberschreiben")
        case .importFiles: return tr("Aus der Dateien-App, iCloud oder einem USB-Stick")
        case .importDrive: return tr("Ein PDF aus deiner Google-Ablage")
        case .templates: return tr("Vorlagen umbenennen, ordnen, neue anlegen")
        }
    }

    var symbol: String {
        switch self {
        case .newDocument: return "doc.badge.plus"
        case .newFolder: return "folder.badge.plus"
        case .scan: return "doc.viewfinder"
        case .photos: return "photo.on.rectangle"
        case .importFiles: return "folder"
        case .importDrive: return "externaldrive"
        case .templates: return "square.grid.3x3"
        }
    }

    enum Part: Int, CaseIterable, Sendable {
        /// Made here.
        case create
        /// Brought in from elsewhere.
        case bringIn
        case manage
    }

    var part: Part {
        switch self {
        case .newDocument, .newFolder: return .create
        case .scan, .photos, .importFiles, .importDrive: return .bringIn
        case .templates: return .manage
        }
    }

    /// The menu: the groups in order, each with its entries that are available; empty groups left out.
    static var menu: [[LibraryCreateAction]] {
        Part.allCases.map { part in allCases.filter { $0.part == part && $0.isAvailable } }.filter { !$0.isEmpty }
    }
}

#if canImport(UIKit)
/// An entry with a screen of its own, asked for in a folder.
struct LibraryCreateRequest: Identifiable {
    let id = UUID()
    var action: LibraryCreateAction
    /// Where the new document goes ([] the top).
    var folder: [String]
}

/// The screens of the entries that bring their own (Scannen, Fotos): the scan screen (ScanViews.swift), its PDF taken
/// in like an imported one and put into the request's folder. `opened` takes the new document: the library lets the
/// sheet go, then opens it.
struct LibraryCreateSheet: View {
    @Environment(\.appLanguage) private var appLanguage
    let request: LibraryCreateRequest
    let opened: (Doc) -> Void
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    /// The document made, once the screen is done (a box: the screen's closures keep it, not a copy of the view).
    @State private var made = ScanMadeBox()

    var body: some View {
        ScanEditorView(purpose: .newDocument(folder: request.folder), start: request.action == .scan ? .camera : .photos,
                       finish: { session, name in
                           made.doc = try await ScanFinish.newDocument(session, name: name, folder: request.folder, model: model, library: library)
                       },
                       close: {
                           if let doc = made.doc { opened(doc) } else { dismiss() }
                       })
    }
}

final class ScanMadeBox {
    var doc: Doc?
}
#endif

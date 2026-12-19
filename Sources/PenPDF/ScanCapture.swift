import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VisionKit

//  Where the pictures of a scan session come from: the document camera (VisionKit: many pages one after the other,
//  edges found and straightened by the system), the photo library (PHPicker: several at once, no permission to the
//  library needed, each photo handed over as a file) and the Files app (pictures, through `.fileImporter` in
//  ScanViews.swift).

enum ScanCamera {
    /// Why the camera cannot be used, in words; nil when it can (or the system will ask).
    static func problem() -> String? {
        guard VNDocumentCameraViewController.isSupported else {
            return tr("Auf diesem Gerät gibt es keine Kamera zum Scannen. Du kannst Fotos oder Bilder aus der Dateien-App nehmen.")
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied:
            return tr("PenPDF darf die Kamera nicht benutzen. Erlaube es unter Einstellungen › Datenschutz & Sicherheit › Kamera (bei LiveContainer für LiveContainer) und versuch es noch einmal.")
        case .restricted:
            return tr("Die Kamera ist auf diesem iPad eingeschränkt (Bildschirmzeit oder Verwaltung).")
        default:
            return nil
        }
    }
}

/// The document camera presented by UIKit itself, full screen over everything, with the window's traits. Embedded in
/// SwiftUI's cover above the scan sheet it took the sheet's compact width and laid its buttons out as on a phone,
/// broken inside the words ("Auto-ma-tisch", "Manu-ell"). False when there is nothing to present it from.
@MainActor
enum DocumentCamera {
    private static var current: DocumentCameraView.Coordinator?

    static func present(_ finished: @escaping @MainActor (Result<VNDocumentCameraScan?, Error>) -> Void) -> Bool {
        guard current == nil, let presenter = topController() else { return false }
        let controller = VNDocumentCameraViewController()
        controller.modalPresentationStyle = .fullScreen
        if presenter.view.window?.traitCollection.horizontalSizeClass == .regular {
            controller.traitOverrides.horizontalSizeClass = .regular
        }
        let coordinator = DocumentCameraView.Coordinator { [weak controller] result in
            MainActor.assumeIsolated {
                current = nil
                if let controller, controller.presentingViewController != nil {
                    controller.dismiss(animated: true) { finished(result) }
                } else {
                    finished(result)
                }
            }
        }
        current = coordinator
        controller.delegate = coordinator
        presenter.present(controller, animated: true)
        return true
    }

    private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.filter { $0.activationState == .foregroundActive }.flatMap(\.windows) + scenes.flatMap(\.windows)
        var top = (windows.first { $0.isKeyWindow } ?? windows.first)?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

/// The document camera. `finished` gets the scan (nil: cancelled) or an error, once.
struct DocumentCameraView: UIViewControllerRepresentable {
    let finished: (Result<VNDocumentCameraScan?, Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        private var finished: ((Result<VNDocumentCameraScan?, Error>) -> Void)?

        init(finished: @escaping (Result<VNDocumentCameraScan?, Error>) -> Void) { self.finished = finished }

        private func end(_ result: Result<VNDocumentCameraScan?, Error>) {
            let call = finished
            finished = nil
            call?(result)
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            end(.success(scan))
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { end(.success(nil)) }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            end(.failure(error))
        }
    }
}

/// The photo picker, several at once in the order chosen. `finished` gets the item providers (empty: cancelled).
struct PhotoPickerView: UIViewControllerRepresentable {
    let finished: ([NSItemProvider]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 0
        configuration.selection = .ordered
        configuration.preferredAssetRepresentationMode = .current
        let controller = PHPickerViewController(configuration: configuration)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private var finished: (([NSItemProvider]) -> Void)?

        init(finished: @escaping ([NSItemProvider]) -> Void) { self.finished = finished }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            let call = finished
            finished = nil
            call?(results.map(\.itemProvider))
        }
    }
}

enum PhotoImport {
    /// A picked photo as a JPEG in `folder` (ScanImaging.ingest): loaded as a file and read while it exists.
    static func ingest(_ provider: NSItemProvider, into folder: URL) async throws -> (file: String, width: Int, height: Int) {
        let type = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true } ?? UTType.image.identifier
        return try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                guard let url else {
                    continuation.resume(throwing: error ?? ScanImaging.Problem.unreadable(tr("Das Foto")))
                    return
                }
                // The file exists only while this runs.
                continuation.resume(with: Result { try ScanImaging.ingest(fileAt: url, into: folder) })
            }
        }
    }
}

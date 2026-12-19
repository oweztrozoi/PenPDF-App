import SwiftUI
import UIKit

//  What a sticker import brought (StickerImportReport): a card at the top for about 5 s, above everything the app
//  shows — the reader, sheets such as the sticker picker, alerts — in a window of its own over the scene (as the
//  timer's banner, TimerViews.swift). Only the card takes touches; writing goes on beside it. "Anzeigen" opens the
//  reader's sticker picker at the pack (only while a document is open).

final class StickerNotices: ObservableObject {
    static let shared = StickerNotices()

    struct Focus: Equatable {
        let pack: String
        let token = UUID()
    }

    /// The pack "Anzeigen" asked for; the reader opens its picker at it and the picker clears it.
    @Published var focus: Focus?
    /// Readers on screen (ReaderScreen counts itself in and out).
    var openReaders = 0

    // Touched on the main thread only.
    private var window: StickerNoticeWindow?
    private var hideTask: Task<Void, Never>?
    private var pending: StickerImportReport.Message?
    private var activation: NSObjectProtocol?

    @MainActor
    func show(_ message: StickerImportReport.Message) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive })
                ?? scenes.first(where: { $0.activationState == .foregroundInactive }) else {
            // Handed over before the scene is up: shown once it is.
            pending = message
            if activation == nil {
                activation = NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: nil,
                                                                    queue: .main) { _ in
                    MainActor.assumeIsolated { StickerNotices.shared.showPending() }
                }
            }
            return
        }
        let window = self.window?.windowScene === scene ? self.window! : StickerNoticeWindow(windowScene: scene)
        window.windowLevel = .alert + 2
        window.backgroundColor = .clear
        let showsPack = message.pack != nil && openReaders > 0
        let card = StickerNoticeCard(message: message, showsPack: showsPack, show: { [weak self] in
            guard let self, let pack = message.pack else { return }
            self.focus = Focus(pack: pack)
            self.hide()
        }, close: { [weak self] in self?.hide() })
        window.setCard(card)
        if window.isHidden {
            window.alpha = 0
            window.isHidden = false
            UIView.animate(withDuration: 0.25) { window.alpha = 1 }
        }
        self.window = window
        UIAccessibility.post(notification: .announcement, argument: ([message.text] + [message.detail].compactMap { $0 }).joined(separator: " "))
        hideTask?.cancel()
        let seconds: UInt64 = message.failed || message.detail != nil ? 8 : 5
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    @MainActor
    func hide() {
        hideTask?.cancel()
        hideTask = nil
        guard let window else { return }
        self.window = nil
        UIView.animate(withDuration: 0.25, animations: { window.alpha = 0 }) { _ in
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    @MainActor
    private func showPending() {
        guard let message = pending else { return }
        pending = nil
        if let activation { NotificationCenter.default.removeObserver(activation) }
        activation = nil
        show(message)
    }
}

/// A window over the scene in which only the card takes touches.
final class StickerNoticeWindow: UIWindow {
    private let root = StickerNoticeRoot()

    override init(windowScene: UIWindowScene) {
        super.init(windowScene: windowScene)
        rootViewController = root
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var canBecomeKey: Bool { false }

    func setCard(_ card: StickerNoticeCard) {
        if rootViewController !== root { rootViewController = root }
        root.setCard(card)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === root.view || hit === self ? nil : hit
    }
}

/// Holds the card at the top, sized to it; hands the status bar, home indicator and rotation to the app's own window.
private final class StickerNoticeRoot: UIViewController {
    private var host: UIHostingController<StickerNoticeCard>?

    override func loadView() {
        view = UIView()
        view.backgroundColor = .clear
    }

    func setCard(_ card: StickerNoticeCard) {
        if let host {
            host.rootView = card
            return
        }
        let host = UIHostingController(rootView: card)
        host.sizingOptions = .intrinsicContentSize
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            host.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 56),
            host.view.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32),
        ])
        host.didMove(toParent: self)
        self.host = host
    }

    private var below: UIViewController? {
        guard let scene = view.window?.windowScene else { return nil }
        let windows = scene.windows.filter { !($0 is StickerNoticeWindow) && !($0 is PassThroughWindow) && !$0.isHidden }
        var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController
        while let next = top?.presentedViewController, next.modalPresentationCapturesStatusBarAppearance
                || [.fullScreen, .overFullScreen].contains(next.modalPresentationStyle) {
            top = next
        }
        return top
    }

    private func leaf(_ next: (UIViewController) -> UIViewController?) -> UIViewController? {
        var current = below
        while let controller = current, let child = next(controller), child !== controller { current = child }
        return current
    }

    override var prefersStatusBarHidden: Bool { leaf { $0.childForStatusBarHidden }?.prefersStatusBarHidden ?? false }
    override var preferredStatusBarStyle: UIStatusBarStyle { leaf { $0.childForStatusBarStyle }?.preferredStatusBarStyle ?? .default }
    override var prefersHomeIndicatorAutoHidden: Bool { leaf { $0.childForHomeIndicatorAutoHidden }?.prefersHomeIndicatorAutoHidden ?? false }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { below?.supportedInterfaceOrientations ?? .all }
}

struct StickerNoticeCard: View {
    @Environment(\.appLanguage) private var appLanguage
    let message: StickerImportReport.Message
    let showsPack: Bool
    let show: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: message.failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(message.failed ? Color.orange : Color.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(message.text).font(.subheadline.weight(.semibold)).lineLimit(3)
                if let detail = message.detail {
                    Text(detail).font(.footnote).opacity(0.8).lineLimit(4)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            if showsPack {
                Button(tr("Anzeigen"), action: show)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderedProminent)
            }
            Button(action: close) {
                Image(systemName: "xmark").font(.footnote.weight(.bold)).frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr("Schließen"))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: 560)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(white: 0.12).opacity(0.94))
        }
        .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
        .padding(8)
        .environment(\.colorScheme, .dark)
    }
}

import SwiftUI
import UIKit

//  The clipboard side of ClipboardAnswer: requests go into the clipboard with their code, and when the app becomes
//  active while an answer is awaited, the clipboard is looked at once per new content. Nothing is read while nothing
//  is awaited (reading another app's text shows the system's paste notice or asks for permission); before reading,
//  `hasStrings` (no notice) rules out what cannot be an answer.

@MainActor
enum ClipboardWatcher {
    private static var seen: Int? {
        get { UserDefaults.standard.object(forKey: ClipboardAnswer.seenKey) as? Int }
        set { UserDefaults.standard.set(newValue, forKey: ClipboardAnswer.seenKey) }
    }

    private static var enabled: Bool { UserDefaults.standard.object(forKey: ClipboardAnswer.autoKey) as? Bool ?? true }

    /// A request into the clipboard; from now on its answer is awaited. The app's own copy counts as seen.
    static func copyRequest(_ text: String, kind: String, code: String) {
        UIPasteboard.general.string = text
        ClipboardAnswer.expect(kind, code: code)
        seen = UIPasteboard.general.changeCount
    }

    /// The app's own copy (pictures and request in one) counts as seen: it is never read back.
    static func markSeen() { seen = UIPasteboard.general.changeCount }

    /// Called when the scene becomes active. While an answer is awaited, new text in the clipboard is read (the system
    /// shows its paste notice then; the former gate through `detectPatterns` was asynchronous and not reliable for long
    /// texts). Right after the switch the clipboard may not be readable yet: tried once more a moment later.
    static func check(retry: Bool = true) {
        let board = UIPasteboard.general
        let count = board.changeCount
        guard enabled, ClipboardAnswer.isWaiting(), count != seen else { return }
        guard board.hasStrings else {
            if retry { DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { check(retry: false) } }
            return
        }
        guard ClipboardAnswer.shouldLook(enabled: enabled, waiting: true, changeCount: count, seen: seen, hasStrings: true),
              let text = board.string, !text.isEmpty else { return }
        seen = count
        let waiting = ClipboardAnswer.all()
        let verdict = ClipboardAnswer.verdict(text, waiting: waiting)
        switch verdict {
        case let .answer(kind):
            ClipboardAnswer.deliver(text, kind: kind)
        case .noCode where CorrectionChatRequest.offersPaste(verdict, waiting: waiting):
            CorrectionClipboard.offer(text)
        default:
            break
        }
    }

    /// A sheet over whatever is on screen, for an answer whose own sheet is closed.
    static func present<Content: View>(_ content: (_ close: @escaping () -> Void) -> Content) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = scene?.windows.first(where: \.isKeyWindow)?.rootViewController ?? scene?.windows.first?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        guard let top else { return }
        weak var shown: UIViewController?
        let host = UIHostingController(rootView: AnyView(content { shown?.dismiss(animated: true) }.tint(AccentTint.color(UserDefaults.standard.string(forKey: AccentTint.key) ?? ""))))
        host.modalPresentationStyle = .formSheet
        shown = host
        top.present(host, animated: true)
    }
}

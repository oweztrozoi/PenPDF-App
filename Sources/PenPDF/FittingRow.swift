import SwiftUI

//  Button rows that never break inside a word. German words are long ("Dateien", "Scannen") and buttons squeezed
//  into a row of a sheet hyphenated them ("Datei-en"): a row here is shown with its labels on one line while it fits
//  at its natural width, else in its compact form (symbols only; the titles stay for VoiceOver).

/// A row of buttons drawn by `content`: with full labels (`compact` false) when they fit on one line, else compact.
struct FittingRow<Content: View>: View {
    @Environment(\.appLanguage) private var appLanguage
    @ViewBuilder let content: (_ compact: Bool) -> Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            content(false).fixedSize(horizontal: true, vertical: false)
            content(true)
        }
    }
}

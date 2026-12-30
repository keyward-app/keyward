import SwiftUI

/// On the phone this keeps a secret out of screenshots. A Mac has no such surface, so here the
/// content is only drawn. What can be asked for a whole window `ScreenPictures` asks, and macOS need not heed it: a program that
/// is allowed to record the screen has to be taken for one that sees the secret.
struct Unseen<Content: View>: View {
    var touchable = false
    var fills = false
    @ViewBuilder let content: Content

    var body: some View { content }
}

extension Unseen where Content == Text {
    init(_ value: String, touchable: Bool = false) { self.init(touchable: touchable) { Text(verbatim: value) } }
}

/// A secret being typed in the clear.
struct UnseenField: View {
    @Binding var text: String
    let keyboard: UIKeyboardType
    let content: UITextContentType?
    let mono: Bool
    let focused: Bool
    @FocusState private var typing: Bool

    var body: some View {
        TextField("", text: $text).focused($typing).onAppear { typing = focused }
    }
}

extension EnvironmentValues {
    /// Whether the screen is being recorded is not told on a Mac.
    var isSceneCaptured: Bool { false }
}

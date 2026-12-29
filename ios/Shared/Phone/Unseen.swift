import SwiftUI
import UIKit

/// iOS leaves the inside of a password field out of screenshots, recordings and mirroring.
/// It has no public call for this, so the field lends its drawing surface to other content.
final class UnseenBox: UIView {
    private let source = UITextField()
    private let surface: UIView
    private let hosted: UIView

    init(_ hosted: UIView) {
        source.isSecureTextEntry = true
        let found = source.subviews.first
        assert(found != nil, "no drawing surface in a password field: the content is open to screenshots")
        #if DEBUG
        // Test seam: `-kwPictures YES` lets walks see the layout.
        surface = UserDefaults.standard.bool(forKey: "kwPictures") ? UIView() : found ?? UIView()
        #else
        surface = found ?? UIView()
        #endif
        self.hosted = hosted
        super.init(frame: .zero)
        surface.subviews.forEach { $0.removeFromSuperview() }
        surface.removeFromSuperview()
        surface.isUserInteractionEnabled = true
        hosted.backgroundColor = .clear
        surface.addSubview(hosted)
        addSubview(surface)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        hosted.frame = surface.bounds
    }
}

/// Seen on the screen, absent from every picture of it.
struct Unseen<Content: View>: UIViewRepresentable {
    /// Off inside a button: the button takes the touch.
    var touchable = false
    /// Takes all the space offered instead of the size of the content.
    var fills = false
    @ViewBuilder let content: Content

    func makeCoordinator() -> UIHostingController<AnyView> {
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        host.safeAreaRegions = []
        return host
    }

    func makeUIView(context: Context) -> UnseenBox { UnseenBox(context.coordinator.view) }

    func updateUIView(_ box: UnseenBox, context: Context) {
        box.isUserInteractionEnabled = touchable
        context.coordinator.rootView = AnyView(content.environment(\.self, context.environment))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UnseenBox, context: Context) -> CGSize? {
        if fills { return nil }
        let most = CGFloat.greatestFiniteMagnitude
        return context.coordinator.sizeThatFits(in: CGSize(width: min(proposal.width ?? most, most), height: most))
    }
}

extension Unseen where Content == Text {
    /// A line of a secret; the words stay readable to VoiceOver.
    init(_ value: String, touchable: Bool = false) {
        self.init(touchable: touchable) { Text(verbatim: value) }
    }
}

/// A secret being typed in the clear.
struct UnseenField: UIViewRepresentable {
    @Binding var text: String
    let keyboard: UIKeyboardType
    let content: UITextContentType?
    let mono: Bool
    /// Continues the typing that was under way when the secret was shown.
    let focused: Bool

    @MainActor final class Coordinator: NSObject {
        let field = UITextField()
        var changed: (String) -> Void = { _ in }
        @objc func edited() { changed(field.text ?? "") }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UnseenBox {
        let field = context.coordinator.field
        field.addTarget(context.coordinator, action: #selector(Coordinator.edited), for: .editingChanged)
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.adjustsFontForContentSizeCategory = true
        field.tintColor = UIColor(Theme.accent)
        if focused { DispatchQueue.main.async { field.becomeFirstResponder() } }
        return UnseenBox(field)
    }

    func updateUIView(_ box: UnseenBox, context: Context) {
        let field = context.coordinator.field
        context.coordinator.changed = { text = $0 }
        if field.text != text { field.text = text }
        field.keyboardType = keyboard
        field.textContentType = content
        field.font = mono ? UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 17, weight: .regular)) : .preferredFont(forTextStyle: .body)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UnseenBox, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 200, height: context.coordinator.field.intrinsicContentSize.height)
    }
}

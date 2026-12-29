import AppKit
import SwiftUI

// Words of iOS in the shared screens that mean nothing on a Mac, or mean something close.

enum UIKeyboardType { case `default`, URL, emailAddress, numberPad, numbersAndPunctuation, asciiCapable, decimalPad, phonePad }
typealias UITextContentType = NSTextContentType
enum TextInputAutocapitalization { case never, words, sentences, characters }
enum BarTitleMode { case inline, large, automatic }
enum PhoneBar { case tabBar, navigationBar, bottomBar }
struct PhoneSpacing { static let compact = PhoneSpacing(), `default` = PhoneSpacing() }

extension View {
    func keyboardType(_: UIKeyboardType) -> some View { self }
    func textInputAutocapitalization(_: TextInputAutocapitalization?) -> some View { self }
    func navigationBarTitleDisplayMode(_: BarTitleMode) -> some View { self }
    func toolbar(_: Visibility, for _: PhoneBar) -> some View { self }
    func listSectionSpacing(_: PhoneSpacing) -> some View { self }
    func listSectionSpacing(_: CGFloat) -> some View { self }
    func liftShape(_ shape: some Shape) -> some View { contentShape(.dragPreview, shape) }
    func grows(from _: some Hashable, in _: Namespace.ID) -> some View { self }
    func statusBarHidden(_: Bool = true) -> some View { self }

    func fullScreenCover(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> some View) -> some View {
        sheet(isPresented: isPresented) { content().frame(width: 560, height: 640) }
    }

    func fullScreenCover<Item: Identifiable>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (Item) -> some View) -> some View {
        sheet(item: item, onDismiss: onDismiss) { content($0).frame(minWidth: 720, minHeight: 560) }
    }
}

typealias UIImage = NSImage

extension NSImage {
    var cgImage: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }
    convenience init(cgImage: CGImage) { self.init(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)) }
}

extension Image {
    init(uiImage: NSImage) { self.init(nsImage: uiImage) }
}

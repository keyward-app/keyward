import KeywardKit
import KeywardPlugins
import SwiftTerm
import SwiftUI

/// A shell of a server. What the server sends is only drawn: it reaches neither the clipboard, nor the files, nor the browser.
struct TerminalNode: SwiftUI.View {
    @State private var session: TerminalSession
    @State private var pasting: Paste?
    @State private var link: ServerLink?
    @Environment(ScreenStore.self) private var store
    @Environment(PluginDesk.self) private var plugins
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var scheme

    init(node: ScreenTerminal, store: ScreenStore) {
        _session = State(initialValue: TerminalSession(node) { [weak store] op, payload, lane in
            // The screen is gone, and the shell with it.
            guard let store else { throw CancellationError() }
            return try await store.call(op, payload: payload, lane: lane)
        })
    }

    private func say(_ text: PluginText) -> String { plugins.hub.say(text, of: store.plugin) }

    var body: some SwiftUI.View {
        ZStack {
            Shell(session: session, look: Look.shared.palette, scheme: scheme, isCovered: session.state != .open || pasting != nil || link != nil) { pasting = $0 } onLink: { link = $0 }
                .padding(10).opacity(session.ask == nil ? 1 : 0).accessibilityHidden(session.ask != nil)
            cover
        }
        .frame(maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
        .background { RoundedRectangle(cornerRadius: Theme.control, style: .continuous).fill(Theme.cell).panelShadow() }
        .clipShape(.rect(cornerRadius: Theme.control, style: .continuous))
        .onDisappear { session.leave() }
        .sheet(item: $pasting) { paste in PasteSheet(paste: paste) { session.onPaste(paste); pasting = nil } cancel: { pasting = nil } }
        .sheet(item: $link) { link in LinkSheet(link: link) { url in openURL(url); self.link = nil } cancel: { self.link = nil } }
    }

    @ViewBuilder private var cover: some SwiftUI.View {
        if let ask = session.ask { HostKey(text: say(ask.text), code: ask.code) { session.answer($0) } }
        else {
            switch session.state {
            case .open: EmptyView()
            case .closed:
                VStack(spacing: 12) {
                    Image(decorative: session.error == nil ? "checkmark.circle" : "exclamationmark.circle.fill").font(.kwLarge).foregroundStyle(session.error == nil ? Theme.dim : Theme.rose)
                    SwiftUI.Text("The session has ended").font(.kwHeading)
                    if let error = session.error { SwiftUI.Text(verbatim: say(error)).foregroundStyle(Theme.dim).multilineTextAlignment(.center) }
                    Button("Connect again") { session.again() }.glassButton(prominent: true)
                }
                .padding(24).frame(maxWidth: 380).background { RoundedRectangle(cornerRadius: Theme.card, style: .continuous).fill(Theme.back).panelShadow() }
            default:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    session.state == .authenticating ? SwiftUI.Text("Signing in…") : session.state == .verify ? SwiftUI.Text("Checking the key of the server…") : SwiftUI.Text("Connecting…")
                }
                .foregroundStyle(Theme.dim).padding(.horizontal, 18).padding(.vertical, 12).background(Theme.back, in: .capsule)
            }
        }
    }
}

extension Paste: @retroactive Identifiable { public var id: String { clean } }
extension ServerLink: @retroactive Identifiable { public var id: String { shown } }

/// The key of a host nobody has met yet. Neither button is the default one: Return, still on its way from the last command, accepts nothing.
private struct HostKey: SwiftUI.View {
    let text: String
    let code: String?
    let answer: (Bool) -> Void

    var body: some SwiftUI.View {
        VStack(spacing: 16) {
            Image(decorative: "exclamationmark.shield.fill").font(.kwSign).foregroundStyle(Theme.rose)
            SwiftUI.Text("Is this the right server?").font(.kwLead.weight(.bold)).accessibilityAddTraits(.isHeader)
            SwiftUI.Text(verbatim: text).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if let code {
                SwiftUI.Text(verbatim: code).font(.kwSmall.monospaced()).textSelection(.enabled).multilineTextAlignment(.center).padding(.horizontal, 18).padding(.vertical, 12)
                    .background(Theme.fill, in: .rect(cornerRadius: Theme.control, style: .continuous)).accessibilityLabel(SwiftUI.Text("Fingerprint: \(code)"))
            }
            SwiftUI.Text("Compare it with the one the owner of the server gave you.").font(.kwSmall).foregroundStyle(Theme.dim)
            HStack(spacing: 10) {
                Button("Refuse") { answer(false) }.glassButton().keyboardShortcut(.cancelAction)
                Button("Trust") { answer(true) }.glassButton(prominent: true).focusable(false)
            }
            .controlSize(.large)
        }
        .padding(28).frame(maxWidth: 520).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.cell)
    }
}

private struct PasteSheet: SwiftUI.View {
    let paste: Paste
    let go: () -> Void
    let cancel: () -> Void

    var body: some SwiftUI.View {
        VStack(alignment: .leading, spacing: 14) {
            SwiftUI.Text("Paste \(paste.lines) lines?").font(.kwLead.weight(.bold)).accessibilityAddTraits(.isHeader)
            SwiftUI.Text("The server may run every line at once.").foregroundStyle(Theme.dim)
            ScrollView([.horizontal, .vertical]) { SwiftUI.Text(verbatim: paste.clean).font(.kwSmall.monospaced()).padding(14).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(maxHeight: 220).background(Theme.fill, in: .rect(cornerRadius: Theme.control, style: .continuous)).privacySensitive()
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel", action: cancel).glassButton().keyboardShortcut(.cancelAction)
                Button("Paste", action: go).glassButton(prominent: true)
            }
            .controlSize(.large)
        }
        .padding(24).frame(width: 460).background { Theme.back.ignoresSafeArea() }.brand()
    }
}

private struct LinkSheet: SwiftUI.View {
    let link: ServerLink
    let open: (URL) -> Void
    let cancel: () -> Void

    var body: some SwiftUI.View {
        VStack(alignment: .leading, spacing: 14) {
            SwiftUI.Text(link.url == nil ? "This link is not opened" : "Open the link of the server?").font(.kwLead.weight(.bold)).accessibilityAddTraits(.isHeader)
            SwiftUI.Text(link.url == nil ? "Only plain web addresses are opened from a terminal." : "The words in the terminal may name another address. It leads here:").foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            ScrollView { SwiftUI.Text(verbatim: link.shown).font(.kwMono).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(14) }
                .scrollBounceBehavior(.basedOnSize).frame(maxHeight: 140).fixedSize(horizontal: false, vertical: true).background(Theme.fill, in: .rect(cornerRadius: Theme.control, style: .continuous))
            HStack(spacing: 10) {
                Spacer()
                Button(link.url == nil ? "Close" : "Cancel", action: cancel).glassButton(prominent: link.url == nil).keyboardShortcut(.cancelAction)
                if let url = link.url { Button("Open") { open(url) }.glassButton(prominent: true) }
            }
            .controlSize(.large)
        }
        .padding(24).frame(width: 460).background { Theme.back.ignoresSafeArea() }.brand()
    }
}

// MARK: SwiftTerm

private struct Shell: NSViewRepresentable {
    let session: TerminalSession
    /// Read here so that another palette or theme draws the terminal anew.
    let look: Palette
    let scheme: ColorScheme
    let isCovered: Bool
    let onPaste: (Paste) -> Void
    let onLink: (ServerLink) -> Void

    func makeCoordinator() -> ShellEnds { ShellEnds(session) }

    func makeNSView(context: Context) -> ShellView {
        var options = TerminalOptions.default
        options.scrollback = 5000
        // Pictures are not needed here, and one of their protocols names files of this Mac for the terminal to read.
        options.enableSixelReported = false
        options.kittyGraphics.storageLimitBytesPerScreen = 0
        options.kittyGraphics.localMediaPolicy = []
        options.inlineImages.maximumPixelDimension = 0
        let view = ShellView(frame: CGRect(x: 0, y: 0, width: 640, height: 400), font: .monospacedSystemFont(ofSize: 13, weight: .regular), options: options)
        view.terminalDelegate = context.coordinator
        view.bellStyle = .none
        view.copyOnSelect = .off
        view.focusRingType = .none
        // A link is seen as one only with ⌘ held; the press shows its address first.
        view.linkReporting = .implicit
        view.paint()
        session.onOutput = { [weak view] data in view?.feed(byteArray: ArraySlice(data)) }
        session.onRestart = { [weak view] in view?.feed(text: "\u{1B}c") }
        session.onPaste = { [weak view] in view?.pasteText($0.clean) }
        return view
    }

    func updateNSView(_ view: ShellView, context: Context) {
        (view.asks, context.coordinator.onLink) = (onPaste, onLink)
        if view.painted.map({ $0 != (look, scheme) }) ?? true { view.painted = (look, scheme); view.paint() }
        if view.isCovered != isCovered {
            view.isCovered = isCovered
            Task { @MainActor in
                if !view.isCovered { view.window?.makeFirstResponder(view) } else if view.window?.firstResponder === view { view.window?.makeFirstResponder(nil) }
            }
        }
    }
}

private final class ShellView: TerminalView {
    var asks: (Paste) -> Void = { _ in }
    var painted: (Palette, ColorScheme)?
    /// Something stands over it: nothing typed reaches the shell.
    var isCovered = true

    /// The library would offer the types on the clipboard to a program that asks for them, so its own way is not taken.
    override func paste(_: Any) {
        guard !isCovered, let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        let paste = Paste(text)
        if paste.asks { asks(paste) } else { pasteText(paste.clean) }
    }

    /// Of what the person has selected, and by the app's rules: it goes from the clipboard in its time.
    override func copy(_: Any) {
        guard let text = getSelection(), !text.isEmpty else { return }
        Shared.copy(text)
    }

    func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            func ns(_ colour: SwiftUI.Color) -> NSColor { NSColor(colour).usingColorSpace(.sRGB) ?? .labelColor }
            nativeBackgroundColor = ns(Theme.cell)
            nativeForegroundColor = ns(Theme.text)
            caretColor = ns(Theme.accent)
            caretTextColor = ns(Theme.cell)
            selectedTextBackgroundColor = ns(Theme.accent).withAlphaComponent(0.33)
            // The palette has no green or yellow: a program's colours are told apart by its own accents.
            let eight: [SwiftUI.Color] = [Theme.text, Theme.rose, Theme.digit, Theme.symbol, Theme.accent, Theme.secret, Theme.digit, Theme.dim]
            let bright: [SwiftUI.Color] = [Theme.faint, Theme.rose, Theme.digit, Theme.symbol, Theme.accent, Theme.secret, Theme.digit, Theme.text]
            installColors((eight + bright).map { colour in
                let c = ns(colour)
                return SwiftTerm.Color(red: UInt16(c.redComponent * 65535), green: UInt16(c.greenComponent * 65535), blue: UInt16(c.blueComponent * 65535))
            })
        }
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }
}

/// What the terminal asks of the app. Everything a server could use to reach further is answered with no.
@MainActor private final class ShellEnds: @preconcurrency TerminalViewDelegate {
    let session: TerminalSession
    var onLink: (ServerLink) -> Void = { _ in }

    init(_ session: TerminalSession) { self.session = session }

    func send(source _: TerminalView, data: ArraySlice<UInt8>) { session.type(Data(data)) }

    func sizeChanged(source _: TerminalView, newCols: Int, newRows: Int) {
        // The first size opens the shell, so that its first line is as wide as the window.
        session.open(cols: newCols, rows: newRows)
        session.resize(cols: newCols, rows: newRows)
    }

    func requestOpenLink(source _: TerminalView, request: TerminalLinkRequest) { onLink(ServerLink(request.link)) }
    func requestOpenLink(source _: TerminalView, link: String, params _: [String: String]) { onLink(ServerLink(link)) }

    func clipboardCopy(source _: TerminalView, content _: Data) {}
    func clipboardRead(source _: TerminalView) -> Data? { nil }
    func kittyClipboardCapabilities(source _: TerminalView) -> KittyClipboardCapabilities { [] }
    func kittyClipboardAvailableMimeTypes(source _: TerminalView, location _: KittyClipboardLocation) -> [String]? { [] }
    func kittyClipboardRead(source _: TerminalView, location _: KittyClipboardLocation, mimeType _: String) -> KittyClipboardReadResult? { .denied }
    func kittyClipboardWrite(source _: TerminalView, location _: KittyClipboardLocation, content _: KittyClipboardWriteContent) -> KittyClipboardWriteResult { .denied }
    func kittyClipboardRequestPermission(source _: TerminalView, request _: KittyClipboardPermissionRequest) -> KittyClipboardPermissionResult { .deny }

    func setTerminalTitle(source _: TerminalView, title _: String) {}
    func hostCurrentDirectoryUpdate(source _: TerminalView, directory _: String?) {}
    func scrolled(source _: TerminalView, position _: Double) {}
    func bell(source _: TerminalView) {}
    func iTermContent(source _: TerminalView, content _: ArraySlice<UInt8>) {}
    func rangeChanged(source _: TerminalView, startY _: Int, endY _: Int) {}
    func progressReport(source _: TerminalView, report _: Terminal.ProgressReport) {}
    func notification(source _: TerminalView, title _: String, body _: String) {}
}

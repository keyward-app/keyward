import AppKit
import KeywardDesk
import KeywardFill
import SwiftUI

/// Lies over the application in front and takes the keyboard without making keyward active, so the application stays in front
/// and has its focus back as soon as the panel is gone.
final class FillPanel: NSPanel {
    static let size = NSSize(width: 460, height: 500)
    private unowned let filler: Filler

    init(filler: Filler) {
        self.filler = filler
        super.init(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .modalPanel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        (isOpaque, backgroundColor, hasShadow) = (false, .clear, false)
        (hidesOnDeactivate, isReleasedWhenClosed, isMovableByWindowBackground) = (false, false, true)
        // keyward itself may be hidden, with no window open.
        canHide = false
        animationBehavior = .utilityWindow
        title = "keyward"
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Made anew each time: a search or a half-typed password of the time before does not wait in it.
    func show() {
        follow(appearanceOf: self)
        ScreenPictures.apply(to: self)
        contentView = hosting(FillView().environment(filler).environment(filler.model).ours())
        if let space = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            setFrame(NSRect(x: space.midX - Self.size.width / 2, y: space.maxY - Self.size.height - space.height * 0.14, width: Self.size.width, height: Self.size.height), display: true)
        }
        orderFrontRegardless()
        // The keyboard belongs to whoever sits at this Mac.
        if !Demo.isOn { makeKey() }
    }

    func hide() {
        // A field for a password holds secure input for as long as it has the keyboard.
        makeFirstResponder(nil)
        orderOut(nil)
        contentView = nil
    }

    override func resignKey() {
        super.resignKey()
        filler.close()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, takes(event) { return }
        super.sendEvent(event)
    }

    private func takes(_ event: NSEvent) -> Bool {
        // The letters of an input method are its own until they are chosen.
        if (firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        let held = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 53 {
            if !event.isARepeat { filler.back() }
            return true
        }
        switch filler.flow.phase {
        case .picking:
            switch (event.keyCode, held) {
            case (125, []): filler.picker?.step(1)
            case (126, []): filler.picker?.step(-1)
            case (48, []): filler.picker?.stepMode(1)
            case (48, .shift): filler.picker?.stepMode(-1)
            case (36, []), (76, []): if !event.isARepeat { filler.pick() }
            default: return false
            }
            return true
        // Return alone is not enough: the same press repeated would pass the warning unread.
        case .stranger:
            guard event.keyCode == 36, held == .command, !event.isARepeat else { return false }
            filler.confirmStranger()
            return true
        default: return false
        }
    }
}

/// Says over the other application what has gone wrong once the panel is gone. Takes neither the keyboard nor the focus.
final class FillNotice: NSPanel {
    private var ending: Task<Void, Never>?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 130), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        (isOpaque, backgroundColor, hasShadow, hidesOnDeactivate, isReleasedWhenClosed) = (false, .clear, false, false, false)
        canHide = false
        animationBehavior = .utilityWindow
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(_ error: FillError) {
        follow(appearanceOf: self)
        ScreenPictures.apply(to: self)
        contentView = hosting(NoticeView(title: error.title, words: error.text) { [weak self] in self?.hide() }.ours())
        if let space = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame { setFrameOrigin(NSPoint(x: space.midX - frame.width / 2, y: space.maxY - frame.height - 8)) }
        orderFrontRegardless()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: error.title.said + ". " + error.text.said, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        ending?.cancel()
        ending = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(9))) != nil else { return }
            self?.hide()
        }
    }

    func hide() {
        ending?.cancel()
        orderOut(nil)
    }
}

private struct NoticeView: View {
    let title, words: Words
    let close: () -> Void

    var body: some View {
        Button(action: close) {
            HStack(alignment: .top, spacing: 12) {
                Image(decorative: "exclamationmark.circle.fill").font(.kwLead).foregroundStyle(Theme.rose)
                VStack(alignment: .leading, spacing: 3) {
                    title.text.font(.kwBody.weight(.semibold))
                    words.text.font(.kwSecond).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading).padding(16).floating().contentShape(.rect)
        }
        .buttonStyle(Press()).padding(12).frame(maxHeight: .infinity, alignment: .top)
    }
}

/// The window keeps its size whatever is in it.
@MainActor private func hosting(_ view: some View) -> NSView {
    let host = NSHostingView(rootView: view)
    host.sizingOptions = []
    return host
}

/// The look chosen in keyward and not that of the system.
@MainActor private func follow(appearanceOf window: NSWindow) {
    window.appearance = switch Shared.defaults.string(forKey: "appearance").flatMap(Appearance.init) ?? .system {
    case .system: nil
    case .light: NSAppearance(named: .aqua)
    case .dark: NSAppearance(named: .darkAqua)
    }
}

extension View {
    /// Glass over another application, dense enough to read on.
    func floating() -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.card, style: .continuous)
        return background(Theme.back.opacity(0.72), in: shape).glassPlate(in: shape).background { shape.fill(Theme.back.opacity(0.4)).panelShadow() }.clipShape(shape.inset(by: -12))
    }

    fileprivate func ours() -> some View { brand().environment(\.locale, Language.current.locale) }
}

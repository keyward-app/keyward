import KeywardPlugins
import SwiftUI

/// The page of the route that stands over a place. A refusal is said over what was read before.
struct ScreenView: View {
    @Environment(ScreenStore.self) private var store
    @Environment(PluginDesk.self) private var plugins

    private func say(_ text: PluginText) -> String { plugins.hub.say(text, of: store.plugin) }

    /// A terminal takes the whole screen instead of a place in a scroll.
    private var fills: Bool { store.page.map { Self.holdsTerminal($0.body) } ?? false }

    var body: some View {
        VStack(spacing: 0) {
            if let page = store.page {
                if fills {
                    // Laid over nothing, it asks the window for no height of its own: long names at no width would push the whole window out of its frame.
                    Color.clear.overlay(alignment: .top) { VStack(alignment: .leading, spacing: 10) { head(page); NodeList(nodes: page.body, fills: true) }.padding(.horizontal, 14).padding(.bottom, 14) }
                }
                else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) { head(page); NodeList(nodes: page.body) }
                            .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 20).frame(maxWidth: 980).frame(maxWidth: .infinity)
                    }
                }
            } else if let why = store.refusal {
                VStack(spacing: 14) {
                    Image(decorative: "exclamationmark.circle.fill").font(.kwSign).foregroundStyle(Theme.rose)
                    Say(why).multilineTextAlignment(.center)
                    Button("Try again") { store.refresh() }.glassButton()
                }
                .padding(30).frame(maxWidth: 420, maxHeight: .infinity)
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel(Text("Asking the plugin…")) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .page().withoutBand(fills || store.page == nil)
        .backBar(!store.isDirect, shortcut: KeyboardShortcut("[")) { store.close() }
        .toolbar { if #available(macOS 26, *), fills { ToolbarSpacer(.flexible) } }
        .barTitle(store.page?.title.map(say) ?? store.places.place(store.place).map { say($0.title) } ?? "")
        .bar {
            ForEach(Array((store.page?.buttons ?? []).enumerated()), id: \.offset) { _, button in ActionButton(button: button, inBar: true) }
        }
    }

    @ViewBuilder private func head(_ page: ScreenPage) -> some View {
        if let why = store.refusal {
            HStack(spacing: 10) {
                Image(decorative: "exclamationmark.circle.fill").foregroundStyle(Theme.rose)
                VStack(alignment: .leading, spacing: 1) { Say(why); Text("What stands below was read earlier.").font(.kwSmall).foregroundStyle(Theme.dim) }
                Spacer(minLength: 0)
                Button("Try again") { store.refresh() }.glassButton()
            }
            .padding(.horizontal, 16).padding(.vertical, 10).background { RoundedRectangle(cornerRadius: Theme.control, style: .continuous).fill(Theme.wrong) }
        }
        // The window's own title is that of the middle column.
        if !store.isDirect, let title = page.title { Say(title).font(.kwLead.weight(.bold)).textSelection(.enabled).padding(.horizontal, 6).accessibilityAddTraits(.isHeader) }
        PageHead(page: page)
    }

    private static func holdsTerminal(_ nodes: [ScreenNode]) -> Bool {
        nodes.contains { node in
            switch node {
            case .terminal: true
            case .tabs(let tabs): tabs.tabs.contains { holdsTerminal($0.body) }
            default: false
            }
        }
    }
}

/// The quiet line under the title: the way up, the second line, the chips.
private struct PageHead: View {
    let page: ScreenPage
    @Environment(ScreenStore.self) private var store

    var body: some View {
        if page.crumb != nil || page.subtitle != nil || !page.chips.isEmpty {
            Flow(spacing: 8) {
                if let crumb = page.crumb {
                    Button { Task { await store.press(crumb.action) } } label: { HStack(spacing: 4) { Image(decorative: "chevron.left").font(.kwNote); Say(crumb.label) } }.foregroundStyle(Theme.accent)
                }
                if let sub = page.subtitle { Say(sub).font(.kwSecond).foregroundStyle(Theme.dim).textSelection(.enabled).padding(.vertical, 4) }
                ForEach(Array(page.chips.enumerated()), id: \.offset) { _, chip in ChipView(chip: chip) }
            }
            .padding(.horizontal, 6)
        }
    }
}

/// A drawer or a dialogue: a sheet either way, the first one wider.
struct PageSheet: View {
    let page: ScreenPage
    var wide = false
    let close: () -> Void
    @Environment(ScreenStore.self) private var store
    @Environment(PluginDesk.self) private var plugins

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if let icon = page.icon { Image(decorative: PluginIcon.name(icon)).foregroundStyle(Theme.accent) }
                if let title = page.title { Say(title).font(.kwSub.weight(.semibold)).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader) }
                Spacer(minLength: 0)
                ForEach(Array(page.buttons.enumerated()), id: \.offset) { _, button in ActionButton(button: button) }
                Button(action: close) { Image("xmark") }.glassButton(circle: true).accessibilityLabel(Text("Close")).keyboardShortcut(.cancelAction)
            }
            .controlSize(.large).padding(.horizontal, 20).frame(height: 60)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) { PageHead(page: page); NodeList(nodes: page.body) }.padding(.horizontal, 20).padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .overlay(alignment: .bottom) { NoteView().padding(16) }
        // A dialogue asked for from a drawer stands over it.
        .sheet(isPresented: Binding { wide && store.dialog != nil } set: { if !$0 { store.closeDialog() } }) { if let page = store.dialog { PageSheet(page: page) { store.closeDialog() } } }
        .frame(width: wide ? 640 : 480).frame(minHeight: 200, idealHeight: wide ? 560 : 440, maxHeight: 640)
        .background { Theme.back.ignoresSafeArea() }.brand()
    }
}

/// Things that go on in the next line where there is no room.
struct Flow: Layout {
    var spacing: CGFloat = 8
    /// Between the lines, where it is not the same.
    var line: CGFloat?

    private func rows(_ width: CGFloat, _ views: Subviews) -> (at: [CGPoint], size: CGSize) {
        var at: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, tall: CGFloat = 0, widest: CGFloat = 0
        for view in views {
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width { (x, y, tall) = (0, y + tall + (line ?? spacing), 0) }
            at.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            (tall, widest) = (max(tall, size.height), max(widest, x - spacing))
        }
        return (at, CGSize(width: widest, height: y + tall))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize { rows(proposal.width ?? .infinity, subviews).size }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        for (view, at) in zip(subviews, rows(bounds.width, subviews).at) {
            view.place(at: CGPoint(x: bounds.minX + at.x, y: bounds.minY + at.y), proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}

struct ChipView: View {
    let chip: ScreenChip
    @Environment(ScreenStore.self) private var store
    @Environment(PluginDesk.self) private var plugins

    var body: some View {
        HStack(spacing: 5) {
            if let sign = chip.tone.sign ?? chip.icon.map(PluginIcon.name) { Image(decorative: sign) }
            else if chip.dot { Circle().fill(chip.tone.ink).frame(width: 6, height: 6) }
            Say(chip.label).lineLimit(1)
        }
        .font(.kwSmall).foregroundStyle(chip.tone.ink).padding(.horizontal, 9).frame(height: 22).background(Theme.fill, in: .capsule)
        .help(chip.title.map { plugins.hub.say($0, of: store.plugin) } ?? "").accessibilityElement(children: .combine)
    }
}

/// A button of a plugin: a second press or a typed word where the action asks for one.
struct ActionButton: View {
    enum Look { case bar, row, plain }
    let button: ScreenButton
    var look = Look.plain
    @Environment(ScreenStore.self) private var store
    @Environment(PluginDesk.self) private var plugins
    @State private var asked: String?
    @State private var typed = ""

    init(button: ScreenButton, inBar: Bool = false, inRow: Bool = false) { (self.button, look) = (button, inBar ? .bar : inRow ? .row : .plain) }

    var body: some View {
        let armed = store.armed == button.action, busy = button.busy || store.running.contains(button.action)
        let title = plugins.hub.say(button.title, of: store.plugin)
        styled(Button { press() } label: {
            HStack(spacing: 6) {
                if busy { ProgressView().controlSize(.small) } else if let icon = button.icon, !armed { Image(decorative: PluginIcon.name(icon)) }
                if armed { Text("Press again") } else if let label = button.label { Say(label) }
            }
            .foregroundStyle(ink(armed))
        })
        .disabled(button.disabled || busy)
        .help(title).accessibilityLabel(armed ? Text("Press again: \(title)") : Text(verbatim: title))
        .popover(isPresented: Binding { asked != nil } set: { if !$0 { asked = nil } }) {
            if let asked {
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: title).font(.kwHeading)
                    WordField(word: asked, typed: $typed)
                    Button { press(typed) } label: { Text(verbatim: title) }.glassButton(prominent: true, destructive: button.tone == .bad).disabled(typed != asked).frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(18).frame(width: 300).brand()
            }
        }
    }

    private func ink(_ armed: Bool) -> AnyShapeStyle {
        if armed || button.tone == .bad { return AnyShapeStyle(button.primary && look == .plain ? AnyShapeStyle(.white) : AnyShapeStyle(Theme.rose)) }
        return AnyShapeStyle(.foreground)
    }

    @ViewBuilder private func styled(_ it: some View) -> some View {
        switch look {
        case .bar: it
        case .row: it.buttonStyle(Quiet())
        case .plain: it.glassButton(prominent: button.primary, destructive: button.tone == .bad, circle: button.label == nil && store.armed != button.action)
        }
    }

    private func press(_ word: String? = nil) {
        Task {
            if case .needsWord(let word) = await store.press(button, typed: word) { (typed, asked) = ("", word) } else if word != nil { asked = nil }
        }
    }
}

import KeywardKit
import KeywardPlugins
import SwiftUI

/// The last column in a plugin: an item of the vault, the plugin's map, a place's own page, or the screen it opens.
struct PluginDetail: View {
    let plugin: String
    /// Told from outside: a screen on its way out would read here where the way leads now, and close the screen that came instead of itself.
    let open: PlaceTarget
    @Environment(PluginDesk.self) private var plugins

    var body: some View {
        switch open {
        case .item(let id): ItemView(id: id)
        case .place(let id):
            if plugins.hub.places[plugin]?.place(id)?.map == true { TopologyScreen(plugin: plugin) }
            else if let store = plugins.hub.store(plugin, id) { PluginPage(id: id).environment(store) }
            else { BrandScene(name: .locked).page() }
        }
    }
}

private struct PluginPage: View {
    let id: String
    @Environment(ScreenStore.self) private var store
    @Environment(PluginDesk.self) private var plugins
    @Environment(\.controlActiveState) private var window

    var body: some View {
        Group {
            if store.route != nil { ScreenView() } else if let place = store.places.place(id) { PlacePage(place: place) }
        }
        .overlay(alignment: .bottom) { NoteView().padding(16) }
        .sheet(isPresented: Binding { store.drawer != nil } set: { if !$0 { store.closeDrawer() } }) { if let page = store.drawer { PageSheet(page: page, wide: true) { store.closeDrawer() } } }
        .sheet(isPresented: Binding { store.dialog != nil && store.drawer == nil } set: { if !$0 { store.closeDialog() } }) { if let page = store.dialog { PageSheet(page: page) { store.closeDialog() } } }
        .onAppear { store.appear() }
        .onDisappear { store.disappear() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
            if let window = note.object as? NSWindow, MainWindow.isMain(window) { store.isActive = window.occlusionState.contains(.visible) }
        }
    }
}

/// What an action said, over whatever stands.
struct NoteView: View {
    @Environment(PluginDesk.self) private var plugins
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            if let note = plugins.note {
                Button { plugins.hideNote() } label: {
                    HStack(spacing: 8) {
                        Image(decorative: note.isRefusal ? "exclamationmark.circle.fill" : "checkmark.circle").foregroundStyle(note.isRefusal ? Theme.rose : Theme.accent)
                        Text(verbatim: note.text).multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10).background { Capsule().fill(Theme.cell).panelShadow() }
                }
                .buttonStyle(Press()).frame(maxWidth: 480).transition(still ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: plugins.note)
    }
}

/// A place's page: the head is ours, the rest the plugin's.
private struct PlacePage: View {
    let place: PluginPlace
    @Environment(ScreenStore.self) private var store
    @Environment(PluginDesk.self) private var plugins
    @Environment(AppModel.self) private var model
    @State private var asked: TargetVerb?

    private func say(_ text: PluginText) -> String { plugins.hub.say(text, of: store.plugin) }

    var body: some View {
        let verbs = store.places.verbs(on: .place(place.id)), doc = place.page
        let first = verbs.first { $0.id == doc?.primary }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                head(doc, first)
                ForEach(Array((doc?.sections ?? []).enumerated()), id: \.offset) { _, section in
                    if !section.blocks.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack { Say(section.title); if let count = section.count { Text(count, format: .number).monospacedDigit() } }
                                .font(.kwSmall).foregroundStyle(Theme.dim).padding(.horizontal, 16).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                            Rows { ForEach(Array(section.blocks.enumerated()), id: \.offset) { _, block in BlockView(block: block) } }
                        }
                    }
                }
                let others = verbs.filter { $0.id != first?.id }
                if !others.isEmpty {
                    Rows {
                        ForEach(others) { one in
                            Button(role: one.verb.preview.danger ? .destructive : nil) { asked = one } label: { Label { Say(one.verb.name) } icon: { Image(PluginIcon.name(one.verb.icon ?? "verb")) } }
                        }
                    }
                }
                if let note = doc?.note, !isSaid(note, doc) { Say(note).font(.kwSmall).foregroundStyle(Theme.dim).padding(.horizontal, 16) }
            }
            .frame(maxWidth: Panels<EmptyView>.width).padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 20).frame(maxWidth: .infinity)
        }
        .page().barTitle(say(place.title))
        .bar {
            if doc?.map == true, let map = store.places.places.first(where: \.map) {
                Button { plugins.go(store.plugin, .place(map.id)) } label: { Image("map") }.help(say(map.title)).accessibilityLabel(Text(verbatim: say(map.title)))
            }
            if let route = store.places.settings { Button { store.open(route) } label: { Image("gearshape") }.help(Text("Settings of the plugin")).accessibilityLabel(Text("Settings of the plugin")) }
        }
        .sheet(item: $asked) { VerbSheet(target: $0) }
    }

    /// Under the door to the map the same words may stand already.
    private func isSaid(_ note: PluginText, _ doc: PlaceDoc?) -> Bool {
        (doc?.sections ?? []).flatMap(\.blocks).contains { if case .mapDoor(_, let sub) = $0 { sub == note } else { false } }
    }

    private func head(_ doc: PlaceDoc?, _ first: TargetVerb?) -> some View {
        let state = doc?.state, why = state?.text ?? place.why
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(decorative: PluginIcon.name(place.icon)).font(.kwLarge).foregroundStyle(Theme.mainOn).frame(width: 52, height: 52).background(Theme.mainInner, in: .circle)
                VStack(alignment: .leading, spacing: 2) {
                    if let sub = doc?.what ?? place.subtitle { Say(sub).font(.kwSecond).foregroundStyle(Theme.mainDim) }
                    Say(place.title).font(.kwLead.weight(.bold)).foregroundStyle(Theme.mainOn).textSelection(.enabled)
                    if let why {
                        let level = state?.level ?? place.level
                        HStack(spacing: 5) { Image(decorative: level.sign); Say(why) }.font(.kwSmall).foregroundStyle(level == .critical ? Theme.mainRose : Theme.mainDim)
                    }
                }
            }
            HStack(spacing: 10) {
                if let first { heroButton(say(first.verb.name), PluginIcon.name(first.verb.icon ?? "verb"), warm: place.screen == nil) { asked = first } }
                if let route = place.screen { heroButton(String(spoken: "Open"), "arrow.right", warm: true) { store.open(route) } }
            }
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background { RoundedRectangle(cornerRadius: Theme.hero, style: .continuous).fill(Theme.main).panelShadow() }
    }

    private func heroButton(_ title: String, _ icon: String, warm: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) { Image(decorative: icon); Text(verbatim: title).lineLimit(1) }
                .font(.kwBody.weight(.semibold)).foregroundStyle(warm ? Theme.warmOn : Theme.mainOn).frame(maxWidth: .infinity, minHeight: 40)
                .background(warm ? Theme.warm : Theme.mainInner, in: .capsule).contentShape(.capsule)
        }
        .buttonStyle(Press())
    }
}

private struct BlockView: View {
    let block: PlaceBlock
    @Environment(ScreenStore.self) private var store
    @Environment(PluginDesk.self) private var plugins
    @Environment(AppModel.self) private var model

    var body: some View {
        switch block {
        case .field(let field):
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Say(field.label).font(.kwSmall).foregroundStyle(Theme.dim)
                    Say(field.value).font(field.mono ? .kwSecond.monospaced() : .kwBody).textSelection(.enabled)
                }
                Spacer(minLength: 0)
                if let mark = field.mark { LevelMark(level: mark.level, text: plugins.hub.say(mark.text, of: store.plugin)) }
            }
        case .ref(let ref):
            step(ref.to) {
                icon(ref.to)
                VStack(alignment: .leading, spacing: 1) {
                    (ref.title.map { Text(verbatim: plugins.hub.say($0, of: store.plugin)) } ?? name(ref.to)).font(ref.mono ? .kwSecond.monospaced() : .kwBody)
                    if let context = ref.context { Say(context).font(.kwSmall).foregroundStyle(Theme.dim) }
                }
                Spacer(minLength: 0)
                if let mark = ref.mark { LevelMark(level: mark.level, text: plugins.hub.say(mark.text, of: store.plugin)) }
            }
        case .finding(let found):
            step(found.to) {
                Image(decorative: found.level.sign).foregroundStyle(found.level.ink).frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Say(found.title)
                    if let sub = found.sub { Say(sub).font(.kwSmall).foregroundStyle(found.level.ink) }
                }
                Spacer(minLength: 0)
            }
        case .para(let text): Say(text).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        case .mapDoor(let title, let sub):
            step(store.places.places.first(where: \.map).map { .place($0.id) }) {
                Image(decorative: "map").foregroundStyle(Theme.accent).frame(width: 22)
                VStack(alignment: .leading, spacing: 1) { Say(title); Say(sub).font(.kwSmall).foregroundStyle(Theme.dim).multilineTextAlignment(.leading) }
                Spacer(minLength: 0)
            }
        case .unsupported: Unknown()
        }
    }

    private func name(_ target: PlaceTarget) -> Text {
        switch target {
        case .item(let id): model.items.first { $0.id == id }.map { Text(verbatim: $0.name) } ?? Text("This item is gone")
        case .place(let id): Text(verbatim: store.places.place(id).map { plugins.hub.say($0.title, of: store.plugin) } ?? id)
        }
    }

    @ViewBuilder private func icon(_ target: PlaceTarget) -> some View {
        if case .item(let id) = target, let item = model.items.first(where: { $0.id == id }) { ItemIcon(item: item, size: 28) }
        else if case .place(let id) = target { Image(decorative: PluginIcon.name(store.places.place(id)?.icon ?? "")).foregroundStyle(Theme.dim).frame(width: 28) }
        else { Image(decorative: "key").foregroundStyle(Theme.dim).frame(width: 28) }
    }

    @ViewBuilder private func step(_ target: PlaceTarget?, @ViewBuilder _ label: () -> some View) -> some View {
        if let target {
            Button { plugins.go(store.plugin, target) } label: { HStack(spacing: 10) { label(); Image(decorative: "chevron.right").font(.kwSmall).foregroundStyle(Theme.faint) } }
        } else { HStack(spacing: 10, content: label) }
    }
}

/// What a verb will do, before it does.
private struct VerbSheet: View {
    let target: TargetVerb
    @Environment(ScreenStore.self) private var store
    @Environment(PluginDesk.self) private var plugins
    @Environment(\.dismiss) private var dismiss
    @State private var word = ""
    @State private var refusal: PluginText?

    var body: some View {
        let preview = target.verb.preview, action = target.action
        VStack(alignment: .leading, spacing: 16) {
            Say(target.verb.name).font(.kwLead.weight(.bold)).accessibilityAddTraits(.isHeader)
            Say(preview.lede).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            if !preview.steps.isEmpty {
                Rows {
                    ForEach(Array(preview.steps.enumerated()), id: \.offset) { at, step in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(at + 1, format: .number).monospacedDigit().foregroundStyle(Theme.dim)
                            VStack(alignment: .leading, spacing: 1) { Say(step.title); Say(step.sub).font(.kwSmall).foregroundStyle(Theme.dim) }
                        }
                    }
                }
            }
            if let note = preview.note { Say(note).font(.kwSmall).foregroundStyle(Theme.dim) }
            if let asked = action.confirm { WordField(word: asked, typed: $word) }
            if let refusal { ErrorLine(text: plugins.hub.say(refusal, of: store.plugin)) }
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel") { dismiss() }.glassButton().keyboardShortcut(.cancelAction)
                Button { go() } label: { if store.running.contains(action) { ProgressView().controlSize(.small) } else { Say(preview.go) } }
                    .glassButton(prominent: true, destructive: preview.danger).disabled(action.confirm.map { $0 != word } ?? false)
            }
            .controlSize(.large)
        }
        .padding(24).frame(width: 440).background { Theme.back.ignoresSafeArea() }.brand()
    }

    private func go() {
        Task {
            var result = await store.press(target.action, typed: word)
            // The preview was the first press.
            if result == .armed { result = await store.press(target.action, typed: word) }
            switch result {
            case .done: dismiss()
            case .refused(let why): refusal = why
            default: break
            }
        }
    }
}

/// The word that has to be typed before something goes for good.
struct WordField: View {
    let word: String
    @Binding var typed: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Type \(Text(verbatim: word).bold()) to confirm").font(.kwSmall).foregroundStyle(Theme.dim)
            TextField(text: $typed, prompt: Text(verbatim: word).foregroundStyle(Theme.faint)) { Text("Type the word to confirm") }
                .font(.kwMono).padding(.horizontal, 14).frame(height: 36).background(Theme.fill, in: .capsule)
        }
    }
}

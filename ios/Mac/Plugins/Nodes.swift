import KeywardPlugins
import SwiftUI

struct NodeList: View {
    let nodes: [ScreenNode]
    var fills = false

    var body: some View { ForEach(Array(nodes.enumerated()), id: \.offset) { _, node in NodeView(node: node, fills: fills) } }
}

/// One node of a page. What this version does not know is said in its place.
struct NodeView: View {
    let node: ScreenNode
    var fills = false
    @Environment(ScreenStore.self) private var store
    @Environment(PluginDesk.self) private var plugins

    var body: some View {
        switch node {
        case .section(let section): SectionNode(section: section)
        case .list(let rows): Rows { ForEach(rows) { RowNode(row: $0) } }
        case .cards(let rows):
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 12, alignment: .top)], spacing: 12) { ForEach(rows) { row in Rows { RowNode(row: row) } } }
        case .table(let table): TableNode(table: table, store: store).id(table.id)
        case .tabs(let tabs): TabsNode(tabs: tabs, store: store, fills: fills).id(tabs.id)
        case .select(let select): SelectNode(select: select)
        case .form(let form): FormNode(form: form, store: store)
        case .pre(let text): PreNode(text: text)
        case .editor(let editor): EditorNode(editor: editor, store: store)
        case .terminal(let terminal): TerminalNode(node: terminal, store: store).id(terminal)
        case .danger(let danger):
            Rows {
                HStack(spacing: 12) {
                    Image(decorative: "exclamationmark.triangle").foregroundStyle(Theme.rose).frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) { Say(danger.title); Say(danger.hint).font(.kwSmall).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
                    Spacer(minLength: 8)
                    ActionButton(button: danger.button)
                }
                .padding(.vertical, 4)
            }
        case .chips(let chips): Flow { ForEach(Array(chips.enumerated()), id: \.offset) { _, chip in ChipView(chip: chip) } }
        case .actions(let buttons): Flow { ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in ActionButton(button: button) } }
        case .alert(let text, let tone):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(decorative: tone.sign ?? "info.circle").foregroundStyle(tone.ink)
                Say(text).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 10).background(tone == .bad ? Theme.wrong : Theme.fill, in: .rect(cornerRadius: Theme.control, style: .continuous)).accessibilityElement(children: .combine)
        case .empty(let icon, let title, let text):
            VStack(spacing: 10) {
                Image(decorative: PluginIcon.name(icon)).font(.kwSign).foregroundStyle(Theme.faint)
                Say(title).font(.kwHeading)
                if let text { Say(text).foregroundStyle(Theme.dim).multilineTextAlignment(.center) }
            }
            .padding(36).frame(maxWidth: 460).frame(maxWidth: .infinity).accessibilityElement(children: .combine)
        case .busy(let text): HStack(spacing: 10) { ProgressView().controlSize(.small); Say(text).foregroundStyle(Theme.dim) }.padding(20).frame(maxWidth: .infinity)
        case .unsupported: Unknown().padding(.horizontal, 16)
        }
    }
}

private struct SectionNode: View {
    let section: ScreenSection
    @State private var folded: Bool

    init(section: ScreenSection) { (self.section, _folded) = (section, State(initialValue: section.folded)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.snappy(duration: 0.2)) { folded.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(decorative: PluginIcon.name(section.icon)).foregroundStyle(section.tone == .plain ? Theme.dim : section.tone.ink)
                    Say(section.title).font(.kwHeading)
                    if let count = section.count { Text(count, format: .number).font(.kwSmall).monospacedDigit().foregroundStyle(Theme.dim) }
                    Image(decorative: folded ? "chevron.right" : "chevron.down").font(.kwNote).foregroundStyle(Theme.faint)
                }
            }
            .accessibilityAddTraits(.isHeader).accessibilityValue(folded ? Text("Folded") : Text("Unfolded"))
            if !folded {
                if let hint = section.hint { Say(hint).font(.kwSmall).foregroundStyle(Theme.dim).padding(.horizontal, 10).fixedSize(horizontal: false, vertical: true) }
                NodeList(nodes: section.body)
            }
        }
    }
}

private struct RowNode: View {
    let row: ScreenRow
    @Environment(ScreenStore.self) private var store

    var body: some View {
        HStack(spacing: 8) {
            if let open = row.open { Button { Task { await store.press(open) } } label: { label } } else { label }
            ForEach(Array(row.actions.enumerated()), id: \.offset) { _, button in ActionButton(button: button, inRow: true) }
        }
    }

    private var label: some View {
        HStack(spacing: 12) {
            if row.busy { ProgressView().controlSize(.small).frame(width: 22) }
            else { Image(decorative: PluginIcon.name(row.icon)).foregroundStyle(row.tone == .bad ? Theme.rose : row.tone == .plain ? Theme.dim : Theme.accent).frame(width: 22) }
            VStack(alignment: .leading, spacing: 3) {
                Say(row.title).font(row.mono ? .kwSecond.monospaced() : .kwBody).lineLimit(2).truncationMode(.middle)
                if let sub = row.subtitle { Say(sub).font(.kwSmall).foregroundStyle(Theme.dim).lineLimit(2).truncationMode(.middle) }
                if !row.chips.isEmpty { Flow(spacing: 5) { ForEach(Array(row.chips.enumerated()), id: \.offset) { _, chip in ChipView(chip: chip) } } }
                if let note = row.note { Say(note).font(.kwSmall).foregroundStyle(row.tone.ink) }
                if let code = row.code { Text(verbatim: code).font(.kwSmall.monospaced()).foregroundStyle(Theme.dim).textSelection(.enabled) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let at = row.at { Ago(at: at).font(.kwSmall).foregroundStyle(Theme.dim) }
        }
        .contentShape(.rect)
    }
}

/// How long ago, in the words of the system.
struct Ago: View {
    let at: UInt64
    var body: some View {
        let date = Date(timeIntervalSince1970: TimeInterval(at))
        TimelineView(.periodic(from: .now, by: 30)) { now in Text(date, format: .relative(presentation: .numeric, unitsStyle: .abbreviated)).id(now.date) }.help(date.formatted(date: .long, time: .standard))
    }
}

private struct PreNode: View {
    let text: String

    var body: some View {
        ScrollView(.horizontal) { Text(verbatim: text).font(.kwSmall.monospaced()).lineSpacing(3).textSelection(.enabled).padding(16) }
            .frame(maxWidth: .infinity, alignment: .leading).background { RoundedRectangle(cornerRadius: Theme.control, style: .continuous).fill(Theme.cell).panelShadow() }
    }
}

private struct SelectNode: View {
    let select: ScreenSelect
    @Environment(ScreenStore.self) private var store
    @Environment(PluginDesk.self) private var plugins

    var body: some View {
        Menu {
            Picker(selection: Binding { select.value } set: { value in Task { await store.choose(value, in: select) } }) {
                ForEach(select.options, id: \.value) { Text(verbatim: plugins.hub.say($0.label, of: store.plugin)).tag($0.value) }
            } label: { Say(select.title) }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 8) {
                Image(decorative: PluginIcon.name(select.icon)).foregroundStyle(Theme.dim)
                Say(select.title).foregroundStyle(Theme.dim)
                if let now = select.options.first(where: { $0.value == select.value }) { Say(now.label) }
                Image(decorative: "chevron.up.chevron.down").font(.kwNote).foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 14).frame(height: 32).background { Capsule().fill(Theme.cell).panelShadow() }
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }
}

private struct TabsNode: View {
    let tabs: ScreenTabs
    let fills: Bool
    @State private var model: TabsModel
    @Environment(ScreenStore.self) private var store
    @Environment(PluginDesk.self) private var plugins

    init(tabs: ScreenTabs, store: ScreenStore, fills: Bool) { (self.tabs, self.fills, _model) = (tabs, fills, State(initialValue: TabsModel(tabs, store: store))) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    ForEach(model.node.tabs) { tab in
                        let chosen = tab.id == model.tab?.id, title = plugins.hub.say(tab.title, of: store.plugin)
                        Button { model.pick(tab.id) } label: {
                            HStack(spacing: 6) {
                                if let icon = tab.icon { Image(decorative: PluginIcon.name(icon)) }
                                if !tabs.iconsOnly || chosen || tab.icon == nil { Text(verbatim: title).lineLimit(1) }
                            }
                            .font(.kwSecond.weight(.medium)).foregroundStyle(chosen ? Theme.mainOn : Theme.text).padding(.horizontal, 12).frame(height: 28)
                            .background { if chosen { Capsule().fill(Theme.main) } }.hovers(in: .capsule, on: !chosen).contentShape(.capsule)
                        }
                        .buttonStyle(Press()).help(title).accessibilityLabel(Text(verbatim: title)).accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                }
                .padding(2).background(Theme.fill, in: .capsule)
            }
            .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            if let why = model.refusal { NodeView(node: .alert(why, .bad)) }
            if let nodes = model.body { NodeList(nodes: nodes, fills: fills).id(model.tab?.id) }
            else if model.refusal == nil { ProgressView().controlSize(.small).padding(24).frame(maxWidth: .infinity).accessibilityLabel(Text("Asking the plugin…")) }
        }
        .onAppear { model.appear() }.onDisappear { model.disappear() }.onChange(of: tabs) { _, now in model.declare(now) }
    }
}

private struct EditorNode: View {
    let editor: ScreenEditor
    @State private var model: EditorModel
    private let watching = Watching()
    @Environment(\.scenePhase) private var phase

    init(editor: ScreenEditor, store: ScreenStore) { (self.editor, _model) = (editor, State(initialValue: EditorModel(editor, store: store))) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextEditor(text: $model.text).font(.kwSecond.monospaced()).scrollContentBackground(.hidden).autocorrectionDisabled().padding(12).frame(minHeight: 240)
                .background { RoundedRectangle(cornerRadius: Theme.control, style: .continuous).fill(Theme.cell).panelShadow() }
            if model.checked != nil {
                Text(model.isNew ? "This will be new" : model.hasChanges ? "What will change" : "Nothing will change").font(.kwHeading)
                if model.hasChanges {
                    ScrollView([.horizontal, .vertical]) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(model.changes.enumerated()), id: \.offset) { _, line in
                                HStack(spacing: 8) {
                                    Text(verbatim: line.kind == .add ? "+" : line.kind == .delete ? "−" : " ").foregroundStyle(line.kind == .delete ? Theme.rose : Theme.accent)
                                    Text(verbatim: line.text).foregroundStyle(line.kind == .same ? Theme.dim : line.kind == .delete ? Theme.rose : Theme.text)
                                }
                                .fontWeight(line.kind == .add ? .semibold : .regular)
                            }
                        }
                        .font(.kwSmall.monospaced()).padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 260).background { RoundedRectangle(cornerRadius: Theme.control, style: .continuous).fill(Theme.cell).panelShadow() }
                }
            }
            if let why = model.refusal { NodeView(node: .alert(why, .bad)) }
            HStack(spacing: 10) {
                Spacer()
                if model.isBusy { ProgressView().controlSize(.small) }
                Button("Check") { Task { await model.check() } }.glassButton(prominent: model.checked == nil).disabled(!model.canCheck)
                Button("Apply") { Task { await model.apply() } }.glassButton(prominent: model.checked != nil).disabled(!model.canApply)
            }
            .controlSize(.large)
        }
        .onChange(of: editor) { _, now in model.declare(now) }
    }
}

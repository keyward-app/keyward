import KeywardKit
import KeywardPlugins
import SwiftUI

struct FormNode: View {
    let form: ScreenForm
    @State private var model: FormModel
    @State private var asked: String?
    @State private var word = ""
    @State private var armed = false
    @Environment(ScreenStore.self) private var store
    @Environment(PluginDesk.self) private var plugins

    init(form: ScreenForm, store: ScreenStore) { (self.form, _model) = (form, State(initialValue: FormModel(form, store: store))) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !form.fields.isEmpty { Rows { ForEach(form.fields) { FieldRow(field: $0, model: model) } } }
            if let asked { WordField(word: asked, typed: $word) }
            if let why = model.refusal { NodeView(node: .alert(why, .bad)) }
            HStack {
                Spacer()
                Button { send() } label: {
                    HStack(spacing: 6) {
                        if model.isBusy || form.submit.busy { ProgressView().controlSize(.small) } else if let icon = form.submit.icon { Image(decorative: PluginIcon.name(icon)) }
                        if store.armed == form.submit.action { Text("Press again") } else { Say(form.submit.label ?? form.submit.title) }
                    }
                }
                .glassButton(prominent: true, destructive: form.submit.tone == .bad).controlSize(.large).disabled(!model.canSend || asked.map { $0 != word } ?? false)
            }
        }
        .onSubmit { if model.canSend { send() } }
        .onChange(of: form) { _, now in model.declare(now) }
    }

    private func send() {
        Task {
            switch await model.send(typed: asked == nil ? nil : word) {
            case .needsWord(let one): (word, asked) = ("", one)
            case .done: asked = nil
            default: break
            }
        }
    }
}

private struct FieldRow: View {
    let field: ScreenField
    let model: FormModel
    @State private var shown = false
    @State private var tag = ""
    @Environment(ScreenStore.self) private var store
    @Environment(PluginDesk.self) private var plugins
    @Environment(AppModel.self) private var app

    private var text: Binding<String> { Binding { model[field.id] } set: { model[field.id] = $0 } }
    private var label: String { plugins.hub.say(field.label, of: store.plugin) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if field.kind != .toggle { Text(verbatim: label).font(.kwSmall).foregroundStyle(Theme.dim).accessibilityHidden(true) }
            control.accessibilityLabel(Text(verbatim: label))
            if let hint = field.hint { Say(hint).font(.kwSmall).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
            if !model[field.id].isEmpty || model.problems[field.id] == .unsupported, let problem = model.problems[field.id] { ErrorLine(text: words(problem)) }
        }
    }

    private func words(_ problem: FieldProblem) -> String {
        switch problem {
        case .notANumber: String(spoken: "This is not a number")
        case .outOfRange(let least, let most): String(spoken: "From \(least) to \(most)")
        case .unsupported: String(spoken: "This version cannot fill in this field. Update keyward.")
        }
    }

    @ViewBuilder private var control: some View {
        switch field.kind {
        case .text: SwiftUI.TextField("", text: text)
        case .number: SwiftUI.TextField("", text: text).monospacedDigit()
        case .area: SwiftUI.TextField("", text: text, axis: .vertical).lineLimit(3...10).font(.kwSecond.monospaced())
        case .secret:
            HStack(spacing: 6) {
                Group { if shown { SwiftUI.TextField("", text: text).font(.kwMono) } else { SwiftUI.SecureField("", text: text) } }.privacySensitive().autocorrectionDisabled()
                Button { shown.toggle() } label: { Image(decorative: shown ? "eye.slash" : "eye").foregroundStyle(Theme.dim).frame(width: 28, height: 22) }
                    .buttonStyle(Press()).accessibilityLabel(shown ? Text("Hide") : Text("Show"))
            }
            // Emptied as it is sent: what comes next is hidden again.
            .onChange(of: model[field.id].isEmpty) { _, empty in if empty { shown = false } }
        case .select(let options): menu(options.map { ($0.value, plugins.hub.say($0.label, of: store.plugin)) })
        case .toggle:
            HStack {
                Text(verbatim: label)
                Spacer()
                Toggle(isOn: Binding { model[field.id] == "true" } set: { model[field.id] = $0 ? "true" : "false" }) { Text(verbatim: label) }.labelsHidden().toggleStyle(SwitchToggleStyle(tint: Theme.accent)).controlSize(.small)
            }
        case .item(let pick):
            menu([("", String(spoken: "Not chosen"))] + app.items.filter { pick != .note || $0.kind == .note }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map { ($0.id, $0.name) })
        case .tags: tags
        case .unsupported: Unknown()
        }
    }

    private func menu(_ options: [(value: String, title: String)]) -> some View {
        Menu {
            Picker(selection: text) { ForEach(options, id: \.value) { Text(verbatim: $0.title).tag($0.value) } } label: { Text(verbatim: label) }.pickerStyle(.inline).labelsHidden()
        } label: {
            HStack {
                Text(verbatim: options.first { $0.value == model[field.id] }?.title ?? model[field.id]).lineLimit(1)
                Spacer()
                Image(decorative: "chevron.up.chevron.down").font(.kwNote).foregroundStyle(Theme.dim)
            }
            .contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
    }

    private var tags: some View {
        VStack(alignment: .leading, spacing: 6) {
            let taken = model.tags(field.id), offers = model.offers(field.id, typed: tag).prefix(12)
            if !taken.isEmpty { Flow(spacing: 5) { ForEach(taken, id: \.self) { one in word(one, "xmark", on: true) { model.removeTag(one, from: field.id) } } } }
            SwiftUI.TextField("", text: $tag).onSubmit(add).onChange(of: tag) { if tag.hasSuffix(",") { add() } }
            if !offers.isEmpty { Flow(spacing: 5) { ForEach(offers, id: \.self) { one in word(one, "plus", on: false) { model.addTags(one, to: field.id); tag = "" } } } }
        }
    }
    private func add() { model.addTags(tag, to: field.id); tag = "" }
    private func word(_ one: String, _ icon: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) { Text(verbatim: one); Image(decorative: icon).font(.kwTiny) }
                .font(.kwSmall).foregroundStyle(on ? Theme.mainOn : Theme.text).padding(.horizontal, 9).frame(height: 22).background(on ? Theme.main : Theme.fill, in: .capsule)
        }
        .buttonStyle(Press())
    }
}

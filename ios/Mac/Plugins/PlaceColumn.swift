import KeywardKit
import KeywardPlugins
import SwiftUI

/// The middle column in a plugin: the place itself, then what is under it.
struct PlaceColumn: View {
    let plugin: String
    @Environment(PluginDesk.self) private var plugins
    @Environment(AppModel.self) private var model

    @State private var turningOff: PluginInfo?

    private struct Group: Identifiable { let id: Int; var title: PluginText?; var rows: [KeywardPlugins.PlaceRow] = [] }

    var body: some View {
        let hub = plugins.hub, trail = plugins.trail(plugin)
        Panels {
            if let places = hub.places[plugin], let here = places.place(trail.column) {
                if let why = hub.refusals[plugin] { Section { Label { Text(verbatim: hub.say(why, of: plugin)) } icon: { Image("exclamationmark.circle.fill").foregroundStyle(Theme.rose) }.foregroundStyle(Theme.rose) } }
                Section { row(here, sub: here.subtitle, trail) }
                ForEach(groups(places.rows(under: here.id))) { group in
                    Section { ForEach(Array(group.rows.enumerated()), id: \.offset) { _, one in line(one, trail) } } header: {
                        if let title = group.title { Text(verbatim: hub.say(title, of: plugin)) }
                    }
                }
            } else if let why = hub.refusals[plugin] {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("The plugin did not answer").font(.kwHeading)
                        Text(verbatim: hub.say(why, of: plugin)).foregroundStyle(Theme.dim)
                    }
                    .padding(.vertical, 6)
                    Button { hub.refresh(plugin) } label: { Label("Try again", image: "arrow.clockwise") }
                }
            } else { Section { HStack { ProgressView().controlSize(.small); Text("Asking the plugin…").foregroundStyle(Theme.dim) } } }
            // There too when the plugin does not answer.
            if !trail.canGoUp, let info = hub.plugin(plugin) {
                Section { Button(role: .destructive) { turningOff = info } label: {
                    // As wide as the pictures of the places over it.
                    HStack(spacing: 10) { Image(decorative: "xmark").frame(width: 28); Text("Turn off…") }.foregroundStyle(Theme.rose)
                }.disabled(hub.isBusy) }
            }
        }
        .page()
        .turnsOff($turningOff)
        .barTitle(title(trail))
        .backBar(trail.canGoUp && !isUnderScreen(trail), shortcut: KeyboardShortcut(.upArrow, modifiers: .command)) { plugins.up(plugin) }
    }

    /// A screen that stands over its place brings a way back of its own, and that one comes first: two arrows side by side tell nobody which is which.
    private func isUnderScreen(_ trail: PlaceTrail) -> Bool {
        guard case .place(let id) = trail.open, let store = plugins.hub.store(plugin, id) else { return false }
        return store.route != nil && !store.isDirect
    }

    private func title(_ trail: PlaceTrail) -> String {
        guard let here = plugins.hub.places[plugin]?.place(trail.column) else { return plugins.hub.plugin(plugin)?.title ?? "" }
        return plugins.hub.say(here.title, of: plugin)
    }

    private func groups(_ rows: [KeywardPlugins.PlaceRow]) -> [Group] {
        var out = [Group(id: 0)]
        for row in rows {
            switch row {
            case .gap: out.append(Group(id: out.count))
            case .heading(let title): out.append(Group(id: out.count, title: title))
            default: out[out.count - 1].rows.append(row)
            }
        }
        return out.filter { !$0.rows.isEmpty }
    }

    @ViewBuilder private func line(_ one: KeywardPlugins.PlaceRow, _ trail: PlaceTrail) -> some View {
        switch one {
        case .place(let place, let sub): row(place, sub: sub ?? place.subtitle, trail)
        case .item(let id, let sub):
            let item = model.items.first { $0.id == id }
            button(.item(id), trail) {
                if let item { ItemIcon(item: item, size: 28) } else { Image(decorative: "key").foregroundStyle(Theme.dim).frame(width: 28) }
                words(item.map { Text(verbatim: $0.name) } ?? Text("This item is gone"), sub, mono: false, subMono: false)
                if let mark = plugins.hub.places[plugin]?.marks.first(where: { $0.item == id }), mark.level.isLoud { LevelMark(level: mark.level) }
            }
        case .unsupported: Unknown()
        case .heading, .gap: EmptyView()
        }
    }

    private func row(_ place: PluginPlace, sub: PluginText?, _ trail: PlaceTrail) -> some View {
        button(.place(place.id), trail) {
            Image(decorative: PluginIcon.name(place.icon)).foregroundStyle(Theme.accent).frame(width: 28)
            words(Text(verbatim: plugins.hub.say(place.rowTitle ?? place.title, of: plugin)), sub, mono: place.mono, subMono: place.subMono)
            if place.level.isLoud {
                LevelMark(level: place.level).help(place.why.map { plugins.hub.say($0, of: plugin) } ?? "").accessibilityLabel(Text(verbatim: place.short.map { plugins.hub.say($0, of: plugin) } ?? ""))
            }
            if let count = place.count { Text(count, format: .number).font(.kwSmall).monospacedDigit().foregroundStyle(Theme.dim) }
            if place.id != trail.column, !place.kids.isEmpty { Image(decorative: "chevron.right").font(.kwSmall).foregroundStyle(Theme.faint) }
        }
    }

    private func words(_ title: Text, _ sub: PluginText?, mono: Bool, subMono: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            title.font(mono ? .kwSecond.monospaced() : .kwBody).lineLimit(1).truncationMode(.middle)
            if let sub { Text(verbatim: plugins.hub.say(sub, of: plugin)).font(subMono ? .kwSmall.monospaced() : .kwSmall).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func button(_ target: PlaceTarget, _ trail: PlaceTrail, @ViewBuilder _ label: () -> some View) -> some View {
        let chosen = trail.open == target
        return Button { plugins.go(plugin, target) } label: { HStack(spacing: 10, content: label).frame(minHeight: 32) }
            .environment(\.isChosen, chosen).accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// In the place of something this version cannot draw.
struct Unknown: View {
    var body: some View {
        Label("This version cannot show this part. Update keyward.", image: "questionmark.square.dashed").foregroundStyle(Theme.dim)
    }
}

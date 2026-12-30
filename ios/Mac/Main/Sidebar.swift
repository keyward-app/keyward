import KeywardDesk
import KeywardKit
import KeywardPlugins
import SwiftUI

extension Theme {
    /// Under the sidebar, a step darker than the columns: the gutter of the web.
    static var gutter: Color {
        let tones = Look.shared.palette.tones, hue = isPlain ? tones.text.light : tones.digit.light
        func mix(_ from: Palette.RGB, _ to: Palette.RGB, _ part: Double) -> NSColor {
            NSColor(srgbRed: from.red + (to.red - from.red) * part, green: from.green + (to.green - from.green) * part, blue: from.blue + (to.blue - from.blue) * part, alpha: 1)
        }
        let light = mix(tones.back.light, hue, 0.07), dark = mix(tones.back.dark, Palette.RGB(0x000000), 0.35)
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }

    /// Under what is chosen in the sidebar: the hue of the palette, thin.
    static var tint: Color { isPlain ? text.opacity(0.1) : digit.opacity(0.2) }

    /// A palette without a hue.
    private static var isPlain: Bool { [.mono, .graphite].contains(Look.shared.palette) }
}

/// The first column. The selection of a list of the system is in the colour of the system, so the rows are ours.
struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk
    @Environment(\.accessibilityReduceMotion) private var still
    @AppStorage("sidebar.plugins", store: Shared.defaults) private var showsPlugins = false
    @State private var edit: FolderEdit?
    @State private var turningOff: PluginInfo?
    @FocusState private var focus: Spot?

    /// What can have the focus here.
    private enum Spot: Hashable { case section(Desk.Section), plugins, lock }

    var body: some View {
        VStack(spacing: 0) {
            // Not in the list: were that to begin under the title bar, the system would lay a band over it.
            VaultMenu().frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    places
                    folders
                    plugins
                }
                .padding(.horizontal, 10).padding(.top, 2).padding(.bottom, 12)
            }
            .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
            // Under the list and not over it: a row that scrolls would show through between these.
            Line().padding(.horizontal, 20)
            VStack(spacing: 1) {
                row(.trash, model.trash.count)
                HStack(spacing: 4) {
                    row(.settings)
                    RoundButton(title: "Lock now", icon: "lock") { Task { await model.lockByHand() } }.focused($focus, equals: .lock)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
        }
        .background { Theme.gutter.ignoresSafeArea() }.withoutBand()
        .folderEditing($edit).turnsOff($turningOff)
        .onMoveCommand(perform: walk).onChange(of: focus) { _, now in desk.sidebarHasFocus = now != nil }.onDisappear { desk.sidebarHasFocus = false }
        // What is open is in sight.
        .onChange(of: desk.section, initial: true) { _, now in if now.plugin != nil || now == .plugins { showsPlugins = true } }
    }

    @ViewBuilder private var places: some View {
        let shown = model.shown, favorites = shown.count(where: \.isFavorite), found = desk.safety.board(model)?.groups ?? []
        row(.all, shown.count)
        if favorites > 0 { row(.favorites, favorites) }
        row(.codes, model.items.count(where: \.hasTOTP))
        row(.passkeys, model.items.reduce(0) { $0 + $1.passkeys.count })
        row(.files, model.items.reduce(0) { $0 + $1.attachments.count })
        row(.safety, found.reduce(0) { $0 + $1.items.count }, guessed: found.contains { $0.reason.isEstimate })
    }

    @ViewBuilder private var folders: some View {
        let tiles = model.folderTiles, loose = model.loose.count
        HStack {
            Text("Folders").heading().accessibilityAddTraits(.isHeader)
            Spacer()
            RoundButton(title: "Folders", icon: "ellipsis", chosen: desk.section == .folders) { desk.section = .folders }.focused($focus, equals: .section(.folders))
        }
        .padding(.top, 14)
        ForEach(tiles) { tile in
            row(.place(tile.place), tile.items.count).contextMenu { if let folder = tile.folder { FolderMenu(folder: folder, edit: $edit) } }
        }
        if !tiles.isEmpty, loose > 0 { row(.place(.loose), loose) }
    }

    /// Not there without a daemon: a line in the settings tells of it.
    @ViewBuilder private var plugins: some View {
        let hub = desk.plugins.hub, levels = hub.plugins.compactMap(level)
        if ![.unknown, .absent, .ready([])].contains(hub.state) {
            // Nothing bad hides in a folded list.
            FoldHeading(title: "Plugins", level: levels.contains(.critical) ? .critical : levels.first, open: $showsPlugins).focused($focus, equals: .plugins).padding(.top, 14)
            if showsPlugins {
                if hub.plugins.isEmpty { row(.plugins, name: hub.state.isLocked ? Text("Locked") : Text("Not available")) }
                ForEach(hub.plugins) { one in
                    row(.plugin(one.id), name: Text(verbatim: one.title), level: level(one), isOff: !one.isEnabled)
                        .contextMenu { if one.isEnabled { Button("Turn off…", role: .destructive) { turningOff = one }.disabled(hub.isBusy) } }
                }
            }
        }
    }

    private func level(_ plugin: PluginInfo) -> PlaceLevel? { (desk.plugins.hub.places[plugin.id]?.root.level).flatMap { $0.isLoud ? $0 : nil } }

    /// `name`: of a plugin, it comes with it.
    private func row(_ section: Desk.Section, _ count: Int = 0, guessed: Bool = false, name: Text? = nil, level: PlaceLevel? = nil, isOff: Bool = false) -> some View {
        let chosen = section == .safety ? desk.section.isSafety : desk.section == section
        return PlaceButton(section: section, chosen: chosen) {
            HStack(spacing: 10) {
                if let icon = section.icon { Image(decorative: icon).foregroundStyle(chosen ? Theme.text : Theme.dim).frame(width: 18) }
                // Not a spacer: it would take the gap of the row twice.
                (name ?? section.title).fontWeight(chosen ? .medium : .regular).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if isOff { Text("Off").font(.kwSmall).foregroundStyle(Theme.dim) }
                if let level { Sign(level: level) }
                Count(count: count, guessed: guessed).foregroundStyle(Theme.dim)
            }
            .foregroundStyle(Theme.text).padding(.horizontal, 10).frame(height: 30)
        }
        .focused($focus, equals: .section(section))
    }

    /// From top to bottom, as `body` has them.
    private var spots: [Spot] {
        let tiles = model.folderTiles, hub = desk.plugins.hub
        var sections: [Desk.Section] = [.all, .favorites, .codes, .passkeys, .files, .safety, .folders] + tiles.map { .place($0.place) }
        if !model.shown.contains(where: \.isFavorite) { sections.removeAll { $0 == .favorites } }
        if !tiles.isEmpty, !model.loose.isEmpty { sections.append(.place(.loose)) }
        var spots = sections.map(Spot.section)
        if ![.unknown, .absent, .ready([])].contains(hub.state) {
            spots.append(.plugins)
            if showsPlugins { spots += hub.plugins.isEmpty ? [.section(.plugins)] : hub.plugins.map { .section(.plugin($0.id)) } }
        }
        return spots + [.section(.trash), .section(.settings), .lock]
    }

    private func walk(_ way: MoveCommandDirection) {
        if focus == .plugins, way == .left || way == .right { return withAnimation(still ? nil : .snappy(duration: 0.22)) { showsPlugins = way == .right } }
        guard way == .up || way == .down, let focus, let at = spots.firstIndex(of: focus) else { return }
        self.focus = spots[min(max(at + (way == .down ? 1 : -1), 0), spots.count - 1)]
    }
}

/// Whose items are shown. Without organizations there is nothing to choose from.
private struct VaultMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk
    @FocusState private var focused: Bool

    var body: some View {
        let organizations = model.snapshot?.organizations ?? []
        if !organizations.isEmpty {
            Menu {
                Picker("Vault", selection: Binding { model.space } set: { model.space = $0; desk.section = .all }) {
                    Text("Personal").tag(Space.personal)
                    ForEach(organizations) { Text(verbatim: $0.name).tag(Space.organization($0)) }
                    Text("All vaults").tag(Space.all)
                }
                .pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: 6) {
                    name.font(.kwSub.weight(.bold)).lineLimit(1)
                    Image(decorative: "chevron.up.chevron.down").font(.kwNote).foregroundStyle(Theme.dim)
                }
                .padding(.horizontal, 10).frame(height: 34)
                .background { if focused { Capsule().fill(Theme.text.opacity(0.14)) } }.hovers(in: .capsule)
            }
            .focused($focused).menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var name: Text {
        switch model.space {
        case .all: Text("All vaults")
        case .personal: Text("Personal")
        case .organization(let organization): Text(verbatim: organization.name)
        }
    }
}

/// A place that is pressed and takes what is dragged on it. Its ground shows that it is chosen, has the focus or is under what is dragged.
private struct PlaceButton<Label: View>: View {
    let section: Desk.Section
    let chosen: Bool
    var rest = Color.clear
    @ViewBuilder let label: Label
    @Environment(Desk.self) private var desk
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var targeted = false
    @FocusState private var focused: Bool

    private var target: Place? {
        switch section {
        case .place(let place): place
        case .trash: .trash
        default: nil
        }
    }

    var body: some View {
        if let target { button.takesItems(on: target) { targeted = $0 }.sensoryFeedback(.alignment, trigger: targeted) { _, now in now } } else { button }
    }

    private var button: some View {
        Button { withAnimation(still ? nil : .snappy(duration: 0.2)) { desk.section = section } } label: {
            label.background { if focused || targeted { Capsule().fill(Theme.text.opacity(0.14)) } }
                .background(chosen ? Theme.tint : rest, in: .capsule).hovers(in: .capsule, on: !chosen).contentShape(.capsule)
        }
        .buttonStyle(Press()).focused($focused).accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// A heading that opens and closes its list; closed, it has the worst sign of what is in it.
private struct FoldHeading: View {
    let title: LocalizedStringKey
    let level: PlaceLevel?
    @Binding var open: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @FocusState private var focused: Bool

    var body: some View {
        Button { withAnimation(still ? nil : .snappy(duration: 0.22)) { open.toggle() } } label: {
            HStack(spacing: 10) {
                Text(title).heading().frame(maxWidth: .infinity, alignment: .leading)
                if !open, let level { Sign(level: level) }
                Image(decorative: "chevron.right").font(.kwTiny).foregroundStyle(Theme.dim).rotationEffect(.degrees(open ? 90 : 0)).frame(width: 12)
            }
            .padding(.trailing, 10).frame(height: 30)
            .background { if focused { Capsule().fill(Theme.text.opacity(0.14)) } }.hovers(in: .capsule).contentShape(.capsule)
        }
        .buttonStyle(Press()).focused($focused).accessibilityAddTraits(.isHeader).accessibilityValue(open ? Text("Unfolded") : Text("Folded"))
    }
}

private struct RoundButton: View {
    let title: LocalizedStringKey, icon: String
    var chosen = false
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            Image(decorative: icon).foregroundStyle(chosen ? Theme.text : Theme.dim).frame(width: 32, height: 32)
                .background { if focused { Circle().fill(Theme.text.opacity(0.14)) } }.background(chosen ? Theme.tint : .clear, in: .circle)
                .hovers(in: .circle, on: !chosen).contentShape(.circle)
        }
        .buttonStyle(Press()).focused($focused).help(Text(title)).accessibilityLabel(Text(title)).accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

private struct Sign: View {
    let level: PlaceLevel
    var body: some View {
        Image(level.sign).foregroundStyle(level == .critical ? Theme.rose : Theme.text).accessibilityLabel(level == .critical ? Text("Critical") : Text("Needs attention"))
    }
}

private struct Count: View {
    let count: Int
    /// An estimate is among what is counted.
    let guessed: Bool

    var body: some View {
        if count > 0 {
            (guessed ? Text(verbatim: "≈") + Text(count, format: .number) : Text(count, format: .number)).font(.kwSmall).monospacedDigit()
                .accessibilityLabel(guessed ? Text("About \(count)") : Text(count, format: .number))
        }
    }
}

private extension Text {
    @MainActor func heading() -> some View { font(.kwSmall.weight(.semibold)).foregroundStyle(Theme.dim).padding(.leading, 10) }
}

/// Over the list of what needs a look: all of it, or one reason. The chosen one stays when its last item has gone.
struct SafetyFilter: View {
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk

    var body: some View {
        if let board = desk.safety.board(model) {
            let groups = board.groups, reasons = SecurityReason.allCases.filter { board.count($0) > 0 || desk.section == .security($0) }
            if !reasons.isEmpty {
                Flow(spacing: 6) {
                    chip(.safety, Text("All"), groups.reduce(0) { $0 + $1.items.count }, groups.contains { $0.reason.isEstimate })
                    ForEach(reasons, id: \.self) { chip(.security($0), $0.short.text, board.count($0), $0.isEstimate) }
                }
                .accessibilityElement(children: .contain).accessibilityLabel(Text("Security"))
            }
        }
    }

    private func chip(_ section: Desk.Section, _ title: Text, _ count: Int, _ guessed: Bool) -> some View {
        PlaceButton(section: section, chosen: desk.section == section, rest: Theme.fill) {
            HStack(spacing: 5) {
                title.font(.kwSecond.weight(.medium)).foregroundStyle(Theme.text)
                Count(count: count, guessed: guessed).foregroundStyle(Theme.dim)
            }
            .padding(.horizontal, 11).frame(height: 26)
        }
    }
}

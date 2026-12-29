import KeywardDesk
import KeywardKit
import KeywardPlugins
import SwiftUI

/// The first column. Its ground is the system's: glass, or the sidebar material before macOS 26. The selection of a list of the
/// system is in the colour of the system, so the rows are ours.
struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var edit: FolderEdit?
    @State private var turningOff: PluginInfo?
    @Namespace private var space

    var body: some View {
        let shown = model.shown, loose = model.loose.count, tiles = model.folderTiles, board = desk.safety.board(model)
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    vaults.padding(.bottom, 6)
                    row(.all, shown.count)
                    if shown.contains(where: \.isFavorite) { row(.favorites, shown.count(where: \.isFavorite)) }
                    row(.codes, model.items.count(where: \.hasTOTP))
                    row(.passkeys, model.items.reduce(0) { $0 + $1.passkeys.count })
                    row(.files, model.items.reduce(0) { $0 + $1.attachments.count })
                    let found = SecurityReason.allCases.compactMap { reason in board.map { (reason: reason, count: $0.count(reason)) } }.filter { $0.count > 0 }
                    if !found.isEmpty {
                        Text("Security").font(.kwSmall.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader).padding(.leading, 10).padding(.top, 14)
                        ForEach(found, id: \.reason) { row(.security($0.reason), $0.count) }
                    }
                    plugins
                    HStack {
                        Text("Folders").font(.kwSmall.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button { desk.section = .folders } label: { Image("ellipsis").foregroundStyle(.secondary) }.accessibilityLabel(Text("Folders"))
                    }
                    .padding(.leading, 10).padding(.top, 14)
                    ForEach(tiles) { tile in
                        row(.place(tile.place), tile.items.count).contextMenu { if let folder = tile.folder { FolderMenu(folder: folder, edit: $edit) } }
                    }
                    if !tiles.isEmpty, loose > 0 { row(.place(.loose), loose) }
                }
                .padding(.horizontal, 10).padding(.bottom, 10)
            }
            .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
            // Under the list and not over it: a row that scrolls would show through between these.
            Line().padding(.horizontal, 20)
            VStack(spacing: 2) {
                row(.trash, model.trash.count)
                HStack(spacing: 4) {
                    row(.settings, 0)
                    Button { Task { await model.lockByHand() } } label: { Image("lock").frame(width: 32, height: 32).hovers(in: .circle) }
                        .buttonStyle(Press()).help(Text("Lock now")).accessibilityLabel(Text("Lock now"))
                }
            }
            .padding(10)
        }
        .folderEditing($edit).turnsOff($turningOff)
    }

    /// Whose items are shown. Without organizations there is nothing to choose from.
    @ViewBuilder private var vaults: some View {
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
                    name(model.space).font(.kwSub.weight(.bold)).lineLimit(1)
                    Image(decorative: "chevron.up.chevron.down").font(.kwNote).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10).frame(height: 32).hovers(in: .capsule)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func name(_ space: Space) -> Text {
        switch space {
        case .all: Text("All vaults")
        case .personal: Text("Personal")
        case .organization(let organization): Text(verbatim: organization.name)
        }
    }

    /// Not there without a daemon: a line in the settings tells of it.
    @ViewBuilder private var plugins: some View {
        let hub = desk.plugins.hub
        if ![.unknown, .absent, .ready([])].contains(hub.state) {
            Text("Plugins").font(.kwSmall.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader).padding(.leading, 10).padding(.top, 14)
            if hub.plugins.isEmpty { row(.plugins, 0, icon: hub.state.isLocked ? "lock" : "plug", name: hub.state.isLocked ? String(spoken: "Locked") : String(spoken: "Not available")) }
            ForEach(hub.plugins) { one in
                let level = hub.places[one.id]?.root.level ?? .healthy
                row(.plugin(one.id), 0, icon: PluginIcon.name(one.icon), name: one.title, level: level.isLoud ? level : nil, isOff: !one.isEnabled)
                    .contextMenu { if one.isEnabled { Button("Turn off…", role: .destructive) { turningOff = one }.disabled(hub.isBusy) } }
            }
        }
    }

    private func row(_ section: Desk.Section, _ count: Int, icon: String? = nil, name: String? = nil, level: PlaceLevel? = nil, isOff: Bool = false) -> some View {
        SidebarRow(section: section, icon: icon, name: name, level: level, isOff: isOff, count: count, chosen: desk.section == section, space: space) {
            withAnimation(still ? nil : .snappy(duration: 0.25)) { desk.section = section }
        }
    }
}

private struct SidebarRow: View {
    let section: Desk.Section
    /// Of a plugin: these come with it.
    let icon: String?, name: String?, level: PlaceLevel?, isOff: Bool
    let count: Int
    let chosen: Bool
    let space: Namespace.ID
    let action: () -> Void
    @State private var targeted = false

    /// The count is an estimate.
    private var guessed: Bool { if case .security(let reason) = section { reason.isEstimate } else { false } }

    /// Where a dragged item can land.
    private var target: Place? {
        switch section {
        case .place(let place): place
        case .trash: .trash
        default: nil
        }
    }

    var body: some View {
        if let target {
            button.takesItems(on: target) { targeted = $0 }.sensoryFeedback(.alignment, trigger: targeted) { _, now in now }
        } else { button }
    }

    private var button: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(decorative: icon ?? section.icon ?? section.place?.icon ?? "folder").foregroundStyle(chosen ? Theme.mainOn : Theme.accent).frame(width: 20)
                (name.map { Text(verbatim: $0) } ?? section.short).fontWeight(chosen ? .medium : .regular).lineLimit(1)
                    // Not a spacer: it would take the gap of the row twice.
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isOff { Text("Off").font(.kwSmall).foregroundStyle(chosen ? Theme.mainDim : Theme.dim) }
                if let level { Image(level.sign).foregroundStyle(level == .critical ? (chosen ? Theme.mainRose : Theme.rose) : chosen ? Theme.mainOn : Theme.text).accessibilityLabel(level == .critical ? Text("Critical") : Text("Needs attention")) }
                if count > 0 { (guessed ? Text(verbatim: "≈") + Text(count, format: .number) : Text(count, format: .number)).font(.kwSmall).monospacedDigit().foregroundStyle(chosen ? AnyShapeStyle(Theme.mainDim) : AnyShapeStyle(.secondary)) }
            }
            .foregroundStyle(chosen ? Theme.mainOn : Theme.text).padding(.horizontal, 10).frame(height: 32)
            .background { if chosen { Capsule().fill(Theme.main).matchedGeometryEffect(id: "chosen", in: space) } else if targeted { Capsule().fill(Theme.text.opacity(0.14)) } }
            .hovers(in: .capsule, on: !chosen).contentShape(.capsule)
        }
        .buttonStyle(Press()).accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

#if DEBUG
import KeywardDesk
import KeywardKit
import KeywardPlugins
import SwiftUI

/// A prototype: `-demoSidebar a|b|c` draws one of three sidebars to choose from. The losers are deleted.
enum SidebarVariant: String {
    /// Calm: security is one row, the plugins fold, the signs are quiet.
    case a
    /// Words: large headings that are places themselves, no signs at all.
    case b
    /// Tiles: the main places are a block of six, below it are the lists.
    case c

    static let chosen = Demo.isOn ? UserDefaults.standard.string(forKey: "demoSidebar").flatMap(SidebarVariant.init) : nil
    /// The reasons of security are a filter over the list, not rows of the sidebar.
    static var filters: Bool { chosen == .a || chosen == .c }
}

extension Theme {
    /// Under the sidebar, a step darker than the columns: the gutter of the web.
    static var gutter: Color {
        let palette = Look.shared.palette, back = palette.tones.back, hue = [.mono, .graphite].contains(palette) ? palette.tones.text.light : palette.tones.digit.light
        func mix(_ from: Palette.RGB, _ to: Palette.RGB, _ part: Double) -> Color {
            Color(red: from.red + (to.red - from.red) * part, green: from.green + (to.green - from.green) * part, blue: from.blue + (to.blue - from.blue) * part)
        }
        let light = NSColor(mix(back.light, hue, 0.07)), dark = NSColor(mix(back.dark, Palette.RGB(0x000000), 0.35))
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
    /// The hue of the palette, thin. Those without a hue are grey.
    static var tint: Color { [.mono, .graphite].contains(Look.shared.palette) ? text.opacity(0.1) : digit.opacity(0.2) }
}

/// What needs a look, every item once, under the most serious of its reasons.
extension SecurityBoard {
    var groups: [(reason: SecurityReason, items: [Item])] {
        var seen = Set<String>()
        return SecurityReason.allCases.map { reason in (reason, list(reason).filter { seen.insert($0.id).inserted }) }.filter { !$0.1.isEmpty }
    }
}

struct SidebarChoice: View {
    let variant: SidebarVariant
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk
    @State private var edit: FolderEdit?
    @State private var turningOff: PluginInfo?

    var body: some View {
        Group {
            switch variant {
            case .a: CalmSidebar(edit: $edit, turningOff: $turningOff)
            case .b: WordSidebar(edit: $edit, turningOff: $turningOff)
            case .c: TileSidebar(edit: $edit, turningOff: $turningOff)
            }
        }
        .background { Theme.gutter.ignoresSafeArea() }.withoutBand()
        .folderEditing($edit).turnsOff($turningOff)
    }
}

// MARK: What the three have in common

/// The counts of the sidebar, taken once for a drawing.
@MainActor private struct Counts {
    let all, favorites, codes, passkeys, files, loose, trash, attention: Int
    let guessed: Bool
    let tiles: [FolderTile]
    let reasons: [(reason: SecurityReason, count: Int)]

    init(_ model: AppModel, _ desk: Desk) {
        let shown = model.shown, board = desk.safety.board(model), groups = board?.groups ?? []
        (all, favorites) = (shown.count, shown.count(where: \.isFavorite))
        codes = model.items.count(where: \.hasTOTP)
        passkeys = model.items.reduce(0) { $0 + $1.passkeys.count }
        files = model.items.reduce(0) { $0 + $1.attachments.count }
        (loose, trash, tiles) = (model.loose.count, model.trash.count, model.folderTiles)
        attention = groups.reduce(0) { $0 + $1.items.count }
        guessed = groups.contains { $0.reason.isEstimate }
        reasons = SecurityReason.allCases.compactMap { reason in board.map { (reason, $0.count(reason)) } }.filter { $0.1 > 0 }
    }
}

private extension Desk {
    var showsPlugins: Bool { ![.unknown, .absent, .ready([])].contains(plugins.hub.state) }
    func level(_ plugin: PluginInfo) -> PlaceLevel? { (plugins.hub.places[plugin.id]?.root.level).flatMap { $0.isLoud ? $0 : nil } }
    /// Of a folded list: nothing bad may hide in it.
    var worst: PlaceLevel? {
        let levels = plugins.hub.plugins.compactMap(level)
        return levels.contains(.critical) ? .critical : levels.first
    }
}

private struct VaultMenu: View {
    let font: Font
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk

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
                    name.font(font).lineLimit(1)
                    Image(decorative: "chevron.up.chevron.down").font(.kwNote).foregroundStyle(Theme.dim)
                }
                .padding(.horizontal, 10).frame(height: 34).hovers(in: .capsule)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true)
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

private struct Sign: View {
    let level: PlaceLevel
    var ink: Color?
    var body: some View {
        Image(level.sign).foregroundStyle(ink ?? (level == .critical ? Theme.rose : Theme.text)).accessibilityLabel(level == .critical ? Text("Critical") : Text("Needs attention"))
    }
}

/// A place that is pressed, takes what is dragged on it, and shows by its ground that it is chosen or has the focus.
private struct PlaceButton<S: Shape, Label: View>: View {
    let section: Desk.Section
    let shape: S
    let chosen: Bool
    let ground: Color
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
            label
                .background { if focused || targeted { shape.fill(Theme.text.opacity(0.14)) } }
                .background(chosen ? ground : rest, in: shape)
                .hovers(in: shape, on: !chosen).contentShape(shape)
        }
        .buttonStyle(Press()).focused($focused).accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

private struct Count: View {
    let count: Int
    var guessed = false
    var body: some View {
        if count > 0 { (guessed ? Text(verbatim: "≈") + Text(count, format: .number) : Text(count, format: .number)).font(.kwSmall).monospacedDigit() }
    }
}

/// Opens and closes a list under a heading.
private struct Fold: View {
    let title: LocalizedStringKey
    @Binding var open: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        Button { withAnimation(still ? nil : .snappy(duration: 0.22)) { open.toggle() } } label: {
            Image(decorative: "chevron.right").font(.kwTiny).foregroundStyle(Theme.dim).rotationEffect(.degrees(open ? 90 : 0)).frame(width: 24, height: 24).hovers(in: .circle).contentShape(.circle)
        }
        .buttonStyle(Press()).accessibilityLabel(Text(title)).accessibilityValue(open ? Text("Unfolded") : Text("Folded"))
    }
}

private struct RoundButton: View {
    let title: LocalizedStringKey, icon: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Image(decorative: icon).foregroundStyle(Theme.dim).frame(width: 32, height: 32).hovers(in: .circle).contentShape(.circle) }
            .buttonStyle(Press()).help(Text(title)).accessibilityLabel(Text(title))
    }
}

private struct LockButton: View {
    @Environment(AppModel.self) private var model
    var body: some View { RoundButton(title: "Lock now", icon: "lock") { Task { await model.lockByHand() } } }
}

/// The choice of the vault stays; were the list to begin under the title bar, the system would lay a band over it.
private struct Lists<Content: View, Foot: View>: View {
    let vault: Font
    @ViewBuilder let content: Content
    @ViewBuilder let foot: Foot
    var body: some View {
        VStack(spacing: 0) {
            VaultMenu(font: vault).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.bottom, 4)
            ScrollView { VStack(alignment: .leading, spacing: 1) { content }.padding(.horizontal, 10).padding(.top, 2).padding(.bottom, 12) }
                .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
            Line().padding(.horizontal, 20)
            foot.padding(.horizontal, 10).padding(.vertical, 8)
        }
    }
}

// MARK: A

private struct CalmSidebar: View {
    @Binding var edit: FolderEdit?
    @Binding var turningOff: PluginInfo?
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk
    @State private var open = false

    var body: some View {
        let counts = Counts(model, desk)
        Lists(vault: .kwSub.weight(.bold)) {
            row(.all, counts.all)
            if counts.favorites > 0 { row(.favorites, counts.favorites) }
            row(.codes, counts.codes)
            row(.passkeys, counts.passkeys)
            row(.files, counts.files)
            if counts.attention > 0 { row(.safety, counts.attention, guessed: counts.guessed) }
            HStack {
                heading("Folders")
                Spacer()
                RoundButton(title: "Folders", icon: "ellipsis") { desk.section = .folders }
            }
            .padding(.top, 14)
            ForEach(counts.tiles) { tile in
                row(.place(tile.place), tile.items.count, bare: true).contextMenu { if let folder = tile.folder { FolderMenu(folder: folder, edit: $edit) } }
            }
            if !counts.tiles.isEmpty, counts.loose > 0 { row(.place(.loose), counts.loose, bare: true) }
            if desk.showsPlugins {
                HStack(spacing: 6) {
                    heading("Plugins")
                    Spacer()
                    if !open, let worst = desk.worst { Sign(level: worst) }
                    Fold(title: "Plugins", open: $open).padding(.trailing, 4)
                }
                .padding(.top, 14)
                if open {
                    if desk.plugins.hub.plugins.isEmpty { row(.plugins, 0, name: desk.plugins.hub.state.isLocked ? String(spoken: "Locked") : String(spoken: "Not available"), bare: true) }
                    ForEach(desk.plugins.hub.plugins) { one in
                        row(.plugin(one.id), 0, name: one.title, bare: true, level: desk.level(one), isOff: !one.isEnabled)
                            .contextMenu { if one.isEnabled { Button("Turn off…", role: .destructive) { turningOff = one }.disabled(desk.plugins.hub.isBusy) } }
                    }
                }
            }
        } foot: {
            VStack(spacing: 1) {
                row(.trash, counts.trash)
                HStack(spacing: 4) { row(.settings, 0); LockButton() }
            }
        }
        // What is open is in sight.
        .onChange(of: desk.section, initial: true) { _, now in if now.plugin != nil || now == .plugins { open = true } }
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.kwSmall.weight(.semibold)).foregroundStyle(Theme.dim).accessibilityAddTraits(.isHeader).padding(.leading, 10)
    }

    private func row(_ section: Desk.Section, _ count: Int, guessed: Bool = false, name: String? = nil, bare: Bool = false, level: PlaceLevel? = nil, isOff: Bool = false) -> some View {
        let chosen = section == .safety ? desk.section.isSafety : desk.section == section
        return PlaceButton(section: section, shape: .capsule, chosen: chosen, ground: Theme.tint) {
            HStack(spacing: 10) {
                if !bare { Image(decorative: section.icon ?? "folder").foregroundStyle(chosen ? Theme.text : Theme.dim).frame(width: 18) }
                (name.map { Text(verbatim: $0) } ?? section.short).fontWeight(chosen ? .medium : .regular).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if isOff { Text("Off").font(.kwSmall).foregroundStyle(Theme.dim) }
                if let level { Sign(level: level) }
                Count(count: count, guessed: guessed).foregroundStyle(Theme.dim)
            }
            .foregroundStyle(Theme.text).padding(.horizontal, 10).frame(height: 30)
        }
    }
}

// MARK: B

private struct WordSidebar: View {
    @Binding var edit: FolderEdit?
    @Binding var turningOff: PluginInfo?
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk
    @State private var folders = true
    @State private var plugins = true
    @State private var safety = false

    var body: some View {
        let counts = Counts(model, desk), hub = desk.plugins.hub
        Lists(vault: .kwLarge.weight(.bold)) {
            head(.all, counts.all)
            if counts.favorites > 0 { row(.favorites, counts.favorites) }
            row(.codes, counts.codes)
            row(.passkeys, counts.passkeys)
            row(.files, counts.files)
            if counts.attention > 0 {
                head(.safety, counts.attention, guessed: counts.guessed, fold: $safety).padding(.top, 12)
                if safety { ForEach(counts.reasons, id: \.reason) { row(.security($0.reason), $0.count, guessed: $0.reason.isEstimate) } }
            }
            head(.folders, 0, fold: $folders).padding(.top, 12)
            if folders {
                ForEach(counts.tiles) { tile in
                    row(.place(tile.place), tile.items.count).contextMenu { if let folder = tile.folder { FolderMenu(folder: folder, edit: $edit) } }
                }
                if !counts.tiles.isEmpty, counts.loose > 0 { row(.place(.loose), counts.loose) }
            }
            if desk.showsPlugins {
                head(nil, 0, fold: $plugins, level: plugins ? nil : desk.worst).padding(.top, 12)
                if plugins {
                    if hub.plugins.isEmpty { row(.plugins, 0, name: hub.state.isLocked ? String(spoken: "Locked") : String(spoken: "Not available")) }
                    ForEach(hub.plugins) { one in
                        row(.plugin(one.id), 0, name: one.title, level: desk.level(one), isOff: !one.isEnabled)
                            .contextMenu { if one.isEnabled { Button("Turn off…", role: .destructive) { turningOff = one }.disabled(hub.isBusy) } }
                    }
                }
            }
        } foot: {
            HStack(spacing: 2) {
                foot(.trash, counts.trash)
                foot(.settings, 0)
                Spacer(minLength: 0)
                LockButton()
            }
        }
        .onChange(of: desk.section, initial: true) { _, now in
            if now.isSafety { safety = true }
            if now.plugin != nil || now == .plugins { plugins = true }
        }
    }

    /// A heading is a place too. That of the plugins has none and only folds.
    private func head(_ section: Desk.Section?, _ count: Int, guessed: Bool = false, fold: Binding<Bool>? = nil, level: PlaceLevel? = nil) -> some View {
        HStack(spacing: 2) {
            if let section {
                let chosen = desk.section == section
                PlaceButton(section: section, shape: .capsule, chosen: chosen, ground: Theme.cell) {
                    HStack(spacing: 8) {
                        section.title.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Count(count: count, guessed: guessed).fontWeight(.medium).foregroundStyle(chosen ? Theme.accent : Theme.dim)
                    }
                    .foregroundStyle(chosen ? Theme.accent : Theme.text).padding(.horizontal, 10).frame(height: 32)
                }
                .accessibilityAddTraits(.isHeader)
            } else {
                Text("Plugins").accessibilityAddTraits(.isHeader).padding(.leading, 10).frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                if let level { Sign(level: level) }
            }
            if let fold { Fold(title: section == .safety ? "Security" : section == .folders ? "Folders" : "Plugins", open: fold) }
        }
        .font(.kwSub.weight(.semibold)).foregroundStyle(Theme.text)
    }

    private func row(_ section: Desk.Section, _ count: Int, guessed: Bool = false, name: String? = nil, level: PlaceLevel? = nil, isOff: Bool = false) -> some View {
        let chosen = desk.section == section
        return PlaceButton(section: section, shape: .capsule, chosen: chosen, ground: Theme.cell) {
            HStack(spacing: 8) {
                (name.map { Text(verbatim: $0) } ?? section.short).font(.system(size: 13, weight: chosen ? .semibold : .regular)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(chosen ? Theme.accent : isOff ? Theme.dim : Theme.text.opacity(0.82))
                if isOff { Text("Off").font(.kwSmall).foregroundStyle(Theme.dim) }
                if let level { Sign(level: level) }
                Count(count: count, guessed: guessed).foregroundStyle(chosen ? Theme.accent : Theme.dim)
            }
            .padding(.horizontal, 10).frame(height: 26)
        }
    }

    private func foot(_ section: Desk.Section, _ count: Int) -> some View {
        let chosen = desk.section == section
        return PlaceButton(section: section, shape: .capsule, chosen: chosen, ground: Theme.cell) {
            HStack(spacing: 5) { section.title.lineLimit(1); Count(count: count).foregroundStyle(Theme.dim) }
                .font(.system(size: 13, weight: .medium)).foregroundStyle(chosen ? Theme.accent : Theme.text).padding(.horizontal, 10).frame(height: 30)
        }
        .fixedSize()
    }
}

// MARK: C

/// The choice of C: the warm colour; the palettes without a hue have a warm colour like that of the tiles, so they take the accent.
@MainActor private enum Pick {
    private static var isPlain: Bool { [.mono, .graphite].contains(Look.shared.palette) }
    static var ground: Color { isPlain ? Theme.accent : Theme.warm }
    static var on: Color { isPlain ? Theme.accentOn : Theme.warmOn }
}

private struct TileSidebar: View {
    @Binding var edit: FolderEdit?
    @Binding var turningOff: PluginInfo?
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk

    var body: some View {
        let counts = Counts(model, desk), hub = desk.plugins.hub
        Lists(vault: .kwSub.weight(.bold)) {
            // All six always: a block that changes its places cannot be learnt.
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                GridRow { tile(.all, counts.all); tile(.favorites, counts.favorites) }
                GridRow { tile(.codes, counts.codes); tile(.passkeys, counts.passkeys) }
                GridRow { tile(.files, counts.files); tile(.safety, counts.attention, guessed: counts.guessed) }
            }
            HStack {
                heading("Folders")
                Spacer()
                RoundButton(title: "Folders", icon: "ellipsis") { desk.section = .folders }
            }
            .padding(.top, 14)
            ForEach(counts.tiles) { tile in
                row(.place(tile.place), tile.items.count).contextMenu { if let folder = tile.folder { FolderMenu(folder: folder, edit: $edit) } }
            }
            if !counts.tiles.isEmpty, counts.loose > 0 { row(.place(.loose), counts.loose) }
            if desk.showsPlugins {
                heading("Plugins").padding(.top, 18).padding(.bottom, 6)
                if hub.plugins.isEmpty { row(.plugins, 0, name: hub.state.isLocked ? String(spoken: "Locked") : String(spoken: "Not available")) }
                ForEach(hub.plugins) { one in
                    row(.plugin(one.id), 0, name: one.title, level: desk.level(one), isOff: !one.isEnabled)
                        .contextMenu { if one.isEnabled { Button("Turn off…", role: .destructive) { turningOff = one }.disabled(hub.isBusy) } }
                }
            }
        } foot: {
            HStack(spacing: 2) {
                row(.trash, counts.trash, icon: "trash")
                PlaceButton(section: .settings, shape: .circle, chosen: desk.section == .settings, ground: Pick.ground) {
                    Image(decorative: "gearshape").foregroundStyle(desk.section == .settings ? Pick.on : Theme.dim).frame(width: 32, height: 32)
                }
                .help(Text("Settings")).accessibilityLabel(Text("Settings"))
                LockButton()
            }
        }
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.kwSmall.weight(.semibold)).foregroundStyle(Theme.dim).accessibilityAddTraits(.isHeader).padding(.leading, 10)
    }

    private func tile(_ section: Desk.Section, _ count: Int, guessed: Bool = false) -> some View {
        let chosen = section == .safety ? desk.section.isSafety : desk.section == section
        return PlaceButton(section: section, shape: .rect(cornerRadius: 18, style: .continuous), chosen: chosen, ground: Pick.ground, rest: Theme.cell) {
            VStack(alignment: .leading, spacing: 1) {
                (guessed ? Text(verbatim: "≈") + Text(count, format: .number) : Text(count, format: .number)).font(.kwLead.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(chosen ? Pick.on : count == 0 ? Theme.faint : Theme.text)
                section.short.font(.kwSmall.weight(.medium)).lineLimit(1).minimumScaleFactor(0.9).foregroundStyle(chosen ? Pick.on : Theme.dim)
            }
            .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        }
        .background { RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.cell).panelShadow() }
        .accessibilityElement(children: .combine).accessibilityLabel(section.short).accessibilityValue(Text(count, format: .number))
    }

    private func row(_ section: Desk.Section, _ count: Int, icon: String? = nil, name: String? = nil, level: PlaceLevel? = nil, isOff: Bool = false) -> some View {
        let chosen = desk.section == section
        return PlaceButton(section: section, shape: .capsule, chosen: chosen, ground: Pick.ground) {
            HStack(spacing: 8) {
                if let icon { Image(decorative: icon).foregroundStyle(chosen ? Pick.on : Theme.dim).frame(width: 18) }
                (name.map { Text(verbatim: $0) } ?? section.short).fontWeight(chosen ? .medium : .regular).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if isOff { Text("Off").font(.kwSmall).foregroundStyle(chosen ? Pick.on : Theme.dim) }
                if let level { Sign(level: level, ink: chosen ? Pick.on : nil) }
                Count(count: count).foregroundStyle(chosen ? Pick.on : Theme.dim)
            }
            .foregroundStyle(chosen ? Pick.on : Theme.text).padding(.horizontal, 10).frame(height: 30)
        }
    }
}

// MARK: The second column

/// Over the list of what needs a look: all of it, or one reason.
struct SafetyFilter: View {
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let counts = Counts(model, desk)
        Flow(spacing: 6) {
            chip(.safety, Text("All"), counts.attention, counts.guessed)
            ForEach(counts.reasons, id: \.reason) { chip(.security($0.reason), $0.reason.short.text, $0.count, $0.reason.isEstimate) }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(Text("Security"))
    }

    private func chip(_ section: Desk.Section, _ title: Text, _ count: Int, _ guessed: Bool) -> some View {
        PlaceButton(section: section, shape: .capsule, chosen: desk.section == section, ground: SidebarVariant.chosen == .c ? Pick.ground : Theme.tint, rest: Theme.fill) {
            HStack(spacing: 5) { title.font(.kwSecond.weight(.medium)); Count(count: count, guessed: guessed).opacity(0.7) }
                .foregroundStyle(SidebarVariant.chosen == .c && desk.section == section ? Pick.on : Theme.text).padding(.horizontal, 11).frame(height: 26)
        }
    }
}
#endif

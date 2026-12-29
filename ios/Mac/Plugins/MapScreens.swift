import KeywardKit
import KeywardPlugins
import SwiftUI

/// The map a plugin declares, in the last column.
struct TopologyScreen: View {
    let plugin: String
    @Environment(PluginDesk.self) private var plugins
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk

    var body: some View {
        let map = plugins.hub.places[plugin].flatMap { places in plugins.graph(model, desk).flatMap { try? MapModel.topology(of: plugin, places, in: $0) } }
        Group {
            if let map { MapCanvas(map: map) { opens($0) } } else { Unknown().padding(30).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .page().barTitle(map.map { plugins.say($0.title) } ?? "")
    }

    private func opens(_ point: MapPoint) -> (() -> Void)? {
        plugins.target(point.id).flatMap { at in at.plugin == nil || at.plugin == plugin ? { plugins.go(plugin, at.target) } : nil }
    }
}

extension PluginDesk {
    /// What a point of a map leads to: a place of its plugin, or an item, which is of none.
    func target(_ id: String) -> (plugin: String?, target: PlaceTarget)? {
        if id.hasPrefix("item:") { return (nil, .item(String(id.dropFirst(5)))) }
        if id.hasPrefix("plugin:") { return (String(id.dropFirst(7)), .place("")) }
        guard let cut = id.firstIndex(of: ":"), let places = hub.places[String(id[..<cut])] else { return nil }
        let place = String(id[id.index(after: cut)...])
        return places.place(place) == nil ? nil : (String(id[..<cut]), .place(place))
    }
}

/// What an item is tied to, and who reaches the organization it lives in.
struct RelationsSheet: View {
    let id: String
    @Environment(PluginDesk.self) private var plugins
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk
    @Environment(\.dismiss) private var dismiss
    @State private var shows = Demo.showsAccess ? Shows.access : .relations
    @State private var people: [VaultParts.Person]?
    @State private var refusal: String?

    enum Shows { case relations, access }

    private var item: Item? { model.snapshot?.items.first { $0.id == id } }

    var body: some View {
        let map = map
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: map.map { plugins.say($0.title) } ?? item?.name ?? "").font(.kwSub.weight(.semibold)).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                    if let map { Text(verbatim: plugins.say(map.place)).font(.kwSmall).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle) }
                }
                Spacer(minLength: 0)
                if item?.organizationID != nil {
                    Segments("What the map shows", selection: $shows) { Text("Relations").tag(Shows.relations); Text("Access").tag(Shows.access) }.frame(width: 220)
                }
                Button { dismiss() } label: { Image("xmark") }.glassButton(circle: true).controlSize(.large).accessibilityLabel(Text("Close")).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20).frame(height: 64)
            if let map { MapCanvas(map: map) { opens($0) }.id(shows) }
            else if let refusal, shows == .access { VStack(spacing: 12) { ErrorLine(text: refusal); Button("Try again") { Task { await ask() } }.glassButton() }.frame(maxWidth: 420, maxHeight: .infinity) }
            else if shows == .access { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else { Text("This item is gone").foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .frame(minWidth: 720, idealWidth: 980, minHeight: 480, idealHeight: 660).background { Theme.back.ignoresSafeArea() }.brand()
        .task(id: shows) { if shows == .access, people == nil { await ask() } }
    }

    private var map: MapModel? {
        guard let item, let graph = plugins.graph(model, desk, members: people ?? []) else { return nil }
        switch shows {
        case .relations: return try? .relations(of: "item:\(id)", in: graph)
        case .access: return people == nil ? nil : item.organizationID.flatMap { try? .access(to: "organization:\($0)", in: graph) }
        }
    }

    private func ask() async {
        guard let organization = item?.organizationID, let vault = model.vault else { return }
        refusal = nil
        #if DEBUG
        if Demo.isOn { people = Demo.people(organization, model); return }
        #endif
        do { people = try await vault.sharing(of: organization).members.map { VaultParts.Person($0, in: organization) } } catch { refusal = describe(error) }
    }

    private func opens(_ point: MapPoint) -> (() -> Void)? {
        guard point.id != "item:\(id)", let at = plugins.target(point.id) else { return nil }
        return {
            dismiss()
            if let plugin = at.plugin { desk.section = .plugin(plugin); plugins.go(plugin, at.target) }
            else if case .item(let id) = at.target { desk.section = .all; desk.item = id }
        }
    }
}

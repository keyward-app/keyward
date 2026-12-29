import KeywardKit
import SwiftUI

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk
    @State private var edit: FolderEdit?

    var body: some View {
        let shown = model.shown, loose = model.loose.count, tiles = model.folderTiles
        VStack(alignment: .leading, spacing: 0) {
            space.padding(.top, Desk.strip - 10).padding(.bottom, 10)
            VStack(spacing: 2) {
                row(.all, shown.count)
                if shown.contains(where: \.isFavorite) { row(.favorites, shown.count(where: \.isFavorite)) }
                row(.codes, model.items.count(where: \.hasTOTP))
                row(.passkeys, model.items.reduce(0) { $0 + $1.passkeys.count })
                row(.files, model.items.reduce(0) { $0 + $1.attachments.count })
            }
            HStack {
                Text("Folders").font(.kwSmall).foregroundStyle(Theme.dim).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { desk.section = .folders } label: { Image("ellipsis").foregroundStyle(Theme.dim) }.accessibilityLabel(Text("Folders"))
            }
            .padding(.leading, 14).padding(.top, 16).padding(.bottom, 4)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(tiles) { tile in
                        row(.place(tile.place), tile.items.count, height: 34)
                            .contextMenu { if let folder = tile.folder { FolderMenu(folder: folder, edit: $edit) } }
                    }
                    if !tiles.isEmpty, loose > 0 { row(.place(.loose), loose, height: 34) }
                }
            }
            .scrollIndicators(.never).frame(maxHeight: .infinity)
            row(.trash, model.trash.count)
            HStack(spacing: 4) {
                row(.settings, 0)
                Button { Task { await model.lockByHand() } } label: { Image("lock").frame(width: 40, height: 40).foregroundStyle(Theme.dim).hovers(in: .circle) }
                    .buttonStyle(Press()).help(Text("Lock now")).accessibilityLabel(Text("Lock now"))
            }
            .padding(.top, 2)
        }
        .folderEditing($edit)
    }

    /// Whose items are shown. Without organizations there is nothing to choose from.
    @ViewBuilder private var space: some View {
        let organizations = model.snapshot?.organizations ?? []
        if organizations.isEmpty { Text("Vault").font(.kwVault).padding(.horizontal, 14).frame(height: 44) } else {
            Menu {
                Picker("Vault", selection: Binding { model.space } set: { model.space = $0; desk.section = .all }) {
                    Text("Personal").tag(Space.personal)
                    ForEach(organizations) { Text(verbatim: $0.name).tag(Space.organization($0)) }
                    Text("All vaults").tag(Space.all)
                }
                .pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: 8) {
                    name(model.space).font(.kwVault).lineLimit(1)
                    Image(decorative: "chevron.up.chevron.down").font(.kwNote).foregroundStyle(Theme.dim)
                }
                .padding(.horizontal, 14).frame(height: 44).hovers(in: .capsule)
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

    private func row(_ section: Desk.Section, _ count: Int, height: CGFloat = 40) -> some View {
        SidebarRow(section: section, count: count, height: height, chosen: desk.section == section) { desk.section = section; desk.aside = false }
    }
}

private struct SidebarRow: View {
    let section: Desk.Section
    let count: Int
    let height: CGFloat
    let chosen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let icon = section.icon { Image(decorative: icon).frame(width: 18) }
                section.title.fontWeight(chosen ? .medium : .regular).lineLimit(1)
                Spacer(minLength: 0)
                if count > 0 { Text(count, format: .number).font(.kwSmall).monospacedDigit().foregroundStyle(chosen ? Theme.mainDim : Theme.dim) }
            }
            .foregroundStyle(chosen ? Theme.mainOn : Theme.dim).padding(.horizontal, 14).frame(height: height)
            .background { if chosen { Capsule().fill(Theme.main).panelShadow() } }.hovers(in: .capsule, on: !chosen).contentShape(.capsule)
        }
        .buttonStyle(Press()).accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

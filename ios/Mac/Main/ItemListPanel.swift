import KeywardDesk
import KeywardKit
import SwiftUI

/// The list in the middle, rows with a selection. A list of the system swipes; its own selection is in the colour of the system,
/// so the selection and the arrows are ours.
struct ItemListPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk

    var body: some View {
        @Bindable var desk = desk
        let items = desk.items(model) ?? []
        Group { if items.isEmpty { empty.frame(maxWidth: .infinity, maxHeight: .infinity) } else { rows(items) } }
            .page().barTitle(title).searchable(text: $desk.query, prompt: "Name, login or site")
            .bar { NewItemMenu(place: desk.section.place ?? .all, new: $desk.new) }
    }

    /// Under a filter the heading stays.
    private var title: Text {
        desk.section.isSafety ? Desk.Section.safety.title : desk.section.title
    }

    @ViewBuilder private var empty: some View {
        if desk.section.isSafety {
            VStack(spacing: 0) {
                SafetyFilter().padding(.horizontal, 16).padding(.top, 8)
                Group {
                    if !desk.query.isEmpty { notFound } else if desk.safety.health != nil { Empty("Nothing needs attention", scene: .done) } else { ProgressView() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if !desk.query.isEmpty { notFound }
        else if desk.section == .all { Empty("The vault is empty", detail: Text("Add the first item with the plus button.")) }
        else { Empty("Nothing here") }
    }

    private var notFound: some View { Empty("Nothing found for “\(desk.query)”", scene: .nothing) }

    private func rows(_ items: [Item]) -> some View {
        ScrollViewReader { scroll in
            List {
                if desk.section.isSafety { SafetyFilter().padding(.horizontal, 8).padding(.bottom, 6).listRowSeparator(.hidden).listRowBackground(Color.clear) }
                if case .security(let reason) = desk.section { reason.note.text.font(.kwSmall).foregroundStyle(Theme.dim).padding(.horizontal, 8).padding(.bottom, 4).listRowSeparator(.hidden).listRowBackground(Color.clear) }
                if desk.section == .safety {
                    let found = Set(items.map(\.id))
                    ForEach(desk.safety.board(model)?.groups ?? [], id: \.reason) { part in
                        let own = part.items.filter { found.contains($0.id) }
                        if !own.isEmpty {
                            part.reason.short.text.font(.kwSmall.weight(.semibold)).foregroundStyle(Theme.dim).accessibilityAddTraits(.isHeader)
                                .padding(.horizontal, 8).padding(.top, 8).listRowSeparator(.hidden).listRowBackground(Color.clear)
                            sheet(own)
                        }
                    }
                } else { sheet(items) }
            }
            .swipedList().contentMargins(.vertical, 6, for: .scrollContent)
            .onChange(of: desk.item) { _, id in if let id { scroll.scrollTo(id) } }
            .refreshable { await model.sync() }
        }
    }

    private func sheet(_ items: [Item]) -> some View {
        ForEach(items) { item in
            ListRow(item: item, version: model.version, chosen: desk.item == item.id, first: item.id == items.first?.id, last: item.id == items.last?.id, model: model, desk: desk)
        }
    }
}

/// The list makes every row of it, and not only those in sight, so a step of the selection is to draw two of them and not a thousand.
private struct ListRow: View, Equatable {
    let item: Item
    /// Of the snapshot the item is from: it is another item only with another snapshot.
    let version: Int
    let chosen, first, last: Bool
    /// For what is done here. Nothing of theirs is shown, so the row does not follow them.
    let model: AppModel
    let desk: Desk
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var asking: (() -> Void)?

    /// SwiftUI asks this by itself. `.equatable()` would hide the ground and the insets of the row from the list.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.item.id == b.item.id && a.version == b.version && (a.chosen, a.first, a.last) == (b.chosen, b.first, b.last) && a.model === b.model && a.desk === b.desk
    }

    var body: some View {
        HStack(spacing: 4) {
            ItemRow(item: item).contentShape(.rect)
            // The most frequent action, without opening the item.
            if item.kind == .login, item.canViewPassword { CopyPassword(item: item, model: model, asking: $asking) }
        }
        .contentShape(.rect).onTapGesture(perform: action)
        .onDrag {
            let provider = NSItemProvider()
            provider.register(ItemDrag(id: item.id))
            return provider
        } preview: { ItemIcon(item: item, size: 48).environment(model) }
        .rowMenu {
            ItemMenu(item: item)
            if item.canEdit { Button("Move to trash", image: .trash, role: .destructive) { model.move(item, .trash) } }
        }
        .swipeActions { if item.canEdit { Button("Move to trash", image: .trash) { model.move(item, .trash) }.tint(Theme.danger) } }
        .accessibilityElement(children: .contain).accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton).accessibilityAction(.default, action)
        .swipedRow(first: first, last: last, chosen: chosen, cut: 68)
        .asksPassword($asking)
    }

    private func action() { withAnimation(still ? nil : .snappy(duration: 0.18)) { desk.item = item.id } }
}

private struct CopyPassword: View {
    let item: Item
    let model: AppModel
    @Binding var asking: (() -> Void)?
    @State private var copied = Copied()
    private let watching = Watching()

    var body: some View {
        Button { if item.needsReprompt { asking = copy } else { copy() } } label: {
            Image(decorative: copied.on ? "checkmark" : "doc.on.doc").contentTransition(.symbolEffect(.replace)).foregroundStyle(Theme.dim).frame(width: 32, height: 32).hovers(in: .circle).contentShape(.circle)
        }
        .buttonStyle(Press()).help(Text("Copy password")).accessibilityLabel(Text(copied.on ? "Copied" : "Copy password")).accessibilityValue(Text(verbatim: item.name))
    }

    private func copy() {
        guard let password = item.value("password"), !password.isEmpty else { return }
        model.secret {
            Shared.copy(password)
            withAnimation { copied.note() }
        }
    }
}

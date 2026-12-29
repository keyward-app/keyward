import KeywardKit
import SwiftUI

/// The list in the middle: a search on top, rows with a selection. The arrows walk it from the search as well.
struct ItemListPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk
    @FocusState private var walking: Bool

    var body: some View {
        @Bindable var desk = desk
        let items = desk.items(model) ?? []
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                desk.section.title.font(.kwPanel).lineLimit(1).padding(.leading, 10).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                NewItemMenu(place: desk.section.place ?? .all, new: $desk.new)
                    .menuStyle(.button).buttonStyle(Pill(prominent: true, large: true)).menuIndicator(.hidden).fixedSize()
            }
            .frame(height: 40).padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 12)
            SearchField(text: $desk.query, calls: desk.finds).padding(.horizontal, 16).padding(.bottom, 8)
            if items.isEmpty { empty.frame(maxWidth: .infinity, maxHeight: .infinity) } else { rows(items) }
        }
        .onKeyPress(keys: [.upArrow, .downArrow]) { key in desk.step(key.key == .downArrow ? 1 : -1, model); return .handled }
    }

    @ViewBuilder private var empty: some View {
        if !desk.query.isEmpty { Empty("Nothing found for “\(desk.query)”", scene: .nothing) }
        else if desk.section == .all { Empty("The vault is empty", detail: Text("Add the first item with the plus button.")) }
        else { Empty("Nothing here") }
    }

    private func rows(_ items: [Item]) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 2) { ForEach(items) { item in ListRow(item: item, chosen: desk.item == item.id) { desk.item = item.id; walking = true } } }
                    .padding(.horizontal, 12).padding(.bottom, 12)
            }
            .focusable().focused($walking).focusEffectDisabled()
            .onChange(of: desk.item) { _, id in if let id { scroll.scrollTo(id) } }
        }
    }
}

private struct ListRow: View {
    let item: Item
    let chosen: Bool
    let action: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        ItemRow(item: item).padding(.horizontal, 12).padding(.vertical, 8)
            .background(chosen ? Theme.group : .clear, in: .rect(cornerRadius: Theme.row, style: .continuous)).hovers(on: !chosen).contentShape(.rect)
            .onTapGesture(perform: action)
            .contextMenu { ItemMenu(item: item) }
            .accessibilityElement(children: .combine).accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton).accessibilityAction(.default, action)
    }
}

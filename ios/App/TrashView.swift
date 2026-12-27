import KeywardKit
import SwiftUI

/// Swiping right brings an item back, swiping left deletes it for good. Many at once: choose them, the two buttons stand apart.
struct TrashView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    /// Nil while nothing is being selected.
    @State private var selected: Set<String>?
    @State private var asking: [Item] = []

    var body: some View {
        let items = model.trash.filter { query.isEmpty || $0.matches(query) }, own = items.filter(\.canEdit)
        List {
            ForEach(items) { item in
                Group {
                    if let selected {
                        Button { toggle(item) } label: {
                            HStack(spacing: 12) {
                                SelectionMark(on: selected.contains(item.id)).opacity(item.canEdit ? 1 : 0)
                                ItemRow(item: item)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(Press()).foregroundStyle(.primary).disabled(!item.canEdit)
                        .accessibilityAddTraits(selected.contains(item.id) ? .isSelected : [])
                    } else { ItemRowLink(item: item) }
                }
                .swipeActions(edge: .leading) {
                    if item.canEdit, selected == nil { Button("Restore", systemImage: "arrow.uturn.backward") { model.move(item, .restore) }.tint(.green) }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if item.canEdit, selected == nil { Button("Delete forever", systemImage: "trash") { asking = [item] }.tint(.red) }
                }
            }
        }
        .overlay { if items.isEmpty { ContentUnavailableView("Nothing here", systemImage: "trash") } }
        .page().navigationTitle("Trash").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(selected != nil)
        .searchable(text: $query, prompt: "Name, login or site")
        .refreshable { await model.sync() }
        .toolbar {
            if selected != nil {
                ToolbarItem(placement: .cancellationAction) {
                    let ids = Set(own.map(\.id)), whole = ids.isSubset(of: selected ?? [])
                    Button(whole ? "Deselect all" : "Select all") { selected = whole ? [] : ids }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { withAnimation { selected = nil } } }
            } else if !own.isEmpty {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Select") { withAnimation { selected = [] } }
                    Menu { Button("Empty the trash", systemImage: "trash", role: .destructive) { asking = model.trash.filter(\.canEdit) } } label: { Image(systemName: "ellipsis") }
                        .accessibilityLabel(Text("More"))
                }
            }
        }
        .toolbar(selected == nil ? .automatic : .hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom) {
            if let selected {
                let chosen = own.filter { selected.contains($0.id) }
                HStack {
                    Button { withAnimation { chosen.forEach { model.move($0, .restore) }; self.selected = nil } } label: {
                        Label("Restore (\(chosen.count))", systemImage: "arrow.uturn.backward").font(.body.weight(.semibold)).frame(minHeight: 44).padding(.horizontal, 6)
                    }
                    .glassButton(prominent: true, round: true)
                    Spacer(minLength: 40)
                    Button { asking = chosen } label: { Image(systemName: "trash").font(.title3).foregroundStyle(chosen.isEmpty ? Color.secondary : .red).frame(width: 44, height: 44) }
                        .glassButton(round: true).accessibilityLabel(Text("Delete forever"))
                }
                .disabled(chosen.isEmpty).padding(.horizontal, 20).padding(.bottom, 8)
            }
        }
        .sensoryFeedback(.selection, trigger: selected)
        .alert(asking.count == 1 ? Text("Delete \u{201c}\(asking[0].name)\u{201d} forever?") : Text("Delete the items forever (\(asking.count))?"),
               isPresented: Binding { !asking.isEmpty } set: { if !$0 { asking = [] } }, presenting: asking) { gone in
            Button("Delete forever", role: .destructive) { withAnimation { gone.forEach { model.move($0, .erase) }; selected = nil } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("This cannot be undone.") }
    }

    private func toggle(_ item: Item) {
        if selected?.remove(item.id) == nil { selected?.insert(item.id) }
    }
}

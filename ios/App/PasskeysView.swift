import KeywardKit
import SwiftUI

/// Every passkey of the vault. One of an item that asks for the password is reached through the item.
struct PasskeysView: View {
    private struct Entry: Identifiable {
        let item: Item
        let passkey: Passkey
        var id: String { item.id + passkey.credentialID }
        var free: Bool { item.canEdit && !item.needsReprompt }
    }

    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var selected: Set<String>?
    @State private var asking: [Entry] = []
    @State private var gone: Set<String> = []

    private var entries: [Entry] {
        model.items.filter(\.hasPasskey).flatMap { item in item.passkeys.map { Entry(item: item, passkey: $0) } }
            .filter { entry in
                !gone.contains(entry.id) && (query.isEmpty || [entry.item.name, entry.passkey.rpID, entry.passkey.userName ?? ""].contains { $0.localizedCaseInsensitiveContains(query) })
            }
            .sorted { ($0.passkey.rpID, $0.passkey.userName ?? "", $0.id) < ($1.passkey.rpID, $1.passkey.userName ?? "", $1.id) }
    }

    var body: some View {
        let entries = entries, free = entries.filter(\.free)
        let broken = query.isEmpty ? model.items.filter { $0.hasPasskey && $0.passkeys.isEmpty } : []
        Panels {
            Section {
                ForEach(entries) { entry in
                    Group {
                        if let selected {
                            Button { if self.selected?.remove(entry.id) == nil { self.selected?.insert(entry.id) } } label: {
                                HStack(spacing: 12) { SelectionMark(on: selected.contains(entry.id)).opacity(entry.free ? 1 : 0); row(entry) }.contentShape(.rect)
                            }
                            .buttonStyle(Press()).foregroundStyle(.primary).disabled(!entry.free)
                            .accessibilityAddTraits(selected.contains(entry.id) ? .isSelected : [])
                        } else {
                            NavigationLink {
                                if entry.item.needsReprompt { ItemView(id: entry.item.id) } else { PasskeyView(item: entry.item, passkey: entry.passkey) { $0() } }
                            } label: { row(entry) }
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if entry.free, selected == nil { Button("Delete", image: .trash) { asking = [entry] }.tint(Theme.danger) }
                    }
                }
            }
            if !broken.isEmpty {
                Section { ForEach(broken) { ItemRowLink(item: $0) } } header: { Text("Could not be read") }
            }
        }
        .overlay {
            if entries.isEmpty, broken.isEmpty {
                ContentUnavailableView("No passkeys", image: "person.badge.key", description: Text("Create one on a site and choose keyward to keep it."))
            }
        }
        .page().navigationTitle("Passkeys").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Name, login or site")
        .refreshable { await model.sync() }
        .toolbar {
            if selected != nil {
                ToolbarItem(placement: .cancellationAction) {
                    let ids = Set(free.map(\.id)), whole = ids.isSubset(of: selected ?? [])
                    Button(whole ? "Deselect all" : "Select all") { selected = whole ? [] : ids }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { withAnimation { selected = nil } } }
            } else if !free.isEmpty {
                ToolbarItem(placement: .primaryAction) { Button("Select") { withAnimation { selected = [] } } }
            }
        }
        .toolbar(selected == nil ? .automatic : .hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom) {
            if let selected {
                let chosen = free.filter { selected.contains($0.id) }
                Button { asking = chosen } label: { Label(chosen.isEmpty ? "Delete" : "Delete \(chosen.count)", image: "trash").font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44) }
                    .glassButton(prominent: true, destructive: true).disabled(chosen.isEmpty).padding(.horizontal, 16).padding(.bottom, 8)
            }
        }
        .alert(asking.count == 1 ? Text("Delete the passkey?") : Text("Delete the passkeys (\(asking.count))?"),
               isPresented: Binding { !asking.isEmpty } set: { if !$0 { asking = [] } }, presenting: asking) { chosen in
            Button("Delete", role: .destructive) { withAnimation { selected = nil }; remove(chosen) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("You will not be able to sign in to the site with it. This cannot be undone.") }
    }

    private func row(_ entry: Entry) -> some View {
        HStack(spacing: 12) {
            ItemIcon(item: entry.item)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.passkey.rpID).lineLimit(1)
                Text(verbatim: [entry.passkey.userName ?? "", entry.item.name].filter { !$0.isEmpty }.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if entry.item.needsReprompt { Image(decorative: "lock").foregroundStyle(.secondary).accessibilityLabel(Text("Asks for the password")) }
        }
    }

    /// Gone from the list at once; back if the server refuses.
    private func remove(_ chosen: [Entry]) {
        let vault = model.vault
        withAnimation { gone.formUnion(chosen.map(\.id)) }
        Task {
            for entry in chosen {
                do { try await model.write(in: vault) { try await $0.remove(passkey: entry.passkey.credentialID, from: entry.item.id) } } catch { model.problem = describe(error) }
                withAnimation { _ = gone.remove(entry.id) }
            }
        }
    }
}

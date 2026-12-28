import KeywardKit
import SwiftUI

/// A filter that sits in the search field as a token. Several narrow the search together.
enum SearchTag: Hashable, Identifiable {
    case tag(String), kind(ItemKind), folder(Snapshot.Named), collection(Snapshot.Named), login(String), favorite, code, passkey

    var id: Self { self }

    var name: String {
        switch self {
        case .tag(let name), .login(let name): name
        case .folder(let place), .collection(let place): place.name
        case .favorite: String(spoken: "Favorites")
        case .code: String(spoken: "With a code")
        case .passkey: String(spoken: "With a passkey")
        case .kind(.login): String(spoken: "Logins")
        case .kind(.note): String(spoken: "Notes")
        case .kind(.card): String(spoken: "Cards")
        case .kind(.identity): String(spoken: "Identities")
        case .kind(.sshKey): String(spoken: "SSH keys")
        }
    }

    var icon: String {
        switch self {
        case .tag: "tag"
        case .kind(let kind): kind.icon
        case .folder: "folder"
        case .collection: "square.3.layers.3d"
        case .login: "person"
        case .favorite: "star"
        case .code: "clock"
        case .passkey: "person.badge.key"
        }
    }

    func fits(_ item: Item) -> Bool {
        switch self {
        case .tag(let name): item.label.tag == name
        case .kind(let kind): item.kind == kind
        case .folder(let folder): item.folderID == folder.id
        case .collection(let collection): item.collectionIDs.contains(collection.id)
        case .login(let name): item.kind == .login && item.subtitle == name
        case .favorite: item.isFavorite
        case .code: item.hasTOTP
        case .passkey: item.hasPasskey
        }
    }
}

struct SearchView: View {
    private struct Hint: Identifiable {
        let tag: SearchTag
        let count: Int
        var id: SearchTag { tag }
    }

    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var tags: [SearchTag] = []

    private var typed: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        let scope = model.items.filter { item in tags.allSatisfy { $0.fits(item) } }
        let found = typed.isEmpty ? scope : ranked(scope.filter { $0.matches(typed) })
        Group {
            if typed.isEmpty, tags.isEmpty { start } else { results(found, hints(scope: scope, found: found)) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .page().spokenTitle("Search").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, tokens: $tags, prompt: Text("Name, login, site or tag")) { tag in
            Label { Text(verbatim: [tag.name, organization(tag)].compactMap(\.self).joined(separator: " · ")) } icon: { Image(decorative: tag.icon) }
        }
        .navigationDestination(for: String.self) { ItemView(id: $0) }
    }

    private var start: some View {
        let hints = Array(counted(model.items).prefix(14))
        let recent = Array(model.byUse(model.items).prefix(8))
        return VStack(alignment: .leading, spacing: 12) {
            if !hints.isEmpty {
                Text("Filters").font(.headline).padding(.horizontal, 4)
                Flow(spacing: 8) { ForEach(hints) { chip($0) } }
            }
            if !recent.isEmpty {
                Text("Recent").font(.headline).padding(.horizontal, 4).padding(.top, 12)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 0) {
                    ForEach(recent) { item in NavigationLink(value: item.id) { ItemCell(item: item) }.buttonStyle(Press()) }
                }
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).fitted(.top)
    }

    private func results(_ found: [Item], _ hints: [Hint]) -> some View {
        VStack(spacing: 0) {
            if !hints.isEmpty {
                ScrollView(.horizontal) { HStack(spacing: 8) { ForEach(hints) { chip($0) } }.padding(.horizontal, 16) }
                    .scrollIndicators(.hidden).padding(.vertical, 4)
            }
            if found.isEmpty {
                Empty("Nothing found for “\(typed)”", scene: .nothing).frame(maxHeight: .infinity)
            } else {
                Panels { ForEach(found) { ItemRowLink(item: $0) } }.contentMargins(.top, 8, for: .scrollContent)
            }
        }
    }

    /// Whose the folder or the collection is, when it is not your own.
    private func organization(_ tag: SearchTag) -> String? {
        switch tag {
        case .folder(let place), .collection(let place): model.snapshot?.organizations.first { $0.id == place.organizationID }?.name
        default: nil
        }
    }

    private func chip(_ hint: Hint) -> some View {
        Button {
            // A word that led to this tag is spent; any other word keeps narrowing.
            if hint.tag.name.localizedStandardContains(typed) { query = "" }
            tags.append(hint.tag)
        } label: {
            HStack(spacing: 6) {
                Image(decorative: hint.tag.icon).font(.footnote).foregroundStyle(.secondary)
                Text(verbatim: hint.tag.name).lineLimit(1).frame(maxWidth: 180).fixedSize()
                if let organization = organization(hint.tag) { Text(verbatim: organization).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 110).fixedSize() }
                Text(hint.count, format: .number).foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.subheadline.weight(.medium)).padding(.horizontal, 14).frame(minHeight: 40)
            .background { Capsule().fill(Theme.cell).panelShadow() }.frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(Press()).foregroundStyle(.primary)
    }

    /// Tags named like the typed word first, then those that would shorten the list.
    private func hints(scope: [Item], found: [Item]) -> [Hint] {
        let named = typed.isEmpty ? [] : counted(scope).filter { $0.tag.name.localizedStandardContains(typed) }
        let taken = Set(named.map(\.tag))
        let narrower = counted(found).filter { $0.count < found.count && !taken.contains($0.tag) }
        return Array((named + narrower).prefix(10))
    }

    private func counted(_ items: [Item]) -> [Hint] {
        let folders = Dictionary(uniqueKeysWithValues: (model.snapshot?.folders ?? []).map { ($0.id, $0) })
        let collections = Dictionary(uniqueKeysWithValues: (model.snapshot?.collections ?? []).map { ($0.id, $0) })
        var counts: [SearchTag: Int] = [:]
        for item in items {
            var own: [SearchTag] = [.kind(item.kind)]
            if let tag = item.label.tag { own.append(.tag(tag)) }
            if let folder = item.folderID.flatMap({ folders[$0] }) { own.append(.folder(folder)) }
            own += item.collectionIDs.compactMap { collections[$0] }.map(SearchTag.collection)
            if item.kind == .login, !item.subtitle.isEmpty { own.append(.login(item.subtitle)) }
            if item.isFavorite { own.append(.favorite) }
            if item.hasTOTP { own.append(.code) }
            if item.hasPasskey { own.append(.passkey) }
            for tag in own { counts[tag, default: 0] += 1 }
        }
        return counts.filter { !tags.contains($0.key) && ($0.value > 1 || !Self.isLogin($0.key)) }
            .map { Hint(tag: $0.key, count: $0.value) }
            .sorted { $0.count == $1.count ? $0.tag.name < $1.tag.name : $0.count > $1.count }
    }

    private static func isLogin(_ tag: SearchTag) -> Bool { if case .login = tag { true } else { false } }

    /// Names that begin with the typed word come first.
    private func ranked(_ items: [Item]) -> [Item] {
        func starts(_ item: Item) -> Bool { item.label.title.range(of: typed, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil }
        return items.filter(starts) + items.filter { !starts($0) }
    }
}

/// Chips that wrap to the next line.
struct Flow: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        return CGSize(width: proposal.width ?? 0, height: places(subviews, width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, point) in zip(subviews, places(subviews, bounds.width).points) {
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func places(_ subviews: Subviews, _ width: CGFloat) -> (points: [CGPoint], height: CGFloat) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line; line = 0 }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            line = max(line, size.height)
        }
        return (points, y + line)
    }
}

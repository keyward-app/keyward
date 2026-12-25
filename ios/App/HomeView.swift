import KeywardKit
import SwiftUI

extension ItemKind {
    var icon: String {
        switch self {
        case .login: "globe"
        case .note: "doc.text"
        case .card: "creditcard"
        case .identity: "person.text.rectangle"
        case .sshKey: "key.horizontal"
        }
    }

    var single: LocalizedStringKey {
        switch self {
        case .login: "Login"
        case .note: "Note"
        case .card: "Card"
        case .identity: "Identity"
        case .sshKey: "SSH key"
        }
    }
}

struct NewItem: Identifiable { let kind: ItemKind; var id: Int { kind.rawValue } }

struct NewItemMenu: View {
    @Binding var new: NewItem?
    var generate: (() -> Void)?

    var body: some View {
        Menu {
            ForEach(ItemKind.allCases, id: \.self) { kind in
                Button { new = NewItem(kind: kind) } label: { Label(kind.single, systemImage: kind.icon) }
            }
            if let generate {
                Divider()
                Button("Generate a password", systemImage: "wand.and.stars", action: generate)
            }
        } label: { Image(systemName: "plus") }
        .accessibilityLabel(Text("New item"))
    }
}

extension ItemKind {
    var color: Color {
        switch self {
        case .login: .blue
        case .note: .orange
        case .card: .green
        case .identity: .purple
        case .sshKey: .gray
        }
    }
}

/// Icons on side-by-side pages, like the phone's own home screen; favourites come first.
/// The chips above swap the icons for one folder's.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var new: NewItem?
    @State private var chosen: String?
    @State private var page = 0
    @State private var edit: FolderEdit?
    @State private var generating = false
    @State private var picking = false

    private static let maxPages = 3

    private var places: [Place] {
        guard let snapshot = model.snapshot else { return [] }
        return snapshot.folders.map(Place.folder) + snapshot.collections.map(Place.collection)
    }

    var body: some View {
        let places = places
        let place = places.first { $0.id == chosen } ?? .all
        let shown = place.items(model)
        VStack(spacing: 0) {
            switcher(places, place)
            springboard(model.byUse(shown), place)
            VStack(spacing: 0) {
                NavigationLink(value: place) { rowLabel(place.title, "list.bullet", shown.count) }
                Divider().padding(.leading, 54)
                NavigationLink(value: Place.trash) { rowLabel(Text("Trash"), "trash", model.trash.count) }
            }
            .buttonStyle(Press()).card().padding(.horizontal, 16).padding(.bottom, 12)
        }
        .page().spokenTitle("Vault").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { Task { await model.lockByHand() } } label: { Image(systemName: "lock") }.accessibilityLabel(Text("Lock"))
            }
            ToolbarItem(placement: .primaryAction) { NewItemMenu(new: $new) { generating = true } }
        }
        .navigationDestination(for: Place.self) { PlaceView(place: $0) }
        .navigationDestination(for: String.self) { ItemView(id: $0) }
        .sheet(item: $new) { EditorView(draft: place.draft($0.kind)) }
        .sheet(isPresented: $picking) {
            PlacePicker(current: place) { picked in
                if let id = picked.id { model.notePicked(id) }
                chosen = picked.id
                page = 0
            }
        }
        .sheet(isPresented: $generating) {
            NavigationStack {
                GeneratorView().navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { generating = false } } }
            }
        }
        .folderEditing($edit)
    }

    /// As many of the places used last as fit; the rest are behind the button, never off the edge.
    private func switcher(_ places: [Place], _ current: Place) -> some View {
        let ordered = model.byUse(places)
        return HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                chips(ordered.prefix(4), current)
                chips(ordered.prefix(3), current)
                chips(ordered.prefix(2), current)
                chips(ordered.prefix(1), current)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { picking = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "folder")
                    if !places.isEmpty { Text(places.count, format: .number).monospacedDigit() }
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                }
                .font(.subheadline.weight(.medium)).padding(.horizontal, 12).frame(minHeight: 36)
                .background(Theme.cell, in: .capsule).frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(Press()).foregroundStyle(Theme.accent).accessibilityLabel(Text("All folders"))
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func chips(_ places: ArraySlice<Place>, _ current: Place) -> some View {
        HStack(spacing: 8) {
            chip(Text("All"), .all, current).fixedSize()
            ForEach(places, id: \.self) { place in
                chip(place.title, place, current).contextMenu {
                    if case .folder(let folder) = place { FolderMenu(folder: folder, edit: $edit) }
                }
            }
        }
    }

    private func chip(_ title: Text, _ place: Place, _ current: Place) -> some View {
        let on = place == current
        return Button { withAnimation(.snappy(duration: 0.25)) { chosen = place.id; page = 0 } } label: {
            title.font(.subheadline.weight(.medium)).lineLimit(1).foregroundStyle(on ? Color(.systemBackground) : .primary)
                .padding(.horizontal, 16).frame(minHeight: 36)
                .background(on ? Color.primary : Theme.cell, in: .capsule).frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(Press()).accessibilityAddTraits(on ? .isSelected : [])
    }

    /// Fills the space it has; the scroll view is there for pull to sync.
    private func springboard(_ items: [Item], _ place: Place) -> some View {
        GeometryReader { space in
            ScrollView {
                Group {
                    if !items.isEmpty { pages(items, space.size.height) }
                    else if place == .all {
                        ContentUnavailableView("The vault is empty", systemImage: "lock.square", description: Text("Add the first item with the plus button."))
                    } else { ContentUnavailableView("Nothing here", systemImage: "tray") }
                }
                .frame(width: space.size.width, height: space.size.height)
            }
            .scrollBounceBehavior(.always).scrollIndicators(.hidden).refreshable { await model.sync() }
        }
    }

    private func pages(_ items: [Item], _ height: CGFloat) -> some View {
        let rows = max(1, Int((height - 44) / 104)), perPage = rows * 4
        let pages = min(Self.maxPages, (items.count + perPage - 1) / perPage)
        return VStack(spacing: 0) {
            TabView(selection: $page) {
                ForEach(0..<pages, id: \.self) { index in
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 0) {
                        ForEach(items.dropFirst(index * perPage).prefix(perPage)) { item in
                            NavigationLink(value: item.id) { ItemCell(item: item) }.buttonStyle(Press())
                        }
                    }
                    .padding(.horizontal, 12).padding(.top, 8).frame(maxHeight: .infinity, alignment: .top).tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            HStack(spacing: 8) {
                if pages > 1 {
                    ForEach(0..<pages, id: \.self) { Circle().fill(Color.primary.opacity($0 == page ? 0.8 : 0.2)).frame(width: 7, height: 7) }
                }
            }
            .frame(height: 28).accessibilityHidden(true)
        }
    }

    private func rowLabel(_ title: Text, _ icon: String, _ count: Int?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(Theme.accent).frame(width: 26).accessibilityHidden(true)
            title
            Spacer()
            if let count { Text(count, format: .number).foregroundStyle(.secondary).monospacedDigit() }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .foregroundStyle(.primary).padding(.horizontal, 16).frame(minHeight: 52).contentShape(.rect)
    }
}

struct ItemCell: View {
    let item: Item

    var body: some View {
        VStack(spacing: 7) {
            ItemIcon(item: item, size: 62)
            VStack(spacing: 0) {
                Text(verbatim: item.label.title).font(.caption).lineLimit(1)
                if let tag = item.label.tag { Text(verbatim: tag).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            }
            .padding(.horizontal, 2)
        }
        .foregroundStyle(.primary).frame(maxWidth: .infinity).frame(height: 104, alignment: .top)
        .accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: item.name)).contentShape(.rect)
    }
}

/// A plain item row for Sections; the List draws the chevron and separators.
struct ItemRowLink: View {
    let item: Item
    var body: some View {
        NavigationLink(value: item.id) { ItemRow(item: item) }
            .contextMenu {
                if item.kind == .login, !item.needsReprompt {
                    if !item.subtitle.isEmpty { Button("Copy username", systemImage: "person") { Shared.copy(item.subtitle) } }
                    if item.canViewPassword, let password = item.value("password") {
                        Button("Copy password", systemImage: "key") { Shared.copy(password) }
                    }
                    if let totp = item.totp { Button("Copy code", systemImage: "clock") { Shared.copy(totp.code()) } }
                }
            }
    }
}

struct ItemRows: View {
    let items: [Item]

    var body: some View {
        if items.isEmpty {
            ContentUnavailableView("Nothing here", systemImage: "tray").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List { ForEach(items) { ItemRowLink(item: $0) } }
                .listStyle(.insetGrouped)
        }
    }
}

struct ItemRow: View {
    let item: Item
    var body: some View {
        HStack(spacing: 12) {
            ItemIcon(item: item)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.name).lineLimit(1)
                if !item.subtitle.isEmpty { Text(verbatim: item.subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            if item.hasPasskey { Image(systemName: "person.badge.key").foregroundStyle(.secondary).accessibilityLabel(Text("Has a passkey")) }
        }
    }
}

struct PlaceView: View {
    let place: Place
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var new: NewItem?

    private var items: [Item] {
        let list = place.items(model)
        return query.isEmpty ? list : list.filter { $0.matches(query) }
    }

    var body: some View {
        ItemRows(items: items)
            .page().navigationTitle(place.title).navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Name, login or site")
            .refreshable { await model.sync() }
            .toolbar { if place != .trash { NewItemMenu(new: $new) } }
            .sheet(item: $new) { EditorView(draft: place.draft($0.kind)) }
    }
}

struct CodesView: View {
    @Environment(AppModel.self) private var model
    @State private var scanning = false
    @State private var draft: EditorSeed?
    @State private var codes: CodeImport?
    @State private var scannedDraft: EditorSeed?
    @State private var scannedCodes: CodeImport?

    var body: some View {
        let items = model.items.filter(\.hasTOTP)
        Group {
            if items.isEmpty {
                ContentUnavailableView("No one-time codes", systemImage: "clock", description: Text("Scan a site's QR code, or the export from Google Authenticator."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(items) { item in
                            HStack(spacing: 14) {
                                ItemIcon(item: item, size: 48)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(verbatim: item.name).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                    if item.needsReprompt { NavigationLink("Open the item to see the code", value: item.id).frame(minHeight: 44) }
                                    else if let totp = item.totp { CodeLine(totp: totp) }
                                    else { NavigationLink("The secret cannot be read. Open the item", value: item.id).frame(minHeight: 44) }
                                }
                            }
                            .padding(.horizontal, 16).padding(.vertical, 10).card()
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                }
            }
        }
        .page().spokenTitle("Codes").refreshable { await model.sync() }
        .navigationDestination(for: String.self) { ItemView(id: $0) }
        .toolbar { Button { scanning = true } label: { Image(systemName: "qrcode.viewfinder") }.accessibilityLabel(Text("Scan a QR code")) }
        .sheet(isPresented: $scanning, onDismiss: {
            (draft, codes) = (scannedDraft, scannedCodes)
            (scannedDraft, scannedCodes) = (nil, nil)
        }) {
            ScannerView(imported: { scannedCodes = CodeImport(entries: $0) }) { text in
                guard let totp = TOTP(text) else { return }
                var new = ItemDraft(new: .login)
                new.name = totp.issuer ?? totp.account ?? ""
                new.values = ["username": totp.account ?? "", "totp": text]
                scannedDraft = EditorSeed(draft: new)
            }
        }
        .sheet(item: $draft) { EditorView(draft: $0.draft) }
        .sheet(item: $codes) { ImportView(entries: $0.entries) }
    }
}

extension Item {
    /// `[Work] GitLab` reads as GitLab with a small "Work" under it.
    var label: (title: String, tag: String?) {
        guard name.hasPrefix("["), let end = name.firstIndex(of: "]") else { return (name, nil) }
        let tag = name[name.index(after: name.startIndex)..<end].trimmingCharacters(in: .whitespaces)
        let title = name[name.index(after: end)...].trimmingCharacters(in: .whitespaces)
        return tag.isEmpty || title.isEmpty ? (name, nil) : (title, tag)
    }
}

struct EditorSeed: Identifiable { let id = UUID(); let draft: ItemDraft }

struct CodeLine: View {
    let totp: TOTP
    @Environment(\.isSceneCaptured) private var captured

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let code = totp.code(at: context.date), left = totp.remaining(at: context.date)
            Button { Shared.copy(code) } label: {
                HStack {
                    Text(verbatim: captured ? "••• •••" : totp.steam ? code : code.prefix(code.count / 2) + " " + code.suffix(code.count - code.count / 2))
                        .font(.kwCode).lineLimit(1).minimumScaleFactor(0.6)
                    Spacer()
                    Text(verbatim: "\(Int(left.rounded(.up)))").font(.footnote.weight(.semibold)).monospacedDigit()
                        .frame(width: 34, height: 34)
                        .background {
                            Circle().stroke(Color(.tertiarySystemFill), lineWidth: 3)
                            Circle().trim(from: 0, to: left / Double(totp.period)).stroke(left <= 5 ? .red : Theme.accent, style: .init(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                }
                .frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(Press()).accessibilityLabel(Text("Copy code")).accessibilityValue(Text(verbatim: code))
        }
    }
}

import KeywardKit
import SwiftUI

struct NewItemMenu: View {
    let place: Place
    @Binding var new: EditorSeed?
    var generate: (() -> Void)?
    var folders: (() -> Void)?
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            ForEach(ItemKind.allCases, id: \.self) { kind in
                Button { new = place.draft(kind, model).map { EditorSeed(draft: $0) } } label: { Label(kind.single, image: kind.icon) }
                    .disabled(place.draft(kind, model) == nil)
            }
            if generate != nil || folders != nil { Divider() }
            if let folders { Button("Folders", image: .folder, action: folders) }
            if let generate { Button("Generate a password", image: .wandAndStars, action: generate) }
        } label: { Image("plus") }
        .accessibilityLabel(Text("New item"))
    }
}

/// The icon alone out of the whole tile: what rises under a held finger, as on the phone's own home screen.
struct IconShape: Shape {
    static let size: CGFloat = 60, corner = size * 0.24

    func path(in rect: CGRect) -> Path {
        Path(roundedRect: CGRect(x: rect.midX - Self.size / 2, y: rect.minY, width: Self.size, height: Self.size), cornerRadius: Self.corner, style: .continuous)
    }
}

extension EnvironmentValues { @Entry var tileHeight: CGFloat = 100 }

/// An icon with its name under it, and a smaller line that tells namesakes apart.
struct TileCell<Icon: View>: View {
    let title: String
    let tag: String?
    @ViewBuilder let icon: Icon
    @Environment(\.tileHeight) private var height

    var body: some View {
        VStack(spacing: 6) {
            icon
            VStack(spacing: -1) {
                Text(verbatim: title).font(.kwNote).lineLimit(1)
                if let tag { Text(verbatim: tag).font(.kwTiny).foregroundStyle(.secondary).lineLimit(1) }
            }
            .padding(.horizontal, 2)
        }
        .foregroundStyle(.primary).frame(maxWidth: .infinity).frame(height: height, alignment: .top).contentShape(.rect)
            .liftShape(IconShape())
    }
}

struct ItemCell: View {
    let item: Item

    var body: some View {
        TileCell(title: item.label.title, tag: item.label.tag) { ItemIcon(item: item, size: IconShape.size) }
            .accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: item.name))
    }
}

/// An item on the home screen or in an open folder: a touch opens it, a held one is dragged.
struct ItemTile: View {
    let item: Item
    @Binding var arranging: Bool
    let open: (Item) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        // No context menu here: it opens under the finger, and a drag downwards turns into a choice in it, "Move to trash" too.
        Button { open(item) } label: { ItemCell(item: item) }
            .buttonStyle(Press())
            // Inside what is dragged: outside it, the minus stays under the risen icon.
            .overlay(alignment: .top) {
                if arranging, item.canEdit {
                    Color.clear.frame(width: IconShape.size, height: IconShape.size).allowsHitTesting(false)
                        .overlay(alignment: .topLeading) { RemoveBadge(item: item).offset(x: -15, y: -15) }
                }
            }
            .sways(arranging, seed: item.id.hashValue & 0xff)
            // Asked for when the icon rises, before the finger has moved. The preview is built outside this view's environment.
            .onDrag {
                arranging = true
                let provider = NSItemProvider()
                provider.register(ItemDrag(id: item.id))
                return provider
            } preview: { ItemIcon(item: item, size: IconShape.size).contentShape(.dragPreview, IconShape()).environment(model) }
    }
}

struct ItemMenu: View {
    let item: Item
    @Environment(AppModel.self) private var model

    var body: some View {
        if item.kind == .login, !item.needsReprompt {
            if !item.subtitle.isEmpty { Button("Copy username", image: .person) { Shared.copy(item.subtitle) } }
            if item.canViewPassword, let password = item.value("password") {
                Button("Copy password", image: .key) { model.secret { Shared.copy(password) } }
            }
            if let totp = item.totp { Button("Copy code", image: .clock) { model.secret { Shared.copy(totp.code()) } } }
        }
        if !item.isTrashed {
            MoveMenu(item: item)
        }
    }
}

/// A plain item row for Sections; the List draws the chevron and separators. A swipe to the left shows the button of the trash.
struct ItemRowLink: View {
    let item: Item
    @Environment(AppModel.self) private var model
    @State private var asking: (() -> Void)?
    @State private var copied = Copied()

    var body: some View {
        HStack(spacing: 4) {
            // Not by value: from a screen that was itself opened by a plain link such a link does nothing.
            NavigationLink { ItemView(id: item.id) } label: { ItemRow(item: item) }.withoutChevron()
            // The most frequent action, without opening the item.
            if item.kind == .login, !item.isTrashed, item.canViewPassword {
                Button { if item.needsReprompt { asking = copy } else { copy() } } label: {
                    Image(decorative: copied.on ? "checkmark" : "doc.on.doc").foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(.rect)
                }
                .buttonStyle(.borderless).padding(.trailing, -10)
                .accessibilityLabel(Text(copied.on ? "Copied" : "Copy password")).accessibilityValue(Text(verbatim: item.name))
            }
        }
        .contextMenu { ItemMenu(item: item) }
        .rowActions {
            if item.canEdit, !item.isTrashed { Button("Move to trash", image: .trash) { model.move(item, .trash) }.tint(Theme.danger) }
        }
        .asksPassword($asking)
    }

    private func copy() {
        guard let password = item.value("password"), !password.isEmpty else { return }
        model.secret {
            Shared.copy(password)
            copied.note()
        }
    }
}

struct ItemRows: View {
    let items: [Item]

    var body: some View {
        if items.isEmpty {
            Empty("Nothing here").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Panels(swipes: true) { ForEach(items) { ItemRowLink(item: $0) } }
        }
    }
}

struct ItemRow: View {
    let item: Item
    var body: some View {
        HStack(spacing: 12) {
            ItemIcon(item: item)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.name).fontWeight(.medium).lineLimit(1)
                if !item.subtitle.isEmpty { Text(verbatim: item.subtitle).font(.kwSecond).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            if item.hasPasskey { Image(decorative: "person.badge.key").foregroundStyle(.secondary).accessibilityLabel(Text("Has a passkey")) }
        }
    }
}

struct PlaceView: View {
    let place: Place
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var new: EditorSeed?

    private var items: [Item] {
        let list = place.items(model)
        return query.isEmpty ? list : list.filter { $0.matches(query) }
    }

    var body: some View {
        ItemRows(items: items)
            .page().barTitle(place.title).navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Name, login or site")
            .refreshable { await model.sync() }
            .bar {
                if place.draft(.login, model) != nil { NewItemMenu(place: place, new: $new) }
            }
            .sheet(item: $new) { EditorView(draft: $0.draft) }
    }
}

struct CodesView: View {
    @Environment(AppModel.self) private var model
    @State private var scanning = false

    var body: some View {
        let items = model.items.filter(\.hasTOTP)
        Group {
            if items.isEmpty {
                Empty("No one-time codes", detail: Text("Scan a site's QR code, or the export from Google Authenticator."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Panels {
                    ForEach(items) { item in
                        HStack(spacing: 14) {
                            ItemIcon(item: item)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(verbatim: item.name).font(.kwSecond).foregroundStyle(.secondary).lineLimit(1)
                                if item.needsReprompt { link("Open the item to see the code", item) }
                                else if let totp = item.totp { CodeLine(totp: totp) }
                                else { link("The secret cannot be read. Open the item", item) }
                            }
                        }
                    }
                }
            }
        }
        .page().spokenTitle("Codes").navigationBarTitleDisplayMode(.inline).refreshable { await model.sync() }
        .navigationDestination(for: String.self) { ItemView(id: $0) }
        .bar { Button { scanning = true } label: { Image("qrcode.viewfinder") }.accessibilityLabel(Text("Scan a QR code")) }
        .scansCodes(isPresented: $scanning)
    }

    private func link(_ title: LocalizedStringKey, _ item: Item) -> some View {
        NavigationLink(title, value: item.id).frame(minHeight: 44)
    }
}

struct EditorSeed: Identifiable { let id = UUID(); let draft: ItemDraft }

struct CodeLine: View {
    let totp: TOTP
    /// On the main card, larger than in a list.
    var onMain = false
    /// Of an item that asks for the password first; `allow` asks.
    var locked = false
    var allow: (@escaping () -> Void) -> Void = { $0() }
    @Environment(AppModel.self) private var model
    @Environment(\.isSceneCaptured) private var captured
    @State private var shown = false

    var body: some View {
        if !shown, locked || model.coversSecrets {
            Button { allow { model.secret { shown = true } } } label: {
                Text(verbatim: "••• •••").font(onMain ? .kwHeroCode : .kwCode).foregroundStyle(onMain ? Theme.mainOn : Theme.text).frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(Press()).accessibilityLabel(Text("One-time code")).accessibilityHint(Text("Show"))
        } else { code }
    }

    private var code: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let code = totp.code(at: context.date), left = totp.remaining(at: context.date)
            Button { model.secret { Shared.copy(totp.code()) } } label: {
                HStack {
                    Unseen {
                        Text(verbatim: captured ? "••• •••" : totp.steam ? code : code.prefix(code.count / 2) + " " + code.suffix(code.count - code.count / 2))
                            .font(onMain ? .kwHeroCode : .kwCode).foregroundStyle(onMain ? Theme.mainOn : Theme.text).lineLimit(1).minimumScaleFactor(0.6)
                    }
                    Spacer()
                    Text(Int(left.rounded(.up)), format: .number).font(.kwSmall.weight(.medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.4).foregroundStyle(ring(left)).padding(5)
                        .frame(width: 34, height: 34)
                        .background {
                            Circle().stroke(onMain ? Theme.mainInner : Theme.fill, lineWidth: 3)
                            Circle().trim(from: 0, to: left / Double(totp.period)).stroke(ring(left), style: .init(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                }
                .frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(Press()).accessibilityLabel(Text("Copy code")).accessibilityValue(Text(verbatim: code))
        }
    }

    private func ring(_ left: Double) -> Color {
        if onMain { return left <= 5 ? Theme.mainRose : Theme.warm }
        return left <= 5 ? Theme.rose : Theme.accent
    }
}

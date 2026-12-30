import AuthenticationServices
import KeywardKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var leaving = false
    @State private var fills = true
    @State private var picking = false

    var body: some View {
        Panels {
            Section {
                VStack(spacing: 4) {
                    Monogram(name: model.account?.email ?? "", size: 96, main: true).padding(.bottom, 6)
                    Text(verbatim: model.account?.email ?? "").font(.kwSub.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: model.account?.server.base.host() ?? "").font(.kwSecond).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).bare()
                .accessibilityElement(children: .combine)
                .contentShape(.rect).modifier(WayOut())
            }
            Section {
                ForEach(model.profiles.filter { $0.slot != model.slot && !model.inDecoy }) { other in
                    Button { Task { await model.use(other) } } label: {
                        HStack(spacing: 14) {
                            Monogram(name: other.account.email, size: 36)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: other.account.email).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                                Text(verbatim: other.account.server.base.host() ?? "").font(.kwSmall).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(Press()).accessibilityHint(Text("Switches the account"))
                }
                if !model.inDecoy {
                    ForEach(model.keepassFiles) { file in
                        Button { Task { await model.openKeePass(file) } } label: {
                            HStack(spacing: 14) {
                                Monogram(name: file.name, icon: "lock.doc.fill", size: 36)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: file.name).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                                    Text("KeePass, read only").font(.kwSmall).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(Press())
                        .rowActions(allowsFullSwipe: false) { Button("Remove", image: .minusCircle) { model.keepassFiles.removeAll { $0.id == file.id } }.tint(Theme.danger) }
                        .contextMenu { Button("Remove from the list", image: .minusCircle, role: .destructive) { model.keepassFiles.removeAll { $0.id == file.id } } }
                    }
                }
                Menu {
                    Button("Keyward or Bitwarden server", image: .serverRack) { model.addAccount() }
                    Button("KeePass file", image: .lockDoc) { picking = true }
                } label: { Label("Add account", image: "plus").frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }
            }
            Section {
                Button { Task { await model.sync() } } label: {
                    HStack {
                        Label("Sync now", image: "arrow.triangle.2.circlepath")
                        if model.syncing { Spacer(); ProgressView() }
                    }
                }
                .disabled(model.syncing)
            } footer: {
                if let at = model.syncedAt { Text("Last sync: \(Text(at, format: .dateTime.day().month().hour().minute()))") }
            }
            Section {
                NavigationLink { AccountSettingsView() } label: { Label("Account", image: "person.circle") }
                NavigationLink { OrganizationsView() } label: { Label("Organizations", image: "building.2") }
                NavigationLink { TransferView() } label: { Label("Export and import", image: "arrow.up.arrow.down") }
                NavigationLink { TrashView() } label: { Label("Trash", image: "trash").counted(model.trash.count) }
            }
            Section {
                NavigationLink { UnlockingSettings(slot: model.slot) } label: { Label("Unlocking", image: "lock.shield") }
                NavigationLink { LookSettings() } label: { Label("Look and language", image: "paintbrush") }
                NavigationLink { ClipboardSettings() } label: { Label("Clipboard", image: "doc.on.clipboard") }
                NavigationLink { TrapSettings() } label: { Label("Trap mode", image: "theatermasks") }
                #if os(macOS)
                MacSettings()
                #endif
                if !Shared.hasGroup {} else if fills { Label("AutoFill is on", image: "checkmark.circle") }
                else { Button { ASSettingsHelper.openCredentialProviderAppSettings() } label: { Label("Turn on AutoFill in Settings", image: "text.cursor") } }
            }
            Section {
                Button { Task { await model.lockByHand() } } label: { Label("Lock now", image: "lock") }
                Button(role: .destructive) { leaving = true } label: { Label("Sign out", image: "rectangle.portrait.and.arrow.right").foregroundStyle(Theme.rose) }
            }
        }
        .listSectionSpacing(.compact)
        .page().spokenTitle("Settings").navigationBarTitleDisplayMode(.inline)
        .task { fills = await ASCredentialIdentityStore.shared.state().isEnabled }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { picked in
            Task { await model.openKeePass(picked) }
        }
        .alert("Sign out and erase the vault from this phone?", isPresented: $leaving) {
            Button("Sign out", role: .destructive) { Task { await model.signOut() } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// Belongs to the account in use: a work vault may be stricter than a personal one.
struct UnlockingSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage private var lockSeconds: Double
    @AppStorage private var signsOut: Bool
    @AppStorage("clipboardSeconds", store: Shared.defaults) private var clipboardSeconds = 30.0
    @AppStorage("clipboardShared", store: Shared.defaults) private var clipboardShared = false
    @AppStorage("icons", store: Shared.defaults) private var icons = true
    @State private var settingPIN = false
    @State private var pin = ""

    init(slot: String) {
        _lockSeconds = AppStorage(wrappedValue: Shared.lockSeconds(slot), Shared.key("lockSeconds", slot), store: Shared.defaults)
        _signsOut = AppStorage(wrappedValue: false, Shared.key("signsOut", slot), store: Shared.defaults)
    }

    var body: some View {
        Panels {
            Section {
                if let biometry = Shared.biometry() {
                    Toggle(isOn: Binding { model.biometricOn } set: { on in Task { await model.setBiometric(on) } }) {
                        Label { Text(verbatim: biometry.name) } icon: { Image(decorative: biometry.icon) }
                    }
                }
                Toggle(isOn: Binding { model.hasPIN } set: { on in if on { settingPIN = true } else { Task { await model.setPIN(nil) } } }) {
                    Label("PIN", image: "circle.grid.3x3")
                }
            }
            #if os(macOS)
            if Shared.biometry() != nil, !Keychain.hasChip {
                Section {} footer: { Text("This Mac gives keyward no chip to keep the key for Touch ID. keyward asks for the finger itself and keeps the key in the keychain, which is a weaker protection.") }
            }
            SecretRows()
            #endif
            Section {
                Picker(selection: $lockSeconds) {
                    Text("At once").tag(0.0)
                    Text("1 minute").tag(60.0)
                    Text("5 minutes").tag(300.0)
                    Text("15 minutes").tag(900.0)
                    Text("30 minutes").tag(1800.0)
                    Text("1 hour").tag(3600.0)
                    Text("4 hours").tag(14400.0)
                    #if os(macOS)
                    Text("Never by time").tag(-1.0)
                    #else
                    Text("When the app closes").tag(-1.0)
                    #endif
                } label: { Label("Time after leaving", image: "timer") }
                Picker(selection: $signsOut) {
                    Text("Lock").tag(false)
                    Text("Sign out").tag(true)
                } label: { Label("When it is out", image: "hourglass.bottomhalf.filled") }
            } footer: {
                #if os(macOS)
                let staysOpen = !signsOut && lockSeconds < 0
                #else
                let staysOpen = false
                #endif
                if staysOpen { Text("The vault still locks when the Mac sleeps, its screen is locked, another person takes it, or keyward quits.") }
                else if !signsOut { Text("Only for \(model.account?.email ?? "").") }
                else if lockSeconds < 0 { Text("The vault, the PIN and biometrics are erased from this phone; you sign in with the master password. iOS may also close the app by itself.") }
                else { Text("The vault, the PIN and biometrics are erased from this phone; you sign in with the master password.") }
            }
            Section {
                if lockSeconds == 0, clipboardSeconds == 10, !clipboardShared, !icons {
                    Label("Maximum protection is on", image: "checkmark.shield")
                } else {
                    Button { (lockSeconds, clipboardSeconds, clipboardShared, icons) = (0, 10, false, false) } label: { Label("Maximum protection", image: "shield") }
                }
            } footer: { Text("Locks as soon as you leave, clears the clipboard after 10 seconds, keeps it on this phone and does not load site icons.") }
        }
        .page().spokenTitle("Unlocking").navigationBarTitleDisplayMode(.inline)
        .alert("New PIN", isPresented: $settingPIN) {
            SecureField("At least 6 digits", text: $pin).keyboardType(.numberPad)
            Button("Save") {
                let typed = pin
                pin = ""
                if typed.count >= 6 { Task { await model.setPIN(typed) } } else { model.problem = String(spoken: "A PIN needs at least 6 digits.") }
            }
            Button("Cancel", role: .cancel) { pin = "" }
        } message: { Text("Five wrong tries erase the PIN.") }
    }
}

struct LookSettings: View {
    @AppStorage("appearance", store: Shared.defaults) private var appearance = Appearance.system
    @AppStorage("language", store: Shared.defaults) private var language = Language.system
    @AppStorage("icons", store: Shared.defaults) private var icons = true

    var body: some View {
        Panels {
            Section {
                Picker(selection: $appearance) {
                    Text("System").tag(Appearance.system)
                    Text("Light").tag(Appearance.light)
                    Text("Dark").tag(Appearance.dark)
                } label: { Label("Theme", image: "circle.lefthalf.filled") }
                Picker(selection: Binding { language } set: { $0.use() }) {
                    Text("Same as the phone").tag(Language.system)
                    Text(verbatim: "Русский").tag(Language.ru)
                    Text(verbatim: "English").tag(Language.en)
                } label: { Label("Language", image: "globe") }
            }
            Section { palettes }
            Section {
                Toggle(isOn: $icons) { Label("Site icons", image: "photo") }
            } footer: { Text("Icons come from your server, so it sees the addresses of your sites.") }
        }
        .page().spokenTitle("Look and language").navigationBarTitleDisplayMode(.inline)
    }

    private var palettes: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Color scheme", image: "paintbrush")
                Spacer()
                Text(Look.shared.palette.title).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: Palette.allCases.count), spacing: 0) {
                ForEach(Palette.allCases) { palette in
                    let chosen = Look.shared.palette == palette, colours = Colours(palette)
                    Button { Look.shared.palette = palette } label: {
                        Circle().fill(colours.main).frame(width: 30, height: 30).overlay { Circle().fill(colours.warm).frame(width: 11, height: 11) }
                            .padding(4).background(chosen ? Theme.text.opacity(0.26) : .clear, in: .circle).frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(Press()).accessibilityLabel(Text(palette.title)).accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
        }
        .sensoryFeedback(.selection, trigger: Look.shared.palette)
    }
}

struct ClipboardSettings: View {
    @AppStorage("clipboardSeconds", store: Shared.defaults) private var seconds = 30.0
    @AppStorage("clipboardShared", store: Shared.defaults) private var shared = false
    #if os(macOS)
    @AppStorage("minimisesOnCopy", store: Shared.defaults) private var minimises = false
    #endif

    var body: some View {
        Panels {
            Section {
                Picker(selection: $seconds) {
                    Text("10 seconds").tag(10.0)
                    Text("30 seconds").tag(30.0)
                    Text("1 minute").tag(60.0)
                    Text("2 minutes").tag(120.0)
                    Text("5 minutes").tag(300.0)
                    Text("Never").tag(0.0)
                } label: { Label("Clear the clipboard", image: "timer") }
            }
            Section {
                Toggle(isOn: $shared) { Label("Share with your other devices", image: "laptopcomputer.and.iphone") }
            } footer: { Text("A copied password can then be pasted on a Mac or iPad with the same Apple Account.") }
            #if os(macOS)
            Section { Toggle(isOn: $minimises) { Label("Minimize the window after copying", image: "minus") } }
            #endif
        }
        .page().spokenTitle("Clipboard").navigationBarTitleDisplayMode(.inline)
    }
}

private extension Palette {
    var title: LocalizedStringKey {
        switch self {
        case .mono: "Black and white"
        case .graphite: "Graphite"
        case .green: "Green"
        case .sea: "Sea"
        case .blue: "Blue"
        case .indigo: "Indigo"
        case .plum: "Plum"
        case .wine: "Wine"
        }
    }
}

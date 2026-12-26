import AuthenticationServices
import KeywardKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var leaving = false
    @State private var fills = true
    @State private var picking = false

    private func avatar(_ account: Account?, _ size: CGFloat) -> some View {
        let email = account?.email ?? ""
        return Text(verbatim: email.prefix(1).uppercased()).font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(.white)
            .frame(width: size, height: size).background(Monogram.color(email), in: .circle).accessibilityHidden(true)
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 4) {
                    avatar(model.account, 84).padding(.bottom, 6)
                    Text(verbatim: model.account?.email ?? "").font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: model.account?.server.base.host() ?? "").font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                .accessibilityElement(children: .combine)
                .contentShape(.rect).modifier(WayOut())
            }
            Section {
                ForEach(model.profiles.filter { $0.slot != model.slot && !model.inDecoy }) { other in
                    Button { Task { await model.use(other) } } label: {
                        HStack(spacing: 14) {
                            avatar(other.account, 36)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: other.account.email).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                                Text(verbatim: other.account.server.base.host() ?? "").font(.footnote).foregroundStyle(.secondary)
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
                                Image(systemName: "lock.doc.fill").foregroundStyle(.white).frame(width: 36, height: 36).background(.green.gradient, in: .circle)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: file.name).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                                    Text("KeePass, read only").font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(Press())
                        .swipeActions(allowsFullSwipe: false) { Button("Remove", systemImage: "minus.circle") { model.keepassFiles.removeAll { $0.id == file.id } }.tint(.red) }
                        .contextMenu { Button("Remove from the list", systemImage: "minus.circle", role: .destructive) { model.keepassFiles.removeAll { $0.id == file.id } } }
                    }
                }
                Menu {
                    Button("Keyward or Bitwarden server", systemImage: "server.rack") { model.addAccount() }
                    Button("KeePass file", systemImage: "lock.doc") { picking = true }
                } label: { Label("Add account", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }
            }
            Section {
                Button { Task { await model.sync() } } label: {
                    HStack {
                        Label("Sync now", systemImage: "arrow.triangle.2.circlepath")
                        if model.syncing { Spacer(); ProgressView() }
                    }
                }
                .disabled(model.syncing)
            } footer: {
                if let at = model.syncedAt { Text("Last sync: \(Text(at, format: .dateTime.day().month().hour().minute()))") }
            }
            Section {
                NavigationLink { AccountSettingsView() } label: { Label("Account", systemImage: "person.circle") }
                NavigationLink { OrganizationsView() } label: { Label("Organizations", systemImage: "building.2") }
                NavigationLink { TransferView() } label: { Label("Export and import", systemImage: "arrow.up.arrow.down") }
                NavigationLink { TrashView() } label: { Label("Trash", systemImage: "trash").badge(model.trash.count) }
            }
            Section {
                NavigationLink { UnlockingSettings(slot: model.slot) } label: { Label("Unlocking", systemImage: "lock.shield") }
                NavigationLink { LookSettings() } label: { Label("Look and language", systemImage: "paintbrush") }
                NavigationLink { ClipboardSettings() } label: { Label("Clipboard", systemImage: "doc.on.clipboard") }
                NavigationLink { TrapSettings() } label: { Label("Trap mode", systemImage: "theatermasks") }
                if !Shared.hasGroup {} else if fills { Label("AutoFill is on", systemImage: "checkmark.circle") }
                else { Button { ASSettingsHelper.openCredentialProviderAppSettings() } label: { Label("Turn on AutoFill in Settings", systemImage: "text.cursor") } }
            }
            Section {
                Button { Task { await model.lockByHand() } } label: { Label("Lock now", systemImage: "lock") }
                Button(role: .destructive) { leaving = true } label: { Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right").foregroundStyle(.red) }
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
private struct UnlockingSettings: View {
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
        List {
            Section {
                if let biometry = Shared.biometry() {
                    Toggle(isOn: Binding { model.biometricOn } set: { on in Task { await model.setBiometric(on) } }) {
                        Label { Text(verbatim: biometry.name) } icon: { Image(systemName: biometry.icon) }
                    }
                }
                Toggle(isOn: Binding { model.hasPIN } set: { on in if on { settingPIN = true } else { Task { await model.setPIN(nil) } } }) {
                    Label("PIN", systemImage: "circle.grid.3x3")
                }
            }
            Section {
                Picker(selection: $lockSeconds) {
                    Text("At once").tag(0.0)
                    Text("1 minute").tag(60.0)
                    Text("5 minutes").tag(300.0)
                    Text("15 minutes").tag(900.0)
                    Text("30 minutes").tag(1800.0)
                    Text("1 hour").tag(3600.0)
                    Text("4 hours").tag(14400.0)
                    Text("When the app closes").tag(-1.0)
                } label: { Label("Time after leaving", systemImage: "timer") }
                Picker(selection: $signsOut) {
                    Text("Lock").tag(false)
                    Text("Sign out").tag(true)
                } label: { Label("When it is out", systemImage: "hourglass.bottomhalf.filled") }
            } footer: {
                if !signsOut { Text("Only for \(model.account?.email ?? "").") }
                else if lockSeconds < 0 { Text("The vault, the PIN and biometrics are erased from this phone; you sign in with the master password. iOS may also close the app by itself.") }
                else { Text("The vault, the PIN and biometrics are erased from this phone; you sign in with the master password.") }
            }
            Section {
                if lockSeconds == 0, clipboardSeconds == 10, !clipboardShared, !icons {
                    Label("Maximum protection is on", systemImage: "checkmark.shield")
                } else {
                    Button { (lockSeconds, clipboardSeconds, clipboardShared, icons) = (0, 10, false, false) } label: { Label("Maximum protection", systemImage: "shield") }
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

private struct LookSettings: View {
    @AppStorage("appearance", store: Shared.defaults) private var appearance = Appearance.system
    @AppStorage("language", store: Shared.defaults) private var language = Language.system
    @AppStorage("icons", store: Shared.defaults) private var icons = true

    var body: some View {
        List {
            Section {
                Picker(selection: $appearance) {
                    Text("System").tag(Appearance.system)
                    Text("Light").tag(Appearance.light)
                    Text("Dark").tag(Appearance.dark)
                } label: { Label("Theme", systemImage: "circle.lefthalf.filled") }
                Picker(selection: Binding { language } set: { $0.use() }) {
                    Text("Same as the phone").tag(Language.system)
                    Text(verbatim: "Русский").tag(Language.ru)
                    Text(verbatim: "English").tag(Language.en)
                } label: { Label("Language", systemImage: "globe") }
            }
            Section {
                Toggle(isOn: $icons) { Label("Site icons", systemImage: "photo") }
            } footer: { Text("Icons come from your server, so it sees the addresses of your sites.") }
        }
        .page().spokenTitle("Look and language").navigationBarTitleDisplayMode(.inline)
    }
}

private struct ClipboardSettings: View {
    @AppStorage("clipboardSeconds", store: Shared.defaults) private var seconds = 30.0
    @AppStorage("clipboardShared", store: Shared.defaults) private var shared = false

    var body: some View {
        List {
            Section {
                Picker(selection: $seconds) {
                    Text("10 seconds").tag(10.0)
                    Text("30 seconds").tag(30.0)
                    Text("1 minute").tag(60.0)
                    Text("2 minutes").tag(120.0)
                    Text("5 minutes").tag(300.0)
                    Text("Never").tag(0.0)
                } label: { Label("Clear the clipboard", systemImage: "timer") }
            }
            Section {
                Toggle(isOn: $shared) { Label("Share with your other devices", systemImage: "laptopcomputer.and.iphone") }
            } footer: { Text("A copied password can then be pasted on a Mac or iPad with the same Apple Account.") }
        }
        .page().spokenTitle("Clipboard").navigationBarTitleDisplayMode(.inline)
    }
}

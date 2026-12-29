import KeywardPlugins
import SwiftUI

/// Why there are no plugins to show, and what to do about it.
struct PluginStateView: View {
    @Environment(PluginDesk.self) private var plugins

    var body: some View {
        Panels {
            switch plugins.hub.state {
            case .unknown: Section { ProgressView().frame(maxWidth: .infinity) }
            case .absent, .ready: card("plug", "There is no keyward service on this Mac.", Text("Plugins work through it. Once it runs, they appear here."))
            case .tooOld:
                card("clock.arrow.circlepath", "The keyward service is too old", Text("It does not know these screens yet. Update it, and the plugins appear here."))
            case .notTrusted:
                card("exclamationmark.lock", "The service and this app do not trust each other", Text("The keyward service is on this Mac, but the two are signed by different makers. Install both from one build. Until then your password is not sent to it."))
            case .signedOut:
                card("person", "The service has no account", Text("Sign in to it in the keyward app, and the plugins appear here."))
            case .failed(let why):
                card("exclamationmark.triangle", "The service does not answer as it should", Text("\(plugins.hub.say(why, of: "")) keyward asks it again every few seconds."))
            case .locked(let touchID, let pin):
                card("lock", "The keyward service is locked", Text("Plugins work with the vault that the service has open."))
                Section { ServiceUnlock(touchID: touchID, hasPIN: pin).bare() }
            case .otherAccount(let daemon, let app, let canSwitch):
                card("person.2", "The service has another account open", Text("Plugins would show the items of that account, so they wait."))
                Section {
                    account("In the service", daemon)
                    account("In this window", app)
                }
                if canSwitch { action("Switch the service", "arrow.right.arrow.left") { await $0.switchAccount() } }
                else { Section { Text("The service does not know this account. Add it in the keyward app.") } }
            }
        }
        .page().barTitle("Plugins")
    }

    /// The address stands under its name: beside it a long one is torn in the middle of a word.
    private func account(_ title: LocalizedStringKey, _ address: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.kwSmall).foregroundStyle(Theme.dim)
            Text(verbatim: address.replacing(" · ", with: "\n")).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    private func card(_ icon: String, _ title: LocalizedStringKey, _ text: Text) -> some View {
        Section {
            HStack(alignment: .top, spacing: 14) {
                Image(decorative: icon).font(.kwLarge).foregroundStyle(Theme.accent).frame(width: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.kwHeading)
                    text.foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 6).accessibilityElement(children: .combine)
        }
    }

    private func action(_ title: LocalizedStringKey, _ icon: String, _ work: @escaping (PluginHub) async -> Void) -> some View {
        Section { PluginAsk(title: title, icon: icon, work: work).bare() }
    }
}

/// Opens the service by its own means: they need not be those of this app.
private struct ServiceUnlock: View {
    let touchID: Bool, hasPIN: Bool
    @Environment(PluginDesk.self) private var plugins
    @State private var typed = ""
    @State private var prefersPassword = false

    var body: some View {
        let pin = hasPIN && !prefersPassword
        VStack(spacing: 12) {
            if touchID { PrimaryButton(title: "Unlock with \("Touch ID")", icon: "touchid", busy: plugins.hub.isBusy) { Task { await plugins.hub.unlock(by: .touchID) } } }
            Field(title: pin ? "PIN" : "Master password", text: $typed, secret: true, keyboard: pin ? .numberPad : .default).id(pin)
            HStack {
                if hasPIN { Button(prefersPassword ? "Use PIN" : "Use password") { prefersPassword.toggle(); typed = "" }.foregroundStyle(Theme.accent) }
                Spacer(minLength: 0)
                Button("Unlock") {
                    let given = typed
                    typed = ""
                    Task { await plugins.hub.unlock(by: pin ? .pin(given) : .password(given)) }
                }
                .glassButton(prominent: !touchID).disabled(typed.isEmpty || plugins.hub.isBusy)
            }
            if let why = plugins.hub.refusal { ErrorLine(text: plugins.hub.say(why, of: "")) }
        }
    }
}

extension PluginsState {
    var isLocked: Bool { if case .locked = self { true } else { false } }

    /// In one line, for the settings; nothing while all is well.
    var word: Text? {
        switch self {
        case .unknown, .ready: nil
        case .absent: Text("No keyward service on this Mac")
        case .tooOld: Text("The keyward service is too old")
        case .notTrusted: Text("The service does not trust this app")
        case .signedOut: Text("The service has no account")
        case .locked: Text("The keyward service is locked")
        case .otherAccount: Text("The service has another account open")
        case .failed: Text("The service does not answer as it should")
        }
    }
}

extension View {
    /// Asks before a plugin is turned off, and says in plain words what ends with it.
    func turnsOff(_ asked: Binding<PluginInfo?>) -> some View { modifier(TurningOff(asked: asked)) }
}

private struct TurningOff: ViewModifier {
    @Binding var asked: PluginInfo?
    @Environment(PluginDesk.self) private var plugins
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.confirmationDialog("Turn off \(asked?.title ?? "")?", isPresented: Binding { asked != nil } set: { if !$0 { asked = nil } }, titleVisibility: .visible, presenting: asked) { plugin in
            Button("Turn off", role: .destructive) {
                Task { if let why = await plugins.hub.disable(plugin.id) { model.problem = plugins.hub.say(why, of: plugin.id) } }
            }
        } message: { plugin in Text("\(Self.ends(plugin.id)) It is turned off in the other keyward app too. Its settings stay.") }
    }

    private static func ends(_ id: String) -> Text {
        switch id {
        case "ssh": Text("ssh and git can no longer sign in with the keys of your vault, and the terminals opened here close.")
        case "kube": Text("Your clusters are no longer shown, and the shells opened in them here close.")
        case "hashicorp": Text("keyward no longer warns that an access runs out and no longer removes the rights it added on the server. Access already given out is not revoked.")
        case "vaultwarden": Text("The server’s admin panel is no longer shown here. The server itself goes on working.")
        default: Text("Its screens close, and everything it does for you stops.")
        }
    }
}

/// The middle column of one plugin, whatever the daemon says by now.
struct PluginSection: View {
    let id: String
    @Environment(PluginDesk.self) private var plugins

    var body: some View {
        if let plugin = plugins.hub.plugin(id) {
            if plugin.isEnabled { PlaceColumn(plugin: id) } else { PluginConsentView(plugin: plugin) }
        } else { PluginStateView() }
    }
}

/// One thing asked of the daemon, and its refusal.
struct PluginAsk: View {
    let title: LocalizedStringKey
    var icon: String?
    let work: (PluginHub) async -> Void
    @Environment(PluginDesk.self) private var plugins

    var body: some View {
        VStack(spacing: 8) {
            PrimaryButton(title: title, icon: icon, busy: plugins.hub.isBusy) { Task { await work(plugins.hub) } }
            if let why = plugins.hub.refusal { ErrorLine(text: plugins.hub.say(why, of: "")) }
        }
    }
}

/// A plugin that is not turned on: what it is, every right it asks for, and the consent.
struct PluginConsentView: View {
    let plugin: PluginInfo
    @Environment(PluginDesk.self) private var plugins

    var body: some View {
        Panels {
            Section {
                HStack(alignment: .top, spacing: 14) {
                    Image(decorative: PluginIcon.name(plugin.icon)).font(.kwLarge).foregroundStyle(Theme.accent).frame(width: 34)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: plugin.title).font(.kwHeading)
                        Text(verbatim: plugins.hub.say(plugin.about, of: plugin.id)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 6)
                LabeledContent { Text(verbatim: plugin.version) } label: { Text("Version") }
                if plugin.isUnverified { Label { Text("The package is not signed: nobody vouches for who made it.") } icon: { Image("exclamationmark.shield.fill").foregroundStyle(Theme.rose) }.foregroundStyle(Theme.rose) }
                if plugin.isFound { Label { Text("It was found in the plugins folder: neither this app nor the service installed it. Turn it on only if you know where it comes from.") } icon: { Image("exclamationmark.shield.fill").foregroundStyle(Theme.rose) }.foregroundStyle(Theme.rose) }
            }
            PluginRights(plugin: plugin)
            Section { PluginAsk(title: "Allow and turn on", icon: "checkmark") { await $0.enable(plugin) }.bare() }
        }
        .page().barTitle(plugin.title)
    }
}

/// Every right a plugin asks for, in words.
struct PluginRights: View {
    let plugin: PluginInfo

    var body: some View {
        let weighty = PluginPermission.weighty(in: plugin.permissions)
        Section {
            if plugin.permissions.isEmpty { Text("Asks for nothing") }
            ForEach(plugin.permissions, id: \.self) { right in
                HStack(spacing: 12) {
                    Image(decorative: right.icon).foregroundStyle(weighty.contains(right) ? Theme.rose : Theme.dim).frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        right.title
                        if weighty.contains(right) { Text("With the network it could send them away").font(.kwSmall).foregroundStyle(Theme.rose) }
                        else if plugin.added.contains(right) { Text("New in this version").font(.kwSmall).foregroundStyle(Theme.dim) }
                    }
                }
                .accessibilityElement(children: .combine)
            }
        } header: { Text("What it asks for") } footer: { Text("Turning it on gives it exactly these rights. The service checks them at every call.") }
    }
}

private extension PluginPermission {
    var title: Text {
        switch self {
        case .entries: Text("Read SSH keys and items with keyward fields")
        case .items: Text("Read items")
        case .itemsWrite: Text("Create items and change their fields")
        case .notices: Text("Show notifications")
        case .clipboard: Text("Put values on the clipboard")
        case .sshSign: Text("Sign with the SSH keys of the vault")
        case .secrets: Text("Read passwords and other secrets")
        case .keychain: Text("Keep its own secrets in the keychain")
        case .network: Text("Reach the network")
        default: Text("A right this version does not know: \(rawValue)")
        }
    }
    var icon: String {
        switch self {
        case .entries: "key"
        case .items: "square.stack"
        case .itemsWrite: "pencil"
        case .notices: "message"
        case .clipboard: "doc.on.clipboard"
        case .sshSign: "signature"
        case .secrets: "eye"
        case .keychain: "lock.square"
        case .network: "globe"
        default: "questionmark.circle"
        }
    }
}

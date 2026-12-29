import KeywardPlugins
import SwiftUI

/// Why there are no plugins to show, and what to do about it.
struct PluginStateView: View {
    @Environment(PluginDesk.self) private var plugins

    var body: some View {
        Panels {
            switch plugins.hub.state {
            case .absent, .ready: Section { Text("Plugins need the keyward service on this Mac.") }
            case .tooOld(let version):
                card("clock.arrow.circlepath", "The keyward service is too old", Text("Version \(version) does not know these screens yet. Update it, and the plugins appear here."))
            case .locked:
                card("lock", "The keyward service is locked", Text("Plugins work with the vault that the service has open."))
                action("Unlock", "lock.shield") { await $0.unlock() }
            case .otherAccount(let daemon, let app):
                card("person.2", "The service has another account open", Text("Plugins would show the items of that account, so they wait."))
                Section {
                    LabeledContent { Text(verbatim: daemon).textSelection(.enabled) } label: { Text("In the service") }
                    LabeledContent { Text(verbatim: app).textSelection(.enabled) } label: { Text("In this window") }
                }
                action("Switch the service to this account", "arrow.right.arrow.left") { await $0.switchAccount() }
            }
        }
        .page().barTitle("Plugins")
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
        let weighty = PluginPermission.weighty(in: plugin.permissions)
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
                if plugin.isUnverified { Label("The package is not signed: nobody vouches for who made it.", image: "exclamationmark.shield.fill").foregroundStyle(Theme.rose) }
            }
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
            Section { PluginAsk(title: "Allow and turn on", icon: "checkmark") { await $0.enable(plugin) }.bare() }
        }
        .page().barTitle(plugin.title)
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

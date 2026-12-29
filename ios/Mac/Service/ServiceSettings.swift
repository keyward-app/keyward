import KeywardDaemon
import KeywardPlugins
import ServiceManagement
import SwiftUI

/// One thing asked at a time, and what was said to it.
@MainActor @Observable final class Asking {
    private(set) var isBusy = false
    private(set) var refusal: String?

    /// Whether it was done.
    @discardableResult func run(_ plugins: PluginDesk, _ work: () async throws -> Void) async -> Bool {
        guard !isBusy else { return false }
        (isBusy, refusal) = (true, nil)
        defer { isBusy = false }
        do { try await work(); return true } catch {
            refusal = plugins.why(error)
            return false
        }
    }
}

extension PluginDesk {
    func why(_ error: Error) -> String {
        if let fault = error as? ServiceFault { return fault.said }
        return hub.say((error as? DaemonFault)?.text ?? .raw(error.localizedDescription), of: "")
    }
}

extension PluginsState {
    /// The service answers this app, locked or not.
    var speaks: Bool {
        switch self {
        case .locked, .otherAccount, .ready: true
        default: false
        }
    }
    var isReady: Bool { if case .ready = self { true } else { false } }
}

/// The service on this Mac: whether it is here, whose it is and by what rules it keeps the vault.
struct ServiceSettings: View {
    @Environment(PluginDesk.self) private var plugins
    @State private var state: ServiceState?
    @State private var asking = Asking()
    @State private var replaces = false
    @State private var stops = false
    @State private var removes = false
    @State private var returns = false
    @State private var keeps = false
    @State private var hasPrevious = false

    var body: some View {
        Panels {
            Section {
                HStack(alignment: .top, spacing: 14) {
                    Image(decorative: "server.rack").font(.kwLarge).foregroundStyle(Theme.accent).frame(width: 34)
                    VStack(alignment: .leading, spacing: 4) {
                        if let state { state.title.font(.kwHeading); state.about.foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
                        else { ProgressView() }
                    }
                }
                .padding(.vertical, 6).accessibilityElement(children: .combine)
            } footer: { Text("The service keeps the vault open for ssh, plugins and browsers. It is also the “keyward” command in the terminal.") }
            if let state { Section { actions(state).frame(maxWidth: .infinity).bare(); if let why = asking.refusal { ErrorLine(text: why).bare() } } }
            PluginsToMind()
            LoginRow()
            if plugins.hub.state.speaks { ServiceRules() }
        }
        .page().spokenTitle("The keyward service")
        .task { await look() }
        .confirmationDialog("Replace the service that is here?", isPresented: $replaces, titleVisibility: .visible) {
            Button("Replace") { act { try $0.install(replacing: true) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("It was installed by another keyward app or by hand. Its accounts and settings stay, and its programs are kept in ~/.keyward/backup. ssh and plugins stop for a moment, and the vault is locked.") }
        .confirmationDialog("Stop the service?", isPresented: $stops, titleVisibility: .visible) {
            Button("Stop", role: .destructive) { act { try $0.stop() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("ssh keys, plugins and passkeys in browsers do not work until it runs again. It starts by itself at the next login.") }
        .confirmationDialog("Remove the service?", isPresented: $removes, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { act { try $0.uninstall() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("ssh keys, plugins, passkeys in browsers and the “keyward” command stop working. Accounts and settings stay in ~/.keyward.") }
        .confirmationDialog("Bring back the former service?", isPresented: $returns, titleVisibility: .visible) {
            Button("Bring back") { act { try $0.bringBack() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The programs, the browsers and the start at login become what they were before the last change. ssh and plugins stop for a moment, and the vault is locked.") }
        .confirmationDialog("Keep what is here now?", isPresented: $keeps, titleVisibility: .visible) {
            Button("Keep") { act { try $0.keep() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Nothing on the disk is changed, and the change that was broken off is forgotten. What was here before it stays in ~/.keyward/backup.") }
    }

    @ViewBuilder private func actions(_ state: ServiceState) -> some View {
        let carries = plugins.service.carriesService
        switch state {
        case .none:
            if carries { button("Install the service", "arrow.down") { act { try $0.install() } } } else { nothing }
            former
        case .another(_, let life):
            if carries { button("Replace it with the one of this app…", "arrow.right.arrow.left") { replaces = true } } else { nothing }
            if life != .runs { plain("Start") { act { try $0.start() } } }
            former
        case .ours(let build, let life):
            if build == .older { button("Update the service", "arrow.clockwise") { act { try $0.install() } } }
            if life != .stopped { plain("Stop…") { stops = true } }
            if life != .runs { plain("Start") { act { try $0.start() } } }
            former
            plain("Remove the service…") { removes = true }
        case .unfinished(let changed, _):
            if changed.isEmpty { button("Put the former service back", "arrow.uturn.backward") { act { try $0.recover() } } }
            plain("Keep what is here now…") { keeps = true }
        case .byHand, .otherHome, .unknown: plain("Look again") { Task { await look() } }
        }
    }
    @ViewBuilder private var former: some View { if hasPrevious { plain("Bring back the former service…") { returns = true } } }
    private var nothing: some View { Text("This build of the app carries no service to install.").foregroundStyle(Theme.dim) }
    private func button(_ title: LocalizedStringKey, _ icon: String, _ work: @escaping () -> Void) -> some View { PrimaryButton(title: title, icon: icon, busy: asking.isBusy, action: work) }
    private func plain(_ title: LocalizedStringKey, _ work: @escaping () -> Void) -> some View { Button(title, action: work).glassButton().disabled(asking.isBusy) }

    /// launchd and the disk are slow: not on the main thread.
    private func act(_ work: @escaping @Sendable (ServiceInstaller) throws -> Void) {
        Task {
            let service = plugins.service
            await asking.run(plugins) { try await Task.detached { try work(service) }.value }
            await look()
            await plugins.session.refresh()
        }
    }
    private func look() async {
        let service = plugins.service
        (state, hasPrevious) = await Task.detached { (service.state(), service.hasPrevious) }.value
    }
}

private extension ServiceState {
    var title: Text {
        switch self {
        case .none: Text("There is no keyward service on this Mac.")
        case .ours(_, .runs): Text("The service is running")
        case .ours(_, .stopped): Text("The service is stopped")
        case .ours(_, .silent): Text("The service does not answer")
        case .another: Text("A service of another install is here")
        case .byHand: Text("A service started by hand is running")
        case .otherHome: Text("The service keeps its data elsewhere")
        case .unfinished: Text("A change of the service was broken off")
        case .unknown: Text("The service could not be looked at")
        }
    }
    @MainActor var about: Text {
        switch self {
        case .none(hasData: false): Text("Without it this app shows your vault all the same, but there are no plugins, and ssh cannot use your keys.")
        case .none(hasData: true): Text("An earlier one has left its accounts and settings. A new one goes on with them.")
        case .ours(_, .silent): Text("The system has started it, and it says nothing. Start it again, or bring the former one back.")
        case .ours(.current, _): Text("It is the one that came with this app.")
        case .ours(.older, _): Text("This app carries a newer one. Updating restarts and locks it.")
        case .ours(.notOlder, _): Text("It is newer than the one this app carries, so it stays.")
        case .another(let found, _): Text("This app has not installed it and leaves it alone. You can go on using it.") + Text(verbatim: found.map { "\n~/" + $0 }.joined())
        case .byHand(let pid): Text("Process \(String(pid)) holds the place of the service, and the system did not start it. Stop it there where it was started.")
        case .otherHome(let folder): Text("It is told to use \(folder), and this app looks in ~/.keyward. It is not replaced, so that your accounts are not left behind.")
        case .unfinished(let changed, let backup) where changed.isEmpty: Text("What was here before is kept in \(backup).")
        case .unfinished(let changed, let backup):
            Text("Since then somebody else has changed the files below, so this app touches nothing by itself. What was here before is kept in \(backup).") + Text(verbatim: changed.map { "\n~/" + $0 }.joined())
        case .unknown(let fault): Text(verbatim: fault.said)
        }
    }
}

extension ServiceFault {
    @MainActor var said: String {
        switch self {
        case .nothingToInstall: String(spoken: "This build of the app carries no service to install.")
        case .notOurs(let file): String(spoken: "“\(file)” in this app is not signed by the maker of the app. Nothing was installed.")
        case .anotherInstall: String(spoken: "Another service is here by now. Nothing was changed.")
        case .anotherBridge(let browsers): String(spoken: "Another install has connected these browsers: \(browsers.formatted()). Nothing was changed.")
        case .notNewer: String(spoken: "The service that is here is newer. Nothing was changed.")
        case .byHand(let pid): String(spoken: "Process \(String(pid)) holds the place of the service. Stop it there where it was started.")
        case .otherHome(let folder): String(spoken: "The service that is here keeps its data in \(folder). Nothing was changed.")
        case .busy: String(spoken: "Another copy of the app is changing the service right now.")
        case .noJob: String(spoken: "The system has no service to start.")
        case .notStarted: String(spoken: "The service did not start.")
        case .notStopped: String(spoken: "The service did not stop.")
        case .undone(let why): String(spoken: "\(why.said) What was here before is in its place.")
        case .notUndone(let why, let backup): String(spoken: "\(why.said) The former service could not be put back. Its programs are in \(backup).")
        case .changedSince(let files): String(spoken: "A change was broken off, and since then somebody else has changed \(files.map { "~/" + $0 }.formatted()). Nothing was touched.")
        case .backupsUnknown(let file): String(spoken: "The list of former services in ~/\(file) cannot be read. Nothing was changed. Move that file away to go on: the copies themselves stay.")
        case .launchd(let why): String(spoken: "The system did not carry it out: \(why)")
        case .files(let why): why
        }
    }
}

/// What a newer service does not take over by itself: plugins that nobody installed, and those too old for it.
private struct PluginsToMind: View {
    @Environment(PluginDesk.self) private var plugins

    var body: some View {
        let found = plugins.hub.plugins.filter(\.isFound), old = plugins.hub.plugins.filter { $0.isOutdated && !$0.isFound }
        if !found.isEmpty {
            Section { rows(found) } header: { Text("Plugins found on this Mac") } footer: { Text("They lie in the plugins folder, and the service has no record of installing them, so they are off. Turn on the ones you know in the sidebar.") }
        }
        if !old.isEmpty {
            Section { rows(old) } header: { Text("Plugins to update") } footer: { Text("The service gives them no values out of the vault until they are updated. The rest of them works. One that is not signed is removed first and then installed again.") }
        }
    }
    private func rows(_ all: [PluginInfo]) -> some View {
        ForEach(all) { plugin in LabeledContent { Text(verbatim: plugin.version) } label: { Text(verbatim: plugin.title) } }
    }
}

/// Whether this app opens by itself. The system keeps the choice, and may be told otherwise in its own settings.
private struct LoginRow: View {
    @Environment(PluginDesk.self) private var plugins
    @State private var isOn = !Demo.isOn && SMAppService.mainApp.status == .enabled
    @State private var asking = Asking()

    var body: some View {
        Section {
            Toggle(isOn: Binding { isOn } set: { turn($0) }) { Label("Open keyward at login", image: "arrow.right.square") }
            if let why = asking.refusal { ErrorLine(text: why) }
        }
    }
    private func turn(_ on: Bool) {
        guard !Demo.isOn else { return isOn = on }
        Task {
            await asking.run(plugins) { if on { try SMAppService.mainApp.register() } else { try await SMAppService.mainApp.unregister() } }
            isOn = SMAppService.mainApp.status == .enabled
        }
    }
}

/// The rules the service keeps by itself. One that keeps less than before is confirmed in the service's own prompt.
private struct ServiceRules: View {
    @Environment(PluginDesk.self) private var plugins
    @State private var rules: DaemonRules?
    @State private var asking = Asking()

    var body: some View {
        Section {
            if let rules {
                Toggle(isOn: Binding { rules.sshOutlivesLock } set: { set(.sshOutlivesLock($0)) }) {
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("ssh works after the automatic lock")
                            Text("The service keeps the ssh keys in memory. Locking by hand still takes them away.").font(.kwSmall).foregroundStyle(.secondary)
                        }
                    } icon: { Image("key") }
                }
                Picker(selection: Binding { rules.lock } set: { set(.lock($0)) }) {
                    ForEach(choices([.minutes(5), .minutes(15), .minutes(30), .minutes(60), .minutes(240), .onRestart, .never], rules.lock), id: \.self) { $0.title.tag($0) }
                } label: { Label("Lock the service", image: "lock") }
                Picker(selection: Binding { rules.clipboardSeconds } set: { set(.clipboardSeconds($0)) }) {
                    ForEach(choices([10, 30, 60, 120, 300, 0], rules.clipboardSeconds), id: \.self) { ($0 == 0 ? Text("Never") : lasting(.seconds($0))).tag($0) }
                } label: { Label("Clear what plugins copied", image: "timer") }
            } else if asking.refusal == nil { ProgressView().frame(maxWidth: .infinity) }
            if let why = asking.refusal { ErrorLine(text: why) }
        } header: { Text("Rules of the service") } footer: { Text("These are the service’s own, apart from those of this app. Whatever makes it keep less is confirmed with your finger.") }
        .disabled(asking.isBusy)
        .task { await asking.run(plugins) { rules = try await plugins.admin.rules() } }
    }

    private func set(_ rule: DaemonRule) { Task { await asking.run(plugins) { rules = try await plugins.admin.set(rule) } } }
    /// One set elsewhere is shown too, and not turned into another.
    private func choices<T: Equatable>(_ usual: [T], _ now: T) -> [T] { usual.contains(now) ? usual : [now] + usual }
}

@MainActor private func lasting(_ time: Duration) -> Text { Text(time, format: .units(allowed: [.hours, .minutes, .seconds], width: .wide)) }

private extension DaemonLock {
    @MainActor var title: Text {
        switch self {
        case .minutes(let n): lasting(.seconds(n * 60))
        case .onRestart: Text("At restart")
        case .never: Text("Never")
        }
    }
}

import KeywardDaemon
import KeywardPlugins
import SwiftUI

/// The extensions of browsers that get passkeys from the service, and whether each browser can find it.
struct BrowserSettings: View {
    @Environment(PluginDesk.self) private var plugins
    @State private var paired: [BrowserPairing]?
    @State private var waiting: [BrowserPairing] = []
    @State private var bridges: [(browser: String, isReady: Bool)] = []
    @State private var isOurs = false
    @State private var asking = Asking()
    /// Why the list could not be read; a refusal of a command stands apart from it.
    @State private var silence: String?
    @State private var leaving: BrowserPairing?
    /// Browsers that another install has connected.
    @State private var foreign: [String] = []

    private static let store = URL(string: "https://chromewebstore.google.com/detail/keyward/codlckblccbcnadacdnoieimkmdieajg")!

    var body: some View {
        Panels {
            if let why = asking.refusal { Section { ErrorLine(text: why).bare() } }
            if !plugins.hub.state.isReady { Section { Text("Open the service with this account to see its browsers.").foregroundStyle(Theme.dim) } }
            else if let silence, paired == nil { Section { ErrorLine(text: silence) } }
            ForEach(waiting) { one in
                Section {
                    named(one)
                    KeyWords(words: one.words)
                    PrimaryButton(title: "Pair", icon: "link", busy: asking.isBusy) { Task { await change { try await plugins.admin.pair(one) } } }.bare()
                } header: { Text("Asks to be paired") } footer: { Text("Pair it only if the extension shows the same five words.") }
            }
            if let paired {
                Section {
                    ForEach(paired) { one in
                        HStack {
                            named(one)
                            Spacer(minLength: 0)
                            Button("Unpair…") { leaving = one }.glassButton().disabled(asking.isBusy)
                        }
                    }
                    if paired.isEmpty { Text("No browser yet. Press “Pair” in the extension, and it appears here.").foregroundStyle(Theme.dim) }
                } header: { Text("Paired") }
            }
            Section {
                ForEach(bridges, id: \.browser) { one in
                    LabeledContent { one.isReady ? Text("Finds keyward") : Text("Does not find keyward") } label: { Text(verbatim: one.browser) }
                }
                if bridges.isEmpty { Text("No browser that works with the extension was found.").foregroundStyle(Theme.dim) }
                if isOurs, bridges.contains(where: { !$0.isReady }) { Button("Connect the browsers") { Task { await connect(false) } }.disabled(asking.isBusy) }
                Link(destination: Self.store) { Label("Get the extension", image: "arrow.up.right") }
            } header: { Text("On this Mac") } footer: { Text("Passkeys are given to Google Chrome and Arc.") }
        }
        .page().spokenTitle("Browsers")
        // Once more when the service opens: its browsers are not to come seconds later.
        .task(id: plugins.hub.state.isReady) {
            await look()
            // A browser asks when its owner presses the button there.
            while !Task.isCancelled {
                await read()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .confirmationDialog("Unpair this browser?", isPresented: Binding { leaving != nil } set: { if !$0 { leaving = nil } }, titleVisibility: .visible, presenting: leaving) { one in
            Button("Unpair", role: .destructive) { Task { await change { try await plugins.admin.unpair(one) } } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("It gets no more passkeys until it is paired again.") }
        .confirmationDialog("Connect them to this app instead?", isPresented: Binding { !foreign.isEmpty } set: { if !$0 { foreign = [] } }, titleVisibility: .visible) {
            Button("Connect the browsers") { Task { await connect(true) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Another install has connected these browsers: \(foreign.formatted()). What it told them is kept in ~/.keyward/backup.") }
    }

    private func named(_ one: BrowserPairing) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if one.browser.isEmpty { Text("Unknown browser") } else { Text(verbatim: one.browser) }
            if let at = one.at {
                HStack(spacing: 4) {
                    if !one.mac.isEmpty { Text(verbatim: one.mac + " ·") }
                    Text(at, format: .dateTime.day().month().year())
                }
                .font(.kwSmall).foregroundStyle(Theme.dim)
            }
        }
    }

    private func change(_ work: () async throws -> Void) async {
        await asking.run(plugins, work)
        await read()
    }
    private func read() async {
        guard plugins.hub.state.isReady else { (paired, waiting) = (nil, []); return }
        do {
            let all = try await plugins.admin.browsers()
            (paired, waiting, silence) = (all.paired, all.asking, nil)
        } catch { silence = plugins.why(error) }
    }
    private func look() async {
        let service = plugins.service
        (bridges, isOurs) = await Task.detached { (service.bridges(), { if case .ours = $0 { true } else { false } }(service.state())) }.value
    }
    private func connect(_ replacing: Bool) async {
        let service = plugins.service
        await asking.run(plugins) {
            do { try await Task.detached { try service.connectBrowsers(replacing: replacing) }.value } catch ServiceFault.anotherBridge(let browsers) where !replacing { foreign = browsers }
        }
        await look()
    }
}

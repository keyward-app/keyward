import KeywardDesk
import KeywardFill
import SwiftUI

/// Filling into other applications: on or off, by which shortcut, and whether macOS allows it.
struct FillSettings: View {
    @Environment(Filler.self) private var filler
    @State private var isAllowed = false

    var body: some View {
        Panels {
            Section {
                Toggle(isOn: Binding { filler.isOn } set: { filler.turn($0) }) { Label("Fill in other applications", image: "text.cursor") }
                if filler.isOn {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            Label("Shortcut", image: "hand.tap")
                            Spacer(minLength: 0)
                            if filler.isRecording { Text("Press the new shortcut").foregroundStyle(Theme.dim) } else { Text(verbatim: filler.key.text()).font(.kwBody.weight(.semibold)) }
                            Button(filler.isRecording ? "Cancel" : "Change") { filler.record() }.glassButton()
                        }
                        if filler.isPoorKey { ErrorLine(text: String(spoken: "Hold two of ⌘ ⌥ ⌃, or one of them with ⇧, and press a key.")) }
                        else if let conflict = filler.conflict, !filler.isRecording { ErrorLine(text: conflict.words.said) }
                    }
                    if filler.key != .fill { Button { filler.use(.fill) } label: { Label("Use the usual one", image: "arrow.uturn.backward").counted(0) } }
                }
            } footer: { Text("Press the shortcut with the cursor in a field: keyward offers the items of that page or application and types what you choose.") }
            Section {
                HStack(spacing: 10) {
                    Label(isAllowed ? "Accessibility is allowed" : "Accessibility is not allowed", image: isAllowed ? "checkmark.circle" : "exclamationmark.lock")
                    Spacer(minLength: 0)
                    if !isAllowed { Button("Allow…") { filler.permission.request() }.glassButton(prominent: true) }
                }
            } footer: { Text("Without it macOS lets keyward neither see the field nor type into it. In a browser macOS also asks once whether keyward may learn the address of the page.") }
        }
        .page().spokenTitle("Filling in applications")
        .task {
            // The system does not tell of a change made in its settings.
            while !Task.isCancelled {
                isAllowed = filler.permission.isGranted
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onDisappear { if filler.isRecording { filler.stopRecording() } }
    }
}

/// The rows that only a Mac has in its settings.
struct MacSettings: View {
    @Environment(PluginDesk.self) private var plugins
    @AppStorage("menuBar", store: Shared.defaults) private var inMenuBar = !Demo.isOn
    @AppStorage(ScreenPictures.key, store: Shared.defaults) private var allowsCapture = false

    var body: some View {
        NavigationLink { FillSettings() } label: { Label("Filling in applications", image: "text.cursor") }
        Toggle(isOn: $inMenuBar) { Label("Show in the menu bar", image: "rectangle.on.rectangle") }
        Toggle(isOn: $allowsCapture) {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Allow screen capture")
                    Text("While this is off, keyward asks macOS to leave its windows out of screenshots and recordings. Newer versions of macOS may show them all the same: hide your secrets before you share the screen.").font(.kwSmall).foregroundStyle(.secondary)
                }
            } icon: { Image("eye") }
        }
        .onChange(of: allowsCapture) { ScreenPictures.apply() }
        NavigationLink { ServiceSettings() } label: { LabeledContent { plugins.hub.state.word } label: { Label("The keyward service", image: "server.rack") } }
        if plugins.hub.state.speaks {
            NavigationLink { PluginShelf() } label: { Label("Plugins", image: "plug") }
            NavigationLink { BrowserSettings() } label: { Label("Browsers", image: "globe") }
        }
        if ![.unknown, .absent].contains(plugins.hub.state) {
            @Bindable var session = plugins.session
            Toggle(isOn: $session.unlocksTogether) {
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("One master password for the service too")
                        Text("Typed here, it also opens the keyward service with the same account.").font(.kwSmall).foregroundStyle(.secondary)
                    }
                } icon: { Image("lock.shield") }
            }
        }
    }
}

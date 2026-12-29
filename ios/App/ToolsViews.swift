import AuthenticationServices
import KeywardKit
import PhotosUI
import SwiftUI

struct GeneratorView: View {
    var use: ((String) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State var ofWords = false
    @State private var options = Generator.Password()
    @State private var phrase = Generator.Passphrase()
    @State private var password = ""
    @Environment(\.isSceneCaptured) private var captured

    var body: some View {
        VStack(spacing: 14) {
            Unseen(touchable: true) { captured ? Text(verbatim: "••••••••••") : Text(secret: password) }.font(.kwCode).multilineTextAlignment(.center)
                .minimumScaleFactor(0.5).textSelection(.enabled).privacySensitive().padding(18)
                .frame(maxWidth: .infinity, minHeight: 130, maxHeight: .infinity).card()
            Segments("Kind", selection: $ofWords) {
                Text("Password").tag(false)
                Text("Words").tag(true)
            }
            if ofWords { words } else { signs }
            HStack(spacing: 10) {
                Button { make() } label: {
                    Image(decorative: "arrow.clockwise").font(.kwSub).frame(width: 38, height: 38)
                }
                .glassButton(circle: true).foregroundStyle(.primary).accessibilityLabel(Text("Another one"))
                PrimaryButton(title: use == nil ? "Copy" : "Use this password", icon: use == nil ? "doc.on.doc" : nil) {
                    if let use { use(password); dismiss() } else { Shared.copy(password) }
                }
            }
        }
        .padding(16).fitted().page().spokenTitle("Generator")
        .onAppear { if password.isEmpty { make() } }
        .onChange(of: options) { make() }.onChange(of: phrase) { make() }.onChange(of: ofWords) { make() }
    }

    private func make() { password = ofWords ? Generator.passphrase(phrase) : Generator.password(options) }

    private var words: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                HStack { Text("Words"); Spacer(); Text(phrase.words, format: .number).font(.kwSub.weight(.semibold)).monospacedDigit() }
                Slider(value: Binding { Double(phrase.words) } set: { phrase.words = Int($0) }, in: 3...10, step: 1).tint(Theme.accent).accessibilityLabel(Text("Words"))
            }
            .padding(18).card()
            HStack {
                Text("Between the words")
                Spacer()
                TextField("Nothing", text: Binding { phrase.separator } set: { phrase.separator = String($0.suffix(1)) })
                    .font(.kwMono).multilineTextAlignment(.center).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .frame(width: 90).accessibilityLabel(Text("Between the words"))
            }
            .padding(.horizontal, 18).frame(minHeight: 56).card()
            VStack(spacing: 0) {
                turn("Capital first letters", $phrase.capitals).frame(minHeight: 48)
                turn("A digit after one of the words", $phrase.digit).frame(minHeight: 48)
            }
            .padding(.horizontal, 18).padding(.vertical, 4).card()
        }
    }

    private var signs: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                HStack { Text("Length"); Spacer(); Text(options.length, format: .number).font(.kwSub.weight(.semibold)).monospacedDigit() }
                Slider(value: Binding { Double(options.length) } set: { options.length = Int($0) }, in: 8...64, step: 1).tint(Theme.accent).accessibilityLabel(Text("Length"))
            }
            .padding(18).card()
            HStack(spacing: 10) {
                chip("ABC", "Capital letters", $options.upper)
                chip("abc", "Small letters", $options.lower)
                chip("123", "Digits", $options.digits)
                chip("#$&", "Symbols", $options.symbols)
            }
            turn("Avoid look-alikes", $options.avoidAmbiguous).padding(.horizontal, 18).frame(minHeight: 56).card()
        }
    }

    /// Outside a form a Mac makes a switch only as wide as its words.
    private func turn(_ title: LocalizedStringKey, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) { Text(title).frame(maxWidth: .infinity, alignment: .leading) }
    }

    private func chip(_ sample: String, _ title: LocalizedStringKey, _ on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            Text(verbatim: sample).font(.kwMono.weight(.semibold)).foregroundStyle(on.wrappedValue ? Theme.mainOn : Theme.text)
                .frame(maxWidth: .infinity, minHeight: 50).contentShape(.rect)
                .background(on.wrappedValue ? Theme.main : Theme.cell, in: .capsule)
        }
        .buttonStyle(Press()).accessibilityLabel(Text(title)).accessibilityAddTraits(on.wrappedValue ? .isSelected : [])
    }
}

/// Reads a one-time code's QR, and hands a site's passkey QR (`FIDO:/`) to iOS,
/// which talks to the computer and then asks keyward for the passkey.
struct ScannerView: View {
    /// Set where a Google Authenticator export is welcome.
    var imported: (([GoogleExport.Entry]) -> Void)?
    /// Set where a link into an organization is welcome too.
    var invited: ((String) -> Void)?
    /// Links into an organization are read, and nothing else.
    var invitations = false
    let found: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var note: LocalizedStringKey?
    @State private var parts: [Int: GoogleExport] = [:]
    @State private var pictures: [PhotosPickerItem] = []
    @State private var done = false

    var body: some View {
        NavigationStack {
            Group {
                if Scanner.isAvailable {
                    Scanner(read: read).ignoresSafeArea(edges: .bottom)
                } else {
                    ContentUnavailableView("The camera is not available", image: "camera", description: Text("Allow the camera in Settings, or paste the code."))
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if let note { Text(note).font(.kwSmall) }
                    if !parts.isEmpty { Button("Import what is read") { finish() } }
                    HStack(spacing: 12) {
                        PhotosPicker(selection: $pictures, maxSelectionCount: 10, matching: .images) { Label("From a picture", image: "photo") }
                            .buttonStyle(.bordered).buttonBorderShape(.capsule)
                        PasteButton(payloadType: String.self) { strings in Task { @MainActor in strings.first.map(read) } }
                            .buttonBorderShape(.capsule)
                    }
                }
                .padding(16)
            }
            .spokenTitle("Scan a QR code").navigationBarTitleDisplayMode(.inline)
            .onChange(of: pictures) { _, picked in
                guard !picked.isEmpty else { return }
                pictures = []
                Task { await read(picked) }
            }
            .bar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func read(_ picked: [PhotosPickerItem]) async {
        for picture in picked {
            guard let data = try? await picture.loadTransferable(type: Data.self) else { note = "The picture could not be opened."; continue }
            let texts = await QRPicture.read(data)
            if texts.isEmpty { note = "There is no QR code in the picture." }
            texts.forEach(read)
        }
    }

    private func finish() {
        done = true
        imported?(parts.sorted { $0.key < $1.key }.flatMap(\.value.entries))
        dismiss()
    }

    private func read(_ text: String) {
        guard !done else { return }
        if invitations {
            guard text.contains("#invite=") else { note = "This is not an invitation."; return }
            done = true
            found(text)
            dismiss()
        } else if let invited, text.contains("#invite=") {
            done = true
            invited(text)
            dismiss()
        } else if let export = GoogleExport(text) {
            guard imported != nil else { note = "This is a Google Authenticator export. Scan it on the Codes screen."; return }
            if parts.values.first?.batch != export.batch { parts = [:] }
            parts[export.part] = export
            if parts.count == export.parts { finish() } else { note = "\(parts.count) of \(export.parts) codes read. Show the next one." }
        } else if text.uppercased().hasPrefix("FIDO:/"), let url = URL(string: text) {
            openURL(url) { if $0 { dismiss() } else { note = "Open the Camera app and point it at this code." } }
        } else if TOTP(text) != nil {
            done = true
            found(text)
            dismiss()
        } else {
            note = invited == nil ? "This is not a one-time code or a passkey." : "This is not a one-time code, a passkey or an invitation."
        }
    }
}

/// Reads any code keyward knows, and opens what it is for once the camera is gone.
private struct CodeScanning: ViewModifier {
    private enum Found: Identifiable {
        case code(ItemDraft), export([GoogleExport.Entry]), invitation(String)

        var id: String {
            switch self {
            case .code: "code"
            case .export: "export"
            case .invitation: "invitation"
            }
        }
    }

    @Binding var isPresented: Bool
    @Environment(AppModel.self) private var model
    @State private var scanned: Found?
    @State private var opened: Found?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented, onDismiss: { (opened, scanned) = (scanned, nil) }) {
                let joins = model.vault?.invitations == .link && !model.decoyIsOpen
                ScannerView(imported: { scanned = .export($0) }, invited: joins ? { scanned = .invitation($0) } : nil) { text in
                    guard let totp = TOTP(text) else { return }
                    var new = ItemDraft(new: .login)
                    new.name = totp.issuer ?? totp.account ?? ""
                    new.values = ["username": totp.account ?? "", "totp": text]
                    scanned = .code(new)
                }
            }
            .sheet(item: $opened) { found in
                switch found {
                case .code(let draft): EditorView(draft: draft)
                case .export(let entries): ImportView(entries: entries)
                case .invitation(let link): JoinView(scanned: link)
                }
            }
    }
}

extension View {
    func scansCodes(isPresented: Binding<Bool>) -> some View { modifier(CodeScanning(isPresented: isPresented)) }
}

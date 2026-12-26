import SwiftUI

/// System semantic colors — adapt to light and dark on their own.
enum Theme {
    static let accent = Color.accentColor
    static let text = Color.primary
    static let dim = Color.secondary
    static let rose = Color.red
    static let sky = Color.accentColor

    static let cell = tone(light: 0xFFFFFF, dark: 0x1D2028)
    static let folder = tone(light: 0xF6F8FC, dark: 0x24272E)
    static let back = tone(light: 0xE8ECF4, dark: 0x0B0D12)

    /// The page's own colour with a little blue, violet and teal let in at the corners, row by row.
    static let glow = [
        tone(light: 0xD6E2FA, dark: 0x14213F), tone(light: 0xE3E8F6, dark: 0x10162A), tone(light: 0xE6DFF7, dark: 0x1E1836),
        tone(light: 0xE6ECF6, dark: 0x0D121E), back, tone(light: 0xE9E8F5, dark: 0x11111F),
        tone(light: 0xDDEEF0, dark: 0x0C1F25), tone(light: 0xE5ECF5, dark: 0x0C131D), tone(light: 0xDCE4F9, dark: 0x131B35),
    ]

    static let lights: [(color: Color, at: UnitPoint, size: CGFloat)] = [
        (.blue, UnitPoint(x: 0.1, y: 0.18), 0.6), (.purple, UnitPoint(x: 0.95, y: 0.38), 0.55), (.teal, UnitPoint(x: 0.25, y: 0.85), 0.6),
    ]

    static let wrong = tone(light: 0xFBDDDD, dark: 0x3A1A1E)

    private static func tone(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }

    static let control: CGFloat = 16
    static let card: CGFloat = 26
}

extension Font {
    static let kwTitle = Font.largeTitle.weight(.bold)
    static let kwHeading = Font.headline
    static let kwName = Font.body
    static let kwBody = Font.body
    static let kwSmall = Font.footnote
    static let kwMono = Font.body.monospaced()
    static let kwCode = Font.system(.title, design: .rounded).weight(.semibold).monospacedDigit()
}

struct Press: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var still

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

struct PrimaryButton: View {
    let title: LocalizedStringKey
    var icon: String?
    var busy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(.white) } else if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 38)
        }
        .glassButton(prominent: true).disabled(busy)
    }
}

/// A labeled text field. Inside a Form the row is the box, so pass `boxed: false`.
struct Field: View {
    let title: LocalizedStringKey
    @Binding var text: String
    var secret = false
    var mono = false
    var keyboard: UIKeyboardType = .default
    var content: UITextContentType?
    var boxed = true
    var wrong = false
    /// Offers to empty the field at one touch.
    var clears = false
    @State private var shown = false
    @State private var selection: TextSelection?
    @Environment(\.isSceneCaptured) private var captured
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
            HStack {
                Group {
                    if secret && (!shown || captured) { SecureField("", text: $text) }
                    else if secret { UnseenField(text: $text, keyboard: keyboard, content: content ?? .oneTimeCode, mono: mono, focused: focused) }
                    else if keyboard != .default { TextField("", text: $text) }
                    else { TextField("", text: $text, selection: $selection, axis: .vertical) }
                }
                .font(mono ? .body.monospaced() : .body).tint(Theme.accent)
                // Two secrets on one screen look like a new password and its repeat: iOS then covers
                // the form with its own password, and writes it over both.
                .focused($focused).keyboardType(keyboard).textContentType(content ?? (secret ? .oneTimeCode : nil))
                .textInputAutocapitalization(mono || secret || keyboard != .default ? .never : .sentences)
                .autocorrectionDisabled(mono || secret || keyboard != .default)
                .accessibilityLabel(Text(title))
                if clears, !text.isEmpty {
                    Button { selection = nil; text = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 28)
                    }
                    .buttonStyle(.borderless).accessibilityLabel(Text("Clear"))
                }
                if secret {
                    Button { shown.toggle() } label: {
                        Image(systemName: shown ? "eye.slash" : "eye").foregroundStyle(.secondary).frame(width: 44, height: 28)
                    }
                    .buttonStyle(.borderless).accessibilityLabel(Text(shown ? "Hide" : "Show"))
                }
            }
        }
        .padding(.horizontal, boxed ? 14 : 0).padding(.vertical, boxed ? 10 : 0)
        .background(boxed ? (wrong ? Theme.wrong : focused ? Color(.tertiarySystemFill) : Theme.cell) : .clear, in: .rect(cornerRadius: Theme.control))
        .contentShape(.rect).onTapGesture { focused = true }
        // A field that grows would otherwise start before its first letter.
        .onChange(of: focused) { selection = focused ? TextSelection(insertionPoint: text.endIndex) : nil }
        .animation(.easeOut(duration: 0.16), value: focused).animation(.easeOut(duration: 0.2), value: wrong)
    }
}

/// A box per digit over one real field, so that a pasted or suggested code lands whole.
struct CodeField: View {
    static let length = 6
    @Binding var text: String
    var wrong = false
    /// Called when the last digit is in.
    let filled: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            TextField("", text: $text)
                .keyboardType(.numberPad).textContentType(.oneTimeCode).focused($focused)
                .accessibilityLabel(Text("Code")).opacity(0.02).allowsHitTesting(false)
            HStack(spacing: 8) {
                ForEach(0..<Self.length, id: \.self) { box($0) }
            }
            .accessibilityHidden(true)
        }
        .contentShape(.rect).onTapGesture { focused = true }
        .contextMenu {
            Button("Paste", systemImage: "doc.on.clipboard") { if let copied = UIPasteboard.general.string { text = copied } }
        }
        .onAppear { focused = true }
        .onChange(of: wrong) { if wrong { focused = true } }
        .onChange(of: text) { old, new in
            let digits = String(new.compactMap(\.wholeNumberValue).map(String.init).joined().prefix(Self.length))
            if digits != new { text = digits } else if digits.count == Self.length, old != new { filled() }
        }
    }

    private func box(_ i: Int) -> some View {
        let digits = Array(text)
        let next = focused && i == digits.count
        return Text(verbatim: i < digits.count ? String(digits[i]) : " ")
            .font(.title2.weight(.semibold).monospacedDigit()).frame(maxWidth: .infinity, minHeight: 58)
            .background(next ? Theme.accent.opacity(0.28) : wrong ? Theme.wrong : Theme.cell, in: .rect(cornerRadius: Theme.control))
            .animation(.easeOut(duration: 0.12), value: next)
    }
}

struct BrandMark: View {
    let size: CGFloat

    var body: some View {
        Image("BrandMark").resizable().frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct Monogram: View {
    let name: String
    var icon: String?
    var size: CGFloat = 40
    var fill = Theme.accent
    var flat = false

    var body: some View {
        Group {
            if let icon { Image(systemName: icon).font(.system(size: size * 0.42, weight: .medium)) }
            else { Text((name.first { $0.isLetter || $0.isNumber }.map(String.init) ?? "•").uppercased()).font(.system(size: size * 0.42, weight: .semibold)) }
        }
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .background(icon == nil ? Self.color(name) : fill, in: .rect(cornerRadius: size * 0.24)).iconGlass(corner: size * 0.24)
        .tileShadow(!flat)
        .accessibilityHidden(true)
    }

    /// The same name keeps its colour between launches, which `hashValue` would not.
    static func color(_ name: String) -> Color {
        let palette: [Color] = [.blue, .indigo, .purple, .pink, .red, .orange, .green, .teal]
        return palette[name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff } % palette.count]
    }
}

struct ErrorLine: View {
    let text: String?
    var body: some View {
        if let text {
            Text(text).font(.footnote).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
                .transition(.opacity)
        }
    }
}

/// What went wrong and what to do about it.
struct Failure: Equatable {
    let title: String
    let text: String
    var icon = "exclamationmark.circle.fill"
}

struct FailureCard: View {
    let failure: Failure?

    var body: some View {
        if let failure {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: failure.icon).font(.title2).foregroundStyle(.red).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: failure.title).font(.headline)
                    if !failure.text.isEmpty { Text(verbatim: failure.text).font(.subheadline).foregroundStyle(.secondary) }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(16).background(Theme.wrong, in: .rect(cornerRadius: Theme.control))
            .accessibilityElement(children: .combine).transition(.opacity)
            .onAppear { AccessibilityNotification.Announcement(failure.title).post() }
        }
    }
}

extension View {
    /// A refusal is felt and seen: a tap of the phone and a short shake.
    func refused(_ count: Int) -> some View { modifier(Refusal(count: count)) }
}

private struct Refusal: ViewModifier {
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 0.0, trigger: count) { view, x in view.offset(x: still ? 0 : x) } keyframes: { _ in
            LinearKeyframe(-7, duration: 0.06)
            LinearKeyframe(6, duration: 0.08)
            LinearKeyframe(-3, duration: 0.07)
            LinearKeyframe(0, duration: 0.06)
        }
        .sensoryFeedback(.error, trigger: count)
    }
}

struct Backdrop: View {
    var body: some View {
        MeshGradient(width: 3, height: 3, points: [[0, 0], [0.5, 0], [1, 0], [0, 0.45], [0.55, 0.5], [1, 0.4], [0, 1], [0.5, 1], [1, 1]], colors: Theme.glow)
            .overlay {
                // Out-of-focus lights. Drawn soft: a real blur of this size is paid for on every frame of a transition.
                GeometryReader { space in
                    let side = max(space.size.width, space.size.height)
                    ForEach(Array(Theme.lights.enumerated()), id: \.offset) { _, light in
                        Circle().fill(RadialGradient(colors: [light.color.opacity(0.13), light.color.opacity(0.05), .clear], center: .center, startRadius: 0, endRadius: side * light.size / 2))
                            .frame(width: side * light.size, height: side * light.size)
                            .position(x: space.size.width * light.at.x, y: space.size.height * light.at.y)
                    }
                }
            }
            .clipped().ignoresSafeArea().accessibilityHidden(true)
    }
}

extension View {
    func page() -> some View { scrollContentBackground(.hidden).background { Backdrop() } }

    /// The shadow belongs to the shape, not to the text on it.
    func card() -> some View {
        background { RoundedRectangle(cornerRadius: Theme.card).fill(Theme.cell).shadow(color: Color(red: 0.1, green: 0.15, blue: 0.35).opacity(0.10), radius: 14, y: 6) }
    }

    func tileShadow(_ on: Bool = true) -> some View { shadow(color: .black.opacity(on ? 0.14 : 0), radius: 5, y: 3) }

    /// The light along the edge and over the top half that the phone's own icons have.
    func iconGlass(corner: CGFloat) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: corner).fill(LinearGradient(colors: [.white.opacity(0.2), .clear, .black.opacity(0.1)], startPoint: .top, endPoint: .bottom)).allowsHitTesting(false)
        }
        .overlay {
            RoundedRectangle(cornerRadius: corner)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.65), .white.opacity(0.08), .white.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8).allowsHitTesting(false)
        }
    }

    @ViewBuilder func glassPlate(in shape: some Shape, on: Bool = true) -> some View {
        if !on { self } else if #available(iOS 26, *) { glassEffect(.regular, in: shape) } else { background(.ultraThinMaterial, in: shape) }
    }

    /// The system's own glass button: `glassEffect(.interactive())` inside a label takes the touch from the button.
    @ViewBuilder func glassButton(prominent: Bool = false, round: Bool = false) -> some View {
        Group {
            if #available(iOS 26, *) {
                if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
            } else {
                if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
            }
        }
        .buttonBorderShape(round ? .capsule : .roundedRectangle(radius: Theme.control))
    }

    /// Fills the screen and scrolls only when large text leaves no other way.
    func fitted(_ alignment: Alignment = .center) -> some View {
        GeometryReader { space in
            ScrollView { self.frame(maxWidth: .infinity, minHeight: space.size.height, alignment: alignment) }.scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// Rows on one sheet, split by hairlines.
struct Card<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    row.padding(.horizontal, 18).padding(.vertical, 10).frame(minHeight: 54)
                    if row.id != rows.last?.id { Divider().padding(.leading, 18) }
                }
            }
        }
        .card()
    }
}

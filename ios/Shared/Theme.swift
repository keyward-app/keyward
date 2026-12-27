import SwiftUI

/// System semantic colors — adapt to light and dark on their own.
enum Theme {
    static let accent = Color.accentColor
    static let text = Color.primary
    static let dim = Color.secondary
    static let rose = Color.red
    static let sky = Color.accentColor

    static let cell = tone(light: 0xFFFFFF, dark: 0x1B1D22)
    static let back = tone(light: 0xEAECEF, dark: 0x0D0E12)

    /// What the main button is filled with; white is read on it in both themes. `accent` is for signs and text.
    static let main = tone(light: 0x051230, dark: 0x1D2F66)
    static let accentOn = tone(light: 0xFFFFFF, dark: 0x2B1808)
    /// The one most frequent action of a screen.
    static let warm = tone(light: 0xEEB480, dark: 0xEEB480)
    static let warmOn = tone(light: 0x2B1808, dark: 0x2B1808)

    static let wrong = tone(light: 0xFBDDDD, dark: 0x3A1A1E)

    private static func tone(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }

    static let control: CGFloat = 20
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
            .opacity(configuration.isPressed ? 0.7 : 1).scaleEffect(configuration.isPressed && !still ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct PrimaryButton: View {
    let title: LocalizedStringKey
    var icon: String?
    var busy = false
    var destructive = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(.white) } else if let icon { Image(decorative: icon) }
                Text(title)
            }
            .font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 38)
        }
        .glassButton(prominent: true, destructive: destructive).disabled(busy)
    }
}

/// A round button with its name under it, one of a few in a row.
struct RoundAction: View {
    let title: LocalizedStringKey
    let icon: String
    var hint: LocalizedStringKey = ""
    /// The one most frequent action of the screen.
    var warm = false
    let action: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            Button(action: action) {
                Image(decorative: icon).font(.title3).foregroundStyle(warm ? Theme.warmOn : Theme.accent).frame(width: 40, height: 44)
            }
            .glassButton(prominent: warm, circle: true, fill: Theme.warm).accessibilityLabel(Text(title)).accessibilityHint(Text(hint))
            Text(title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8).accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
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
                        Image(decorative: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 28)
                    }
                    .buttonStyle(.borderless).accessibilityLabel(Text("Clear"))
                }
                if secret {
                    Button { shown.toggle() } label: {
                        Image(decorative: shown ? "eye.slash" : "eye").foregroundStyle(.secondary).frame(width: 44, height: 28)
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
            Button("Paste", image: .docOnClipboard) { if let copied = UIPasteboard.general.string { text = copied } }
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
        Image("BrandMark").resizable().scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct Monogram: View {
    let name: String
    var icon: String?
    var size: CGFloat = 40
    var fill = Theme.main
    var flat = false

    var body: some View {
        Group {
            if let icon { Image(decorative: icon).font(.system(size: size * 0.42, weight: .medium)) }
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
                Image(decorative: failure.icon).font(.title2).foregroundStyle(.red).accessibilityHidden(true)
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
    var body: some View { Theme.back.ignoresSafeArea().accessibilityHidden(true) }
}

extension View {
    func page() -> some View { scrollContentBackground(.hidden).background { Backdrop() } }

    /// The shadow belongs to the shape, not to the text on it.
    func card() -> some View {
        background { RoundedRectangle(cornerRadius: Theme.card).fill(Theme.cell).shadow(color: Color(red: 0.02, green: 0.07, blue: 0.19).opacity(0.12), radius: 1.5, y: 1) }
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
    @ViewBuilder func glassButton(prominent: Bool = false, destructive: Bool = false, circle: Bool = false, fill: Color = Theme.main) -> some View {
        Group {
            if #available(iOS 26, *) {
                if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
            } else {
                if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
            }
        }
        .buttonBorderShape(circle ? .circle : .capsule)
        .tint(prominent ? (destructive ? .red : fill) : nil)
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

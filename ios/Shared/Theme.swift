import KeywardKit
import SwiftUI

/// The palette chosen in the settings. A view that reads a colour is drawn again when another one is chosen.
@MainActor @Observable final class Look {
    static let shared = Look()

    var palette: Palette {
        didSet {
            Shared.defaults.set(palette.rawValue, forKey: "palette")
            colours = Colours(palette)
        }
    }
    fileprivate var colours: Colours

    private init() {
        let kept = Shared.defaults.string(forKey: "palette").flatMap(Palette.init) ?? .indigo
        palette = kept
        colours = Colours(kept)
    }
}

/// `Palette.Tones` as the screen takes them.
struct Colours {
    let back, cell, tile, text, dim, faint, main, mainOn, mainDim, mainInner, mainRose, warm, warmOn, accent, accentOn, secret, digit, symbol: Color

    init(_ palette: Palette) {
        let t = palette.tones
        (back, cell, tile, text, dim, faint) = (Color(t.back), Color(t.cell), Color(t.tile), Color(t.text), Color(t.dim), Color(t.faint))
        (main, mainOn, mainDim, mainInner, mainRose) = (Color(t.main), Color(t.mainOn), Color(t.mainDim), Color(t.mainInner), Color(t.mainRose))
        (warm, warmOn, accent, accentOn) = (Color(t.warm), Color(t.warmOn), Color(t.accent), Color(t.accentOn))
        (secret, digit, symbol) = (Color(t.secret), Color(t.digit), Color(t.symbol))
    }
}

extension Color {
    init(_ tone: Palette.Tone) {
        let (light, dark) = (UIColor(tone.light), UIColor(tone.dark))
        self.init(UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    init(light: UInt32, dark: UInt32) { self.init(Palette.Tone(light: Palette.RGB(light), dark: Palette.RGB(dark))) }
}

private extension UIColor {
    convenience init(_ c: Palette.RGB) { self.init(red: c.red, green: c.green, blue: c.blue, alpha: 1) }
}

@MainActor enum Theme {
    private static var now: Colours { Look.shared.colours }

    static var back: Color { now.back }
    static var cell: Color { now.cell }
    static var text: Color { now.text }
    static var dim: Color { now.dim }
    static var faint: Color { now.faint }

    /// The main card, the primary button, what is selected. `accent` is for signs and text.
    static var main: Color { now.main }
    static var mainOn: Color { now.mainOn }
    static var mainDim: Color { now.mainDim }
    static var mainInner: Color { now.mainInner }
    static var accent: Color { now.accent }
    static var accentOn: Color { now.accentOn }
    /// The one most frequent action of a screen.
    static var warm: Color { now.warm }
    static var warmOn: Color { now.warmOn }

    /// The one warm piece of the mark.
    static var secret: Color { now.secret }
    static var digit: Color { now.digit }
    static var symbol: Color { now.symbol }

    /// What is chosen in a list, and the circle of a letter.
    static var fill: Color { now.text.opacity(0.07) }

    /// Under a downloaded sign that is dark: white in the dark theme.
    static var tile: Color { now.tile }

    // Danger is not a part of the palette.
    static let rose = Color(light: 0xCC1236, dark: 0xF0526E)
    /// On the main card, which is dark in most palettes.
    static var mainRose: Color { now.mainRose }
    static let danger = Color(light: 0xCC1236, dark: 0xC42C49)
    static let wrong = Color(light: 0xFBDDDD, dark: 0x3A1A1E)

    /// The scheme whose ink is seen on the main colour: a black logo is lost on indigo.
    static func onMain(_ scheme: ColorScheme) -> ColorScheme {
        let ink = Look.shared.palette.tones.mainOn, tone = scheme == .dark ? ink.dark : ink.light
        return tone.green > 0.5 ? .dark : .light
    }

    static let control: CGFloat = 20
    static let card: CGFloat = 26
    static let hero: CGFloat = 30
}

extension Font {
    static let kwTitle = Font.largeTitle.weight(.bold)
    static let kwHeading = Font.headline
    static let kwName = Font.body
    static let kwBody = Font.body
    static let kwSmall = Font.footnote
    static let kwMono = Font.body.monospaced()
    static let kwCode = Font.system(.title, design: .monospaced).weight(.medium)
    static let kwHeroCode = Font.system(.largeTitle, design: .monospaced).weight(.medium)
}

extension Text {
    /// Digits and signs stand out, so that 0 and O are told apart.
    @MainActor init(secret: String) {
        var out = AttributedString()
        for one in secret {
            var part = AttributedString(String(one))
            part.foregroundColor = one.isNumber ? Theme.digit : one.isLetter || one.isWhitespace ? Theme.text : Theme.symbol
            out += part
        }
        self.init(out)
    }
}

struct Press: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var still

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !still ? 0.96 : 1)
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
        Button { if !busy { action() } } label: {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(destructive ? .white : Theme.mainOn) } else if let icon { Image(decorative: icon) }
                Text(title)
            }
            .font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 38)
        }
        .glassButton(prominent: true, destructive: destructive)
    }
}

/// A button on the main card: it copies, and says so.
struct HeroButton: View {
    let title: LocalizedStringKey
    let icon: String
    /// The one most frequent action of the screen.
    var warm = false
    let copy: (_ done: @escaping () -> Void) -> Void
    @State private var copied = Copied()

    var body: some View {
        Button { copy { copied.note() } } label: {
            HStack(spacing: 8) {
                Image(decorative: copied.on ? "checkmark" : icon)
                Text(copied.on ? "Copied" : title).lineLimit(1).minimumScaleFactor(0.7)
            }
            .font(.body.weight(.semibold)).foregroundStyle(warm ? Theme.warmOn : Theme.mainOn).padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 50).background(warm ? Theme.warm : Theme.mainInner, in: .capsule).contentShape(.capsule)
        }
        .buttonStyle(Press()).accessibilityHint(Text("Copies the value"))
    }
}

/// A tick in place of the sign for a moment after a copy.
@MainActor @Observable final class Copied {
    private(set) var on = false
    private var ending: Task<Void, Never>?

    func note() {
        on = true
        ending?.cancel()
        ending = Task {
            guard (try? await Task.sleep(for: .seconds(1.2))) != nil else { return }
            on = false
        }
    }
}

/// A round button with its name under it, one of a few in a row.
struct RoundAction: View {
    let title: LocalizedStringKey
    let icon: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            Button(action: action) {
                Image(decorative: icon).font(.title3).foregroundStyle(Theme.accent).frame(width: 40, height: 44)
            }
            .glassButton(circle: true).accessibilityLabel(Text(title))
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
        .background(boxed ? (wrong ? Theme.wrong : Theme.cell) : .clear, in: .rect(cornerRadius: Theme.control))
        .contentShape(.rect).onTapGesture { focused = true }
        // A field that grows would otherwise start before its first letter.
        .onChange(of: focused) { selection = focused ? TextSelection(insertionPoint: text.endIndex) : nil }
        .animation(.easeOut(duration: 0.2), value: wrong)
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
            .background(next ? Theme.fill : wrong ? Theme.wrong : Theme.cell, in: .rect(cornerRadius: Theme.control))
            .animation(.easeOut(duration: 0.12), value: next)
    }
}

/// Two capsules and a ring in the colours of the palette; the drawing is docs/assets/brand/logo/mark.svg.
struct BrandMark: View {
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, space in
            context.scaleBy(x: space.height / 24, y: space.height / 24)
            var ink = Path()
            ink.move(to: CGPoint(x: 4, y: 4))
            ink.addLine(to: CGPoint(x: 4, y: 20))
            ink.move(to: CGPoint(x: 13, y: 15.892))
            ink.addLine(to: CGPoint(x: 17.108, y: 20))
            context.stroke(ink, with: .color(scheme == .dark ? Theme.text : Theme.main), style: StrokeStyle(lineWidth: 8, lineCap: .round))
            context.stroke(Path(ellipseIn: CGRect(x: 10.5, y: 1.5, width: 8, height: 8)), with: .color(Theme.secret), lineWidth: 3)
        }
        .frame(width: size * 21.108 / 24, height: size).accessibilityHidden(true)
    }
}

/// How an item without a logo is marked: a letter or the sign of its kind. No colour of ours: only logos bring theirs.
struct Monogram: View {
    let name: String
    var icon: String?
    var size: CGFloat = 40
    /// The one the screen is about.
    var main = false

    var body: some View {
        Group {
            if let icon { Image(decorative: icon).font(.system(size: size * 0.42, weight: .medium)) }
            else { Text((name.first { $0.isLetter || $0.isNumber }.map(String.init) ?? "•").uppercased()).font(.system(size: size * 0.4, weight: .semibold)) }
        }
        .foregroundStyle(main ? Theme.secret : Theme.dim).frame(width: size, height: size).background(main ? Theme.main : Theme.fill, in: .circle).accessibilityHidden(true)
    }
}

struct ErrorLine: View {
    let text: String?
    var body: some View {
        if let text {
            Text(text).font(.footnote).foregroundStyle(Theme.rose).frame(maxWidth: .infinity, alignment: .leading)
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
                Image(decorative: failure.icon).font(.title2).foregroundStyle(Theme.rose).accessibilityHidden(true)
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
    /// Actions are of the colour of the text; the accent is for small signs, such as a switch.
    func paletteTint() -> some View { tint(Theme.text).toggleStyle(SwitchToggleStyle(tint: Theme.accent)) }

    func page() -> some View { scrollContentBackground(.hidden).background { Backdrop() } }

    /// The shadow belongs to the shape, not to the text on it.
    func card() -> some View {
        background { RoundedRectangle(cornerRadius: Theme.card).fill(Theme.cell).panelShadow() }
    }

    /// Short: it stays in the gap and never reaches what is below.
    func panelShadow() -> some View { shadow(color: Color(light: 0x051230, dark: 0x000000).opacity(0.12), radius: 1.5, y: 1) }

    @ViewBuilder func glassPlate(in shape: some Shape, on: Bool = true) -> some View {
        if !on { self } else if #available(iOS 26, *) { glassEffect(.regular, in: shape) } else { background(.ultraThinMaterial, in: shape) }
    }

    /// The system's own glass button: `glassEffect(.interactive())` inside a label takes the touch from the button.
    func glassButton(prominent: Bool = false, destructive: Bool = false, circle: Bool = false) -> some View {
        modifier(GlassButton(prominent: prominent, destructive: destructive, circle: circle))
    }

    /// Fills the screen and scrolls only when large text leaves no other way.
    func fitted(_ alignment: Alignment = .center) -> some View {
        GeometryReader { space in
            ScrollView { self.frame(maxWidth: .infinity, minHeight: space.size.height, alignment: alignment) }.scrollBounceBehavior(.basedOnSize)
        }
    }
}

private struct GlassButton: ViewModifier {
    let prominent, destructive, circle: Bool
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        Group {
            // Glass that cannot be pressed is only a smudge with a shadow.
            if prominent, !enabled { content.buttonStyle(.borderedProminent).foregroundStyle(Theme.faint) }
            else if #available(iOS 26, *) {
                if prominent { words(content.buttonStyle(.glassProminent)) } else { content.buttonStyle(.glass) }
            } else {
                if prominent { words(content.buttonStyle(.borderedProminent)) } else { content.buttonStyle(.bordered) }
            }
        }
        .buttonBorderShape(circle ? .circle : .capsule)
        .tint(prominent ? (!enabled ? Theme.fill : destructive ? Theme.danger : Theme.main) : nil)
    }

    /// The system writes in white, which is lost on the main colour of a palette that is light in the dark.
    private func words(_ button: some View) -> some View {
        button.foregroundStyle(destructive ? .white : Theme.mainOn)
    }
}

/// The list or the form of a screen: its groups are panels of the palette.
struct Panels<Content: View>: View {
    var form = false
    @ViewBuilder let content: Content

    var body: some View {
        if form { Form { rows } } else { List { rows } }
    }

    private var rows: some View { Group { content }.listRowBackground(Theme.cell).listRowSeparatorTint(Theme.text.opacity(0.09)).listItemTint(Theme.dim) }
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

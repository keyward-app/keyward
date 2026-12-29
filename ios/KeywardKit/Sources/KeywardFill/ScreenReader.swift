#if os(macOS)
import CoreGraphics

/// Finds the fields around the focus. Every step is a round trip to another
/// process, so the search goes outwards from the field, nearest first.
struct ScreenReader {
    struct Field {
        let element: ScreenElement, role: String, subrole: String, captions: String
        var slot: CardSlot? { CardSlot(captions: captions) }
        var isSecure: Bool { subrole == secureField }
    }

    static let secureField = "AXSecureTextField"

    let screen: any FillScreen
    let pace: any FillPace

    static func isTypable(_ role: String, _ subrole: String) -> Bool {
        subrole == secureField || ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXIncrementor", "AXSpinButton"].contains(role)
    }

    // MARK: what is in front

    /// Nil when nothing is. The login form is looked for only when asked: it is the slowest part.
    func context(of app: FrontApp, withLogin: Bool) -> FillContext {
        var context = FillContext(app: app.name, bundleID: app.bundleID, pid: app.pid)
        if let element = focused(in: app.pid) {
            (context.url, context.window) = place(of: element)
            context.field = field(element)
            if withLogin, let kind = context.field?.kind, [.username, .password, .text].contains(kind) { context.field?.login = login(in: app.pid)?.pair }
        }
        if context.url == nil, !app.bundleID.isEmpty { context.url = screen.tabAddress(app.bundleID) }
        return context
    }

    private func focused(in pid: pid_t) -> ScreenElement? {
        guard pid > 0 else { return nil }
        screen.wake(pid)
        // The tree is not built at once.
        for _ in 0..<6 {
            if let element = screen.focused(in: pid) { return element }
            pace.pause(40)
        }
        return nil
    }

    /// The address belongs to the web area the field lies in: sounder than asking a browser
    /// for its front window, which in Arc a small window is not.
    private func place(of element: ScreenElement) -> (url: String?, window: String?) {
        var url: String?, current = element
        for _ in 0..<48 {
            let role = screen.text(current, .role)
            if role == "AXWebArea", url == nil { url = screen.address(current).flatMap { $0.contains("://") ? $0 : nil } }
            if role == "AXWindow" { return (url, screen.text(current, .title)) }
            guard let parent = screen.parent(current) else { break }
            current = parent
        }
        return (url, nil)
    }

    private func field(_ element: ScreenElement) -> FillField {
        let role = screen.text(element, .role), subrole = screen.text(element, .subrole)
        let label = String(joined(element, [.title, .description, .placeholder, .roleDescription]).prefix(120))
        // Whether it is a field at all comes before its caption: a web area is captioned with the page's title.
        let isTypable = Self.isTypable(role, subrole), cells = isTypable ? codeCells(element).count : 0
        let kind: FieldKind = if !isTypable { .unknown }
            else if cells > 0 { .totp }
            else if CardSlot(captions: captions(element)) != nil { .card }
            else if subrole == Self.secureField || FieldWords.any(FieldWords.password, in: label) { .password }
            else if FieldWords.any(FieldWords.code, in: label) { .totp }
            else if FieldWords.any(FieldWords.login, in: label) { .username }
            else { .text }
        return FillField(kind: kind, role: subrole.isEmpty ? role : "\(role)/\(subrole)", label: label, cells: cells)
    }

    // MARK: fields around the focus

    private func joined(_ element: ScreenElement, _ attributes: [ScreenText]) -> String {
        attributes.map { screen.text(element, $0) }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func captions(_ element: ScreenElement) -> String { joined(element, [.title, .description, .placeholder, .domID]) }

    /// In the order of the tree. With `lists`, drop-down lists count too: a card's month is often one.
    private func fields(under element: ScreenElement, depth: Int, lists: Bool = false) -> [ScreenElement] {
        screen.children(element).flatMap { child in
            let role = screen.text(child, .role)
            if Self.isTypable(role, screen.text(child, .subrole)) || (lists && role == "AXPopUpButton") { return [child] }
            return depth > 0 ? fields(under: child, depth: depth - 1, lists: lists) : []
        }
    }

    /// Top to bottom, left to right.
    private func sorted(_ elements: [ScreenElement]) -> [Field] {
        elements.map { (screen.origin($0) ?? .zero, $0) }.sorted { ($0.0.y, $0.0.x) < ($1.0.y, $1.0.x) }.map { _, element in
            Field(element: element, role: screen.text(element, .role), subrole: screen.text(element, .subrole), captions: captions(element))
        }
    }

    /// The payment form, grown one container at a time until there is a number with a code or a date,
    /// or the page runs out. The depth reaches into frames: Stripe keeps each field in one of its own.
    func cardForm(in pid: pid_t) -> [Field] {
        guard var current = screen.focused(in: pid) else { return [] }
        var found: [Field] = []
        for _ in 0..<12 {
            guard let parent = screen.parent(current), screen.text(parent, .role) != "AXWindow" else { break }
            found = sorted(fields(under: parent, depth: 10, lists: true))
            let slots = found.compactMap(\.slot)
            let hasMore = slots.contains { switch $0 { case .code, .expiry, .month: true; default: false } }
            if slots.contains(.number), hasMore { break }
            current = parent
        }
        return found
    }

    /// The login form around the focus. Deliberately narrow, the nearest container with more than
    /// one field: further out lies some other form's password.
    func login(in pid: pid_t) -> (user: ScreenElement, password: ScreenElement, pair: LoginPair)? {
        guard let focused = screen.focused(in: pid) else { return nil }
        var current = focused
        for _ in 0..<8 {
            guard let parent = screen.parent(current), screen.text(parent, .role) != "AXWindow" else { return nil }
            let elements = fields(under: parent, depth: 6)
            current = parent
            guard elements.count >= 2 else { continue }
            let group = sorted(elements)
            // A search box says so in its subrole too: as its own role it is never taken for a login.
            let slots = group.map {
                LoginProof.Slot(role: $0.subrole == "AXSearchField" ? $0.subrole : $0.role, secure: $0.isSecure, captions: $0.captions, focused: $0.element == focused)
            }
            guard let proof = LoginProof(slots) else { return nil }
            let label = group[proof.user].captions.components(separatedBy: " · ").first ?? ""
            return (group[proof.user].element, group[proof.password].element, LoginPair(label: label, named: proof.named))
        }
        return nil
    }

    /// The row of one-character boxes a code is asked for in, left to right. Known by its shape, since
    /// such boxes rarely have captions: 4 to 8 fields of one role and size, narrow, on one line.
    func codeCells(_ focused: ScreenElement) -> [ScreenElement] {
        let role = screen.text(focused, .role)
        var current = focused
        for _ in 0..<4 {
            guard let parent = screen.parent(current) else { break }
            current = parent
            let fields = fields(under: parent, depth: 3)
            guard fields.count >= 2 else { continue }
            guard (4...8).contains(fields.count), fields.contains(focused) else { return [] }
            var boxes: [(element: ScreenElement, frame: CGRect)] = []
            for field in fields {
                guard screen.text(field, .role) == role, let origin = screen.origin(field), let size = screen.size(field) else { return [] }
                boxes.append((field, CGRect(origin: origin, size: size)))
            }
            let first = boxes[0].frame
            let alike = boxes.allSatisfy { _, box in
                box.width <= 90 && abs(box.width - first.width) <= 4 && abs(box.height - first.height) <= 4 && abs(box.minY - first.minY) <= first.height / 2
            }
            return alike ? boxes.sorted { $0.frame.minX < $1.frame.minX }.map(\.element) : []
        }
        return []
    }
}
#endif

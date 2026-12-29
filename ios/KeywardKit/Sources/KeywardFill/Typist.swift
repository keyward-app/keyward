#if os(macOS)
/// Types one fill into the application it was meant for, and stops as soon as it is not in front.
struct Typist {
    let screen: any FillScreen
    let keyboard: any FillKeyboard
    let pace: any FillPace
    let log: FillLog
    let target: FillContext

    private var reader: ScreenReader { ScreenReader(screen: screen, pace: pace) }

    func run(_ values: FillValues, submit: Bool) throws(FillError) {
        keyboard.setSecure(true)
        defer { keyboard.setSecure(false) }
        log("secure input: \(keyboard.isSecure ? "on" : "could not be switched on")")
        screen.activate(target.pid)
        pace.pause(200)
        if let title = target.window, !title.isEmpty {
            // In Arc a small window does not become key by itself when the focus comes back.
            let isRaised = screen.windows(of: target.pid).first { screen.text($0, .title) == title }.map(screen.raise) ?? false
            log("the window: \(isRaised ? "raised" : "not found, typing into the key one")")
            pace.pause(120)
        }
        try waitForTarget()
        switch values.content {
        case .login(let user, let password): try login(user, password)
        case .text(let text): try replace(with: text)
        case .code(let code): if try !cells(code) { try replace(with: code) }
        case .card(let card): try fill(card)
        }
        guard submit else { return }
        pace.pause(40)
        try stayInFront()
        try keyboard.pressReturn()
    }

    // MARK: is it still the place

    /// The focus may take a moment to come back, so a mismatch is looked at again before it counts.
    private func waitForTarget() throws(FillError) {
        for attempt in 0..<6 {
            if attempt > 0 { pace.pause(100) }
            if let app = screen.front(), app.pid == target.pid, target.isStill(reader.context(of: app, withLogin: false)) { return }
        }
        log("the application, the page or the field in front is another one")
        throw .targetChanged
    }

    private func stayInFront() throws(FillError) {
        guard screen.front()?.pid == target.pid else {
            log("stopped: another application came to the front")
            throw .targetChanged
        }
    }

    /// The system may say no and still move the focus, so then it is looked at.
    private func focus(_ element: ScreenElement, _ milliseconds: Int) -> Bool {
        let agreed = screen.focus(element)
        pace.pause(milliseconds)
        return agreed || screen.focused(in: target.pid) == element
    }

    // MARK: values

    /// The field may be half filled in, by the person or the browser: the new value takes its place.
    private func replace(with text: String) throws(FillError) {
        try stayInFront()
        try keyboard.selectAll()
        try keyboard.type(text)
    }

    /// Each value into its own field of the form, found again: a Tab between them leads wherever the page likes.
    private func login(_ user: String, _ password: String) throws(FillError) {
        guard let form = reader.login(in: target.pid) else {
            log("the login form is gone; nothing typed")
            throw .noLoginForm
        }
        for (element, value) in [(form.user, user), (form.password, password)] where !value.isEmpty {
            guard focus(element, 60) else {
                log("a field of the login form would not take the focus")
                throw .targetChanged
            }
            try replace(with: value)
            pace.pause(40)
        }
    }

    /// One character per box, the focus given to each: whether the page moves on by itself does not
    /// matter. False when the row is gone or not as long as the code.
    private func cells(_ code: String) throws(FillError) -> Bool {
        guard target.field?.cells ?? 0 > 0, let focused = screen.focused(in: target.pid) else { return false }
        let boxes = reader.codeCells(focused)
        guard boxes.count == code.count else {
            log("code: \(boxes.count) boxes do not fit it, typing as one field")
            return false
        }
        for (box, character) in zip(boxes, code) {
            if !focus(box, 30) { log("code: a box would not take the focus") }
            try stayInFront()
            try keyboard.selectAll()
            try keyboard.press(character)
            pace.pause(40)
        }
        log("code: typed into \(boxes.count) boxes")
        return true
    }

    // MARK: cards

    private func fill(_ card: CardValues) throws(FillError) {
        let fields = reader.cardForm(in: target.pid).compactMap { field in field.slot.map { (field, $0) } }
        guard !fields.isEmpty else {
            log("card: no form around the field, the number alone")
            return try replace(with: card.number)
        }
        var typed = 0
        for (field, slot) in fields {
            guard let value = card.value(for: slot), !value.isEmpty else {
                log("card: \(slot) is on the form but not on the item")
                continue
            }
            if field.role == "AXPopUpButton" {
                log("card: \(slot) from a list: \(try choose(slot, value, card, in: field.element) ? "chosen" : "nothing matched")")
            } else {
                // A field in a frame of its own takes the focus a little later.
                guard focus(field.element, 80) else {
                    log("card: \(slot) would not take the focus")
                    continue
                }
                var took = try typeMasked(value, into: field)
                // A mask that puts the slash in itself takes the digits alone.
                if !took, case .expiry = slot { took = try typeMasked(CardWords.digits(value), into: field) }
                // `2029` cut down to `20` by a field that never said it wants `29`.
                if !took, slot == .year(short: false) { took = try typeMasked(String(value.dropFirst(2)), into: field) }
                log("card: \(slot) typed, \(took ? "the field agrees" : "the field shows something else")")
            }
            typed += 1
            pace.pause(60)
        }
        // The number must not land in a lone field for the code.
        if typed == 0 { throw .nothingToType }
    }

    /// Key by key, as a mask likes it. What is compared is the digits, since the field formats them its
    /// own way; one that hides what it holds is taken at its word.
    private func typeMasked(_ value: String, into field: ScreenReader.Field) throws(FillError) -> Bool {
        try stayInFront()
        try keyboard.selectAll()
        for character in value {
            try keyboard.press(character)
            pace.pause(8)
        }
        pace.pause(80)
        let digits = CardWords.digits(value)
        return digits.isEmpty || field.isSecure || CardWords.digits(screen.text(field.element, .value)) == digits
    }

    /// By typing an item's beginning, as a person would: Chromium shows a closed list's chosen item
    /// only, so the spellings are tried in turn and the value tells whether one of them hit.
    private func choose(_ slot: CardSlot, _ value: String, _ card: CardValues, in list: ScreenElement) throws(FillError) -> Bool {
        let year = Int(card.expiry?.year ?? "") ?? 0
        let spellings: [String], isChosen: (String) -> Bool
        switch slot {
        case .month: (spellings, isChosen) = (CardWords.spellings(ofMonth: value), { CardWords.month($0, is: Int(value) ?? 0) })
        case .year: (spellings, isChosen) = ([String(year), CardWords.padded(year % 100)], { CardWords.year($0, is: year) })
        default: return false
        }
        for (attempt, spelling) in spellings.enumerated() {
            // A list forgets what was typed after about a second.
            if attempt > 0 { pace.pause(1100) }
            guard focus(list, 80) else { return false }
            try stayInFront()
            for character in spelling {
                try keyboard.press(character)
                pace.pause(20)
            }
            pace.pause(120)
            if isChosen(screen.text(list, .value)) { return true }
        }
        return false
    }
}

extension CardValues {
    func value(for slot: CardSlot) -> String? {
        switch slot {
        case .number: CardWords.digits(number)
        case .code: code
        case .holder: holder
        case .expiry(let long): expiry.map { "\($0.month)/\(long ? $0.year : String($0.year.dropFirst(2)))" }
        case .month: expiry?.month
        case .year(let short): expiry.map { short ? String($0.year.dropFirst(2)) : $0.year }
        }
    }
}
#endif

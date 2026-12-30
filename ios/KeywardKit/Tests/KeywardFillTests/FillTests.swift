#if os(macOS)
import CoreGraphics
import Foundation
import Testing
@testable import KeywardFill
@testable import KeywardKit

@Suite struct FillTests {
    /// The hotkey, the person's pick, the typing.
    private func fill(_ mac: FakeMac, _ item: Item, _ mode: FillMode, submit: Bool = false, between: (FakeMac) -> Void = { _ in }) async throws {
        let engine = mac.engine()
        let context = try #require(await engine.pressed())
        between(mac)
        try await engine.fill(FillValues(item, mode), into: context, submit: submit) { mac.events.append("hide") }
    }

    private func loginForm() -> (user: Node, password: Node) { (.field("Email", y: 10), .field("Password", secure: true, y: 50)) }

    @Test func bothValuesGoEachIntoItsOwnField() async throws {
        let (user, password) = loginForm()
        user.value = "half typed"
        let mac = FakeMac([user, password], focus: password)
        try await fill(mac, item(), .both, submit: true)
        #expect(user.value == "me@example.com" && password.value == "hunter2-secret")
        #expect(mac.events == ["hide", "secure", "activate", "raise Sign in", "return", "open"])
        #expect(mac.typedInTheOpen.isEmpty && mac.secure == 0)
    }

    @Test func oneValueReplacesWhatTheFieldHeld() async throws {
        let field = Node.field("Password", secure: true)
        field.value = "old"
        try await fill(FakeMac([field]), item(), .password)
        #expect(field.value == "hunter2-secret")
    }

    @Test func bothAreRefusedOutsideALoginForm() async {
        let mac = FakeMac([.field("Search")])
        await #expect(throws: FillError.noLoginForm) { try await fill(mac, item(), .both) }
        #expect(mac.events.isEmpty)
    }

    @Test func aLoginFormGoneByTheTimeOfTypingGetsNothing() async {
        let (user, password) = loginForm()
        let mac = FakeMac([user, password])
        await #expect(throws: FillError.noLoginForm) { try await fill(mac, item(), .both) { $0.form.hold([user]) } }
        #expect(user.value.isEmpty && mac.secure == 0)
    }

    @Test func nothingIsTypedWithoutThePermission() async {
        let field = Node.field("Password", secure: true), mac = FakeMac([field])
        await #expect(throws: FillError.noAccess) { try await fill(mac, item(), .password) { $0.isGranted = false } }
        #expect(field.value.isEmpty && mac.events.isEmpty)
    }

    @Test func keywardIsNeverTheTarget() async {
        let mac = FakeMac([.field("Email")])
        for pid: pid_t in [0, 1] {
            await #expect(throws: FillError.noTarget) {
                try await mac.engine().fill(FillValues(item(), .username), into: FillContext(app: "", bundleID: "", pid: pid)) {}
            }
        }
    }

    // MARK: the target has changed

    @Test(arguments: [
        { $0.page.address = "https://evil.example.net/login" },
        { $0.page.address = "http://example.com/login" },
        { $0.page.address = nil },
        { $0.inFront = FrontApp(name: "Slack", bundleID: "com.tinyspeck", pid: 7) },
        { $0.inFront = nil },
        { $0.focusedNode = nil },
        // Another field of the same page.
        { mac in
            let comment = Node.field("Comment")
            mac.form.hold(mac.form.children + [comment])
            mac.focusedNode = comment
        },
    ] as [@Sendable (FakeMac) -> Void])
    func aChangedTargetGetsNothing(_ change: @Sendable (FakeMac) -> Void) async {
        let field = Node.field("Password", secure: true), mac = FakeMac([field])
        await #expect(throws: FillError.targetChanged) { try await fill(mac, item(), .password, submit: true, between: change) }
        #expect(field.value.isEmpty && !mac.events.contains("return") && mac.secure == 0)
    }

    @Test func aSlowSwitchIsWaitedFor() async throws {
        let field = Node.field("Password", secure: true), mac = FakeMac([field])
        let target = mac.inFront
        try await fill(mac, item(), .password) { mac in
            mac.inFront = FrontApp(name: "keyward", bundleID: "k", pid: 1)
            mac.onActivate = { $0.inFront = target }
        }
        #expect(field.value == "hunter2-secret")
    }

    @Test func switchingAwayInTheMiddleStopsTheRest() async {
        let (user, password) = loginForm(), mac = FakeMac([user, password])
        mac.beforeKey = { $0.inFront = FrontApp(name: "Slack", bundleID: "s", pid: 7) }
        await #expect(throws: FillError.targetChanged) { try await fill(mac, item(), .both, submit: true) }
        #expect(password.value.isEmpty && !mac.events.contains("return") && mac.secure == 0)
    }

    @Test func aPasswordFieldThatWillNotTakeTheFocusLeavesThePasswordUntyped() async {
        let (user, password) = loginForm(), mac = FakeMac([user, password])
        password.agreesToFocus = false
        password.takesFocus = false
        await #expect(throws: FillError.targetChanged) { try await fill(mac, item(), .both) }
        #expect(user.value == "me@example.com" && password.value.isEmpty)
    }

    // MARK: codes

    private let code = item(.login, "c", ["username": "u", "totp": "JBSWY3DPEHPK3PXP"])

    @Test func aCodeGoesBoxByBox() async throws {
        let boxes = cells(6)
        try await fill(FakeMac(boxes), code, .totp)
        #expect(boxes.allSatisfy { $0.value.count == 1 && $0.value.allSatisfy(\.isNumber) })
    }

    @Test func aCodeOfAnotherLengthGoesInAsOneText() async throws {
        let boxes = cells(4)
        boxes[0].mask = { $0 }
        try await fill(FakeMac(boxes), code, .totp)
        #expect(boxes[0].value.count == 6 && boxes[1].value.isEmpty)
    }

    @Test func anOwnFieldIsTyped() async throws {
        let field = Node.field("PIN")
        try await fill(FakeMac([field]), item(fields: [CustomField(kind: .hidden, name: "PIN", value: "4242")]), .custom("PIN"))
        #expect(field.value == "4242")
    }

    // MARK: cards

    private func cardForm(expiry: [Node]) -> (all: [Node], number: Node, code: Node, holder: Node) {
        let number = Node.field("Card number", y: 10), code = Node.field("CVC", y: 30), holder = Node.field("Name on card", y: 40)
        // Each field in a frame of its own, as Stripe has it.
        return ([number, code, holder].map { Node("AXGroup", [$0]) } + expiry, number, code, holder)
    }

    @Test func aCardFillsTheWholeForm() async throws {
        let expiry = Node.field("MM / YY", y: 20), form = cardForm(expiry: [expiry])
        try await fill(FakeMac(form.all, focus: form.number), item(.card, "c", visa), .card)
        #expect(form.number.value == "4111111111111111" && form.code.value == "987" && form.holder.value == "R C" && expiry.value == "03/29")
    }

    @Test func aMaskThatRefusesTheSlashGetsTheDigits() async throws {
        let expiry = Node.field("MM / YY", y: 20), form = cardForm(expiry: [expiry])
        expiry.mask = { $0.contains("/") ? "" : $0 }
        try await fill(FakeMac(form.all, focus: form.number), item(.card, "c", visa), .card)
        #expect(expiry.value == "0329")
    }

    @Test func aMonthIsChosenFromAListAndAYearIsCutToFit() async throws {
        let month = Node("AXPopUpButton"), year = Node.field("Expiry year", y: 20, x: 100)
        month.title = "Expiry month"
        month.origin.y = 20
        month.choices = ["January", "February", "March"]
        year.mask = { String($0.prefix(2)) }
        let form = cardForm(expiry: [month, year])
        try await fill(FakeMac(form.all, focus: form.number), item(.card, "c", visa), .card)
        #expect(month.value == "March" && year.value == "29")
    }

    @Test func withoutACardFormTheNumberGoesIntoTheField() async throws {
        let field = Node.field("Comment")
        try await fill(FakeMac([field]), item(.card, "c", visa), .card)
        #expect(field.value == "4111 1111 1111 1111")
    }

    @Test func aCardFieldThatWillNotTakeTheFocusIsPassedOver() async throws {
        let expiry = Node.field("MM / YY", y: 20), form = cardForm(expiry: [expiry])
        form.code.agreesToFocus = false
        form.code.takesFocus = false
        try await fill(FakeMac(form.all, focus: form.number), item(.card, "c", visa), .card)
        #expect(form.code.value.isEmpty && expiry.value == "03/29" && form.holder.value == "R C")
    }

    @Test func theNumberNeverGoesIntoAFieldForTheCode() async {
        let field = Node.field("CVC")
        await #expect(throws: FillError.nothingToType) { try await fill(FakeMac([field]), item(.card, "c", ["number": "4111"]), .card) }
        #expect(field.value.isEmpty)
    }

    // MARK: what is refused before anything is typed

    @Test func valuesAreRefusedWithAReason() {
        #expect(throws: FillError.excluded) { try FillValues(item(fields: [CustomField(kind: .text, name: "_A", value: "1")]), .custom("_A")) }
        #expect(throws: FillError.noSuchField) { try FillValues(item(), .custom("PIN")) }
        #expect(throws: FillError.noSuchField) { try FillValues(item(), .totp) }
        #expect(throws: FillError.noSuchField) { try FillValues(item(.login, "l", ["password": "p"]), .both) }
        #expect(throws: FillError.nothingToType) { try FillValues(item(.login, "l", ["username": "", "password": "p"]), .username) }
        #expect(throws: FillError.passwordHidden) { try FillValues(item(canViewPassword: false), .password) }
        #expect(throws: FillError.needsReprompt) { try FillValues(item(reprompt: true), .password) }
        #expect(throws: Never.self) { try FillValues(item(reprompt: true), .password, confirmed: true) }
    }

    @Test func noSecretIsInTheLogOrInADescription() async throws {
        let (user, password) = loginForm(), mac = FakeMac([user, password])
        try await fill(mac, item(), .both)
        let expiry = Node.field("MM / YY", y: 20), form = cardForm(expiry: [expiry]), shop = FakeMac(form.all, focus: form.number)
        try await fill(shop, item(.card, "c", visa), .card)
        let boxes = cells(6), site = FakeMac(boxes)
        try await fill(site, code, .totp)
        var said = (mac.log + shop.log + site.log).joined(separator: "\n")
        for values in [try FillValues(item(), .both), try FillValues(item(.card, "c", visa), .card)] {
            dump(values, to: &said)
            said += "\(values) \(String(reflecting: values))"
        }
        #expect(!mac.log.isEmpty && !shop.log.isEmpty && !site.log.isEmpty)
        for secret in ["hunter2", "me@example.com", "4111", "987", "R C", "03/29", boxes.map(\.value).joined()] { #expect(!said.contains(secret)) }
    }
}

@Test func longTextIsCutIntoEventsWithoutBreakingACharacter() {
    let text = String(repeating: "a", count: 15) + "😀" + String(repeating: "ж", count: 20)
    let parts = SystemKeyboard.chunks(text)
    #expect(parts.joined() == text)
    #expect(parts.allSatisfy { $0.utf16.count <= 16 })
}

/// The events are built and looked at; nothing is posted.
@Test func aKeystrokeCarriesNoModifiersOfTheHeldHotkey() throws {
    let events = try SystemKeyboard.events("7", key: SystemKeyboard.key(for: "7"))
    #expect(events.count == 2 && events.allSatisfy { $0.flags.isEmpty })
    #expect(events.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [26, 26])
    #expect(SystemKeyboard.key(for: "x") == 0)
}
#endif

#if os(macOS)
import Testing
@testable import KeywardDesk
@testable import KeywardFill
@testable import KeywardKit

@Suite struct FillPickerTests {
    private let mail = entry("Mail", site: "https://mail.org"), own = entry("Own", site: "https://example.com"), second = entry("Second", site: "https://example.com")
    private let code = entry("Code", .login, ["username": "me", "password": "x", "totp": "JBSWY3DPEHPK3PXP"], site: "https://example.com", fields: [CustomField(kind: .text, name: "Team", value: "A")])
    private let card = entry("Visa", .card, ["number": "4111111111111111"]), note = entry("Note", .note, [:])

    @Test func theItemsOfThePageComeFirstInTheirOrder() {
        let picker = FillPicker(context(), items: [mail, second, note, own, card])
        #expect(picker.here.map(\.id) == ["Second", "Own"] && picker.others.map(\.id) == ["Mail", "Visa"])
        #expect(picker.chosen == "Second" && picker.mode == .both)
    }

    @Test func cardsComeFirstInACardField() {
        let picker = FillPicker(context(kind: .card), items: [own, card])
        #expect(picker.chosen == "Visa" && picker.modes == [.card])
    }

    @Test func theArrowsStopAtTheEnds() {
        var picker = FillPicker(context(), items: [mail, own])
        picker.step(-1)
        #expect(picker.chosen == "Own")
        picker.step(1); picker.step(1)
        #expect(picker.chosen == "Mail")
    }

    @Test func theSearchChoosesTheFirstOfWhatIsLeft() {
        var picker = FillPicker(context(), items: [mail, own])
        picker.query = "mai"
        #expect(picker.rows.map(\.id) == ["Mail"] && picker.chosen == "Mail")
        picker.query = "nothing like it"
        #expect(picker.rows.isEmpty && picker.chosen == nil && picker.mode == nil && picker.modes.isEmpty)
        picker.step(1)
        #expect(picker.chosen == nil)
        picker.query = ""
        #expect(picker.chosen == "Own")
    }

    @Test func whatIsTypedGoesRoundAndBeginsWithWhatTheFieldAsksFor() {
        var picker = FillPicker(context(kind: .totp, isLogin: false), items: [code])
        #expect(picker.mode == .totp && picker.modes == [.username, .password, .totp, .custom("Team")])
        picker.stepMode(1)
        #expect(picker.mode == .custom("Team"))
        picker.stepMode(1)
        #expect(picker.mode == .username)
        picker.stepMode(-1)
        #expect(picker.mode == .custom("Team"))
        picker.choose(.both)
        #expect(picker.mode == .custom("Team"), "both are not offered outside a login form")
    }

    @Test func aChangeOfTheVaultKeepsTheChoice() {
        var picker = FillPicker(context(), items: [own, code])
        picker.choose("Code"); picker.choose(.password)
        picker.take([mail, own, code])
        #expect(picker.chosen == "Code" && picker.mode == .password)
        picker.take([mail, own])
        #expect(picker.chosen == "Own" && picker.mode == .both)
    }

    @Test func aStrangerIsALoginOfAnotherSiteOrOfAPageThatDoesNotSay() {
        #expect(!context().isStranger(own) && context().isStranger(mail) && context().isStranger(entry("No site")))
        #expect(!context().isStranger(card))
        #expect(!context(nil).isStranger(mail), "an application has no address")
        #expect(context(nil, bundleID: "com.apple.Safari").isStranger(own))
    }
}

private func context(kind: FieldKind, isLogin: Bool = true) -> FillContext { context("https://example.com/login", kind, isLogin: isLogin) }
#endif

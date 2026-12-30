#if os(macOS)
import Foundation
import Testing
@testable import KeywardFill
@testable import KeywardKit

@Suite struct ContextTests {
    @Test func aLoginFormInABrowser() async throws {
        let user = Node.field("Email", y: 10), password = Node.field("Password", secure: true, y: 50)
        let mac = FakeMac([password, user], focus: password, at: "https://www.example.com/login?token=t0ken")
        let seen = try #require(await mac.engine().pressed())
        #expect(seen.app == "Safari" && seen.bundleID == "com.apple.Safari" && seen.pid == FakeMac.pid && seen.window == "Sign in")
        #expect(seen.url == "https://www.example.com/login?token=t0ken" && seen.domain == "example.com")
        #expect(seen.field?.kind == .password && seen.field?.role == "AXTextField/AXSecureTextField")
        #expect(seen.field?.login == LoginPair(label: "Email", named: true))
        // An address may carry a token: the log names the domain alone.
        #expect(!mac.log.joined().contains("t0ken"))
    }

    @Test(arguments: [
        ("Password", .password), ("Пароль", .password), ("Verification code", .totp), ("Код из письма", .totp), ("Phone or email", .username),
        ("Логин", .username), ("Card number", .card), ("CVC code", .card), ("Comment", .text),
    ] as [(String, FieldKind)])
    func aFieldIsKnownByItsCaption(_ title: String, _ kind: FieldKind) async {
        #expect(await FakeMac([.field(title)]).engine().pressed()?.field?.kind == kind)
    }

    @Test func whatCannotBeTypedIntoIsNotReadByItsCaption() async {
        let web = Node("AXWebArea")
        web.title = "OpenVPN MyAccount"
        #expect(await FakeMac([web]).engine().pressed()?.field?.kind == .unknown)
    }

    @Test func aLongCaptionInAnyLanguageIsCut() async {
        let label = await FakeMac([.field(String(repeating: "ж", count: 300))]).engine().pressed()?.field?.label
        #expect(label?.count == 120)
    }

    @Test func aRowOfBoxesIsACode() async {
        let seen = await FakeMac(cells(6)).engine().pressed()
        #expect(seen?.field?.kind == .totp && seen?.field?.cells == 6)
        // Three boxes, a wide one or a crooked one are no code.
        #expect(await FakeMac(cells(3)).engine().pressed()?.field?.cells == 0)
        let wide = cells(6)
        wide[2].size.width = 200
        #expect(await FakeMac(wide).engine().pressed()?.field?.cells == 0)
        let crooked = cells(6)
        crooked[2].origin.y = 60
        #expect(await FakeMac(crooked).engine().pressed()?.field?.cells == 0)
    }

    @Test func theTabIsAskedWhenThePageDoesNotSay() async {
        let mac = FakeMac([.field("Email")], at: nil)
        mac.tab = "https://example.com/a"
        #expect(await mac.engine().pressed()?.domain == "example.com")
    }

    @Test func keywardItselfIsNoTarget() async {
        let mac = FakeMac([.field("Email")])
        mac.inFront = FrontApp(name: "keyward", bundleID: "k", pid: 1)
        #expect(await mac.engine().pressed() == nil)
    }

    @Test func nothingHappensWhereThereIsNothingToTypeInto() async {
        #expect(await FakeMac([Node("AXButton")]).engine().pressed() == nil)
        // An unfamiliar role, no field in sight, or no right to look: the person decides.
        #expect(await FakeMac([Node("AXGroup")]).engine().pressed() != nil)
        #expect(await FakeMac([]).engine().pressed() != nil)
        let blind = FakeMac([Node("AXButton")])
        blind.isGranted = false
        #expect(await blind.engine().pressed() != nil)
    }

    @Test func aHeldKeyCountsOnce() async {
        let mac = FakeMac([.field("Email")]), engine = mac.engine()
        #expect(await engine.pressed() != nil)
        mac.time += 0.5
        #expect(await engine.pressed() == nil)
        mac.time += 0.5
        #expect(await engine.pressed() != nil)
    }
}

private func context(_ url: String?, _ kind: FieldKind = .text, login: Bool = false) -> FillContext {
    FillContext(app: "A", bundleID: "a", pid: 5, url: url, field: FillField(kind: kind, role: "AXTextField", label: "", login: login ? LoginPair(label: "", named: true) : nil))
}

@Test func itemsOfTheSiteComeFirst() {
    let items = [
        item(.login, "same", sites: ["https://example.com"]), item(.login, "under", sites: ["https://login.example.com"]),
        item(.login, "other", sites: ["https://example.org"]), item(.login, "never", sites: [SavedSite("https://login.example.com", match: 5)]),
        item(.login, "gone", sites: ["https://example.com"], trashed: true), item(.note, "note"), item(.card, "card", visa),
    ]
    let found = context("https://login.example.com/a").sort(items)
    #expect(found.here.map(\.id) == ["same", "under"])
    #expect(found.others.map(\.id) == ["other", "never", "card"])
    // A page on plain http gets nothing saved for https.
    #expect(context("http://example.com").sort(items).here.isEmpty)
    // An application has no site to compare with.
    #expect(context(nil).sort(items).here.isEmpty)
    #expect(context("https://example.com", .card).sort(items).here.map(\.id) == ["card", "same"])
}

@Test func theFieldSaysWhatToType() {
    let login = item(.login, "l", ["username": "u", "password": "p", "totp": "JBSWY3DPEHPK3PXP"])
    #expect(FillMode.wanted(login, in: context(nil, .password, login: true)) == .password)
    #expect(FillMode.wanted(login, in: context(nil, .totp)) == .totp)
    #expect(FillMode.wanted(login, in: context(nil, .username, login: true)) == .both)
    #expect(FillMode.wanted(login, in: context(nil, .username)) == .username)
    #expect(FillMode.wanted(login, in: context(nil, .text, login: true)) == .both)
    #expect(FillMode.wanted(login, in: context(nil, .text)) == .username)
    #expect(FillMode.wanted(item(.card, "c", visa), in: context(nil, .password)) == .card)
    #expect(FillMode.wanted(item(.note), in: context(nil)) == nil)
}

@Test func anItemOffersWhatItHas() {
    let fields = [CustomField(kind: .text, name: "PIN", value: "1"), CustomField(kind: .hidden, name: "_AUTH CODE", value: "2"),
                  CustomField(kind: .boolean, name: "On", value: "true"), CustomField(kind: .text, name: "kw-source", value: "x")]
    #expect(FillMode.offered(by: item(fields: fields)) == [.both, .username, .password, .custom("PIN")])
    #expect(FillMode.offered(by: item(canViewPassword: false)) == [.username])
    #expect(FillMode.offered(by: item(.card, "c", visa)) == [.card])
    #expect(FillMode.offered(by: item(trashed: true)).isEmpty)
}

@Test(arguments: [("_AUTH CODE", false), ("AUTH CODE", true), ("PIN_", true), (" KW-ref", false)])
func aMarkedFieldIsNeverTyped(_ name: String, _ expected: Bool) { #expect(FillMode.mayType(custom: name) == expected) }
#endif

#if os(macOS)
import Testing
@testable import KeywardFill

@Test(arguments: [
    ("Card number · 1234 1234 1234 1234", .number), ("cardnumber", .number), ("Номер карты", .number), ("•••• •••• ••••", .number),
    ("CVC", .code), ("Security code · 3 digits", .code),
    ("Expiration date · MM / YY", .expiry(long: false)), ("MM/YYYY", .expiry(long: true)), ("ММ/ГГ", .expiry(long: false)),
    ("Expiry month · cc-exp-month", .month), ("YY", .year(short: true)), ("Expiry year", .year(short: false)),
    ("Name on card", .holder), ("Cardholder name", .holder),
    ("Email", nil), ("Comment", nil), ("Password", nil),
] as [(String, CardSlot?)])
func cardFieldsAreToldApartByTheirCaptions(_ captions: String, _ slot: CardSlot?) { #expect(CardSlot(captions: captions) == slot) }

@Test(arguments: [
    ("03", 3, true), ("3", 3, true), ("03 - March", 3, true), ("March", 3, true), ("Май", 5, true), ("12", 1, false), ("Month", 3, false), ("March", 13, false),
] as [(String, Int, Bool)])
func aListItemMeansAMonth(_ title: String, _ month: Int, _ expected: Bool) { #expect(CardWords.month(title, is: month) == expected) }

@Test(arguments: [("2029", true), ("29", true), ("2030", false), ("Year", false), ("99999999999999999999", false)])
func aListItemMeansAYear(_ title: String, _ expected: Bool) { #expect(CardWords.year(title, is: 2029) == expected) }

@Test func aMonthIsSpelledInEveryUsualWay() { #expect(CardWords.spellings(ofMonth: "03") == ["03", "3", "March"]) }

private func text(_ captions: String, _ focused: Bool) -> LoginProof.Slot { .init(role: "AXTextField", secure: false, captions: captions, focused: focused) }
private func secret(_ focused: Bool) -> LoginProof.Slot { .init(role: "AXTextField", secure: true, captions: "Password", focused: focused) }

@Test func aLoginFormIsProvenBeforeBothValuesGoIn() {
    #expect(LoginProof([text("Email", true), secret(false)]) == LoginProof(user: 0, password: 1, named: true))
    #expect(LoginProof([text("Email", false), secret(true)]) == LoginProof(user: 0, password: 1, named: true))
    #expect(LoginProof([text("", true), secret(false)]) == LoginProof(user: 0, password: 1, named: false))
    #expect(LoginProof([text("Search or filter", false), text("Username", true), secret(false)]) == LoginProof(user: 1, password: 2, named: true))
}

@Test(arguments: [
    // One field and no password: GitLab's search box.
    [text("Search or filter", true)],
    [text("Search or filter", true), text("Other", false)],
    // A search box is no login.
    [text("Search", true), secret(false)],
    // Two passwords: signing up, or changing one.
    [text("Email", true), secret(false), secret(false)],
    // Two unnamed fields: which one is the login is a guess.
    [text("", true), text("", false), secret(false)],
    // Nothing before the password to take the login.
    [secret(true), text("Email", false)],
    // The focus is elsewhere in the form.
    [text("Company", true), text("Email", false), secret(false)],
])
func anythingInDoubtIsNotALoginForm(_ fields: [LoginProof.Slot]) { #expect(LoginProof(fields) == nil) }

@Test(arguments: [
    ("https://www.github.com/login?x=1", "github.com"), ("http://user@accounts.google.com:8443/", "accounts.google.com"),
    ("about:blank", nil), ("http://localhost:3000/", nil),
] as [(String, String?)])
func theDomainComesOutOfTheAddress(_ url: String, _ domain: String?) { #expect(PageAddress.domain(url) == domain) }

@Test(arguments: [
    ("https://a.com/login", "https://a.com/login/step2#x", true), ("https://a.com:443/", "https://a.com/", true),
    ("https://a.com/", "http://a.com/", false), ("https://a.com/", "https://b.com/", false), ("https://a.com/", "https://a.com:8443/", false),
    ("https://a.com/", "https://sub.a.com/", false), ("https://a.com/", nil, false), (nil, "https://a.com/", false), (nil, nil, true),
] as [(String?, String?, Bool)])
func aPageIsTheSameWhileItsOriginIs(_ before: String?, _ now: String?, _ expected: Bool) { #expect(PageAddress.sameOrigin(before, now) == expected) }

@Test func onlyKnownBrowsersAreAskedForTheirTab() {
    #expect(PageAddress.script(for: "com.apple.Safari") == "tell application id \"com.apple.Safari\" to get URL of current tab of front window")
    #expect(PageAddress.script(for: "company.thebrowser.Browser") == "tell application id \"company.thebrowser.Browser\" to get URL of active tab of front window")
    #expect(PageAddress.script(for: "org.mozilla.firefox") == nil)
    #expect(PageAddress.script(for: "") == nil)
}
#endif

import Testing
@testable import KeywardKit

@Test(arguments: [
    ("https://github.com/login", "github.com", true),
    ("example.com", "https://login.example.com/a", true),
    ("https://www.example.com", "example.com", true),
    ("https://accounts.example.com", "example.com", false),
    ("example.com", "evil-example.com", false),
    ("example.com", "example.com.evil.net", false),
    ("com", "example.com", false),
    ("androidapp://com.example", "example.com", false),
])
func sitesMatch(_ saved: String, _ site: String, _ expected: Bool) {
    #expect(SiteMatch.matches(saved: saved, site: site) == expected)
}

@Test func aPasswordOfASecurePageIsNotForAnOpenOne() {
    #expect(!SiteMatch.matches(saved: "https://bank.com", site: "http://bank.com"))
    #expect(SiteMatch.matches(saved: "http://bank.com", site: "https://bank.com"))
    #expect(SiteMatch.matches(saved: "https://bank.com", site: "bank.com"))
}

@Test(arguments: [
    ("https://example.com", 0, "https://login.example.com/a", true),
    ("https://example.com", 1, "https://example.com/a", true),
    ("https://example.com", 1, "https://login.example.com", false),
    ("https://example.com:8443", 1, "https://example.com:8443/a", true),
    ("https://example.com:8443", 1, "https://example.com", false),
    ("https://example.com:8443", 1, "example.com", true),
    ("https://example.com", 1, "http://example.com", false),
    ("https://example.com/app", 2, "https://example.com/app/login", true),
    ("https://example.com/app", 2, "https://example.com/", false),
    ("", 2, "https://example.com", false),
    ("https://example.com/a", 3, "https://example.com/a", true),
    ("https://example.com/a", 3, "https://example.com/ab", false),
    ("^https://(a|b)\\.example\\.com/", 4, "https://B.example.com/x", true),
    ("^https://(a|b)\\.example\\.com/", 4, "https://c.example.com/x", false),
    ("(", 4, "https://example.com", false),
    ("https://example.com", 5, "https://example.com", false),
    ("https://example.com", 99, "https://example.com", false),
] as [(String, Int, String, Bool)])
func aRuleDecides(_ saved: String, _ match: Int, _ site: String, _ expected: Bool) {
    #expect(SavedSite(saved, match: match).matches(site) == expected)
}

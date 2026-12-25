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

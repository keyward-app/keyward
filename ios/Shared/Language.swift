import SwiftUI

/// The language of the interface. iOS keeps the same choice under the app in
/// Settings, so that one is the source; the copy in the shared defaults is for AutoFill.
enum Language: String {
    case system, ru, en

    private static let key = "language"
    private static let systemKey = "AppleLanguages"

    static var current: Language {
        Shared.defaults.string(forKey: key).flatMap(Language.init) ?? .system
    }

    /// At launch: takes over what was chosen in iOS Settings.
    static func adopt() {
        let own = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier!)?[systemKey] as? [String]
        let code = own?.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier }
        Shared.defaults.set((code.flatMap(Language.init) ?? .system).rawValue, forKey: key)
    }

    func use() {
        if self == .system { UserDefaults.standard.removeObject(forKey: Self.systemKey) }
        else { UserDefaults.standard.set([rawValue], forKey: Self.systemKey) }
        Shared.defaults.set(rawValue, forKey: Self.key)
    }

    private var code: String {
        self == .system ? Bundle.preferredLocalizations(from: ["en", "ru"], forPreferences: Locale.preferredLanguages).first ?? "en" : rawValue
    }

    /// Only the words change: dates and numbers stay as the region of the phone has them.
    var locale: Locale {
        var parts = Locale.Components(locale: .current)
        parts.languageComponents = Locale.Language.Components(identifier: code)
        return Locale(components: parts)
    }

    var bundle: Bundle { Bundle.main.path(forResource: code, ofType: "lproj").flatMap(Bundle.init) ?? .main }
}

extension String {
    /// `String(localized:)` follows the language iOS started the app with; this one follows the switch.
    init(spoken key: String.LocalizationValue) {
        let language = Language.current
        self.init(localized: key, bundle: language.bundle, locale: language.locale)
    }
}

private struct SpokenTitle: ViewModifier {
    let key: String.LocalizationValue
    @AppStorage("language", store: Shared.defaults) private var language = Language.system

    func body(content: Content) -> some View {
        content.navigationTitle(Text(verbatim: String(localized: key, bundle: language.bundle, locale: language.locale)))
    }
}

extension View {
    /// The navigation bar keeps a localized title in the old language after a switch.
    func spokenTitle(_ key: String.LocalizationValue) -> some View { modifier(SpokenTitle(key: key)) }
}

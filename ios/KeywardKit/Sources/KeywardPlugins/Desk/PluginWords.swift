import Foundation
import KeywardKit

/// A plugin's dictionary in one language. The words are the plugin's and come with its data.
public struct PluginWords: Sendable {
    private let dictionary: JSON
    private let plugin: String
    private let locale: Locale

    public init(_ dictionary: JSON, plugin: String, language: String) { (self.dictionary, self.plugin, locale) = (dictionary, plugin, Locale(identifier: language)) }

    /// A word nobody has is said by its key: an empty place would hide that something is there.
    public func say(_ text: PluginText) -> String {
        guard case .key(let key, let args) = text else { if case .raw(let words) = text { return words } else { return "" } }
        switch entry(key) {
        case .string(let words): return fill(words, args)
        case .object(let forms):
            let n = args["n"].int ?? 0
            return (forms[form(n)] ?? forms["other"] ?? forms["many"])?.text.map { fill($0, args) } ?? key
        default: return key
        }
    }

    /// A sentence the daemon sends as `key` or `key {json}`, as `text::render` of the core reads it; nil when the word is not here.
    /// An argument may be such a message itself: the reason of a refusal, the name of a right.
    func render(_ message: String) -> String? {
        let parts = message.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", maxSplits: 1), key = String(parts.first ?? "")
        guard !entry(key).isNull else { return nil }
        guard parts.count == 2 else { return say(.key(key)) }
        guard case .object(let args)? = try? JSON.parse(Data(parts[1].utf8)) else { return nil }
        return say(.key(key, args: .object(args.mapValues { value in value.text.map { .string(render($0) ?? $0) } ?? value })))
    }

    private func entry(_ key: String) -> JSON {
        let whole = dictionary[key]
        guard whole.isNull, key.hasPrefix(plugin + ".") else { return whole }
        return dictionary[String(key.dropFirst(plugin.count + 1))]
    }

    /// Once over the template, so that braces in what is put in stay braces.
    private func fill(_ words: String, _ args: JSON) -> String {
        guard args.isObject else { return words }
        return words.replacing(/\{(\w+)\}/) { m in
            let value = args[String(m.1)]
            return value.isNull ? String(m.0) : said(value)
        }
    }

    private func said(_ value: JSON) -> String {
        switch value {
        case .string(let s): return s
        case .int(let n): return n.formatted(.number.locale(locale).grouping(.never))
        case .double(let n): return n.formatted(.number.locale(locale))
        case .array(let list): return joined(list)
        case .object:
            if case .array(let list) = value["list"] { return joined(list) }
            return PluginText(argument: value).map(say) ?? ""
        default: return ""
        }
    }
    private func joined(_ list: [JSON]) -> String { list.map(said).formatted(.list(type: .and).locale(locale)) }

    /// The plural rules of the languages the app speaks.
    private func form(_ n: Int) -> String {
        guard locale.language.languageCode == .russian else { return n == 1 ? "one" : "other" }
        let ten = abs(n) % 10, hundred = abs(n) % 100
        if ten == 1, hundred != 11 { return "one" }
        return (2...4).contains(ten) && !(12...14).contains(hundred) ? "few" : "many"
    }
}

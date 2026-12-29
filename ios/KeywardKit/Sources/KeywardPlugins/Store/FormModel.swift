import Foundation
import KeywardKit
import Observation

/// What a field will not be sent with.
public enum FieldProblem: Hashable, Sendable {
    case notANumber
    case outOfRange(Int64, Int64)
    /// A field of a kind this app does not know: sent without it, the form could say something else than was meant.
    case unsupported
}

/// A form being filled in. Keep one for as long as its view stands; it holds what was typed, a secret too, until sent.
@MainActor @Observable public final class FormModel: CustomReflectable {
    public private(set) var form: ScreenForm
    /// Why the last sending was refused.
    public private(set) var refusal: PluginText?
    /// Only what the person changed: an untouched field follows the plugin's value when the page is asked again.
    private var typed: [String: String] = [:]
    @ObservationIgnored private let store: ScreenStore

    public init(_ form: ScreenForm, store: ScreenStore) { (self.form, self.store) = (form, store) }

    public nonisolated var customMirror: Mirror { Mirror(self, children: []) }

    public func declare(_ form: ScreenForm) { self.form = form }

    /// By the field's id. A switch is `true` or `false`, several words are joined by commas.
    public subscript(id: String) -> String {
        get { typed[id] ?? form.fields.first { $0.id == id }?.initial ?? "" }
        set {
            typed[id] = newValue
            refusal = nil
        }
    }

    public func tags(_ id: String) -> [String] { Self.words(self[id]) }
    public func addTags(_ text: String, to id: String) {
        let had = tags(id)
        self[id] = Self.words(had.joined(separator: ",") + "," + text).joined(separator: ",")
    }
    public func removeTag(_ tag: String, from id: String) { self[id] = tags(id).filter { $0 != tag }.joined(separator: ",") }
    /// The words offered that are not taken yet and hold what is being typed.
    public func offers(_ id: String, typed: String) -> [String] {
        guard case .tags(let options)? = form.fields.first(where: { $0.id == id })?.kind else { return [] }
        let taken = Set(tags(id)), q = typed.trimmingCharacters(in: .whitespaces).lowercased()
        return options.filter { !taken.contains($0) && (q.isEmpty || $0.lowercased().contains(q)) }
    }
    private static func words(_ text: String) -> [String] {
        var seen: Set<String> = []
        return text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public var problems: [String: FieldProblem] {
        Dictionary(form.fields.compactMap { f in problem(f).map { (f.id, $0) } }) { first, _ in first }
    }
    private func problem(_ field: ScreenField) -> FieldProblem? {
        switch field.kind {
        case .unsupported: return .unsupported
        case .number(let min, let max):
            let text = self[field.id].trimmingCharacters(in: .whitespaces)
            // Left empty is the plugin's to judge.
            if text.isEmpty { return nil }
            guard let n = Int64(text) else { return .notANumber }
            return (min...max).contains(n) ? nil : .outOfRange(min, max)
        default: return nil
        }
    }

    public var isBusy: Bool { store.running.contains(form.submit.action) }
    public var canSend: Bool { !isBusy && !form.submit.disabled && !form.submit.busy && problems.isEmpty }

    /// Sends what stands in the fields. The secrets are emptied as they are taken, whatever the answer.
    @discardableResult public func send(typed word: String? = nil) async -> PressResult {
        guard canSend else { return .ignored }
        if let stopped = store.gate(form.submit.action, typed: word) { return stopped }
        var values: [String: String] = [:]
        for f in form.fields {
            values[f.id] = self[f.id]
            if case .number = f.kind { values[f.id] = self[f.id].trimmingCharacters(in: .whitespaces) }
            if f.kind == .secret { typed[f.id] = nil }
        }
        refusal = nil
        let result = await store.run(form.submit.action, form: values)
        if case .refused(let why) = result { refusal = why }
        return result
    }
}

extension ScreenField {
    fileprivate var initial: String {
        if let value { return value }
        return switch kind {
        case .select(let options): options.first?.value ?? ""
        case .toggle: "false"
        default: ""
        }
    }
}

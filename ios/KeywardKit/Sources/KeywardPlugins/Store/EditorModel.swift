import Foundation
import KeywardKit
import Observation

/// A line of what would change.
public struct DiffLine: Hashable, Sendable {
    public enum Kind: Sendable { case same, add, delete }
    public let kind: Kind
    public let text: String

    /// By lines, over the longest common subsequence.
    public static func between(_ before: String, _ after: String) -> [DiffLine] {
        let a = before.components(separatedBy: "\n"), b = after.components(separatedBy: "\n")
        let (n, m) = (a.count, b.count)
        var lcs = [Int32](repeating: 0, count: (n + 1) * (m + 1))
        func at(_ i: Int, _ j: Int) -> Int { i * (m + 1) + j }
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                lcs[at(i, j)] = a[i] == b[j] ? lcs[at(i + 1, j + 1)] + 1 : max(lcs[at(i + 1, j)], lcs[at(i, j + 1)])
            }
        }
        var out: [DiffLine] = [], i = 0, j = 0
        while i < n || j < m {
            if i < n, j < m, a[i] == b[j] {
                out.append(DiffLine(kind: .same, text: a[i])); i += 1; j += 1
            } else if j == m || (i < n && lcs[at(i + 1, j)] >= lcs[at(i, j + 1)]) {
                out.append(DiffLine(kind: .delete, text: a[i])); i += 1
            } else {
                out.append(DiffLine(kind: .add, text: b[j])); j += 1
            }
        }
        return out
    }

    /// A manifest without what the server fills in and nobody wrote: status, uid, versions, timestamps.
    public static func withoutNoise(_ yaml: String) -> String {
        var out: [String] = [], skip: Int?
        for line in yaml.components(separatedBy: "\n") {
            let indent = line.prefix { $0.isWhitespace }.count, words = line.trimmingCharacters(in: .whitespaces)
            if let skip, indent > skip || words.isEmpty { continue }
            skip = nil
            let key = words.prefix { $0 != ":" }
            if (indent == 0 && key == "status") || (indent == 2 && ["uid", "resourceVersion", "generation", "creationTimestamp"].contains(key)) {
                skip = indent
                continue
            }
            out.append(line)
        }
        return out.joined(separator: "\n")
    }
}

/// Text that is checked before it is applied. Only the text that was checked can be applied.
@MainActor @Observable public final class EditorModel {
    public private(set) var node: ScreenEditor
    public var text: String { didSet { if text != oldValue { (checked, changes) = (nil, []) } } }
    /// What the plugin says would change; gone as soon as the text is touched.
    public private(set) var checked: EditorCheck?
    public private(set) var changes: [DiffLine] = []
    public private(set) var refusal: PluginText?
    public private(set) var isBusy = false
    @ObservationIgnored private let store: ScreenStore

    public init(_ node: ScreenEditor, store: ScreenStore) { (self.node, self.store, text) = (node, store, node.text) }

    /// The same text from a page asked again leaves the person's edit; another text replaces it.
    public func declare(_ node: ScreenEditor) {
        let was = self.node
        self.node = node
        if node.text != was.text { text = node.text }
    }

    public var isNew: Bool { checked != nil && checked?.before == nil }
    public var hasChanges: Bool { changes.contains { $0.kind != .same } }
    public var canCheck: Bool { !isBusy && !text.allSatisfy(\.isWhitespace) }
    public var canApply: Bool { !isBusy && checked != nil && hasChanges }

    public func check() async {
        guard canCheck else { return }
        let asked = text
        guard let reply = await run(node.check), text == asked else { return }
        guard let check: EditorCheck = try? reply.data.decoded() else { return refusal = LinkFault.unreadable("data").words }
        checked = check
        changes = DiffLine.between(DiffLine.withoutNoise(check.before ?? ""), DiffLine.withoutNoise(check.after))
    }

    public func apply() async {
        guard canApply else { return }
        if await run(node.apply) != nil { (checked, changes) = (nil, []) }
    }

    private func run(_ action: ScreenAction) async -> ScreenReply? {
        (isBusy, refusal) = (true, nil)
        defer { isBusy = false }
        switch await store.run(action.with("text", .string(text))) {
        case .done(let reply): return reply
        case .refused(let why): refusal = why; return nil
        default: return nil
        }
    }
}

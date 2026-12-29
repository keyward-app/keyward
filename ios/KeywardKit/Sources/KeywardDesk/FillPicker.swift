#if os(macOS)
import KeywardFill
import KeywardKit

/// The list of the fill panel: what is shown in it, what is chosen and what of it is typed.
public struct FillPicker: Sendable {
    public let context: FillContext
    private var items: [Item]
    /// The items of the page in front, and the others.
    public private(set) var here: [Item] = [], others: [Item] = []
    public private(set) var chosen: String?
    public private(set) var mode: FillMode?
    public var query = "" { didSet { if query != oldValue { narrow(); choose(rows.first?.id) } } }

    /// `items` in the order they are offered in.
    public init(_ context: FillContext, items: [Item]) {
        (self.context, self.items) = (context, items)
        narrow()
        choose(rows.first?.id)
    }

    public var rows: [Item] { here + others }
    public var item: Item? { rows.first { $0.id == chosen } }

    /// Both values go only into a form proven to be a login, so elsewhere they are not offered.
    public var modes: [FillMode] { item.map { FillMode.offered(by: $0).filter { $0 != .both || context.field?.login != nil } } ?? [] }

    /// The vault has changed under the open panel: what was chosen stays, if it is still there.
    public mutating func take(_ items: [Item]) {
        let (id, kept) = (chosen, mode)
        self.items = items
        narrow()
        choose(rows.contains { $0.id == id } ? id : rows.first?.id)
        if chosen == id, let kept, modes.contains(kept) { mode = kept }
    }

    /// With the item goes what the field in front asks of it.
    public mutating func choose(_ id: String?) {
        chosen = id
        mode = item.flatMap { FillMode.wanted($0, in: context) }
    }

    public mutating func choose(_ mode: FillMode) { if modes.contains(mode) { self.mode = mode } }

    /// Stops at both ends.
    public mutating func step(_ by: Int) {
        let rows = rows
        guard let at = rows.firstIndex(where: { $0.id == chosen }) else { return choose(rows.first?.id) }
        let next = min(max(at + by, 0), rows.count - 1)
        if next != at { choose(rows[next].id) }
    }

    /// Goes round.
    public mutating func stepMode(_ by: Int) {
        let modes = modes
        guard let mode, let at = modes.firstIndex(of: mode) else { return }
        self.mode = modes[(at + by + modes.count) % modes.count]
    }

    private mutating func narrow() { (here, others) = context.sort(query.isEmpty ? items : items.filter { $0.matches(query) }) }
}
#endif

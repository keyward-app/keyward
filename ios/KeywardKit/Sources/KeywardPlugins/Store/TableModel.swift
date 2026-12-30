import Foundation
import KeywardKit
import Observation

struct TableChoice: Hashable, Sendable {
    var filters: [String: String] = [:]
    var sort: String
    var descending = false
}

/// A table's filters and sort. Nothing here goes to the plugin.
@MainActor @Observable public final class TableModel {
    public private(set) var table: ScreenTable
    private var choice: TableChoice
    @ObservationIgnored private let store: ScreenStore
    private var key: String { "\(store.plugin)|\(table.id)" }

    public init(_ table: ScreenTable, store: ScreenStore) {
        (self.table, self.store) = (table, store)
        choice = store.memory.tables["\(store.plugin)|\(table.id)"] ?? TableChoice(sort: table.columns.first?.id ?? "")
    }

    public func declare(_ table: ScreenTable) { self.table = table }

    public var sort: (column: String, descending: Bool) { (choice.sort, choice.descending) }
    public func sort(by column: String) {
        choice.descending = choice.sort == column && !choice.descending
        choice.sort = column
        store.memory.tables[key] = choice
    }
    public func filter(_ facet: String) -> String? { choice.filters[facet] }
    /// `nil`: any.
    public func setFilter(_ facet: String, _ value: String?) {
        choice.filters[facet] = value
        store.memory.tables[key] = choice
    }
    public func resetFilters() {
        choice.filters = [:]
        store.memory.tables[key] = choice
    }
    public var isFiltered: Bool { !choice.filters.isEmpty }

    /// A facet's values, with how many rows carry each.
    public func values(of facet: String) -> [(value: String, count: Int)] {
        Dictionary(grouping: table.rows.compactMap { $0.facets[facet] }) { $0 }.map { ($0.key, $0.value.count) }
            .sorted { $0.0.localizedCompare($1.0) == .orderedAscending }
    }

    /// The rows let through, in order. `say` puts a text in the language of the window.
    public func rows(_ say: (PluginText) -> String) -> [ScreenTableRow] {
        let kept = table.rows.filter { row in choice.filters.allSatisfy { row.facets[$0.key] == $0.value } }
        let keyed = kept.enumerated().map { (index: $0.offset, row: $0.element, key: SortKey($0.element, choice.sort, say)) }
        return keyed.sorted {
            let order = $0.key.compare($1.key)
            if order == .orderedSame { return $0.index < $1.index }
            return (order == .orderedAscending) != choice.descending
        }.map(\.row)
    }

    private struct SortKey {
        let number: Double?
        let text: String
        init(_ row: ScreenTableRow, _ column: String, _ say: (PluginText) -> String) {
            (self.number, text) = switch row.sort[column] {
            case .int(let n)?: (Double(n), String(n))
            case .double(let n)?: (n, String(n))
            case .string(let s)?: (nil, s)
            default:
                switch row.cells[column] {
                case .text(let t)?: (nil, say(t))
                case .chip(let c)?: (nil, say(c.label))
                // The newest first.
                case .ago(let at)?: (-Double(at), String(at))
                default: (nil, "")
                }
            }
        }
        func compare(_ other: SortKey) -> ComparisonResult {
            if let a = number, let b = other.number { return a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame }
            return text.localizedCompare(other.text)
        }
    }
}

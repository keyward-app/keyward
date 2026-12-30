import KeywardDesk
import KeywardKit
import SwiftUI

extension SecurityReason {
    var icon: String {
        switch self {
        case .reused: "key"
        case .duplicates: "square.stack"
        case .expired: "creditcard"
        case .expiring: "calendar.badge.exclamationmark"
        case .old: "clock.arrow.circlepath"
        case .weak: "exclamationmark.lock"
        }
    }
}

/// On the screen of an item: why it needs a look, and the way to the items that this is about.
struct HealthRows: View {
    let item: Item
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk

    var body: some View {
        let lines = desk.safety.health?.lines(for: item.id) ?? []
        if !lines.isEmpty { Rows { ForEach(lines, id: \.reason) { row($0) } } }
    }

    @ViewBuilder private func row(_ line: SecurityLine) -> some View {
        if line.others.isEmpty { words(line) } else {
            HStack(spacing: 10) {
                Button { open(line) } label: {
                    HStack(spacing: 8) {
                        words(line)
                        Image(decorative: "chevron.right").font(.kwSmall).foregroundStyle(Theme.dim)
                    }
                }
                .accessibilityHint(line.reason == .duplicates ? Text("Show the copies") : line.reason.title.text)
                if line.reason == .duplicates, item.canEdit { Button("Merge…") { desk.merge(item.id) }.glassButton() }
            }
        }
    }

    private func words(_ line: SecurityLine) -> some View {
        HStack(spacing: 12) {
            Image(decorative: line.reason.icon).foregroundStyle(line.reason == .reused || line.reason == .expired ? Theme.rose : Theme.accent).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                line.words.text
                let names = line.others.prefix(3).compactMap { id in model.items.first { $0.id == id }?.name }
                if !names.isEmpty { Text(verbatim: names.joined(separator: ", ") + (line.others.count > 3 ? "…" : "")).font(.kwSmall).foregroundStyle(Theme.dim).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
    }

    /// One other item opens at once; several are shown in their list, with this one still open.
    private func open(_ line: SecurityLine) {
        if line.others.count == 1 { desk.item = line.others[0]; return }
        desk.section = .security(line.reason)
        desk.item = item.id
    }
}

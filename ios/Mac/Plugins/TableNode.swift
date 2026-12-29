import KeywardPlugins
import SwiftUI

/// Rows by columns where there is room for them, and one under another where there is not.
struct TableNode: View {
    let table: ScreenTable
    @State private var model: TableModel
    @State private var width: CGFloat = 0
    @Environment(ScreenStore.self) private var store
    @Environment(PluginDesk.self) private var plugins

    init(table: ScreenTable, store: ScreenStore) { (self.table, _model) = (table, State(initialValue: TableModel(table, store: store))) }

    private func say(_ text: PluginText) -> String { plugins.hub.say(text, of: store.plugin) }
    private var narrow: Bool { width < CGFloat(table.columns.count) * 96 }
    private var acts: Bool { table.rows.contains { !$0.actions.isEmpty } }

    var body: some View {
        let rows = model.rows(say)
        VStack(alignment: .leading, spacing: 10) {
            if !table.facets.isEmpty || narrow { tools }
            if rows.isEmpty {
                VStack(spacing: 10) {
                    if model.isFiltered { Text("Nothing passes the filter"); Button("Show all") { model.resetFilters() }.glassButton() }
                    else if let empty = table.empty { Say(empty) } else { Text("Nothing here") }
                }
                .foregroundStyle(Theme.dim).padding(30).frame(maxWidth: .infinity)
            } else if narrow { Rows { ForEach(rows) { stacked($0) } } } else { grid(rows) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: table) { _, now in model.declare(now) }
    }

    private var tools: some View {
        Flow {
            ForEach(table.facets) { facet in
                let chosen = model.filter(facet.id)
                menu(facet.icon, say(facet.title), chosen, on: chosen != nil) {
                    Picker(selection: Binding { model.filter(facet.id) } set: { model.setFilter(facet.id, $0) }) {
                        Text("Any").tag(String?.none)
                        ForEach(model.values(of: facet.id), id: \.value) { one in Text(verbatim: "\(one.value) · \(one.count.formatted())").tag(Optional(one.value)) }
                    } label: { Say(facet.title) }
                    .pickerStyle(.inline).labelsHidden()
                }
            }
            // The heads that sort are not there in a narrow window.
            if narrow, table.columns.contains(where: \.sortable) {
                menu("sort", String(spoken: "Order"), table.columns.first { $0.id == model.sort.column }.map { say($0.title) }, on: false) {
                    ForEach(table.columns.filter(\.sortable)) { column in Button { model.sort(by: column.id) } label: { Say(column.title) } }
                }
            }
        }
    }

    private func menu(_ icon: String, _ title: String, _ value: String?, on: Bool, @ViewBuilder _ content: () -> some View) -> some View {
        Menu(content: content) {
            HStack(spacing: 6) {
                Image(decorative: icon == "sort" ? "arrow.up.arrow.down" : PluginIcon.name(icon))
                Text(verbatim: value.map { "\(title): \($0)" } ?? title).lineLimit(1)
                Image(decorative: "chevron.down").font(.kwNote)
            }
            .font(.kwSecond).foregroundStyle(on ? Theme.mainOn : Theme.text).padding(.horizontal, 12).frame(height: 28).background(on ? Theme.main : Theme.fill, in: .capsule)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    private func grid(_ rows: [ScreenTableRow]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ForEach(table.columns) { column in
                    head(column).frame(maxWidth: .infinity, alignment: .leading)
                }
                if acts { Color.clear.frame(width: side, height: 1) }
            }
            .font(.kwSmall).foregroundStyle(Theme.dim).padding(.horizontal, 16).frame(height: 32)
            Line()
            ForEach(rows) { row in
                HStack(spacing: 12) {
                    opens(row) {
                        HStack(spacing: 12) {
                            ForEach(Array(table.columns.enumerated()), id: \.element.id) { at, column in
                                cell(row, column).fontWeight(at == 0 ? .medium : .regular).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    if acts { HStack(spacing: 0) { ForEach(Array(row.actions.enumerated()), id: \.offset) { _, button in ActionButton(button: button, inRow: true) } }.frame(width: side, alignment: .trailing) }
                }
                .padding(.horizontal, 16).frame(minHeight: 40)
                if row.id != rows.last?.id { Line().padding(.horizontal, 16) }
            }
        }
        .buttonStyle(RowButton()).background(Theme.cell).clipShape(.rect(cornerRadius: Theme.control, style: .continuous))
        .background { RoundedRectangle(cornerRadius: Theme.control, style: .continuous).fill(Theme.cell).panelShadow() }
    }

    /// Room for the most buttons a row has.
    private var side: CGFloat { CGFloat(table.rows.map(\.actions.count).max() ?? 0) * 36 }

    @ViewBuilder private func head(_ column: ScreenColumn) -> some View {
        let on = model.sort.column == column.id
        if column.sortable {
            Button { model.sort(by: column.id) } label: {
                HStack(spacing: 3) {
                    Say(column.title).lineLimit(1)
                    if on { Image(decorative: model.sort.descending ? "arrow.down" : "arrow.up").font(.kwTiny) }
                }
                .foregroundStyle(on ? Theme.text : Theme.dim)
            }
            .buttonStyle(.plain).accessibilityValue(on ? (model.sort.descending ? Text("Descending") : Text("Ascending")) : Text(verbatim: ""))
        } else { Say(column.title).lineLimit(1) }
    }

    private func stacked(_ row: ScreenTableRow) -> some View {
        HStack(alignment: .top, spacing: 8) {
            opens(row) {
                VStack(alignment: .leading, spacing: 4) {
                    if let first = table.columns.first { cell(row, first).fontWeight(.medium) }
                    Flow(spacing: 14, line: 4) {
                        ForEach(table.columns.dropFirst()) { column in
                            if let value = row.cells[column.id], value != .empty {
                                HStack(spacing: 6) {
                                    Say(column.title).font(.kwSmall).foregroundStyle(Theme.dim)
                                    cell(row, column).font(.kwSmall)
                                }
                                .frame(minHeight: 22)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(Array(row.actions.enumerated()), id: \.offset) { _, button in ActionButton(button: button, inRow: true) }
        }
    }

    @ViewBuilder private func opens(_ row: ScreenTableRow, @ViewBuilder _ label: () -> some View) -> some View {
        if let open = row.open { Button { Task { await store.press(open) } } label: { label() } } else { label() }
    }

    @ViewBuilder private func cell(_ row: ScreenTableRow, _ column: ScreenColumn) -> some View {
        switch row.cells[column.id] ?? .empty {
        case .text(let text): Say(text).font(column.mono ? .kwSmall.monospaced() : .kwSecond).lineLimit(narrow ? 3 : 1).truncationMode(.middle).help(say(text))
        case .chip(let chip): if narrow { ChipView(chip: chip).fixedSize() } else { ChipView(chip: chip) }
        case .ago(let at): Ago(at: at).font(.kwSecond).foregroundStyle(Theme.dim)
        case .empty: Text(verbatim: "—").foregroundStyle(Theme.faint).accessibilityLabel(Text("Empty"))
        case .unsupported: Image("questionmark.square.dashed").foregroundStyle(Theme.dim).help(Text("This version cannot show this part. Update keyward.")).accessibilityLabel(Text("This version cannot show this part. Update keyward."))
        }
    }
}

import SwiftUI

// `Group(subviews:)`, `Group(sections:)` and `ForEach(subviews:)` of macOS 15 over what SwiftUI has had for it since 10.15 and never named
// in public. Only the build for macOS 13 has this, and that system changes no more.

/// Some pieces of what was given, a view and a list at once.
struct LaidViews: View, RandomAccessCollection {
    typealias Element = _VariadicView_Children.Element
    nonisolated(unsafe) fileprivate let all: [Element]

    nonisolated fileprivate init(_ all: [Element]) { self.all = all }

    nonisolated var startIndex: Int { all.startIndex }
    nonisolated var endIndex: Int { all.endIndex }
    nonisolated subscript(at: Int) -> Element { all[at] }
    var body: some View { ForEach(all) { $0 } }
}

struct SectionPieces: Identifiable {
    let id: AnyHashable
    fileprivate(set) var header = LaidViews([]), content = LaidViews([]), footer = LaidViews([])
}

/// Values a view carries to whoever lays it out.
struct ContainerValues {
    fileprivate let view: LaidViews.Element

    var isBare: Bool { view[Bare.self] }
    func tag<Value: Hashable>(for _: Value.Type) -> Value? { view[Tag<Value>.self] }
}

extension LaidViews.Element {
    var containerValues: ContainerValues { ContainerValues(view: self) }
}

extension View {
    /// A row without the panel under it.
    func bare() -> some View { _trait(Bare.self, true) }

    /// The tag of the system, for its pickers, and once more where `Segments` finds it.
    func tag<Value: Hashable>(_ value: Value) -> some View { tag(value, includeOptional: true)._trait(Tag<Value>.self, value) }
}

/// One of ours and not of the system, which does not tell its pieces apart: it marks them itself. All of the app's lie in `Panels`.
struct Section<Header: View, Content: View, Footer: View>: View {
    fileprivate let header: Header
    fileprivate let content: Content
    fileprivate let footer: Footer

    var body: some View {
        mark(.start)
        header._trait(Piece.self, .header)
        content
        footer._trait(Piece.self, .footer)
        mark(.end)
    }

    private func mark(_ piece: Piece.Kind) -> some View { Color.clear.frame(width: 0, height: 0)._trait(Piece.self, piece) }
}

extension Section {
    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header, @ViewBuilder footer: () -> Footer) {
        (self.header, self.content, self.footer) = (header(), content(), footer())
    }
}

extension Section where Footer == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header) { self.init(content: content, header: header) { EmptyView() } }
}

extension Section where Header == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) { self.init(content: content, header: { EmptyView() }, footer: footer) }
}

extension Section where Header == EmptyView, Footer == EmptyView {
    init(@ViewBuilder content: () -> Content) { self.init(content: content) { EmptyView() } footer: { EmptyView() } }
}

extension Section where Header == Text, Footer == EmptyView {
    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) { self.init(content: content) { Text(title) } }
    @_disfavoredOverload init(_ title: some StringProtocol, @ViewBuilder content: () -> Content) { self.init(content: content) { Text(title) } }
}

extension Group {
    @MainActor init<Base: View, Result: View>(subviews: Base, @ViewBuilder transform: @escaping (LaidViews) -> Result) where Content == Laid<Base, Result> {
        self.init { Laid(base: subviews, transform: transform) }
    }

    @MainActor init<Base: View, Result: View>(sections: Base, @ViewBuilder transform: @escaping ([SectionPieces]) -> Result) where Content == Laid<Base, Result> {
        self.init { Laid(base: sections) { transform(split($0)) } }
    }
}

extension ForEach {
    @MainActor init<Base: View, Row: View>(subviews: Base, @ViewBuilder content: @escaping (LaidViews.Element) -> Row)
        where Data == Range<Int>, ID == Int, Content == Laid<Base, ForEach<[LaidViews.Element], LaidViews.Element.ID, Row>> {
        self.init(0..<1, id: \.self) { _ in Laid(base: subviews) { ForEach<[LaidViews.Element], LaidViews.Element.ID, Row>($0.all, content: content) } }
    }
}

struct Laid<Base: View, Result: View>: View {
    let base: Base
    let transform: (LaidViews) -> Result

    var body: some View { _VariadicView.Tree(Root(transform: transform)) { base } }

    private struct Root: _VariadicView_MultiViewRoot {
        let transform: (LaidViews) -> Result
        func body(children: _VariadicView.Children) -> some View { transform(LaidViews(Array(children))) }
    }
}

/// What lies between two sections is a section of its own, as with the system's.
@MainActor private func split(_ views: LaidViews) -> [SectionPieces] {
    var (out, header, rows, footer) = ([SectionPieces](), [LaidViews.Element](), [LaidViews.Element](), [LaidViews.Element]())
    var start: AnyHashable?
    func close() {
        defer { (start, header, rows, footer) = (nil, [], [], []) }
        guard let id = start ?? rows.first.map({ AnyHashable($0.id) }) else { return }
        out.append(SectionPieces(id: id, header: LaidViews(header), content: LaidViews(rows), footer: LaidViews(footer)))
    }
    for view in views {
        switch view[Piece.self] {
        case .start: close(); start = view.id
        case .end: close()
        case .header: header.append(view)
        case .footer: footer.append(view)
        case .row: rows.append(view)
        }
    }
    close()
    return out
}

private struct Piece: _ViewTraitKey {
    enum Kind { case row, start, header, footer, end }
    static var defaultValue: Kind { .row }
}

private struct Bare: _ViewTraitKey { static var defaultValue: Bool { false } }
private struct Tag<Value: Hashable>: _ViewTraitKey { static var defaultValue: Value? { nil } }

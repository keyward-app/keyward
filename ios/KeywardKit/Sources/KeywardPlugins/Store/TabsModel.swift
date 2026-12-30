import KeywardKit
import Observation

/// One row of tabs on the screen: which is on, and the body of one that is loaded when shown.
@MainActor @Observable public final class TabsModel {
    public private(set) var node: ScreenTabs
    public private(set) var on: String
    /// Why the tab's body could not be read; said over what still stands.
    public private(set) var refusal: PluginText?
    private var loaded: (tab: String, body: [ScreenNode])?

    @ObservationIgnored private let store: ScreenStore
    @ObservationIgnored private var poll: Poll?
    @ObservationIgnored private var shown = false

    public init(_ node: ScreenTabs, store: ScreenStore) {
        self.node = node
        self.store = store
        on = Self.first(node, store)
        poll = store.makePoll { [weak self] in await self?.ask() }
        store.add(self)
    }

    /// The tab the plugin names, else the one the person had on last, else the first.
    private static func first(_ node: ScreenTabs, _ store: ScreenStore) -> String {
        let known = Set(node.tabs.map(\.id))
        return [node.on, store.memory.tabs["\(store.plugin)|\(node.id)"]].compactMap { $0 }.first(where: known.contains) ?? node.tabs.first?.id ?? ""
    }

    public var tab: ScreenTab? { node.tabs.first { $0.id == on } ?? node.tabs.first }

    /// What the tab shows; `nil` while its body is awaited (or was refused, see `refusal`).
    public var body: [ScreenNode]? {
        guard let tab, tab.load != nil else { return tab?.body ?? [] }
        return loaded?.tab == tab.id ? loaded?.body : nil
    }

    public func pick(_ id: String) {
        guard id != on, node.tabs.contains(where: { $0.id == id }) else { return }
        on = id
        store.memory.tabs["\(store.plugin)|\(node.id)"] = id
        (loaded, refusal) = (nil, nil)
        load()
    }

    /// The same tabs from a page asked again. The person's tab stays, unless the plugin now names another.
    public func declare(_ node: ScreenTabs) {
        let was = self.node, before = tab
        self.node = node
        if node.id != was.id || node.on != was.on { on = Self.first(node, store) }
        if tab?.id != before?.id { (loaded, refusal) = (nil, nil) }
        if tab?.id != before?.id || tab?.load != before?.load || tab?.refreshMs != before?.refreshMs { load() }
    }

    public func appear() {
        guard !shown else { return }
        shown = true
        load()
    }
    public func disappear() {
        shown = false
        poll?.stop()
        (loaded, refusal) = (nil, nil)
    }

    func load() { if shown, tab?.load != nil { poll?.start() } else { poll?.stop() } }
    func wake() { poll?.wake() }

    private func ask() async -> Duration? {
        guard let tab, let load = tab.load else { return nil }
        do {
            let reply = try await store.screens.act(load.op, payload: load.payload, fill: load.fill)
            guard !Task.isCancelled else { return nil }
            store.apply(reply.withoutRefresh)
            // The reply may have led elsewhere.
            guard !Task.isCancelled else { return nil }
            guard let body: TabBody = try? reply.data.decoded() else { throw LinkFault.unreadable("data.body") }
            (loaded, refusal) = ((tab.id, body.body), nil)
        } catch {
            guard !Task.isCancelled else { return nil }
            refusal = error.words
        }
        return tab.refreshMs.flatMap(ScreenStore.every)
    }
}

extension ScreenReply {
    /// A tab's own load asking for everything again would ask for itself without end.
    fileprivate var withoutRefresh: ScreenReply {
        var reply = self
        reply.refresh = false
        return reply
    }
}

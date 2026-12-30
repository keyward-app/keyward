import Foundation
import KeywardKit
import Observation

/// What a screen asks of the window around it.
public enum ScreenEvent: Hashable, Sendable {
    /// The route is another place's: step there and open it.
    case step(place: String, route: String)
    /// Step to this vault item. The vault may not have it: that is for the window to say.
    case item(String)
    case toast(PluginText)
    /// An action was refused.
    case refused(PluginText)
    /// The plugin's places, read again after an action changed something.
    case places(PluginPlaces)
}

/// What came of a press.
public enum PressResult: Hashable, Sendable {
    /// Press again within `ScreenStore.armedFor`.
    case armed
    /// This word is to be typed first.
    case needsWord(String)
    case done(ScreenReply)
    case refused(PluginText)
    /// The button is off, or its action is still under way.
    case ignored
}

/// What outlives a screen while the session lasts: the tab a person had on, a table's filters and sort. One for the
/// window; forget it when the vault locks.
@MainActor public final class ScreenMemory {
    var tabs: [String: String] = [:]
    var tables: [String: TableChoice] = [:]
    public init() {}
    public func forget() { (tabs, tables) = ([:], [:]) }
}

extension Error {
    /// A failure in words. A decoding's own words quote what it read, so they are not used.
    var words: PluginText {
        switch self {
        case let e as PluginRefusal: e.text
        case let e as LinkFault: e.text
        case let e as RoadFault: e.text
        case let e as PlacesFault: .raw(e.description)
        default: .raw(localizedDescription)
        }
    }
}

/// One open screen of a plugin over one of its places: the page of its route, the drawer and the dialogue over it.
/// Without UI: the views read it, and tell it when they are shown, hidden and pressed.
@MainActor @Observable public final class ScreenStore {
    public nonisolated static let armedFor = Duration.seconds(3)
    /// The least a screen is asked again after, whatever it asks.
    public nonisolated static let leastRefresh = Duration.milliseconds(500)
    public typealias Wait = @MainActor @Sendable (Duration) async throws -> Void

    public let plugin: String
    /// The place it stands over, by the plugin's id.
    public let place: String
    public private(set) var places: PluginPlaces
    /// `nil`: the place's own page stands, and a drawer or a dialogue may be over it (a verb's answer).
    public private(set) var route: String?
    /// The last page given. It stays through a refusal, and while the page of the next route is awaited.
    public private(set) var page: ScreenPage?
    /// The route `page` is of.
    public private(set) var pageRoute: String?
    /// Why the page could not be read; said over what still stands.
    public private(set) var refusal: PluginText?
    public private(set) var drawer: ScreenPage?
    public private(set) var dialog: ScreenPage?
    /// Moves when a reply asks for the screen again.
    public private(set) var epoch = 0
    public private(set) var armed: ScreenAction?
    public private(set) var running: Set<ScreenAction> = []
    /// False while the window is hidden or covered: nothing is asked by the clock.
    public var isActive = true { didSet { if isActive, !oldValue { wake() } } }

    @ObservationIgnored public var onEvent: (ScreenEvent) -> Void = { _ in }
    @ObservationIgnored let screens: any PluginScreens
    @ObservationIgnored let memory: ScreenMemory
    @ObservationIgnored private let wait: Wait
    @ObservationIgnored private var poll: Poll?
    @ObservationIgnored private var shown = false
    /// One stay on one route. What an action started in an earlier stay would open is dropped.
    @ObservationIgnored private var visit = 0
    @ObservationIgnored private var refreshEvery: Duration?
    @ObservationIgnored private var arming: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var tabs = NSHashTable<TabsModel>.weakObjects()

    /// Without a `route`: the place's own screen where it is direct, else none until `open`.
    public init(plugin: String, place: String, places: PluginPlaces, route: String? = nil, screens: any PluginScreens,
                memory: ScreenMemory, wait: @escaping Wait = { try await Task.sleep(for: $0) }) {
        (self.plugin, self.place, self.places, self.screens, self.memory, self.wait) = (plugin, place, places, screens, memory, wait)
        self.route = route ?? Self.own(place, in: places)
    }

    // MARK: Shown and left

    /// The screen is shown: its page is asked for.
    public func appear() {
        guard !shown else { return }
        shown = true
        load()
    }

    /// The person stepped elsewhere. The route is kept, to come back to; what was shown over and in it is not, and
    /// answers still on their way are dropped.
    public func disappear() {
        shown = false
        visit += 1
        poll?.stop()
        (page, pageRoute, refusal, drawer, dialog, refreshEvery) = (nil, nil, nil, nil, nil, nil)
        disarm()
    }

    public var isWaiting: Bool { route != nil && page == nil && refusal == nil }

    // MARK: Routes

    private static func own(_ place: String, in places: PluginPlaces) -> String? {
        places.all.first { $0.id == place && $0.direct }?.screen
    }
    /// The screen the place opens at once, with no page before it.
    private var own: String? { Self.own(place, in: places) }
    /// Its own screen stands, so there is nothing to close it back to.
    public var isDirect: Bool { own != nil && route == own }

    public func open(_ route: String) {
        guard route != self.route else { return }
        go(to: route)
    }

    private func go(to route: String?) {
        self.route = route
        drawer = nil
        visit += 1
        refreshEvery = nil
        disarm()
        load()
    }

    public func closeDrawer() { drawer = nil }
    public func closeDialog() { dialog = nil }
    /// Closes the screen: to the place's page, or to its own screen where it is direct.
    public func close() { if !isDirect { go(to: own) } }

    /// Closes the topmost: the dialogue, then the drawer, then the screen. False when there was nothing to close.
    @discardableResult public func closeTop() -> Bool {
        if dialog != nil { dialog = nil }
        else if drawer != nil { drawer = nil }
        else if route == nil || isDirect { return false }
        else { close() }
        return true
    }

    /// The places as the plugin declares them now. A direct place whose own route changed comes back to it.
    public func declare(_ places: PluginPlaces) {
        let was = own
        self.places = places
        if own != was, route != own { go(to: own) }
    }

    // MARK: Asking

    /// Asks again: the page and the tabs shown.
    public func refresh() {
        epoch += 1
        load()
        tabs.allObjects.forEach { $0.load() }
    }

    private func load() {
        guard shown, let route else {
            poll?.stop()
            (page, pageRoute, refusal) = (nil, nil, nil)
            return
        }
        let poll = self.poll ?? makePoll { [weak self] in await self?.ask() }
        self.poll = poll
        if pageRoute != route { refusal = nil }
        poll.start()
    }

    private func ask() async -> Duration? {
        guard let route else { return nil }
        do {
            let page = try await screens.view(route)
            guard !Task.isCancelled else { return nil }
            (self.page, pageRoute, refusal) = (page, route, nil)
            refreshEvery = page.refreshMs.flatMap(Self.every)
        } catch {
            guard !Task.isCancelled else { return nil }
            refusal = error.words
        }
        // A screen that asks to be asked again goes on being asked through a refusal.
        return refreshEvery
    }

    static func every(_ ms: UInt64) -> Duration? { ms == 0 ? nil : max(leastRefresh, .milliseconds(Int64(clamping: ms))) }

    func makePoll(_ ask: @escaping @MainActor () async -> Duration?) -> Poll {
        Poll(isActive: { [weak self] in self?.isActive ?? false }, wait: wait, ask: ask)
    }

    private func wake() {
        poll?.wake()
        tabs.allObjects.forEach { $0.wake() }
    }

    func add(_ model: TabsModel) { tabs.add(model) }

    // MARK: Doing

    /// A button was pressed. `typed`: the word typed beside it, where its action asks for one.
    @discardableResult public func press(_ button: ScreenButton, typed: String? = nil) async -> PressResult {
        guard !button.disabled, !button.busy else { return .ignored }
        return await press(button.action, typed: typed)
    }

    /// A row, a crumb or a verb was pressed.
    @discardableResult public func press(_ action: ScreenAction, typed: String? = nil) async -> PressResult {
        if let stopped = gate(action, typed: typed) { return stopped }
        return await run(action)
    }

    /// Another value was picked in a `select`.
    @discardableResult public func choose(_ value: String, in select: ScreenSelect) async -> PressResult {
        guard value != select.value else { return .ignored }
        return await press(select.action.with("value", .string(value)))
    }

    /// An operation whose answer the caller reads and whose refusal is the caller's: a terminal's. Keystrokes go in the
    /// order of the calls only when each waits for the one before.
    public func call(_ op: String, payload: JSON, lane: Lane) async throws -> ScreenReply {
        try await screens.act(op, payload: payload, lane: lane)
    }

    /// What stands between a press and its action, if anything.
    func gate(_ action: ScreenAction, typed: String?) -> PressResult? {
        if running.contains(action) { return .ignored }
        if let word = action.confirm {
            guard typed == word else { return .needsWord(word) }
        } else if action.twice, armed != action {
            arm(action)
            return .armed
        }
        disarm()
        return nil
    }

    func run(_ action: ScreenAction, form: [String: String]? = nil) async -> PressResult {
        running.insert(action)
        defer { running.remove(action) }
        let visit = visit
        do {
            let reply = try await screens.act(action.op, payload: action.payload, form: form, fill: action.fill)
            apply(reply, here: visit == self.visit)
            return .done(reply)
        } catch {
            onEvent(.refused(error.words))
            return .refused(error.words)
        }
    }

    /// Does what a reply says. When the screen it was asked from was left, only what is not about that screen is done:
    /// the toast, and the places read again.
    func apply(_ reply: ScreenReply, here: Bool = true) {
        if here {
            var stepped = false
            if let go = reply.go {
                if let other = places.screens[go], other != place {
                    stepped = true
                    (drawer, dialog) = (nil, nil)
                    onEvent(.step(place: other, route: go))
                } else if go == route {
                    drawer = nil
                } else {
                    self.go(to: go)
                }
            }
            if !stepped {
                if let page = reply.drawer { drawer = page }
                if reply.closeDrawer { drawer = nil }
                if let page = reply.dialog { dialog = page }
                if reply.closeDialog { dialog = nil }
            }
            if reply.refresh { refresh() }
        }
        if reply.refresh { readPlaces() }
        if here, let item = reply.item { onEvent(.item(item)) }
        if let toast = reply.toast { onEvent(.toast(toast)) }
    }

    private func readPlaces() {
        reading?.cancel()
        reading = Task {
            do {
                let places = try await screens.places()
                try places.check()
                guard !Task.isCancelled else { return }
                declare(places)
                onEvent(.places(places))
            } catch {
                if !Task.isCancelled { onEvent(.refused(error.words)) }
            }
        }
    }

    private func arm(_ action: ScreenAction) {
        arming?.cancel()
        armed = action
        arming = Task { [weak self, wait] in
            try? await wait(Self.armedFor)
            if !Task.isCancelled { self?.armed = nil }
        }
    }
    private func disarm() {
        arming?.cancel()
        armed = nil
    }
}

extension ScreenAction {
    /// The same action with one more thing in its payload.
    func with(_ key: String, _ value: JSON) -> ScreenAction {
        var payload = payload
        payload[key] = value
        return ScreenAction(op: op, payload: payload, confirm: confirm, twice: twice, fill: fill)
    }
}

/// Asks, and asks again after the answer: a slow plugin is never asked twice at once. Asks nothing while the window is
/// hidden, and at once when it is back and the time has passed.
@MainActor final class Poll {
    private let isActive: @MainActor () -> Bool
    private let wait: ScreenStore.Wait
    /// Gives how long to wait before the next ask, `nil` for never.
    private let ask: @MainActor () async -> Duration?
    private var task: Task<Void, Never>?
    private var parked = false

    init(isActive: @escaping @MainActor () -> Bool, wait: @escaping ScreenStore.Wait, ask: @escaping @MainActor () async -> Duration?) {
        (self.isActive, self.wait, self.ask) = (isActive, wait, ask)
    }

    func start() {
        stop()
        guard isActive() else { return parked = true }
        task = Task { [weak self, ask, wait] in
            while let pause = await ask(), !Task.isCancelled, (try? await wait(pause)) != nil, !Task.isCancelled {
                guard let self else { return }
                guard isActive() else { return parked = true }
            }
        }
    }
    func stop() {
        task?.cancel()
        parked = false
    }
    func wake() { if parked { start() } }
}

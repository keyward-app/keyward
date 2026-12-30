import KeywardKit
import Observation

/// Everything the window knows of the plugins: the daemon's state, the places of those turned on, their words and open screens.
@MainActor @Observable public final class PluginHub {
    public private(set) var state = PluginsState.unknown
    public private(set) var places: [String: PluginPlaces] = [:]
    /// Why the places of a plugin could not be read; what was read before stands.
    public private(set) var refusals: [String: PluginText] = [:]
    /// Why the daemon did not do what was asked of it.
    public private(set) var refusal: PluginText?
    public private(set) var isBusy = false
    /// What a screen asks of the window: a step, an item, a toast.
    @ObservationIgnored public var onEvent: (String, ScreenEvent) -> Void = { _, _ in }

    private var words: [String: PluginWords] = [:]
    @ObservationIgnored private let source: any PluginSource
    @ObservationIgnored private let wait: ScreenStore.Wait
    @ObservationIgnored private let own: @MainActor (AppWord) -> String
    @ObservationIgnored private var language: String
    @ObservationIgnored private var memory = ScreenMemory()
    @ObservationIgnored private var screens: [String: any PluginScreens] = [:]
    @ObservationIgnored private var stores: [String: ScreenStore] = [:]
    @ObservationIgnored private var reading: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var listening: Task<Void, Never>?

    public init(source: any PluginSource, language: String, wait: @escaping ScreenStore.Wait = { try await Task.sleep(for: $0) }, own: @escaping @MainActor (AppWord) -> String = { $0.rawValue }) {
        (self.source, self.language, self.own, self.wait) = (source, language, own, wait)
    }

    public var plugins: [PluginInfo] { if case .ready(let all) = state { all } else { [] } }
    public func plugin(_ id: String) -> PluginInfo? { plugins.first { $0.id == id } }

    public func start() {
        guard listening == nil else { return }
        listening = Task { [weak self, source] in for await state in await source.states { self?.take(state) } }
    }

    /// The vault of this app was closed: nothing of it stays here either.
    public func stop() {
        listening?.cancel()
        listening = nil
        take(.unknown)
        words = [:]
    }

    private func take(_ state: PluginsState) {
        if !self.state.isLike(state) { refusal = nil }
        self.state = state
        let on = Set(plugins.filter(\.isEnabled).map(\.id))
        for id in Set(reading.keys).union(places.keys).subtracting(on) { forget(id) }
        if on.isEmpty { memory.forget() }
        for id in on where reading[id] == nil { read(id) }
        // Those turned off are spoken of too, and a daemon that is locked refuses in its own words.
        let known: [String] = switch state {
        case .unknown, .absent, .tooOld, .notTrusted: []
        default: [""] + plugins.map(\.id)
        }
        let missing = known.filter { words[$0] == nil && !on.contains($0) }, language = language
        if !missing.isEmpty { Task { for id in missing { await speak(language, of: id) } } }
    }

    private func forget(_ id: String) {
        reading.removeValue(forKey: id)?.cancel()
        (places[id], refusals[id], words[id], screens[id]) = (nil, nil, nil, nil)
        for (key, store) in stores where store.plugin == id {
            store.disappear()
            stores[key] = nil
        }
    }

    /// The places are asked for again for as long as the plugin is on: at its own pace, or after a refusal every half a minute.
    private func read(_ id: String) {
        reading[id] = Task { [weak self, source, wait] in
            while !Task.isCancelled {
                var pause: Duration? = .seconds(30)
                do {
                    let road = try await source.screens(of: id)
                    if self?.words[id] == nil, let language = self?.language { await self?.speak(language, of: id) }
                    let places = try await road.places()
                    try places.check()
                    guard !Task.isCancelled, let self else { return }
                    (screens[id], refusals[id]) = (road, nil)
                    declare(places, of: id)
                    pause = places.refreshMs.flatMap(ScreenStore.every)
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.refusals[id] = error.words
                }
                guard let pause, (try? await wait(pause)) != nil else { return }
            }
        }
    }

    private func declare(_ places: PluginPlaces, of id: String) {
        if self.places[id] != places { self.places[id] = places }
        for store in stores.values where store.plugin == id { store.declare(places) }
    }

    /// Asks for the places at once.
    public func refresh(_ id: String) {
        guard reading[id] != nil else { return }
        reading[id]?.cancel()
        read(id)
    }

    // MARK: Words

    public func say(_ text: PluginText, of plugin: String) -> String {
        if case .key(let key, _) = text, let word = AppWord(rawValue: key) { return own(word) }
        return (words[plugin] ?? words[""] ?? PluginWords(.null, plugin: plugin, language: language)).say(text)
    }

    /// A message of the queue: nothing in it tells whose it is, so whoever has the word says it.
    public func render(_ message: String) -> String {
        for id in words.keys.sorted() { if let said = words[id]?.render(message) { return said } }
        return message
    }

    public func speak(_ language: String) async {
        self.language = language
        for id in words.keys { await speak(language, of: id) }
    }
    private func speak(_ language: String, of id: String) async {
        guard let dictionary = try? await source.words(of: id, language: language), !Task.isCancelled, self.language == language else { return }
        words[id] = PluginWords(dictionary, plugin: id, language: language)
    }

    // MARK: Screens

    /// The screen of a place. One for as long as the plugin is on, so that a way back finds it where it was left.
    public func store(_ plugin: String, _ place: String) -> ScreenStore? {
        guard let places = places[plugin], let road = screens[plugin], places.place(place) != nil else { return nil }
        let key = "\(plugin)|\(place)"
        if let store = stores[key] { return store }
        let store = ScreenStore(plugin: plugin, place: place, places: places, screens: road, memory: memory, wait: wait)
        store.onEvent = { [weak self] event in
            if case .places(let places) = event { self?.declare(places, of: plugin) }
            self?.onEvent(plugin, event)
        }
        stores[key] = store
        return store
    }

    // MARK: Asking the daemon

    public func unlock(by means: PluginUnlock) async { await ask { try await $0.unlock(by: means) } }
    public func switchAccount() async { await ask { try await $0.switchAccount() } }
    /// Turning it on is agreeing to what it asks for, and to no more than was shown.
    public func enable(_ plugin: PluginInfo) async { await ask { try await $0.enable(plugin.id, agreed: plugin.permissions) } }

    /// Asked for from a menu, so a refusal is given back and not left for a screen that has no place for it.
    public func disable(_ id: String) async -> PluginText? {
        guard !isBusy else { return nil }
        isBusy = true
        defer { isBusy = false }
        do { try await source.disable(id) } catch { return error.words }
        return nil
    }

    private func ask(_ work: (any PluginSource) async throws -> Void) async {
        guard !isBusy else { return }
        (isBusy, refusal) = (true, nil)
        defer { isBusy = false }
        do { try await work(source) } catch { refusal = error.words }
    }
}

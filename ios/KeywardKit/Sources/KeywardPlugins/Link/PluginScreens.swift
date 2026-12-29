import KeywardKit

/// What a screen asks of its plugin. `SealedScreens` in the app, a fake in tests.
public protocol PluginScreens: Sendable {
    func view(_ route: String) async throws -> ScreenPage
    func act(_ op: String, payload: JSON, form: [String: String]?, fill: ScreenFill?, lane: Lane) async throws -> ScreenReply
    func places() async throws -> PluginPlaces
}

extension PluginScreens {
    public func act(_ op: String, payload: JSON = .null, form: [String: String]? = nil, fill: ScreenFill? = nil, lane: Lane = .input) async throws -> ScreenReply {
        try await act(op, payload: payload, form: form, fill: fill, lane: lane)
    }
}

/// One plugin's screens over a sealed link, made when first needed and made anew when the plugin forgot it (the vault
/// was locked meanwhile).
public actor SealedScreens: PluginScreens {
    private let road: any PluginRoad
    private var link: Task<SealedLink, any Error>?

    public init(road: any PluginRoad) { self.road = road }

    public func view(_ route: String) async throws -> ScreenPage {
        try await ask(["kind": "view", "route": .string(route)], again: true)
    }
    public func places() async throws -> PluginPlaces { try await ask(["kind": "places"], again: true) }

    public func act(_ op: String, payload: JSON, form: [String: String]?, fill: ScreenFill?, lane: Lane) async throws -> ScreenReply {
        let form = form.map { JSON.object($0.mapValues(JSON.string)) } ?? .null
        if let fill {
            // The daemon puts the fields into the payload, so it must be able to read it: the plain road.
            var filled = payload
            if !form.isNull { filled["form"] = form }
            let answer: JSON
            do { answer = try await road.call(op, filled.isNull ? [:] : filled, fill: fill) } catch { throw Self.lost(filled: error) ? LinkFault.uncertain : error }
            do { return try answer.decoded() } catch { throw LinkFault.unreadable(place(of: error)) }
        }
        return try await ask(["kind": "act", "op": .string(op), "payload": payload, "form": form], lane: lane, again: false)
    }

    /// Drops the keys. The next request makes a new link.
    public func close() async {
        let old = link
        link = nil
        try? await old?.value.close()
    }

    /// `again`: asking twice is harmless. An action is asked twice only when the first surely was not carried out; where
    /// that is not known it ends as `LinkFault.uncertain`.
    private func ask<T: Decodable & Sendable>(_ request: JSON, lane: Lane = .input, again: Bool) async throws -> T {
        var first = true
        while true {
            let current = link ?? Task { [road] in try await SealedLink.open(over: road) }
            link = current
            let sealed: SealedLink
            do { sealed = try await current.value } catch {
                // No link, so nothing was asked over it yet.
                forget(current)
                guard first, !(error is PluginRefusal) else { throw error }
                first = false
                continue
            }
            do {
                return try await sealed.request(lane, request)
            } catch let refusal as PluginRefusal {
                // Said inside the link: it stays.
                throw refusal
            } catch let fault as LinkFault where fault != .closed && fault != .broken {
                throw fault
            } catch {
                forget(current)
                let cause = (error as? SealedLink.Interrupted)?.cause ?? error
                switch Self.fate(of: cause) {
                case .refused: throw cause
                case .notRun where first: break
                case .unknown where first && again: break
                case .notRun: throw cause
                case .unknown: throw again ? cause : LinkFault.uncertain
                }
                first = false
            }
        }
    }

    /// What became of a request that brought no sealed answer.
    private enum Fate { case notRun, refused, unknown }

    /// The daemon's refusals before it gives a request to the plugin. Any other word in the clear may have come after the
    /// work was done: the plugin fell silent, died, or lost the link (`err.linkGone`) when the vault was locked under it.
    private static let refusals: Set = ["err.pluginDisabled", "err.noSuchPlugin", "err.pluginProtocolOld", "err.peerMacNotAllowed", "err.peerNotKeyward"]

    private static func fate(of cause: any Error) -> Fate {
        switch cause {
        case LinkFault.closed, RoadFault.notSent: .notRun
        case let refusal as PluginRefusal where refusal.code == "err.linkNotOpened": .notRun
        case let refusal as PluginRefusal where refusals.contains(refusal.code): .refused
        default: .unknown
        }
    }

    /// On the plain road the plugin's own refusals come in the clear too, and they are answers.
    private static func lost(filled error: any Error) -> Bool {
        switch error {
        case RoadFault.lost: true
        case let refusal as PluginRefusal: ["err.pluginSilent", "err.pluginGone", "err.pluginStoppedAnswering"].contains(refusal.code)
        default: false
        }
    }

    /// Only the link that failed: another request may have made a new one already.
    private func forget(_ failed: Task<SealedLink, any Error>) { if link == failed { link = nil } }
}

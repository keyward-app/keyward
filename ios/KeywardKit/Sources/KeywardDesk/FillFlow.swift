#if os(macOS)
import KeywardFill
import KeywardKit

/// One fill from the press of the key to its end. It decides; the app shows, asks and types.
public struct FillFlow: Sendable {
    public struct Pick: Equatable, Sendable {
        public let itemID: String
        public let name: String
        public let mode: FillMode
        /// It asks for the master password.
        public let isGuarded: Bool
    }

    public enum Vault: Sendable { case signedOut, locked, open }

    public enum Phase: Equatable, Sendable {
        case idle
        /// The panel is there, and first of all asks for this.
        case noAccess, signedOut, locked
        case picking
        /// The item is of another site: asked once more.
        case stranger(Pick)
        case password(Pick)
        /// `hidden`: the panel is gone and the keys go to the other application.
        case typing(Pick, hidden: Bool)
    }

    public enum Effect: Equatable, Sendable {
        case none
        case type(Pick, confirmed: Bool)
        /// The panel is gone, so it has to be said somewhere else.
        case tell(FillError, Pick)
    }

    public private(set) var phase = Phase.idle
    public private(set) var context: FillContext?
    /// Why the last try was refused, for the panel that is still there.
    public private(set) var failure: FillError?

    public init() {}

    public var isShown: Bool {
        switch phase {
        case .idle, .typing(_, hidden: true): false
        default: true
        }
    }

    private var isTyping: Bool { if case .typing = phase { true } else { false } }

    /// True when there is something to show. A press that means nothing leaves everything as it was.
    public mutating func pressed(_ context: FillContext?, vault: Vault, hasAccess: Bool) -> Bool {
        guard let context, !isTyping else { return false }
        self.context = context
        failure = nil
        phase = hasAccess ? Self.start(vault) : .noAccess
        return true
    }

    /// The vault was opened, or closed under the open panel.
    public mutating func vaultChanged(_ vault: Vault) {
        switch phase {
        case .idle, .noAccess, .typing: return
        case .picking, .stranger, .password: if vault == .open { return }
        case .locked, .signedOut: break
        }
        failure = nil
        phase = Self.start(vault)
    }

    private static func start(_ vault: Vault) -> Phase {
        switch vault {
        case .signedOut: .signedOut
        case .locked: .locked
        case .open: .picking
        }
    }

    public mutating func pick(_ item: Item, _ mode: FillMode) -> Effect {
        guard phase == .picking, let context else { return .none }
        failure = nil
        let pick = Pick(itemID: item.id, name: item.name, mode: mode, isGuarded: item.needsReprompt)
        guard !context.isStranger(item) else {
            phase = .stranger(pick)
            return .none
        }
        return go(on: pick)
    }

    public mutating func strangerConfirmed() -> Effect {
        guard case .stranger(let pick) = phase else { return .none }
        return go(on: pick)
    }

    private mutating func go(on pick: Pick) -> Effect {
        phase = pick.isGuarded ? .password(pick) : .typing(pick, hidden: false)
        return pick.isGuarded ? .none : .type(pick, confirmed: false)
    }

    public mutating func passwordAccepted() -> Effect {
        guard case .password(let pick) = phase else { return .none }
        phase = .typing(pick, hidden: false)
        return .type(pick, confirmed: true)
    }

    /// Escape: from a question to the list, from the list away.
    public mutating func back() {
        switch phase {
        case .stranger, .password: phase = .picking
        case .typing: break
        default: close()
        }
    }

    /// The person would not confirm: back to the list, with nothing to say about it.
    public mutating func declined() { if case .typing(_, hidden: false) = phase { phase = .picking } }

    /// The person went elsewhere. What is being typed goes on, or stops by itself.
    public mutating func close() {
        guard !isTyping else { return }
        phase = .idle
        failure = nil
    }

    public mutating func hidden() { if case .typing(let pick, _) = phase { phase = .typing(pick, hidden: true) } }

    public mutating func finished(_ error: FillError?) -> Effect {
        guard case .typing(let pick, let hidden) = phase else { return .none }
        guard let error else { phase = .idle; return .none }
        if hidden { phase = .idle; return .tell(error, pick) }
        switch error {
        case .noAccess: phase = .noAccess
        case .needsReprompt: phase = .password(pick)
        default: (phase, failure) = (.picking, error)
        }
        return .none
    }
}
#endif

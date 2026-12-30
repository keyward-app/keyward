import CryptoKit
import Foundation

/// The rules of `Vault.secretRule` of every account of this Mac, sealed with their keys. It belongs to no slot, so a rule
/// outlives signing out and whatever happens to the files of an account. Nothing here ever stops a vault: what goes wrong is a doubt.
public struct RuleBook: Sendable {
    /// Data in a place that can fail.
    public struct Place: Sendable {
        let get: @Sendable () throws -> Data?
        let set: @Sendable (Data) throws -> Void

        public init(get: @escaping @Sendable () throws -> Data?, set: @escaping @Sendable (Data) throws -> Void) { (self.get, self.set) = (get, set) }
    }

    enum Found: Equatable { case never, sealed(Data), unknown }

    private struct Page: Codable {
        var rules: [String: Data] = [:]
        /// Whose rules were in it before is not known, from then on.
        var isLost = false
    }

    private let list: Place, witness: Place
    /// Several vaults write into the one list.
    private static let lock = NSLock()

    /// `list` may lie where anybody erases it with one command: `witness`, kept elsewhere, knows what was in it.
    public init(list: Place, witness: Place) { (self.list, self.witness) = (list, witness) }

    func find(_ account: String) -> Found {
        Self.lock.withLock {
            guard let page = try? read() else { return .unknown }
            return page.rules[Self.name(account)].map(Found.sealed) ?? (page.isLost ? .unknown : .never)
        }
    }

    /// Without an answer from both places nothing is written: a passing failure must not become a loss.
    func keep(_ sealed: Data, of account: String) {
        Self.lock.withLock {
            guard var page = try? read() else { return }
            page.rules[Self.name(account)] = sealed
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            guard let data = try? encoder.encode(page) else { return }
            // The list first: one without its witness is lost, but a first one that is nowhere would be "never set".
            try? list.set(data)
            try? witness.set(Data(SHA256.hash(data: data)))
        }
    }

    private func read() throws -> Page {
        let data = try list.get(), known = try witness.get()
        if data == nil, known == nil { return Page() }
        guard let data, known == Data(SHA256.hash(data: data)), let page = try? JSONDecoder().decode(Page.self, from: data) else { return Page(isLost: true) }
        return page
    }

    /// Names neither the person nor the server.
    private static func name(_ account: String) -> String { SHA256.hash(data: Data(account.lowercased().utf8)).map { String(format: "%02x", $0) }.joined() }
}

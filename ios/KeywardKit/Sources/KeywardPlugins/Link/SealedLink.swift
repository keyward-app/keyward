import CryptoKit
import Foundation
import KeywardKit

/// The daemon's road to one plugin. It carries an operation and its answer; what it throws is the daemon's or the
/// plugin's word said in the clear. With a `fill` the daemon reads the named fields, behind the person's finger, into
/// the payload.
public protocol PluginRoad: Sendable {
    func call(_ op: String, _ payload: JSON, fill: ScreenFill?) async throws -> JSON
}

/// Why the road itself did not carry a request there and back.
public enum RoadFault: Error, Hashable, Sendable {
    /// Nothing of it reached the daemon: it surely was not carried out.
    case notSent(PluginText)
    /// It was sent and no answer came: it may have been carried out.
    case lost(PluginText)

    public var text: PluginText {
        switch self {
        case .notSent(let text), .lost(let text): text
        }
    }
}

/// A link's two lanes: a long wait for output does not hold the keystrokes behind it.
public enum Lane: String, Codable, CodingKeyRepresentable, Sendable { case input, output }

/// A refusal in the plugin's words: a code of its dictionary, `err.x {"args"}`, or a sentence.
public struct PluginRefusal: Error, Hashable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }

    /// The other way round: a refusal known as a text.
    public init(_ text: PluginText) {
        switch text {
        case .raw(let words): message = words
        case .key(let key, let args): message = args.isNull ? key : key + " " + ((try? args.data()).map { String(decoding: $0, as: UTF8.self) } ?? "")
        }
    }

    /// The code alone, or the sentence's first word.
    public var code: String { String(message.prefix { $0 != " " }) }

    /// The code and its arguments as a text to look up, or the sentence as it is.
    public var text: PluginText {
        let words = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let m = words.wholeMatch(of: /(?s)(err\.[A-Za-z0-9]+)(?: (\{.*\}))?/) else { return .raw(words) }
        guard let json = m.2 else { return .key(String(m.1)) }
        guard let args = try? JSONDecoder().decode(JSON.self, from: Data(json.utf8)), args.isObject else { return .raw(words) }
        return .key(String(m.1), args: args)
    }
}

/// Why a link is of no use. Says nothing of what was carried.
public enum LinkFault: Error, Hashable, Sendable {
    /// It had ended before the request was sent.
    case closed
    /// A key or an answer that does not open. The request may have been carried out.
    case broken
    /// The answer opened and is not what was asked for; where, as a path of keys.
    case unreadable(String)
    /// An action was sent and its answer is lost: whether it was carried out is not known, and it was not sent again.
    /// Read the screen anew and let the person decide.
    case uncertain

    public var text: PluginText {
        switch self {
        case .closed, .broken: .key("err.channelFailed")
        case .unreadable: .key("err.answerUnreadable")
        case .uncertain: .key("err.actionUncertain")
        }
    }
}

/// One lane's keys and the number of its next exchange: `crates/ui/src/link.rs`, the page's half.
struct LaneKeys: CustomReflectable {
    private static let salt = Data("keyward terminal v1".utf8)

    let lane: Lane
    let toPlugin: SymmetricKey
    let toPage: SymmetricKey
    private var counter: UInt64 = 0

    var customMirror: Mirror { Mirror(self, children: ["lane": lane]) }
    private var name: Data { Data(lane.rawValue.utf8) }
    private var nonce: Data { Data(count: 4) + withUnsafeBytes(of: counter.bigEndian) { Data($0) } }

    static func pair(page: P256.KeyAgreement.PrivateKey, plugin: Data) throws -> [Lane: LaneKeys] {
        guard let theirs = try? P256.KeyAgreement.PublicKey(x963Representation: plugin), let shared = try? page.sharedSecretFromKeyAgreement(with: theirs)
        else { throw LinkFault.broken }
        let ends = page.publicKey.x963Representation + plugin
        func key(_ way: String, _ lane: Lane) -> SymmetricKey {
            shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: Data("\(way) \(lane.rawValue)".utf8) + ends, outputByteCount: 32)
        }
        func keys(_ lane: Lane) -> LaneKeys { LaneKeys(lane: lane, toPlugin: key("page to plugin", lane), toPage: key("plugin to page", lane)) }
        return [.input: keys(.input), .output: keys(.output)]
    }

    private init(lane: Lane, toPlugin: SymmetricKey, toPage: SymmetricKey) {
        (self.lane, self.toPlugin, self.toPage) = (lane, toPlugin, toPage)
    }

    /// Seals the next request. One number seals one request: after a failure the link is not used again.
    func seal(_ plain: Data) throws -> String {
        guard let nonce = try? AES.GCM.Nonce(data: nonce), let box = try? AES.GCM.seal(plain, using: toPlugin, nonce: nonce, authenticating: name)
        else { throw LinkFault.broken }
        return (box.ciphertext + box.tag).base64EncodedString()
    }

    /// Opens the answer to it, and steps to the next number.
    mutating func open(_ sealed: String) throws -> Data {
        guard let bytes = Data(base64Encoded: sealed), let box = try? AES.GCM.SealedBox(combined: nonce + bytes),
              let plain = try? AES.GCM.open(box, using: toPage, authenticating: name)
        else { throw LinkFault.broken }
        counter += 1
        return plain
    }
}

/// A sealed link with one plugin: the daemon in between carries only ciphertext. Anything but the plugin's own refusal
/// ends it and drops its keys.
public actor SealedLink {
    /// A failure of the road itself, apart from what the plugin said inside the link.
    struct Interrupted: Error { let cause: any Error }

    private let road: any PluginRoad
    private let id: String
    private var lanes: [Lane: LaneKeys]
    private var last: [Lane: Task<Void, Never>] = [:]

    private init(road: any PluginRoad, id: String, lanes: [Lane: LaneKeys]) {
        (self.road, self.id, self.lanes) = (road, id, lanes)
    }

    public static func open(over road: any PluginRoad) async throws -> SealedLink {
        let page = P256.KeyAgreement.PrivateKey()
        let answer = try await road.call("ui_link", ["public": .string(page.publicKey.x963Representation.base64EncodedString())], fill: nil)
        guard let id = answer["link"].text, let plugin = answer["public"].text.flatMap({ Data(base64Encoded: $0) }) else { throw LinkFault.broken }
        return SealedLink(road: road, id: id, lanes: try LaneKeys.pair(page: page, plugin: plugin))
    }

    public var isClosed: Bool { lanes.isEmpty }
    public func close() { lanes = [:] }

    /// One request, after the answers to those before it on its lane. Once sent it is seen through even if the one who
    /// asked has gone: an answer left unread would put the lane out of step.
    public func request<T: Decodable & Sendable>(_ lane: Lane, _ body: JSON, as _: T.Type = T.self) async throws -> T {
        let before = last[lane]
        let task = Task { () throws -> T in
            await before?.value
            return try await exchange(lane, body)
        }
        last[lane] = Task { _ = await task.result }
        return try await task.value
    }

    private func exchange<T: Decodable>(_ lane: Lane, _ body: JSON) async throws -> T {
        guard let keys = lanes[lane] else { throw LinkFault.closed }
        var plain = try body.data()
        defer { plain.resetBytes(in: plain.indices) }
        let answer: JSON
        do {
            answer = try await road.call("ui", ["link": .string(id), "lane": .string(lane.rawValue), "sealed": .string(keys.seal(plain))], fill: nil)
        } catch {
            close()
            throw Interrupted(cause: error)
        }
        // Closed while it was on its way: there is nothing left to open it with.
        guard lanes[lane] != nil else { throw LinkFault.broken }
        var opened: Data
        do { opened = try lanes[lane]!.open(answer["sealed"].text ?? "") } catch { close(); throw error }
        defer { opened.resetBytes(in: opened.indices) }
        let decoder = JSONDecoder()
        if let refused = try? decoder.decode(Refused.self, from: opened) { throw PluginRefusal(refused.error) }
        // The error of a decoding quotes what it read: only the place is passed on.
        do { return try decoder.decode(T.self, from: opened) } catch { throw LinkFault.unreadable(place(of: error)) }
    }

    private struct Refused: Decodable { let error: String }
}

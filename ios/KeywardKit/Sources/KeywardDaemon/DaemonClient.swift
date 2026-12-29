#if os(macOS)
import Foundation
import KeywardKit
import KeywardPlugins

/// Why a call to the daemon came to nothing.
public enum DaemonFault: Error, Hashable, Sendable {
    /// Nobody holds its socket.
    case absent
    /// Whoever holds it does not carry this program's certificate, or this build has no role of its own: it is unsigned,
    /// signed under another identifier or open to a debugger.
    case notTrusted
    /// Our daemon, but one from before the Mac app.
    case tooOld
    /// The channel broke; `sent`: the daemon may have the request.
    case channel(sent: Bool)
    case timeout(sent: Bool)
    /// The daemon's or the plugin's word: a key of the dictionary with its values.
    case refused(PluginRefusal)
    /// An answer of another shape than expected.
    case unreadable

    public var text: PluginText {
        switch self {
        case .absent: .key("err.daemonAbsent")
        case .notTrusted: .key("err.daemonNotOurs")
        case .tooOld: .key("err.daemonTooOld")
        case .channel: .key("err.channelFailed")
        case .timeout: .key("err.daemonSilent")
        case .refused(let refusal): refusal.text
        case .unreadable: .key("err.answerUnreadable")
        }
    }
}

/// One request to the daemon and its answer. Throws `DaemonFault`. `DaemonClient` in the app, a fake in tests.
public protocol DaemonCalling: Sendable {
    func call(_ request: JSON) async throws -> JSON
}

/// The real daemon, through `crates/daemon-ffi`: the signature, the handshake and the channel are the Rust client's.
public struct DaemonClient: DaemonCalling {
    /// The library blocks its thread, a terminal's read for fifteen seconds and a finger for longer. Threads of its own,
    /// so that neither the main one nor Swift's few are held.
    private static let queue = DispatchQueue(label: "app.keyward.mac.daemon", qos: .userInitiated, attributes: .concurrent)

    public init() {}

    /// Seen through once begun, whatever becomes of the task that asked.
    public func call(_ request: JSON) async throws -> JSON {
        var body = try request.data()
        defer { body.wipe() }
        var answer = try await Self.exchange(body)
        defer { answer.wipe() }
        do { return try JSON.parse(answer) } catch { throw DaemonFault.unreadable }
    }

    /// For whoever is on a thread of their own already.
    static func now(_ request: JSON) throws -> JSON { try JSON.parse(blocking(request.data())) }

    private static func exchange(_ body: Data) async throws -> Data {
        try await withCheckedThrowingContinuation { done in
            queue.async { done.resume(with: Result { try blocking(body) }) }
        }
    }

    private static func blocking(_ body: Data) throws -> Data {
        do {
            let answer = try KeywardDaemon.call(request: body)
            var bytes = Data(count: Int(answer.size()))
            guard copyAnswer(answer: answer, into: &bytes) else { throw DaemonFault.unreadable }
            return bytes
        } catch let e as DaemonError {
            throw DaemonFault(e)
        }
    }
}

extension DaemonFault {
    init(_ e: DaemonError) {
        self = switch e {
        case .Absent: .absent
        case .NotOurs: .notTrusted
        case .TooOld: .tooOld
        case .Channel(let sent): .channel(sent: sent)
        case .Timeout(let sent): .timeout(sent: sent)
        case .Refused(let reason): .refused(PluginRefusal(reason))
        }
    }
}

private extension Data {
    mutating func wipe() { resetBytes(in: indices) }
}
#endif

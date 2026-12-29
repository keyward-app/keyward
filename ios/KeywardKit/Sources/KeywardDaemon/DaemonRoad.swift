#if os(macOS)
import Foundation
import KeywardKit
import KeywardPlugins

/// The daemon's road to one plugin, for `SealedScreens`. Once shut it carries nothing more, so a screen that outlived the
/// lock cannot make itself a new link.
final class DaemonRoad: PluginRoad, @unchecked Sendable {
    private let plugin: String
    private let daemon: any DaemonCalling
    /// Told when the daemon itself did not answer: the session looks at it anew.
    private let failed: @Sendable () -> Void
    private let lock = NSLock()
    private var isShut = false

    init(plugin: String, daemon: any DaemonCalling, failed: @escaping @Sendable () -> Void = {}) {
        (self.plugin, self.daemon, self.failed) = (plugin, daemon, failed)
    }

    func shut() { lock.withLock { isShut = true } }

    func call(_ op: String, _ payload: JSON, fill: ScreenFill?) async throws -> JSON {
        guard !lock.withLock({ isShut }) else { throw RoadFault.notSent(.key("err.vaultLocked")) }
        var request: JSON = ["op": "plugin", "plugin": .string(plugin), "action": .string(op), "payload": payload]
        if let fill {
            request["op"] = "plugin_with_fields"
            request["entry_id"] = .string(fill.entryID)
            request["fields"] = .array(fill.fields.map(JSON.string))
            request["into"] = .string(fill.into)
        }
        do {
            let answer = try await daemon.call(request)
            guard answer["result"] == "plugin" else { throw DaemonFault.unreadable }
            return answer["payload"]
        } catch let fault as DaemonFault {
            if case .refused(let refusal) = fault { throw refusal }
            failed()
            switch fault {
            case .channel(sent: true), .timeout(sent: true), .unreadable: throw RoadFault.lost(fault.text)
            default: throw RoadFault.notSent(fault.text)
            }
        }
    }
}
#endif

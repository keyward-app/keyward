#if os(macOS)
import KeywardKit
import KeywardPlugins
import Testing
@testable import KeywardDaemon

private actor Scripted: DaemonCalling {
    let answer: JSON
    private(set) var asked: [JSON] = []
    init(_ answer: JSON) { self.answer = answer }
    func call(_ request: JSON) async throws -> JSON { asked.append(request); return answer }
}

@Suite struct DaemonAdminTests {
    @Test func whatIsInstalledIsTheMarkOfWhatWasShown() async throws {
        let card: JSON = ["result": "plugin", "payload": ["id": "x", "title": "X", "version": "2", "seen": "m4rk", "permissions": ["network"], "added_permissions": ["network"], "installed_version": "1", "replaces": true, "publisher": "p", "fingerprint": ["a", "b"]]]
        let daemon = Scripted(card), admin = DaemonAdmin(daemon)
        let look = try await admin.look(at: "/a/x.zip")
        #expect(look.replaces && look.installed == "1" && look.plugin.added == [.network] && look.words == ["a", "b"])
        #expect(look.plugin.isUnverified, "a card that is silent about it is not taken for signed")
        try await admin.install(look)
        #expect(await daemon.asked == [["op": "plugin_look", "from": "/a/x.zip"], ["op": "plugin_put", "seen": "m4rk"]])
    }

    @Test func aChangeSaysWhatThePersonWasLookingAt() async throws {
        let daemon = Scripted(["result": "plugin_sources", "sources": ["https://a", "https://b"]]), admin = DaemonAdmin(daemon)
        #expect(try await admin.setSources(["https://a", "https://b"], was: ["https://a"]) == ["https://a", "https://b"])
        try await admin.trust("p", words: ["a", "b"])
        #expect(await daemon.asked == [["op": "plugin_sources", "set": ["https://a", "https://b"], "was": ["https://a"]], ["op": "plugin_trust", "publisher": "p", "trust": true, "words": ["a", "b"]]])
    }

    @Test func rulesAreReadAndWrittenAsTheDaemonWritesThem() async throws {
        let daemon = Scripted(["result": "settings", "settings": ["ssh_outlives_lock": true, "lock_timeout": ["kind": "minutes", "minutes": 15], "clipboard_clear_seconds": 30]])
        let admin = DaemonAdmin(daemon), rules = try await admin.rules()
        #expect(rules.sshOutlivesLock && rules.lock == .minutes(15) && rules.clipboardSeconds == 30)
        _ = try await admin.set(.lock(.never))
        _ = try await admin.set(.sshOutlivesLock(false))
        #expect(await daemon.asked.dropFirst() == [["op": "set_rule", "rule": ["name": "lock_timeout", "value": ["kind": "never"]]], ["op": "set_rule", "rule": ["name": "ssh_outlives_lock", "value": false]]])
    }

    @Test func anAnswerOfAnotherShapeIsNoEmptyList() async {
        let admin = DaemonAdmin(Scripted(["result": "done"]))
        await #expect(throws: DaemonFault.unreadable) { _ = try await admin.offers(refresh: false) }
        await #expect(throws: DaemonFault.unreadable) { _ = try await admin.browsers() }
        await #expect(throws: DaemonFault.unreadable) { _ = try await admin.rules() }
    }
}
#endif

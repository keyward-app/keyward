import Foundation
import KeywardKit
import Testing
@testable import KeywardPlugins

@MainActor private func settle() async {
    for _ in 0..<300 { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(20))
}

/// A shell that answers when the test says so, and remembers what it was asked, in order.
@MainActor private final class Shell {
    struct Call { let op: String, payload: JSON, lane: Lane }
    var calls: [Call] = []
    private var reads: [CheckedContinuation<ScreenReply, any Error>] = []
    private var writes: [CheckedContinuation<Void, Never>] = []
    private var opening: CheckedContinuation<Void, Never>?
    var holdsWrites = false, holdsOpen = false

    func call(_ op: String, _ payload: JSON, _ lane: Lane) async throws -> ScreenReply {
        calls.append(Call(op: op, payload: payload, lane: lane))
        switch op {
        case "open":
            if holdsOpen { await withCheckedContinuation { opening = $0 } }
            return try JSON(parsing: #"{"data":{"stream":"s1"}}"#).read()
        case "read": return try await withCheckedThrowingContinuation { reads.append($0) }
        case "write":
            if holdsWrites { await withCheckedContinuation { writes.append($0) } }
            fallthrough
        default: return try JSON(parsing: "{}").read()
        }
    }
    func opened() { opening?.resume(); opening = nil }
    func wrote() { let all = writes; writes = []; all.forEach { $0.resume() } }
    func say(_ state: String, _ data: String = "", cursor: Int = 0, more: String = "") async throws {
        let reply: ScreenReply = try JSON(parsing: #"{"data":{"state":"\#(state)","data":"\#(Data(data.utf8).base64EncodedString())","cursor":{"at":\#(cursor)}\#(more)}}"#).read()
        try await asked().resume(returning: reply)
    }
    func fail(_ why: String) async throws { try await asked().resume(throwing: PluginRefusal(why)) }
    /// The read that waits for an answer; on a busy machine it may still be on its way.
    private func asked() async throws -> CheckedContinuation<ScreenReply, any Error> {
        let until = ContinuousClock.now + .seconds(10)
        while reads.isEmpty, ContinuousClock.now < until { try await Task.sleep(for: .milliseconds(2)) }
        try #require(!reads.isEmpty, "nobody reads")
        return reads.removeFirst()
    }
    var typed: [String] { calls.filter { $0.op == "write" }.compactMap { $0.payload["data"].text.flatMap { Data(base64Encoded: $0) }.map { String(decoding: $0, as: UTF8.self) } } }
    func count(_ op: String) -> Int { calls.count { $0.op == op } }
}

@MainActor @Suite struct TerminalTests {
    private let shell = Shell()

    private func session(keep: Bool = false) throws -> TerminalSession {
        let node: ScreenTerminal = try JSON(parsing: #"{"open":{"op":"open","payload":{"host":"h"}},"read":"read","write":"write","resize":"resize","close":"close","trust":"trust","keep":\#(keep)}"#).read()
        let shell = shell
        return TerminalSession(node) { try await shell.call($0, $1, $2) }
    }

    @Test func theOutputIsReadByTheCursorAndOnItsOwnLane() async throws {
        let session = try session()
        var out = ""
        session.onOutput = { out += String(decoding: $0, as: UTF8.self) }
        session.open(cols: 80, rows: 24)
        await settle()
        #expect(shell.calls[0].payload["cols"] == 80 && shell.calls[0].payload["host"] == "h")
        try await shell.say("open", "one", cursor: 3)
        await settle()
        try await shell.say("open", "two", cursor: 6)
        await settle()
        let reads = shell.calls.filter { $0.op == "read" }
        #expect(out == "onetwo" && reads.map { $0.payload["cursor"] } == [0, ["at": 3], ["at": 6]])
        #expect(reads.allSatisfy { $0.lane == .output } && session.state == .open)
    }

    @Test func theInputGoesInOrderOneCallAtATime() async throws {
        let session = try session()
        session.open(cols: 80, rows: 24)
        await settle()
        try await shell.say("open")
        await settle()
        shell.holdsWrites = true
        session.type(Data("a".utf8))
        await settle()
        session.type(Data("b".utf8)); session.type(Data("c".utf8))
        await settle()
        #expect(shell.typed == ["a"], "the next waits for the one before")
        shell.wrote()
        await settle()
        #expect(shell.typed == ["a", "bc"])
    }

    @Test func nothingTypedAnswersTheQuestionAboutAKey() async throws {
        let session = try session()
        session.open(cols: 80, rows: 24)
        await settle()
        try await shell.say("verify", more: #","ask":{"text":{"raw":"Unknown key"},"code":"SHA256:x"}"#)
        await settle()
        #expect(session.ask?.code == "SHA256:x")
        session.type(Data("\r".utf8))
        await settle()
        #expect(shell.typed.isEmpty && shell.count("trust") == 0)
        session.answer(true)
        session.answer(true)
        await settle()
        #expect(shell.count("trust") == 1 && shell.calls.last?.payload["answer"] == true && session.ask == nil)
        // The plugin may tell of the same question once more before it has taken the answer.
        try await shell.say("verify", more: #","ask":{"text":{"raw":"Unknown key"},"code":"SHA256:x"}"#)
        await settle()
        #expect(session.ask == nil)
        // Another key is another question.
        try await shell.say("verify", more: #","ask":{"text":{"raw":"Unknown key"},"code":"SHA256:y"}"#)
        await settle()
        #expect(session.ask?.code == "SHA256:y")
    }

    @Test func theSizeIsSentWhenItChangesAndOnlyTheLastOfMany() async throws {
        let session = try session()
        session.open(cols: 80, rows: 24)
        await settle()
        try await shell.say("open")
        await settle()
        session.resize(cols: 80, rows: 24)
        await settle()
        #expect(shell.count("resize") == 0)
        shell.holdsWrites = true
        session.type(Data("a".utf8))
        await settle()
        session.resize(cols: 90, rows: 24); session.resize(cols: 100, rows: 30)
        shell.wrote()
        await settle()
        #expect(shell.count("resize") == 1 && shell.calls.last?.payload["cols"] == 100)
    }

    @Test func leavingClosesItUnlessItIsKept() async throws {
        let one = try session()
        one.open(cols: 80, rows: 24)
        await settle()
        one.leave()
        await settle()
        #expect(shell.count("close") == 1)
        let kept = try session(keep: true)
        kept.open(cols: 80, rows: 24)
        await settle()
        kept.leave()
        await settle()
        #expect(shell.count("close") == 1)
    }

    @Test func leftBeforeItOpenedItIsClosedWhenItDoes() async throws {
        let session = try session()
        shell.holdsOpen = true
        session.open(cols: 80, rows: 24)
        await settle()
        session.leave()
        shell.opened()
        await settle()
        #expect(shell.count("close") == 1 && shell.count("read") == 0)
    }

    @Test func aBrokenOneSaysWhyAndOpensAgain() async throws {
        let session = try session()
        session.open(cols: 80, rows: 24)
        await settle()
        try await shell.fail("err.sshExit {\"code\":1}")
        await settle()
        #expect(session.state == .closed && session.error == .key("err.sshExit", args: ["code": 1]))
        session.again()
        await settle()
        #expect(session.error == nil && session.state == .connecting && shell.count("open") == 2)
    }

    @Test func aPasteOfSeveralLinesAsks() {
        #expect(!Paste("ls -la").asks && Paste("ls\n").asks && Paste("a\rb").asks && Paste("a\u{2028}b").asks)
        #expect(Paste("one\r\ntwo\nthree").lines == 3)
        #expect(Paste("a\u{1B}[201~b\u{7}\tc").clean == "a[201~b\tc", "no sequence of the terminal comes out of a paste")
    }

    @Test func onlyAWebAddressOpens() {
        #expect(ServerLink("https://demo.example/a?b").url?.host() == "demo.example")
        for bad in ["file:///etc/passwd", "ssh://h", "javascript:alert(1)", "x-apple.systempreferences:", "https://", "https://a.example/\u{202E}gpj", "https://me:pw@demo.example", "nothing"] { #expect(ServerLink(bad).url == nil, "\(bad)") }
        #expect(ServerLink("https://a.example/\u{202E}\u{7}x").shown == "https://a.example/x")
    }
}

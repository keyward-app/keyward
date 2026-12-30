import Foundation
import KeywardKit
import Observation

/// One shell of a plugin on the screen: what is typed goes in its order, what comes is read by the plugin's cursor. It draws nothing.
@MainActor @Observable public final class TerminalSession {
    public typealias Call = @MainActor (_ op: String, _ payload: JSON, _ lane: Lane) async throws -> ScreenReply

    public private(set) var state = TerminalChunk.State.connecting
    /// An unknown key of a host. Only `answer` settles it: nothing typed does.
    public private(set) var ask: TerminalChunk.Ask?
    public private(set) var error: PluginText?
    public var keeps: Bool { node.keep }

    @ObservationIgnored public var onOutput: (Data) -> Void = { _ in }
    /// Before the first output of a shell opened again: the plugin replays what it kept.
    @ObservationIgnored public var onRestart: () -> Void = {}

    /// Puts agreed text into the terminal, which knows whether the shell wants its pastes marked.
    @ObservationIgnored public var onPaste: (Paste) -> Void = { _ in }

    @ObservationIgnored public let node: ScreenTerminal
    @ObservationIgnored private let call: Call
    @ObservationIgnored private var stream: String?
    @ObservationIgnored private var size = (cols: 80, rows: 24)
    /// What the plugin was last told.
    @ObservationIgnored private var told = (cols: 0, rows: 0)
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var queue: [Order] = []
    @ObservationIgnored private var sending = false
    /// One stay with one shell: what an earlier one still brings is dropped.
    @ObservationIgnored private var visit = 0
    @ObservationIgnored private var answered: TerminalChunk.Ask?

    private enum Order { case write(Data), resize, trust(Bool), close }
    /// How long a read waits in the plugin for output.
    private static let longest = 15_000

    public init(_ node: ScreenTerminal, call: @escaping Call) { (self.node, self.call) = (node, call) }

    public func open(cols: Int, rows: Int) {
        guard reading == nil else { return }
        size = (cols, rows)
        begin()
    }

    /// After it ended: a new shell in the same place.
    public func again() {
        guard state == .closed else { return }
        onRestart()
        begin()
    }

    private func begin() {
        visit += 1
        (state, ask, error, stream, answered, queue) = (.connecting, nil, nil, nil, nil, [])
        reading?.cancel()
        // Holds itself until the plugin has answered: a shell left while it was opening has to be closed.
        reading = Task { await run(visit) }
    }

    private func run(_ visit: Int) async {
        do {
            told = size
            var payload = node.open.payload
            payload["cols"] = .int(Int64(size.cols))
            payload["rows"] = .int(Int64(size.rows))
            let opened: TerminalStream = try await call(node.open.op, payload, .input).data.decoded()
            guard visit == self.visit else {
                if !node.keep { _ = try? await call(node.close, ["stream": .string(opened.stream)], .input) }
                return
            }
            stream = opened.stream
            resize(cols: size.cols, rows: size.rows)
            var cursor: JSON = 0
            while visit == self.visit {
                let began = ContinuousClock.now
                let chunk: TerminalChunk = try await call(node.read, ["stream": .string(opened.stream), "cursor": cursor, "wait_ms": .int(Int64(Self.longest))], .output).data.decoded()
                guard visit == self.visit else { return }
                if let data = chunk.data.flatMap({ Data(base64Encoded: $0) }), !data.isEmpty { onOutput(data) }
                let stands = chunk.cursor == cursor && chunk.state == state
                (cursor, state) = (chunk.cursor, chunk.state)
                if chunk.state != .verify { answered = nil }
                ask = chunk.state == .verify && chunk.ask != answered ? chunk.ask : nil
                if chunk.state == .closed {
                    error = chunk.error.map { PluginRefusal($0).text }
                    return ended()
                }
                // A plugin that answers at once with nothing new is not asked without a pause.
                if stands, ContinuousClock.now - began < .milliseconds(20) { try await Task.sleep(for: .milliseconds(100)) }
            }
        } catch { if visit == self.visit { fail(error) } }
    }

    private func fail(_ why: any Error) {
        error = why is DecodingError ? LinkFault.unreadable("data").text : why.words
        state = .closed
        ended()
    }
    private func ended() { (ask, stream, queue) = (nil, nil, []) }

    // MARK: To the shell

    public func type(_ data: Data) {
        guard state == .open, stream != nil, !data.isEmpty else { return }
        if case .write(let before)? = queue.last { queue[queue.count - 1] = .write(before + data) } else { queue.append(.write(data)) }
        send()
    }

    public func resize(cols: Int, rows: Int) {
        guard cols > 0, rows > 0 else { return }
        size = (cols, rows)
        guard stream != nil, size != told, !queue.contains(where: { if case .resize = $0 { true } else { false } }) else { return }
        queue.append(.resize)
        send()
    }

    public func answer(_ yes: Bool) {
        guard ask != nil, stream != nil, node.trust != nil else { return }
        (answered, ask) = (ask, nil)
        queue.append(.trust(yes))
        send()
    }

    /// Ends the shell itself, a kept one as well.
    public func close() {
        guard stream != nil else { return }
        queue.append(.close)
        send()
    }

    /// The person stepped elsewhere.
    public func leave() {
        let was = stream
        visit += 1
        (reading, stream, queue, ask) = (nil, nil, [], nil)
        guard let was, !node.keep else { return }
        Task { [call, node] in _ = try? await call(node.close, ["stream": .string(was)], .input) }
    }

    /// One call at a time: the next goes when the one before was answered.
    private func send() {
        guard !sending else { return }
        sending = true
        Task {
            defer { sending = false }
            while !queue.isEmpty, let stream {
                let order = queue.removeFirst(), visit = visit
                var payload: JSON = ["stream": .string(stream)]
                let op: String
                switch order {
                case .write(let data): (op, payload["data"]) = (node.write, .string(data.base64EncodedString()))
                case .resize:
                    if size == told { continue }
                    told = size
                    (op, payload["cols"], payload["rows"]) = (node.resize, .int(Int64(size.cols)), .int(Int64(size.rows)))
                case .trust(let yes): (op, payload["answer"]) = (node.trust ?? "", .bool(yes))
                case .close: op = node.close
                }
                do { _ = try await call(op, payload, .input) } catch { if visit == self.visit { return fail(error) } }
            }
        }
    }
}

/// Text on its way from the clipboard into a shell.
public struct Paste: Hashable, Sendable {
    /// Without control characters: they are not text, and one of them ends a paste for the shell and begins commands.
    public let clean: String

    public init(_ text: String) {
        var out = String.UnicodeScalarView()
        for c in text.replacing("\r\n", with: "\n").unicodeScalars where c.properties.generalCategory != .control || c == "\t" || c == "\n" || c == "\r" { out.append(c) }
        clean = String(out)
    }

    /// Even one line with its end is a command that runs at once.
    public var asks: Bool { clean.contains(where: \.isNewline) }
    public var lines: Int { clean.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline).count }
}

/// An address a server put on the screen: its words may say another one, so the person sees this before it opens.
public struct ServerLink: Hashable, Sendable {
    /// As it is, without the signs that are not seen or turn the text around.
    public let shown: String
    /// Only a web address, without a name and password in it. `nil`: it is shown and cannot be opened.
    public let url: URL?

    public init(_ text: String) {
        shown = String(String.UnicodeScalarView(text.unicodeScalars.filter { ![.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }))
        let found = shown == text ? URL(string: text) : nil
        let isWeb = found.map { ["http", "https"].contains($0.scheme?.lowercased()) && $0.host()?.isEmpty == false && $0.user() == nil && $0.password() == nil } ?? false
        url = isWeb ? found : nil
    }
}

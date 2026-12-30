#if os(macOS)
import Foundation
import Testing

/// Reads the source of the app, which no test here can run: a way of a secret to a person must not lose its question unnoticed.
/// Whoever rewrites such a place on purpose changes the line here as well. A way that is quite new is noticed only when it copies.
@Suite struct SecretSitesTests {
    private static let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../..").standardizedFileURL

    /// Without spaces and line ends: only a change of the words counts.
    private static func bare(_ text: String) -> String { text.filter { !$0.isWhitespace } }
    private static func source(_ file: String) throws -> String { try String(contentsOf: root.appending(path: file), encoding: .utf8) }

    @Test(arguments: [
        ("Mac/Main/ItemView.swift", ["model.secret(strict: item.kind == .sshKey) { editing = true }", "model.secret { Shared.copy(password); done() }", "model.secret { Shared.copy(totp.code()); done() }",
                                     "secret || unseen && model.coversSecrets", "if secret || unseen { model.secret(strict: strict, work) }", "func copy() { allowed { Shared.copy(value)"]),
        ("Mac/Main/ItemListPanel.swift", ["model.secret { Shared.copy(password)"]),
        ("Mac/App/DeskCommands.swift", ["model.secret { Shared.copy(text) }", "model.secret { Shared.copy(totp.code()) }"]),
        ("App/HomeView.swift", ["model.secret { Shared.copy(password) }", "Button(\"Copy code\", image: .clock) { model.secret { Shared.copy(totp.code()) } }", "if !shown, locked || model.coversSecrets {",
                                "model.secret { shown = true }", "Button { model.secret { Shared.copy(totp.code()) } }"]),
        ("Mac/Security/MergeView.swift", ["let asked = { model.secret(work) }"]),
        ("App/AttachmentView.swift", ["model.secret { share(picked, owners) }", "model.secret { if file.isPhoto { shown = file } else { open(file, of: owner) } }", "page: model.coversSecrets ? nil", "!locked(file), !model.coversSecrets"]),
        ("App/PhotoGallery.swift", ["!locked(photo), !model.coversSecrets", "else if model.coversSecrets {"]),
        ("App/KeePassViews.swift", ["model.secret { open(attachment) }", "if shown == nil { model.secret(show) }", "if secret { model.secret(work) }"]),
        ("Mac/Fill/Filler.swift", ["if !confirmed, pick.mode.isSecret, SecretGate.shared.asks(model) {"]),
        ("App/WipeViews.swift", ["model.secret(strict: true) { copy(picked) }"]),
        ("App/SharingViews.swift", ["model.secret { run(leaves: true) { try await $0.handOver(", "if opens { model.secret { run(work) } }", "model.secret(admit)", "model.secret(create)"]),
    ])
    func everyKnownWayAsks(_ file: String, _ gates: [String]) throws {
        let text = Self.bare(try Self.source(file))
        for gate in gates { #expect(text.contains(Self.bare(gate)), "\(file) no longer has: \(gate)") }
    }

    /// Copies that need no question here: a username, what was made this minute, a link, or what is asked about a line above.
    private static let plain = ["Shared.copy(item.subtitle)", "Shared.copy($0.subtitle)", "Shared.copy(user)", "use(password); dismiss() } else { Shared.copy(password) }", "Shared.copy(made.link.absoluteString)",
                                "Shared.copy(s.key)", "Shared.copy(code)", "Shared.copy(text)", "Shared.copy(String(decoding: value, as: UTF8.self))", "allowed { Shared.copy(value)"].map(bare)

    @Test func everyOtherCopyIsKnown() throws {
        var found = 0
        for folder in ["App", "Mac"] {
            let files = try #require(FileManager.default.enumerator(at: Self.root.appending(path: folder), includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" && !file.path.contains("/App/Phone/") {
                let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map { Self.bare(String($0)) }
                for (at, line) in lines.enumerated() where line.contains("Shared.copy(") {
                    found += 1
                    // The question stands before the copy, on its line or on one just above.
                    let before = lines[max(0, at - 2)..<at].joined() + line
                    #expect(before.contains("model.secret{") || Self.plain.contains(where: line.contains), "\(file.lastPathComponent) copies without a question: \(line)")
                }
            }
        }
        #expect(found > 10, "the source was not found")
    }
}
#endif

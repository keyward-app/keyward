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

    /// Copies that need no question here: a username, what was made this minute, a link, or what is asked about where `everyKnownWayAsks` looks.
    /// Each counts once, and in its own file only.
    private static let plain = [
        "App/HomeView.swift": ["{ Shared.copy(item.subtitle) }"],
        "App/AccountSettings.swift": ["Button { Shared.copy(s.key) }", "Button { Shared.copy(code) }"],
        "App/KeePassViews.swift": ["{ Shared.copy(String(decoding: value, as: UTF8.self)) }"],
        "App/SharingViews.swift": ["Button { Shared.copy(made.link.absoluteString) }"],
        "App/ToolsViews.swift": ["use(password); dismiss() } else { Shared.copy(password) }"],
        "Mac/App/DeskCommands.swift": ["free.map { Shared.copy($0.subtitle) }"],
        "Mac/Main/ItemView.swift": ["{ done in Shared.copy(user); done() }", "allowed { Shared.copy(value)"],
        "Mac/Plugins/TerminalNode.swift": ["getSelection(), !text.isEmpty else { return } Shared.copy(text)"],
    ]

    /// Every file of the Mac app, by its name from `ios`.
    private static func sources() throws -> [(name: String, text: String)] {
        try ["App", "Mac", "Shared"].flatMap { folder in
            let files = try #require(FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil))
            return try files.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && !$0.path.contains("/Phone/") }.map {
                (String($0.standardizedFileURL.path.dropFirst(root.path.count + 1)), bare(try String(contentsOf: $0, encoding: .utf8)))
            }
        }
    }

    /// The question stands right before the copy: one of a neighbour does not count.
    @Test func everyOtherCopyIsKnown() throws {
        let copy = "Shared.copy(", asked = "model.secret{"
        var found = 0
        for (name, text) in try Self.sources() {
            let known = (Self.plain[name] ?? []).map(Self.bare)
            for one in known { #expect(text.components(separatedBy: one).count == 2, "\(name): not once: \(one)") }
            let all = text.components(separatedBy: copy).count - 1, gated = text.components(separatedBy: asked + copy).count - 1
            found += all
            #expect(all == gated + known.count, "\(name) copies without a question")
        }
        #expect(found > 10, "the source was not found")
    }

    /// Around `Shared.copy` nothing would be asked and nothing cleared in its time.
    @Test func onlyOnePlaceWritesToTheClipboard() throws {
        for (name, text) in try Self.sources() where name != "Mac/Platform/Platform.swift" {
            let reads = text.replacingOccurrences(of: "NSPasteboard.general.string(forType:.string)", with: "")
            for way in ["NSPasteboard", "UIPasteboard", ".copyable(", "onCopyCommand"] { #expect(!reads.contains(way), "\(name): \(way)") }
            #expect(name == "Shared/Environment.swift" || !text.contains("Platform.copy("), "\(name): Platform.copy")
        }
    }

    /// The two lines no test can run: who carries the rule of a trial version over.
    @Test func thePlainRuleIsKeptBeforeItsSlotIsForgotten() throws {
        let model = Self.bare(try Self.source("App/AppModel.swift")), shared = Self.bare(try Self.source("Shared/Environment.swift"))
        #expect(model.contains("Shared.keepPlainRule(of:account,slot)}do{tryawaitvault?.signOut()"))
        #expect(model.contains("Shared.keepPlainRule(of:old.account,old.slot)tryShared.forget(old.slot)"))
        #expect(model.contains("awaittakeSecretRule()awaitreload()"))
        #expect(shared.contains("keepPlainRule(of:account,slot)}tryforget(slot)"))
    }
}
#endif

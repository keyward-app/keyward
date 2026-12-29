import CryptoKit
import Foundation
import Testing
@testable import KeywardKit

/// Many ciphers in memory, with a wrong step on request.
private actor MergeServer {
    enum Step: Equatable { case save, saveUnanswered, trash(String), upload, pull }
    private(set) var ciphers: [JSON]
    private(set) var log: [String] = []
    private var broken: [Step] = []
    private var revision = 1
    /// Fields the server drops without a word.
    private var forgets: String?
    private var afterSave: (@Sendable (inout [JSON]) -> Void)?

    init(_ ciphers: [JSON]) { self.ciphers = ciphers }
    func fail(_ step: Step) { broken.append(step) }
    func mend() { broken = [] }
    func forget(_ field: String) { forgets = field }
    func onSave(_ work: @escaping @Sendable (inout [JSON]) -> Void) { afterSave = work }
    func change(_ id: String, _ work: @Sendable (inout JSON) -> Void) {
        guard let at = ciphers.firstIndex(where: { $0["id"].text == id }) else { return }
        work(&ciphers[at])
        touch(at)
    }
    var date: JSON { .int(Int64(revision)) }

    private func touch(_ at: Int) {
        revision += 1
        ciphers[at]["revisionDate"] = .string("r\(revision)")
    }

    func pull() throws -> JSON {
        if broken.contains(.pull) { throw APIError.unreachable("test") }
        return ["ciphers": .array(ciphers)]
    }

    func call(_ method: String, _ path: [String], _ body: JSON?) throws -> JSON {
        guard let at = ciphers.firstIndex(where: { $0["id"].text == path.dropFirst().first }) else { throw APIError.status(404) }
        if method == "GET" { return ciphers[at] }
        guard method == "PUT" else { throw APIError.status(404) }
        if path.last == "delete" {
            if broken.contains(.trash(path[1])) { throw APIError.refused("no") }
            log.append("trash \(path[1])")
            ciphers[at]["deletedDate"] = "2026-01-01T00:00:00Z"
            touch(at)
            return nil
        }
        if broken.contains(.save) { throw APIError.unreachable("test") }
        guard var body, body["lastKnownRevisionDate"] == ciphers[at]["revisionDate"] else { throw APIError.conflict }
        if let forgets { body["login"][forgets] = nil }
        log.append("save \(path[1])")
        ciphers[at] = body
        touch(at)
        afterSave?(&ciphers)
        if broken.contains(.saveUnanswered) { throw APIError.unreachable("test") }
        return ciphers[at]
    }

    func upload(_ id: String, _ file: JSON) throws {
        if broken.contains(.upload) { throw AttachmentError.quotaFull }
        log.append("upload \(id)")
        change(id) { $0["attachments"] = .array($0["attachments"].array + [file]) }
    }
}

private struct MergeBackend: Backend {
    let server: MergeServer
    let key: SymmetricKeyPair
    let profile: JSON

    func signIn(email: String, password: String, second: SecondFactor?, newDeviceCode: String?, known: Account?) async throws -> SignInStep { .newDevice }
    func sendTwoFactorEmail(email: String, password: String) async throws {}
    func refresh(_ tokens: Tokens) async throws -> Tokens { tokens }
    func sync(token: String) async throws -> JSON { try await server.pull() }
    func call(_ method: String, _ path: [String], _ body: JSON?, token: String) async throws -> JSON { try await server.call(method, path, body) }
    func revision(token: String) async throws -> JSON { await server.date }
    func icon(domain: String, token: String) async throws -> Data? { nil }
    func banks(prefix: String, token: String) async throws -> JSON { .null }
    func bankIcon(_ id: String, token: String) async throws -> Data? { nil }
    func key(password: String, account: Account) throws -> SymmetricKeyPair { key }
    func cacheKey(_ key: SymmetricKeyPair) -> SymmetricKeyPair { key }
    func open(_ sync: JSON, key: SymmetricKeyPair, account: Account) throws -> any VaultContents {
        BitwardenContents(raw: sync, ring: KeyRing(user: key, profile: profile))
    }
}

@Suite struct MergeTests {
    private let key: SymmetricKeyPair

    init() throws { key = try .generate() }

    /// With a key of its own, so that a value moved without being sealed again does not open.
    private func cipher(_ id: String, _ name: String? = nil, user: String? = "me", password: String? = nil, totp: String? = nil, notes: String? = nil, uris: [SavedSite] = [],
                        fields: [(String, Int, String)] = [], passkeys: [Passkey] = [], history: [(String, String)] = [], files: [String] = [], more: JSON = [:]) throws -> JSON {
        let own = try SymmetricKeyPair.generate()
        func seal(_ text: String?) throws -> JSON { try text.map { .string(try own.seal($0)) } ?? .null }
        var raw: JSON = ["id": .string(id), "type": 1, "key": .string(try EncString.encrypt(own.rawData(), with: key).description), "name": try seal(name ?? id), "notes": try seal(notes), "revisionDate": .string("\(id)1")]
        raw["login"] = ["username": try seal(user), "password": try seal(password), "totp": try seal(totp),
                        "uris": .array(try uris.map { ["uri": try seal($0.text), "match": JSON($0.match)] }),
                        "fido2Credentials": .array(try passkeys.map { try $0.record(encrypt: own.seal) })]
        raw["fields"] = .array(try fields.map { ["type": .int(Int64($0.1)), "name": try seal($0.0), "value": $0.1 == 3 ? nil : try seal($0.2), "linkedId": $0.1 == 3 ? JSON(Int($0.2)) : nil] })
        raw["passwordHistory"] = .array(try history.map { ["password": try seal($0.0), "lastUsedDate": .string($0.1)] })
        raw["attachments"] = .array(try files.map { ["id": .string("\(id)-\($0)"), "fileName": try seal($0), "url": "https://x", "size": "10"] })
        if case .object(let extra) = more { for (name, value) in extra { raw[name] = value } }
        return raw
    }

    private func items(_ ciphers: [JSON]) throws -> [Item] { try ciphers.map { try #require(Item(raw: $0, ring: KeyRing(user: key, profile: [:]))) } }

    private func draft(_ ciphers: [JSON], keep keeper: String) throws -> MergeDraft {
        let items = try items(ciphers)
        return MergeDraft(try MergeComparison(items), keeping: keeper) { slot, item in
            let label = switch slot { case .username: "Login"; case .password: "Password"; case .totp: "Code"; case .notes: "Notes"; case .custom(let name): name }
            return "\(label) (\(item))"
        }
    }

    private func passkey(_ site: String = "icloud.com", user: Data = Data([1])) throws -> Passkey {
        try Passkey.register(rpID: site, userHandle: user, userName: "me", algorithms: [-7], verified: true).passkey
    }

    private func vault(_ ciphers: [JSON], profile: JSON = [:], _ work: (Vault, MergeServer) async throws -> Void) async throws {
        let server = MergeServer(ciphers), id = UUID().uuidString
        let storage = VaultStorage(directory: FileManager.default.temporaryDirectory.appending(path: id), keychain: Keychain(service: "test.keyward.\(id)", accessGroup: nil))
        let expiry = Data(#"{"exp":4102444800}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        try storage.keychain.set(JSONEncoder().encode(Tokens(access: "a.\(expiry).c", refresh: "r")), for: "tokens")
        let account = Account(id: "u", email: "e", server: .us, kdf: .pbkdf2(iterations: 600_000), protectedKey: "", privateKey: nil)
        let vault = Vault(storage: storage, account: account, backend: MergeBackend(server: server, key: key, profile: profile))
        do {
            try await vault.adopt(server.pull(), key: key)
            try await work(vault, server)
        } catch { try storage.forget(); throw error }
        try storage.forget()
    }

    private func thrown(_ work: () async throws -> Void) async -> (any Error)? {
        do { try await work(); return nil } catch { return error }
    }

    // MARK: Comparison

    @Test func aComparisonSaysWhoHoldsAndWhoAgrees() throws {
        let c = try MergeComparison(items([
            cipher("a", password: "one", fields: [("PIN", 1, "1")]),
            cipher("b", password: "two", totp: "JBSWY3DPEHPK3PXP", fields: [("pin ", 0, "1")], passkeys: [passkey()]),
            cipher("c", user: nil, password: "one"),
        ]))
        #expect(c.rows.map(\.slot) == [.username, .password, .totp, .custom("PIN")])
        #expect(c.rows[0].holders.map(\.group) == [0, 0] && c.rows[1].holders.map(\.group) == [0, 1, 0])
        #expect(c.rows[2].holders.map(\.itemID) == ["b"] && c.rows.map(\.isSecret) == [false, true, true, true])
        #expect(c.passkeys == ["b"])
        var out = ""
        dump(c, to: &out)
        #expect(!out.contains("two") && !out.contains("JBSW"))
    }

    @Test func whatCannotBeMergedIsRefused() throws {
        func refusal(_ ciphers: [JSON]) throws -> MergeError? {
            let items = try items(ciphers)
            do { _ = try MergeComparison(items); return nil } catch let error as MergeError { return error }
        }
        let a = try cipher("a")
        #expect(try refusal([a]) == .nothingToMerge)
        #expect(try refusal([a, a]) == .itemTwice)
        #expect(try refusal([a, cipher("b", more: ["type": 2])]) == .onlyLogins)
        #expect(try refusal([a, cipher("b", more: ["deletedDate": "2026-01-01T00:00:00Z"])]) == .inTrash("b"))
        #expect(try refusal([a, cipher("b", more: ["edit": false])]) == .readOnly("b"))
        #expect(try refusal([a, cipher("b", more: ["viewPassword": false])]) == .passwordHidden("b"))
        #expect(try refusal([a, cipher("b", fields: [("PIN", 1, "1"), ("pin", 1, "2")])]) == .fieldNamedTwice("PIN"))
        #expect(try refusal([a, cipher("b", fields: [(" ", 1, "1")])]) == .unnamedField("b"))
    }

    /// Present and not readable is not the same as absent.
    @Test func aValueThatDoesNotOpenIsRefused() throws {
        let foreign = JSON.string(try SymmetricKeyPair.generate().seal("x"))
        let a = try cipher("a")
        for path in ["username", "password", "totp"] {
            var b = try cipher("b")
            b["login"][path] = foreign
            #expect(throws: MergeError.unreadable("b")) { try MergeComparison(items([a, b])) }
        }
        var broken: [JSON] = []
        for (name, value) in [("notes", foreign), ("fields", [["type": 1, "name": .string("x"), "value": foreign]]), ("attachments", [["id": "f", "fileName": foreign]]),
                              ("passwordHistory", [["password": foreign]])] as [(String, JSON)] {
            broken.append(try cipher("b", more: .object([name: value])))
        }
        var b = try cipher("b", passkeys: [passkey()])
        b["login"]["fido2Credentials"] = [["credentialId": foreign]]
        broken.append(b)
        b["login"]["fido2Credentials"] = []
        b["login"]["uris"] = [["uri": foreign]]
        broken.append(b)
        for b in broken { #expect(throws: MergeError.unreadable("b")) { try MergeComparison(items([a, b])) } }
    }

    // MARK: Draft

    @Test func aDraftTakesWhatIsMissingAndLeavesWhatDiffers() throws {
        var d = try draft([cipher("a", "second icloud", password: "1", fields: [("PIN", 1, "1")]),
                           cipher("b", "appleid", password: "2", totp: "JBSWY3DPEHPK3PXP", fields: [("pin", 1, "2")])], keep: "a")
        #expect(d.lines.map(\.state) == [.same, .differs, .missing, .differs])
        #expect(d.lines.flatMap(\.offers).map(\.choice) == [.leave, .take, .leave])
        #expect(d.lines[3].offers[0].name == "PIN (appleid)" && d.lines[3].ownName == "PIN (second icloud)")
        #expect(d.problem == nil && d.plan.takes == [MergeTake(from: "b", slot: .totp, place: .own(keepingOldAs: nil))])

        d.choose(.beside, for: .custom("PIN"), group: 1)
        d.choose(.take, for: .password, group: 1)
        #expect(d.plan.takes == [MergeTake(from: "b", slot: .password, place: .own(keepingOldAs: nil)), MergeTake(from: "b", slot: .totp, place: .own(keepingOldAs: nil)),
                                 MergeTake(from: "b", slot: .custom("PIN"), place: .beside("PIN (appleid)"))])
        d.rename(.custom("PIN"), group: 1, to: "pin")
        #expect(d.problem == .nameTaken("pin"))
        d.rename(.custom("PIN"), group: 1, to: " ")
        #expect(d.problem == .needsName)
        d.rename(.custom("PIN"), group: 1, to: "Old")
        d.choose(.beside, for: .password, group: 1)
        d.rename(.password, group: 1, to: "old ")
        #expect(d.problem == .nameTwice)
        d.rename(.password, group: 1, to: "Older")
        d.choose(.take, for: .custom("PIN"), group: 1)
        d.renameOld(.custom("PIN"), to: "older")
        #expect(d.problem == .nameTwice)
        d.renameOld(.custom("PIN"), to: "My PIN")
        #expect(d.problem == nil && d.plan.takes.last?.place == .own(keepingOldAs: "My PIN"))
    }

    @Test func aFieldIsFilledWithOneValue() throws {
        var d = try draft([cipher("a"), cipher("b", totp: "JBSWY3DPEHPK3PXP"), cipher("c", totp: "GEZDGNBVGY3TQOJQ")], keep: "a")
        #expect(d.lines[1].offers.map(\.choice) == [.take, .leave])
        d.choose(.take, for: .totp, group: 1)
        #expect(d.lines[1].offers.map(\.choice) == [.leave, .take])
    }

    /// The desktop writes the second over the first here.
    @Test func aNameBesideMayNotBeThatOfAFieldTaken() throws {
        var d = try draft([cipher("a", password: "1"), cipher("b", password: "2", fields: [("PIN", 1, "1")])], keep: "a")
        d.choose(.beside, for: .password, group: 1)
        d.rename(.password, group: 1, to: "PIN")
        #expect(d.problem == .nameTaken("PIN"))
    }

    @Test func aMergeToMorePeopleIsSaid() throws {
        let own = try cipher("a"), other = try cipher("b")
        #expect(try !draft([own, other], keep: "a").sharesFurther)
        var shared = try items([cipher("c")])[0].moved(to: .init(id: "k", name: "Team", organizationID: "o", readOnly: false))
        #expect(try MergeDraft(MergeComparison([shared] + items([own])), keeping: "c") { _, _ in "x" }.sharesFurther)
        #expect(try !MergeDraft(MergeComparison([shared] + items([own])), keeping: "a") { _, _ in "x" }.sharesFurther)
        shared = shared.moved(to: nil)
        #expect(try !MergeDraft(MergeComparison([shared] + items([own])), keeping: "c") { _, _ in "x" }.sharesFurther)
    }

    @Test func aPlanThatCannotBeCarriedOutIsRefused() throws {
        func plan(_ others: [String] = ["b", "c"], _ takes: MergeTake...) -> MergePlan { MergePlan(keeper: "a", others: others, takes: takes, revisions: [:]) }
        func own(_ from: String, _ slot: MergeSlot = .password) -> MergeTake { MergeTake(from: from, slot: slot, place: .own(keepingOldAs: nil)) }
        func beside(_ from: String, _ name: String) -> MergeTake { MergeTake(from: from, slot: .password, place: .beside(name)) }
        #expect(throws: MergeError.nothingToMerge) { try plan([]).check() }
        #expect(throws: MergeError.itemTwice) { try plan(["a"]).check() }
        #expect(throws: MergeError.foreignTake) { try plan(["b"], own("z")).check() }
        #expect(throws: MergeError.slotTwice) { try plan(["b", "c"], own("b", .custom("x")), own("c", .custom("X "))).check() }
        #expect(throws: MergeError.needsName) { try plan(["b"], beside("b", " ")).check() }
        #expect(throws: MergeError.nameTwice) { try plan(["b", "c"], beside("b", "x"), beside("c", "X")).check() }
        #expect(throws: Never.self) { try plan(["b", "c"], own("b"), beside("c", "x")).check() }
    }

    // MARK: Carried out

    @Test func nothingIsLost() async throws {
        let mine = try passkey(), theirs = try passkey(user: Data([1])), again = try passkey("apple.com")
        let a = try cipher("a", "iCloud", password: "p-a", notes: "note a", uris: [SavedSite("https://icloud.com", match: 3)], fields: [("PIN", 1, "1111"), ("Link", 3, "100")],
                           passkeys: [mine, again], history: (0..<5).map { ("h\($0)", "2020-01-0\(5 - $0)T00:00:00.000Z") })
        let b = try cipher("b", "Apple", password: "p-b", totp: "JBSWY3DPEHPK3PXP", notes: "note b", uris: [SavedSite("HTTPS://iCloud.com"), SavedSite("https://apple.com", match: 1)],
                           fields: [("pin", 1, "2222"), ("Hint", 0, "cat"), ("Ref", 3, "101")], passkeys: [theirs, again], history: [("h1", "2019-01-01T00:00:00.000Z"), ("old-b", "2021-01-01T00:00:00.000Z")], more: ["reprompt": 1])
        let c = try cipher("c", "Copy", password: "p-c")
        try await vault([a, b, c]) { vault, server in
            var d = try draft([a, b, c], keep: "a")
            d.choose(.take, for: .password, group: 1)
            d.choose(.take, for: .notes, group: 1)
            d.choose(.take, for: .custom("PIN"), group: 1)
            try await vault.merge(d.plan)

            let kept = try await vault.item("a")
            #expect(kept.name == "iCloud" && kept.value("username") == "me" && kept.value("password") == "p-b" && kept.value("totp") == "JBSWY3DPEHPK3PXP" && kept.notes == "note b")
            let fields = Dictionary(uniqueKeysWithValues: kept.fields.map { ($0.name, $0) })
            #expect(fields["PIN"]?.value == "2222" && fields["PIN (iCloud)"]?.value == "1111" && fields["PIN (iCloud)"]?.kind == .hidden)
            #expect(fields["Notes (iCloud)"]?.value == "note a" && fields["Notes (iCloud)"]?.kind == .hidden && fields["Hint"]?.value == "cat" && fields["Hint"]?.kind == .text)
            #expect(fields["Link"]?.raw?["linkedId"].int == 100 && fields["Ref"]?.raw?["linkedId"].int == 101 && fields["Ref"]?.kind == .linked && fields.count == 6)
            #expect(kept.sites == [SavedSite("https://icloud.com", match: 3), SavedSite("https://apple.com", match: 1)])
            #expect(kept.passkeys == [mine, again, theirs])
            // The kept record's own, the one of `c` and both histories, past the usual five.
            #expect(kept.passwordHistory.map(\.password) == ["p-a", "p-c", "old-b", "h0", "h1", "h2", "h3", "h4"])
            #expect(kept.needsReprompt)
            #expect(await server.log == ["save a", "trash b", "trash c"])
            #expect(try await vault.item("b").isTrashed)
            #expect(try await vault.item("c").isTrashed)
        }
    }

    @Test func aPasswordKeptBesideIsNotInTheHistoryToo() async throws {
        let all = [try cipher("a", password: "1"), try cipher("b", password: "2")]
        try await vault(all) { vault, _ in
            var d = try draft(all, keep: "a")
            d.choose(.beside, for: .password, group: 1)
            try await vault.merge(d.plan)
            let kept = try await vault.item("a")
            #expect(kept.fields.map(\.name) == ["Password (b)"] && kept.fields[0].value == "2" && kept.fields[0].kind == .hidden && kept.passwordHistory.isEmpty)
        }
    }

    @Test func aRecordWithNothingToTakeIsNotWritten() async throws {
        let all = [try cipher("a", password: "1"), try cipher("b", password: "1")]
        try await vault(all) { vault, server in
            try await vault.merge(draft(all, keep: "a").plan)
            #expect(await server.log == ["trash b"])
        }
    }

    /// The same passkey used on two devices: the site refuses the lower counter.
    @Test func theHigherCounterOfOnePasskeyStays() async throws {
        var low = try passkey(), high = low
        low.counter = 3
        high.counter = 9
        let all = [try cipher("a", passkeys: [low]), try cipher("b", passkeys: [high])]
        try await vault(all) { vault, _ in
            try await vault.merge(draft(all, keep: "a").plan)
            #expect(try await vault.item("a").passkeys == [high])
        }
    }

    @Test func aValueMayNotBeWrittenOver() async throws {
        let all = [try cipher("a", notes: "mine"), try cipher("b", notes: "theirs")]
        try await vault(all) { vault, server in
            let d = try draft(all, keep: "a")
            let plan = MergePlan(keeper: "a", others: ["b"], takes: [MergeTake(from: "b", slot: .notes, place: .own(keepingOldAs: nil))], revisions: d.plan.revisions)
            await #expect(throws: MergeError.wouldOverwrite(.notes)) { try await vault.merge(plan) }
            #expect(await server.log.isEmpty)
        }
    }

    // MARK: Failures

    private func pair() throws -> [JSON] { [try cipher("a", password: "1"), try cipher("b", password: "2", totp: "JBSWY3DPEHPK3PXP")] }

    @Test func aRefusedSaveLeavesEverything() async throws {
        let all = try pair()
        for step in [MergeServer.Step.save, .saveUnanswered] {
            try await vault(all) { vault, server in
                await server.fail(step)
                await #expect(throws: APIError.unreachable("test")) { try await vault.merge(draft(all, keep: "a").plan) }
                await server.mend()
                try await vault.sync()
                #expect(try await !vault.item("b").isTrashed)
                #expect(try await !vault.item("a").isTrashed)
                #expect(await server.log == (step == .save ? [] : ["save a"]))
                // Looked at again, it goes through.
                let now = try await vault.snapshot().items
                try await vault.merge(MergeDraft(MergeComparison(now), keeping: "a") { _, _ in "x" }.plan)
                let kept = try await vault.item("a")
                #expect(kept.hasTOTP && kept.passwordHistory.map(\.password) == ["2"])
                #expect(try await vault.item("b").isTrashed)
            }
        }
    }

    @Test func withoutTheServerNothingBegins() async throws {
        let all = try pair()
        try await vault(all) { vault, server in
            await server.change("b") { $0["favorite"] = true }
            await server.fail(.pull)
            await #expect(throws: APIError.unreachable("test")) { try await vault.merge(draft(all, keep: "a").plan) }
            #expect(await server.log.isEmpty)
        }
    }

    @Test func anItemChangedSinceItWasComparedStopsTheMerge() async throws {
        let all = try pair()
        for id in ["a", "b"] {
            try await vault(all) { vault, server in
                await server.change(id) { $0["favorite"] = true }
                await #expect(throws: MergeError.changedSince) { try await vault.merge(draft(all, keep: "a").plan) }
                #expect(await server.log.isEmpty)
            }
        }
    }

    @Test func aCopyChangedWhileMergingIsNotThrownAway() async throws {
        let all = try pair()
        try await vault(all) { vault, server in
            await server.onSave { $0[1]["revisionDate"] = "later" }
            let error = await thrown { try await vault.merge(draft(all, keep: "a").plan) } as? MergeInterrupted
            #expect(error?.cause as? MergeError == .changedSince && error?.trashed == [])
            #expect(await server.log == ["save a"])
        }
    }

    @Test func aServerThatDropsAFieldKeepsTheCopies() async throws {
        let all = [try cipher("a"), try cipher("b", passkeys: [passkey()])]
        try await vault(all) { vault, server in
            await server.forget("fido2Credentials")
            let error = await thrown { try await vault.merge(draft(all, keep: "a").plan) } as? MergeInterrupted
            #expect(error?.cause as? MergeError == .notConfirmed)
            let held401 = try await !vault.item("b").isTrashed
            #expect(held401)
        }
    }

    @Test func aTrashThatFailsHalfwayCanBeGoneOnWith() async throws {
        let all = [try cipher("a", password: "1"), try cipher("b", password: "2"), try cipher("c", password: "3")]
        try await vault(all) { vault, server in
            await server.fail(.trash("c"))
            let error = await thrown { try await vault.merge(draft(all, keep: "a").plan) } as? MergeInterrupted
            #expect(error?.cause as? APIError == .refused("no") && error?.trashed == ["b"])
            await server.mend()
            let rest = try await vault.snapshot().items.filter { !$0.isTrashed }
            #expect(rest.map(\.id) == ["a", "c"])
            try await vault.merge(MergeDraft(MergeComparison(rest), keeping: "a") { _, _ in "x" }.plan)
            #expect(try await vault.item("c").isTrashed)
            #expect(try await vault.item("a").passwordHistory.map(\.password).sorted() == ["2", "3"])
        }
    }

    @Test func noSecretIsInAnError() async throws {
        let all = [try cipher("a", password: "hunter-a"), try cipher("b", password: "hunter-b", totp: "JBSWY3DPEHPK3PXP", notes: "hunter-n")]
        try await vault(all) { vault, server in
            await server.fail(.trash("b"))
            let d = try draft(all, keep: "a")
            let error = await thrown { try await vault.merge(d.plan) }
            var out = ""
            dump(error, to: &out)
            dump(d, to: &out)
            dump(d.plan, to: &out)
            #expect(error != nil && !out.contains("hunter") && !out.contains("JBSW"))
        }
    }

    // MARK: Files

    /// What files hold is told by their id; the fake server keeps the names.
    private func files(_ vault: Vault, _ server: MergeServer, _ contents: [String: String]) -> MergeFiles {
        MergeFiles(download: { file, _ in Data((contents[file.id] ?? "?").utf8) }, upload: { item, name, _ in
            let record = item.record as! BitwardenRecord
            try await server.upload(item.id, ["id": .string("new-\(name)"), "fileName": .string(try record.key.seal(name)), "url": "https://x", "size": "10"])
            try await vault.sync()
        })
    }

    @Test func filesGoToTheKeptRecordBeforeTheCopyGoes() async throws {
        let all = [try cipher("a", files: ["same", "scan"]), try cipher("b", files: ["same", "scan", "key"])]
        try await vault(all) { vault, server in
            // "same" is there already; "scan" is another file of that name.
            let files = files(vault, server, ["a-same": "1", "b-same": "1", "a-scan": "2", "b-scan": "3"])
            try await vault.merge(draft(all, keep: "a").plan, files: files)
            #expect(try await vault.item("a").attachments.map(\.fileName) == ["same", "scan", "scan", "key"])
            #expect(await server.log == ["upload a", "upload a", "trash b"])
        }
    }

    @Test func aFileThatDoesNotMoveKeepsItsRecord() async throws {
        let all = [try cipher("a"), try cipher("b", password: "2", files: ["key"])]
        try await vault(all) { vault, server in
            await server.fail(.upload)
            let error = await thrown { try await vault.merge(draft(all, keep: "a").plan, files: files(vault, server, [:])) } as? MergeInterrupted
            #expect(error?.cause as? AttachmentError == .quotaFull && error?.trashed == [])
            let held462 = try await !vault.item("b").isTrashed
            #expect(held462)
            let held463 = try await vault.item("b").attachments.count == 1
            #expect(held463)
            let held464 = try await vault.item("a").value("password") == "2"
            #expect(held464)
        }
    }

    @Test func aFileTooLargeToMoveStopsTheMergeBeforeItBegins() async throws {
        var b = try cipher("b", files: ["film"])
        b["attachments"] = .array(b["attachments"].array.map { var file = $0; file["size"] = "30000000"; return file })
        let all = [try cipher("a"), b]
        try await vault(all) { vault, server in
            await #expect(throws: MergeError.fileTooLarge) { try await vault.merge(draft(all, keep: "a").plan) }
            #expect(await server.log.isEmpty)
        }
    }

    // MARK: Other vaults

    @Test func aVaultWithoutAServerMerges() async throws {
        let id = UUID().uuidString
        let storage = VaultStorage(directory: FileManager.default.temporaryDirectory.appending(path: id), keychain: Keychain(service: "test.keyward.\(id)", accessGroup: nil))
        let model = Account(id: "u", email: "e", server: .eu, kdf: .pbkdf2(iterations: 600_000), protectedKey: "", privateKey: nil)
        do {
            let vault = try await Vault.createLocal(storage: storage, like: model, email: "me@x.org", password: "1470")
            var ids: [String] = []
            for password in ["1", "2"] {
                var draft = ItemDraft(new: .login)
                draft.name = "Shop"
                draft.values["password"] = password
                ids.append(try await vault.save(draft))
            }
            let plan = try await MergeDraft(MergeComparison(vault.snapshot().items), keeping: ids[0]) { _, _ in "x" }.plan
            try await vault.merge(plan)
            #expect(try await vault.item(ids[0]).passwordHistory.map(\.password) == ["2"])
            #expect(try await vault.item(ids[1]).isTrashed)
        } catch { try storage.forget(); throw error }
        try storage.forget()
    }

    /// The other server's items: one sealed payload, fields under names of their own, no key per item.
    @Test func aKeywardServersItemsMerge() throws {
        let place = KeywardContents.Place(id: "v", organizationID: "o", key: SymmetricKey(size: .bits256), keyVersion: 1, isPersonal: true, readOnly: false, sealedName: nil, previousKey: nil, needsNewKey: false)
        func item(_ id: String, _ payload: JSON) throws -> Item {
            let sealed = try KeywardCrypto.seal(payload.data(), key: place.key, aad: KeywardCrypto.itemContext(vault: "v", item: id, type: "login"))
            return try #require(Item(keyward: ["id": .string(id), "vault_id": "v", "item_type": "login", "key_version": 1, "data_enc": .string(sealed), "revision_date": "r1"], in: place))
        }
        let key = try passkey().record { $0 }
        let a = try item("a", ["name": "A", "username": "me", "password": "1", "legacy": "L1", "url": "https://a.com", "odd": ["kept"],
                               "attachments": [["id": "f", "name": "file", "size": 1, "key": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="]]])
        let b = try item("b", ["name": "B", "username": "me", "password": "2", "legacy": "L2", "url": "https://b.com", "urls": ["https://c.com"], "passkeys": [key],
                               "fields": [["name": "PIN", "type": "hidden", "value": "9"]], "password_history": [["password": "0", "replaced_at": "2025-01-01T00:00:00.000Z"]]])
        #expect(b.passwordHistory.count == 1 && b.passwordChanged == nil)
        var d = MergeDraft(try MergeComparison([a, b]), keeping: "a") { slot, name in "\(slot.key) (\(name))" }
        d.choose(.take, for: .custom("legacy"), group: 1)
        let work = try MergeWork(d.plan, in: [a, b])
        let payload = try work.draft.payload()
        #expect(payload["password"] == "1" && payload["odd"] == ["kept"] && payload["attachments"].array.count == 1 && payload["passkeys"] == [key])
        #expect(payload["legacy"].isNull && payload["url"] == "https://a.com" && payload["urls"] == ["https://b.com", "https://c.com"])
        #expect(Set(payload["fields"].array.map { "\($0["name"].text!)=\($0["value"].text!)" }) == ["legacy=L2", "custom:legacy (A)=L1", "PIN=9"])
        #expect(payload["password_history"].array.map { $0["password"].text } == ["2", "0"])
        #expect(try work.isHeld(by: item("a", payload)))
        #expect(try !work.isHeld(by: a))
        // Data of a shape this app cannot show would go unseen.
        let back = MergeDraft(try MergeComparison([a, b]), keeping: "b") { _, _ in "x" }
        #expect(back.problem == .unreadable("a"))
        #expect(throws: MergeError.unreadable("a")) { try MergeWork(back.plan, in: [a, b]) }
    }
}

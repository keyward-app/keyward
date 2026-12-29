import CryptoKit
import Foundation
import KeywardKit
import Testing
@testable import KeywardPlugins

/// The plugin's half, after `crates/ui/src/{link,links,serve}.rs`: its own derivation, not the code under test.
private actor FakePlugin: PluginRoad {
    private struct Link { var keys: [String: SymmetricKey], opened: [String: UInt64] = [:] }
    private var links: [String: Link] = [:]
    private(set) var made = 0, carried: [JSON] = [], filled: [JSON] = []
    var answer: @Sendable (JSON) async -> JSON = { _ in ["body": []] }
    var spoil: @Sendable (JSON) throws -> JSON = { $0 }
    private var spoils = 0

    func answers(_ answer: @escaping @Sendable (JSON) async -> JSON) { self.answer = answer }
    func spoils(_ times: Int = 1, _ spoil: @escaping @Sendable (JSON) throws -> JSON) { (self.spoil, spoils) = (spoil, times) }
    func lock() { links = [:] }
    /// Faults before a request is opened, and after its work is done.
    private var fails: [any Error] = [], losesAnswer: [any Error] = []
    func fails(_ faults: [any Error]) { fails = faults }
    func losesAnswers(_ faults: [any Error]) { losesAnswer = faults }

    func call(_ op: String, _ payload: JSON, fill: ScreenFill?) async throws -> JSON {
        switch op {
        case "ui_link":
            made += 1
            let page = try #require(Data(base64Encoded: payload["public"].text ?? ""))
            let mine = P256.KeyAgreement.PrivateKey()
            let plugin = mine.publicKey.x963Representation
            let shared = try mine.sharedSecretFromKeyAgreement(with: .init(x963Representation: page))
            var keys: [String: SymmetricKey] = [:]
            for lane in ["input", "output"] {
                for way in ["page to plugin", "plugin to page"] {
                    keys["\(way) \(lane)"] = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("keyward terminal v1".utf8),
                                                                            sharedInfo: Data("\(way) \(lane)".utf8) + page + plugin, outputByteCount: 32)
                }
            }
            links["link\(made)"] = Link(keys: keys)
            return ["link": .string("link\(made)"), "public": .string(plugin.base64EncodedString())]
        case "ui":
            let id = payload["link"].text ?? "", lane = payload["lane"].text ?? ""
            if let fault = fails.popLast() { throw fault }
            guard var link = links[id] else { throw PluginRefusal("err.linkNotOpened") }
            let n = link.opened[lane, default: 0]
            let nonce = Data(count: 4) + withUnsafeBytes(of: n.bigEndian) { Data($0) }
            let bytes = Data(base64Encoded: payload["sealed"].text ?? "") ?? Data()
            guard let plain = try? AES.GCM.open(.init(combined: nonce + bytes), using: link.keys["page to plugin \(lane)"]!, authenticating: Data(lane.utf8))
            else { throw PluginRefusal("err.linkNotOpened") }
            link.opened[lane] = n + 1
            links[id] = link
            let request = try JSONDecoder().decode(JSON.self, from: plain)
            carried.append(request)
            let said = try await answer(request).data()
            if let fault = losesAnswer.popLast() {
                links[id] = nil
                throw fault
            }
            let box = try AES.GCM.seal(said, using: link.keys["plugin to page \(lane)"]!, nonce: .init(data: nonce), authenticating: Data(lane.utf8))
            let sealed: JSON = ["sealed": .string((box.ciphertext + box.tag).base64EncodedString())]
            guard spoils > 0 else { return sealed }
            spoils -= 1
            return try spoil(sealed)
        default:
            filled.append(payload)
            return ["toast": ["raw": "done"]]
        }
    }
}

@Suite struct LinkTests {
    private struct Vectors: Decodable {
        struct Exchange: Decodable { let lane: Lane, request: String, sealedRequest: String, answer: String, sealedAnswer: String }
        let pageSecret: Data, pagePublic: Data, pluginSecret: Data, pluginPublic: Data, keys: [String: Data], exchanges: [Exchange]
    }
    private func vectors() throws -> Vectors {
        let url = try #require(Bundle.module.url(forResource: "link", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
    }

    @Test func theKeysAndTheSealedBytesAreThoseWorkedOutFromTheRustSource() throws {
        let v = try vectors()
        let page = try P256.KeyAgreement.PrivateKey(rawRepresentation: v.pageSecret)
        #expect(page.publicKey.x963Representation == v.pagePublic)
        var lanes = try LaneKeys.pair(page: page, plugin: v.pluginPublic)
        for lane in [Lane.input, .output] {
            #expect(lanes[lane]!.toPlugin == SymmetricKey(data: v.keys["page to plugin \(lane.rawValue)"]!))
            #expect(lanes[lane]!.toPage == SymmetricKey(data: v.keys["plugin to page \(lane.rawValue)"]!))
        }
        #expect(v.exchanges.count == 6)
        for e in v.exchanges {
            #expect(try lanes[e.lane]!.seal(Data(e.request.utf8)) == e.sealedRequest)
            #expect(try lanes[e.lane]!.open(e.sealedAnswer) == Data(e.answer.utf8))
        }
    }

    @Test func aReplayedReorderedOrCrossedAnswerDoesNotOpen() throws {
        let v = try vectors()
        var lanes = try LaneKeys.pair(page: .init(rawRepresentation: v.pageSecret), plugin: v.pluginPublic)
        #expect(throws: LinkFault.broken) { try lanes[.input]!.open(v.exchanges[1].sealedAnswer) }
        #expect(throws: LinkFault.broken) { try lanes[.input]!.open(v.exchanges[3].sealedAnswer) }
        _ = try lanes[.input]!.open(v.exchanges[0].sealedAnswer)
        #expect(throws: LinkFault.broken) { try lanes[.input]!.open(v.exchanges[0].sealedAnswer) }
        #expect(throws: LinkFault.broken) { try LaneKeys.pair(page: .init(), plugin: Data("not a key".utf8)) }
    }

    @Test func requestsOfALaneGoOneByOneAndTheLanesDoNotWaitForEachOther() async throws {
        let plugin = FakePlugin()
        let (gate, open) = AsyncStream<Void>.makeStream()
        await plugin.answers { r in
            if r["op"] == "poll" { for await _ in gate { break } }
            return ["data": r["payload"]]
        }
        let road = SealedScreens(road: plugin)
        async let poll = road.act("poll", payload: "out", lane: .output)
        var seen: [JSON] = []
        for i in 0..<20 { seen.append(try await road.act("key", payload: .int(Int64(i))).data) }
        #expect(seen == (0..<20).map { JSON.int(Int64($0)) })
        let many = try await withThrowingTaskGroup(of: JSON.self) { g in
            for i in 0..<20 { g.addTask { try await road.act("key", payload: .int(Int64(i))).data } }
            return try await g.reduce(into: Set<JSON>()) { $0.insert($1) }
        }
        #expect(many.count == 20)
        open.yield()
        #expect(try await poll.data == "out")
        #expect(await plugin.made == 1, "one link served them all")
    }

    @Test func whatIsAskedIsTheRustRequest() async throws {
        let plugin = FakePlugin()
        let road = SealedScreens(road: plugin)
        _ = try await road.view("r/1")
        _ = try await road.act("save", payload: ["id": 1], form: ["a": "b"])
        await plugin.answers { _ in ["root": ["id": "", "icon": "i", "title": ["raw": "t"], "level": "healthy"]] }
        _ = try await road.places()
        _ = try await road.act("rekey", payload: ["id": 1], fill: ScreenFill(entryID: "e", fields: ["share"], into: "shares"))
        #expect(await plugin.carried == [["kind": "view", "route": "r/1"], ["kind": "act", "op": "save", "payload": ["id": 1], "form": ["a": "b"]], ["kind": "places"]])
        #expect(await plugin.filled == [["id": 1]], "a fill goes by the daemon's own road: the plugin's values are put in there")
    }

    @Test func aRefusalInsideTheLinkKeepsIt() async throws {
        let plugin = FakePlugin()
        await plugin.answers { $0["kind"] == "act" ? ["error": "err.no {\"n\":1}"] : ["body": []] }
        let road = SealedScreens(road: plugin)
        await #expect(throws: PluginRefusal("err.no {\"n\":1}")) { try await road.act("x") }
        _ = try await road.view("")
        #expect(await plugin.made == 1)
        #expect(await plugin.carried.count == 2)
    }

    @Test func aLinkThePluginForgotIsMadeAnew() async throws {
        let plugin = FakePlugin()
        let road = SealedScreens(road: plugin)
        _ = try await road.view("")
        await plugin.lock()
        await plugin.answers { _ in [:] }
        _ = try await road.act("delete")
        #expect(await plugin.made == 2)
        #expect(await plugin.carried.count == 2, "refused before it was opened, so asked again")
    }

    @Test func anActionWhoseAnswerDoesNotOpenIsNotCarriedOutTwice() async throws {
        let plugin = FakePlugin()
        let road = SealedScreens(road: plugin)
        await plugin.answers { _ in ["body": []] }
        await plugin.spoils { _ in ["sealed": "AAAA"] }
        await #expect(throws: LinkFault.uncertain) { try await road.act("delete") }
        #expect(await plugin.carried.count == 1)
        // A screen may be asked again, and the broken link is not used for it.
        await plugin.spoils { _ in ["plain": "in the clear"] }
        _ = try await road.view("")
        #expect(await plugin.made == 3)
    }

    /// Locked while it was at work, dead, silent, or the daemon gone with the answer: it may have been carried out.
    @Test(arguments: [PluginRefusal("err.linkGone"), PluginRefusal("err.channelFailed"), PluginRefusal(#"err.pluginSilent {"plugin":"kube"}"#),
                      PluginRefusal("Broken pipe"), RoadFault.lost(.key("err.x"))] as [any Error])
    func anActionThatMayHaveRunIsNeverSentAgain(_ fault: any Error) async throws {
        let plugin = FakePlugin()
        await plugin.answers { _ in [:] }
        let road = SealedScreens(road: plugin)
        await plugin.losesAnswers([fault])
        await #expect(throws: LinkFault.uncertain) { try await road.act("delete") }
        #expect(await plugin.carried.count == 1)
        // A screen is asked again by itself: reading twice is harmless.
        await plugin.answers { _ in ["body": []] }
        await plugin.losesAnswers([fault])
        _ = try await road.view("")
        #expect(await plugin.carried.count == 3)
    }

    @Test func anActionThatSurelyDidNotRunIsSentOnceMore() async throws {
        let plugin = FakePlugin()
        await plugin.answers { _ in [:] }
        let road = SealedScreens(road: plugin)
        let unsent = RoadFault.notSent(.key("err.x"))
        await plugin.fails([unsent])
        _ = try await road.act("delete")
        #expect(await plugin.carried.count == 1)
        await plugin.fails([unsent, unsent])
        await #expect(throws: unsent) { try await road.act("delete") }
        // The daemon's word before the plugin was asked is passed on as it is.
        await plugin.fails([PluginRefusal(#"err.pluginDisabled {"plugin":"kube"}"#)])
        await #expect(throws: PluginRefusal.self) { try await road.act("delete") }
        #expect(await plugin.carried.count == 1)
    }

    @Test func aFailedDecryptionEndsTheLinkAndTheKeysGo() async throws {
        let plugin = FakePlugin()
        let link = try await SealedLink.open(over: plugin)
        await plugin.spoils { _ in ["sealed": "AAAA"] }
        await #expect(throws: LinkFault.broken) { try await link.request(.input, ["kind": "view", "route": ""], as: JSON.self) }
        #expect(await link.isClosed)
        await #expect(throws: LinkFault.closed) { try await link.request(.output, ["kind": "view", "route": ""], as: JSON.self) }
        let other = try await SealedLink.open(over: plugin)
        await other.close()
        await #expect(throws: LinkFault.closed) { try await other.request(.input, ["kind": "places"], as: JSON.self) }
    }

    @Test func nothingOfTheKeysOrTheWordsIsInWhatIsPrinted() async throws {
        let plugin = FakePlugin()
        let link = try await SealedLink.open(over: plugin)
        await plugin.answers { _ in ["body": "hunter2"] }
        let fault = await #expect(throws: LinkFault.self) { try await link.request(.input, ["kind": "view", "route": "hunter2"], as: ScreenPage.self) }
        #expect(!String(reflecting: fault).contains("hunter2"))
        #expect(!String(reflecting: link).contains("Symmetric"))
        let v = try vectors()
        let lanes = try LaneKeys.pair(page: .init(rawRepresentation: v.pageSecret), plugin: v.pluginPublic)
        var dumped = ""
        dump(lanes, to: &dumped)
        for key in v.keys.values { #expect(!dumped.contains(key.base64EncodedString())) }
        #expect(!dumped.contains("Symmetric"), "\(dumped)")
    }
}

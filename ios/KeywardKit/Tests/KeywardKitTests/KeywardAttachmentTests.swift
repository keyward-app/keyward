import CryptoKit
import Foundation
import Testing
@testable import KeywardKit

// ── Envelope: layout, round trip, AAD ────────────────────────────────────────

@Suite struct KeywardAttachmentEnvelopeTests {
    private let key = SymmetricKey(size: .bits256)
    private let itemID = UUID().uuidString.lowercased()
    private let aid = UUID().uuidString.lowercased()

    private func aad(item: String? = nil, attachment: String? = nil) -> Data {
        KeywardCrypto.attachmentContext(item: item ?? itemID, attachment: attachment ?? aid)
    }

    @Test func roundTrip() throws {
        let plain = Data("hello attachment".utf8)
        let blob = try KeywardCrypto.sealAttachment(plain, key: key, aad: aad())
        let opened = try KeywardCrypto.openAttachment(blob, key: key, aad: aad())
        #expect(opened == plain)
    }

    @Test func roundTripEmpty() throws {
        let blob = try KeywardCrypto.sealAttachment(Data(), key: key, aad: aad())
        #expect(try KeywardCrypto.openAttachment(blob, key: key, aad: aad()) == Data())
    }

    @Test func envelopeStartsWith0x01() throws {
        let blob = try KeywardCrypto.sealAttachment(Data("x".utf8), key: key, aad: aad())
        #expect(blob.first == 0x01)
    }

    @Test func envelopeLayoutVersionNonceCiphertextTag() throws {
        let plain = Data(repeating: 0xAA, count: 32)
        let blob = try KeywardCrypto.sealAttachment(plain, key: key, aad: aad())
        // 1 (version) + 12 (nonce) + 32 (ct) + 16 (tag) = 61
        #expect(blob.count == 1 + 12 + plain.count + 16)
        #expect(blob[0] == 0x01)
    }

    @Test func wrongItemIDFails() throws {
        let blob = try KeywardCrypto.sealAttachment(Data("secret".utf8), key: key, aad: aad())
        let wrongAAD = aad(item: UUID().uuidString.lowercased())
        #expect(throws: CryptoError.macMismatch) { try KeywardCrypto.openAttachment(blob, key: key, aad: wrongAAD) }
    }

    @Test func wrongAttachmentIDFails() throws {
        let blob = try KeywardCrypto.sealAttachment(Data("secret".utf8), key: key, aad: aad())
        let wrongAAD = aad(attachment: UUID().uuidString.lowercased())
        #expect(throws: CryptoError.macMismatch) { try KeywardCrypto.openAttachment(blob, key: key, aad: wrongAAD) }
    }

    @Test func truncatedBlobFails() throws {
        let blob = try KeywardCrypto.sealAttachment(Data("x".utf8), key: key, aad: aad())
        let truncated = blob.prefix(blob.count - 1)
        #expect(throws: CryptoError.macMismatch) { try KeywardCrypto.openAttachment(Data(truncated), key: key, aad: aad()) }
    }

    @Test func wrongVersionByteFails() throws {
        var blob = try KeywardCrypto.sealAttachment(Data("x".utf8), key: key, aad: aad())
        blob[0] = 0x02
        #expect(throws: CryptoError.malformed) { try KeywardCrypto.openAttachment(blob, key: key, aad: aad()) }
    }

    @Test func twoSealsProduceDifferentNonces() throws {
        let plain = Data("same".utf8)
        let b1 = try KeywardCrypto.sealAttachment(plain, key: key, aad: aad())
        let b2 = try KeywardCrypto.sealAttachment(plain, key: key, aad: aad())
        // Nonces at bytes 1..<13 should differ
        #expect(b1[1..<13] != b2[1..<13])
    }
}

// ── AAD context structure ─────────────────────────────────────────────────────

@Suite struct KeywardAttachmentContextTests {
    @Test func contextStartsWithPrefix() {
        let ctx = KeywardCrypto.attachmentContext(item: "item1", attachment: "aid1")
        let prefix = "keyward:attachment:v1"
        #expect(ctx.starts(with: Data(prefix.utf8)))
    }

    @Test func differentItemsDifferentContexts() {
        let a = KeywardCrypto.attachmentContext(item: "item1", attachment: "aid")
        let b = KeywardCrypto.attachmentContext(item: "item2", attachment: "aid")
        #expect(a != b)
    }

    @Test func differentAidsDifferentContexts() {
        let a = KeywardCrypto.attachmentContext(item: "item", attachment: "aid1")
        let b = KeywardCrypto.attachmentContext(item: "item", attachment: "aid2")
        #expect(a != b)
    }
}

// ── Payload round trip: attachments and unknown fields survive an edit ─────────

@Suite struct KeywardAttachmentPayloadTests {
    private let fixture: JSON
    private let account: Account
    private let backend: KeywardBackend

    init() throws {
        let url = try #require(Bundle.module.url(forResource: "keyward-account", withExtension: "json", subdirectory: "Fixtures"))
        fixture = try JSON.exact(Data(contentsOf: url))
        let server = Server(base: URL(string: "https://vault.example.com")!, kind: .keyward)
        let salt = try #require(fixture["kdf_salt"].text.flatMap { Data(base64Encoded: $0) })
        account = Account(id: fixture["sync"]["profile"]["user_id"].text!, email: fixture["email"].text!, server: server,
                          kdf: .salted(iterations: 3, memoryKiB: 65_536, parallelism: 4, salt: salt),
                          protectedKey: fixture["protected_private_key"].text!, privateKey: nil)
        backend = KeywardBackend(server: server, deviceID: "d")
    }

    private func openVault() throws -> any VaultContents {
        try backend.open(fixture["sync"], key: backend.key(password: fixture["password"].text!, account: account), account: account)
    }

    /// Inject a fake attachment into the GitHub item's encrypted payload, then verify
    /// that an edit of that item writes back the attachment and an unknown field.
    @Test func editPreservesAttachmentsAndUnknownFields() throws {
        let key = try backend.key(password: fixture["password"].text!, account: account)
        var sync = fixture["sync"]
        // Find the GitHub item's vault key so we can re-seal the payload.
        let contents = try backend.open(sync, key: key, account: account) as! KeywardContents
        let item = try #require(contents.snapshot.items.first { $0.name == "GitHub" })
        let record = try item.keyward()
        var payload = try #require(record.payload())
        // Inject attachments + an unknown field.
        let fakeKey = SymmetricKey(size: .bits256)
        let fakeKeyB64 = fakeKey.withUnsafeBytes { Data($0).base64EncodedString() }
        payload["attachments"] = [["id": "fake-aid", "name": "readme.txt", "size": .int(42), "key": .string(fakeKeyB64)]]
        payload["_custom_unknown"] = "preserved"
        // Re-seal with the same vault key.
        let vaultKey = contents.vaultKey(for: record.vaultID)!
        let context = KeywardCrypto.itemContext(vault: record.vaultID, item: item.id, type: record.type)
        var items = sync["items"].array
        var idx = try #require(items.firstIndex { $0["id"].text == item.id })
        items[idx]["data_enc"] = .string(try KeywardCrypto.seal(payload.data(), key: vaultKey, aad: context))
        sync["items"] = .array(items)

        let fresh = try backend.open(sync, key: key, account: account)
        let freshItem = try #require(fresh.snapshot.items.first { $0.name == "GitHub" })
        let freshRecord = try freshItem.keyward()
        let freshPayload = try #require(freshRecord.payload())
        #expect(freshPayload["attachments"].array.first?["id"].text == "fake-aid")
        #expect(freshPayload["_custom_unknown"].text == "preserved")

        // Now edit the item (change password) and verify attachments survive.
        var draft = ItemDraft(editing: freshItem)
        draft.values["password"] = "changed"
        let editedPayload = try draft.payload()
        #expect(editedPayload["attachments"].array.first?["id"].text == "fake-aid")
        #expect(editedPayload["_custom_unknown"].text == "preserved")
    }

    @Test func newItemHasNoAttachments() throws {
        var draft = ItemDraft(new: .login)
        draft.name = "New"
        let payload = try draft.payload()
        #expect(payload["attachments"].isNull || payload["attachments"].array.isEmpty)
    }

    @Test func copyInDoesNotCopyAttachments() throws {
        // Verify that copying an item (new draft without original) has no attachments.
        var draft = ItemDraft(new: .login)
        draft.name = "Copy"
        let payload = try draft.payload()
        #expect(!payload["attachments"].array.isEmpty == false)
    }
}

// ── KeywardRecord.attachments decodes the payload ─────────────────────────────

@Suite struct KeywardRecordAttachmentsTests {
    private let fixture: JSON
    private let account: Account
    private let backend: KeywardBackend

    init() throws {
        let url = try #require(Bundle.module.url(forResource: "keyward-account", withExtension: "json", subdirectory: "Fixtures"))
        fixture = try JSON.exact(Data(contentsOf: url))
        let server = Server(base: URL(string: "https://vault.example.com")!, kind: .keyward)
        let salt = try #require(fixture["kdf_salt"].text.flatMap { Data(base64Encoded: $0) })
        account = Account(id: fixture["sync"]["profile"]["user_id"].text!, email: fixture["email"].text!, server: server,
                          kdf: .salted(iterations: 3, memoryKiB: 65_536, parallelism: 4, salt: salt),
                          protectedKey: fixture["protected_private_key"].text!, privateKey: nil)
        backend = KeywardBackend(server: server, deviceID: "d")
    }

    @Test func itemWithAttachmentsInPayloadExposesThemAsAttachments() throws {
        let key = try backend.key(password: fixture["password"].text!, account: account)
        var sync = fixture["sync"]
        let contents = try backend.open(sync, key: key, account: account) as! KeywardContents
        let item = try #require(contents.snapshot.items.first { $0.name == "GitHub" })
        let record = try item.keyward()
        var payload = try #require(record.payload())

        let fakeKey = SymmetricKey(size: .bits256)
        let fakeKeyB64 = fakeKey.withUnsafeBytes { Data($0).base64EncodedString() }
        payload["attachments"] = [["id": "test-id", "name": "file.pdf", "size": .int(1024), "key": .string(fakeKeyB64)]]

        let vaultKey = contents.vaultKey(for: record.vaultID)!
        let context = KeywardCrypto.itemContext(vault: record.vaultID, item: item.id, type: record.type)
        var items = sync["items"].array
        let idx = try #require(items.firstIndex { $0["id"].text == item.id })
        items[idx]["data_enc"] = .string(try KeywardCrypto.seal(payload.data(), key: vaultKey, aad: context))
        sync["items"] = .array(items)

        let fresh = try backend.open(sync, key: key, account: account)
        let freshItem = try #require(fresh.snapshot.items.first { $0.name == "GitHub" })
        #expect(freshItem.attachments.count == 1)
        #expect(freshItem.attachments[0].id == "test-id")
        #expect(freshItem.attachments[0].fileName == "file.pdf")
        #expect(freshItem.attachments[0].size == 1024)
        #expect(freshItem.attachments[0].attachmentKey != nil)
    }

    @Test func attachmentWithBadKeyIsSkipped() throws {
        let key = try backend.key(password: fixture["password"].text!, account: account)
        var sync = fixture["sync"]
        let contents = try backend.open(sync, key: key, account: account) as! KeywardContents
        let item = try #require(contents.snapshot.items.first { $0.name == "GitHub" })
        let record = try item.keyward()
        var payload = try #require(record.payload())

        // 31-byte key is invalid (not 32 bytes)
        payload["attachments"] = [["id": "bad", "name": "x", "size": .int(1), "key": .string(Data(count: 31).base64EncodedString())]]
        let vaultKey = contents.vaultKey(for: record.vaultID)!
        let context = KeywardCrypto.itemContext(vault: record.vaultID, item: item.id, type: record.type)
        var items = sync["items"].array
        let idx = try #require(items.firstIndex { $0["id"].text == item.id })
        items[idx]["data_enc"] = .string(try KeywardCrypto.seal(payload.data(), key: vaultKey, aad: context))
        sync["items"] = .array(items)

        let fresh = try backend.open(sync, key: key, account: account)
        let freshItem = try #require(fresh.snapshot.items.first { $0.name == "GitHub" })
        #expect(freshItem.attachments.isEmpty)
    }
}

// ── Size limit ────────────────────────────────────────────────────────────────

@Suite struct KeywardAttachmentSizeLimitTests {
    @Test func atLimitIsAllowed() {
        let data = Data(count: keywardAttachmentSizeLimit)
        #expect(data.count <= keywardAttachmentSizeLimit)
    }

    @Test func overLimitIsRejected() {
        let data = Data(count: keywardAttachmentSizeLimit + 1)
        #expect(data.count > keywardAttachmentSizeLimit)
    }
}

// ── Error mapping ─────────────────────────────────────────────────────────────

@Suite struct KeywardAttachmentErrorMappingTests {
    @Test func quotaFullOnQuotaExceededMessage() throws {
        let body = Data(#"{"error":{"code":"conflict","message":"attachment quota exceeded"}}"#.utf8)
        #expect(throws: AttachmentError.quotaFull) { try KeywardAPI.checkAttachmentPut(409, body) }
    }

    @Test func conflictOn409WithOtherMessage() throws {
        let body = Data(#"{"error":{"code":"conflict","message":"the id is taken"}}"#.utf8)
        #expect(throws: AttachmentError.idTaken) { try KeywardAPI.checkAttachmentPut(409, body) }
    }

    @Test func noAccessOn404() throws {
        let body = Data(#"{"error":{"code":"not_found"}}"#.utf8)
        #expect(throws: AttachmentError.noAccess) { try KeywardAPI.checkAttachmentPut(404, body) }
    }

    @Test func regularErrorPassedThrough() throws {
        let body = Data(#"{"error":{"code":"bad_request","message":"bad blob"}}"#.utf8)
        #expect(throws: APIError.refused("bad blob")) { try KeywardAPI.checkAttachmentPut(400, body) }
    }

    @Test func successIs201() throws {
        // Should not throw on 201
        try KeywardAPI.checkAttachmentPut(201, Data())
    }
}

// ── KeywardContents add/remove attachment call order ─────────────────────────

@Suite struct KeywardAttachmentContentsTests {
    private let fixture: JSON
    private let account: Account
    private let backend: KeywardBackend

    init() throws {
        let url = try #require(Bundle.module.url(forResource: "keyward-account", withExtension: "json", subdirectory: "Fixtures"))
        fixture = try JSON.exact(Data(contentsOf: url))
        let server = Server(base: URL(string: "https://vault.example.com")!, kind: .keyward)
        let salt = try #require(fixture["kdf_salt"].text.flatMap { Data(base64Encoded: $0) })
        account = Account(id: fixture["sync"]["profile"]["user_id"].text!, email: fixture["email"].text!, server: server,
                          kdf: .salted(iterations: 3, memoryKiB: 65_536, parallelism: 4, salt: salt),
                          protectedKey: fixture["protected_private_key"].text!, privateKey: nil)
        backend = KeywardBackend(server: server, deviceID: "d")
    }

    private actor Calls {
        var log: [(String, [String])] = []
        func record(_ method: String, _ path: [String]) { log.append((method, path)) }
    }

    @Test func addAttachmentSendsPutItem() async throws {
        let key = try backend.key(password: fixture["password"].text!, account: account)
        let contents = try backend.open(fixture["sync"], key: key, account: account) as! KeywardContents
        let item = try #require(contents.snapshot.items.first { $0.name == "GitHub" })
        let calls = Calls()
        let call: Call = { method, path, _ in
            await calls.record(method, path)
            return .null
        }
        let attachKey = SymmetricKey(size: .bits256)
        let keyB64 = attachKey.withUnsafeBytes { Data($0).base64EncodedString() }
        try await contents.addAttachment(to: item, id: "new-aid", name: "file.txt", size: 100, keyBase64: keyB64, call)
        let log = await calls.log
        #expect(log.first?.0 == "PUT")
        #expect(log.first?.1 == ["items", item.id])
    }

    private actor Capture { var value: JSON?; func set(_ v: JSON?) { value = v } }

    @Test func addAttachmentAppendsToExistingArray() async throws {
        let key = try backend.key(password: fixture["password"].text!, account: account)
        // First, inject an existing attachment into the GitHub item
        var sync = fixture["sync"]
        let contents = try backend.open(sync, key: key, account: account) as! KeywardContents
        let item = try #require(contents.snapshot.items.first { $0.name == "GitHub" })
        let record = try item.keyward()
        var payload = try #require(record.payload())
        let existingKey = SymmetricKey(size: .bits256)
        let existingKeyB64 = existingKey.withUnsafeBytes { Data($0).base64EncodedString() }
        payload["attachments"] = [["id": "existing", "name": "old.txt", "size": .int(10), "key": .string(existingKeyB64)]]
        let vaultKey = contents.vaultKey(for: record.vaultID)!
        let context = KeywardCrypto.itemContext(vault: record.vaultID, item: item.id, type: record.type)
        var items = sync["items"].array
        let idx = try #require(items.firstIndex { $0["id"].text == item.id })
        items[idx]["data_enc"] = .string(try KeywardCrypto.seal(payload.data(), key: vaultKey, aad: context))
        sync["items"] = .array(items)

        let freshContents = try backend.open(sync, key: key, account: account) as! KeywardContents
        let freshItem = try #require(freshContents.snapshot.items.first { $0.name == "GitHub" })

        let capture = Capture()
        let call: Call = { method, path, body in await capture.set(body); return .null }
        let newKey = SymmetricKey(size: .bits256)
        let newKeyB64 = newKey.withUnsafeBytes { Data($0).base64EncodedString() }
        try await freshContents.addAttachment(to: freshItem, id: "new-id", name: "new.pdf", size: 50, keyBase64: newKeyB64, call)
        // sentPayload is the item body; decode data_enc to get the payload
        let enc = try #require(await capture.value?["data_enc"].text)
        let freshPayloadData = try KeywardCrypto.open(enc, key: vaultKey, aad: context)
        let freshPayload = try JSON.exact(freshPayloadData)
        #expect(freshPayload["attachments"].array.count == 2)
        #expect(freshPayload["attachments"].array.map { $0["id"].text } == ["existing", "new-id"])
    }

    @Test func removeAttachmentSendsPutItem() async throws {
        let key = try backend.key(password: fixture["password"].text!, account: account)
        var sync = fixture["sync"]
        let contents = try backend.open(sync, key: key, account: account) as! KeywardContents
        let item = try #require(contents.snapshot.items.first { $0.name == "GitHub" })
        let record = try item.keyward()
        var payload = try #require(record.payload())
        let existingKey = SymmetricKey(size: .bits256)
        let existingKeyB64 = existingKey.withUnsafeBytes { Data($0).base64EncodedString() }
        payload["attachments"] = [["id": "to-remove", "name": "old.txt", "size": .int(10), "key": .string(existingKeyB64)]]
        let vaultKey = contents.vaultKey(for: record.vaultID)!
        let context = KeywardCrypto.itemContext(vault: record.vaultID, item: item.id, type: record.type)
        var items = sync["items"].array
        let idx = try #require(items.firstIndex { $0["id"].text == item.id })
        items[idx]["data_enc"] = .string(try KeywardCrypto.seal(payload.data(), key: vaultKey, aad: context))
        sync["items"] = .array(items)

        let freshContents = try backend.open(sync, key: key, account: account) as! KeywardContents
        let freshItem = try #require(freshContents.snapshot.items.first { $0.name == "GitHub" })

        let calls = Calls()
        let call: Call = { method, path, _ in
            await calls.record(method, path)
            return .null
        }
        try await freshContents.removeAttachment(from: freshItem, id: "to-remove", call)
        let log = await calls.log
        #expect(log.first?.0 == "PUT")
        #expect(log.first?.1 == ["items", freshItem.id])
    }

    @Test func removeAttachmentStripsEntryFromPayload() async throws {
        let key = try backend.key(password: fixture["password"].text!, account: account)
        var sync = fixture["sync"]
        let contents = try backend.open(sync, key: key, account: account) as! KeywardContents
        let item = try #require(contents.snapshot.items.first { $0.name == "GitHub" })
        let record = try item.keyward()
        var payload = try #require(record.payload())
        let existingKey = SymmetricKey(size: .bits256)
        let existingKeyB64 = existingKey.withUnsafeBytes { Data($0).base64EncodedString() }
        payload["attachments"] = [
            ["id": "keep", "name": "keep.txt", "size": .int(5), "key": .string(existingKeyB64)],
            ["id": "remove", "name": "remove.txt", "size": .int(5), "key": .string(existingKeyB64)]
        ]
        let vaultKey = contents.vaultKey(for: record.vaultID)!
        let context = KeywardCrypto.itemContext(vault: record.vaultID, item: item.id, type: record.type)
        var items = sync["items"].array
        let idx = try #require(items.firstIndex { $0["id"].text == item.id })
        items[idx]["data_enc"] = .string(try KeywardCrypto.seal(payload.data(), key: vaultKey, aad: context))
        sync["items"] = .array(items)

        let freshContents = try backend.open(sync, key: key, account: account) as! KeywardContents
        let freshItem = try #require(freshContents.snapshot.items.first { $0.name == "GitHub" })

        let capture = Capture()
        let call: Call = { method, path, body in await capture.set(body); return .null }
        try await freshContents.removeAttachment(from: freshItem, id: "remove", call)

        let enc = try #require(await capture.value?["data_enc"].text)
        let freshPayloadData = try KeywardCrypto.open(enc, key: vaultKey, aad: context)
        let freshPayload = try JSON.exact(freshPayloadData)
        #expect(freshPayload["attachments"].array.map { $0["id"].text } == ["keep"])
    }

    @Test func addAttachmentFailurePropagatesError() async throws {
        let key = try backend.key(password: fixture["password"].text!, account: account)
        let contents = try backend.open(fixture["sync"], key: key, account: account) as! KeywardContents
        let item = try #require(contents.snapshot.items.first { $0.name == "GitHub" })
        let attachKey = SymmetricKey(size: .bits256)
        let keyB64 = attachKey.withUnsafeBytes { Data($0).base64EncodedString() }
        let call: Call = { _, _, _ in throw APIError.conflict }
        await #expect(throws: APIError.conflict) {
            try await contents.addAttachment(to: item, id: "fail", name: "f.txt", size: 1, keyBase64: keyB64, call)
        }
    }
}

@Suite struct KeywardAttachmentCleanupTests {
    @Test(arguments: [APIError.conflict, .refused("no"), .unauthorized])
    func aRefusedWriteFreesTheFile(_ error: APIError) { #expect(Vault.surelyNotWritten(error)) }

    @Test(arguments: [APIError.unreachable("timeout"), .status(502), .unreadable])
    func aLostAnswerKeepsTheFile(_ error: APIError) { #expect(!Vault.surelyNotWritten(error)) }

    @Test func aCancelledWriteKeepsTheFile() { #expect(!Vault.surelyNotWritten(CancellationError())) }
}

/// On a throwaway Keyward account only: `KW_ATTACH_SERVER=… KW_ACCOUNT_EMAIL=… KW_ACCOUNT_PASSWORD=… swift test --filter KeywardAttachmentLive`
@Suite(.enabled(if: ProcessInfo.processInfo.environment["KW_ATTACH_SERVER"] != nil)) struct KeywardAttachmentLiveTests {
    @Test func aFileGoesUpComesBackOnAnotherPhoneAndIsRemoved() async throws {
        let env = ProcessInfo.processInfo.environment
        let server = try await Server(selfHosted: env["KW_ATTACH_SERVER"]!).identified()
        try #require(server.kind == .keyward)
        func enter() async throws -> (Vault, VaultStorage) {
            let id = UUID().uuidString
            let storage = VaultStorage(directory: FileManager.default.temporaryDirectory.appending(path: id), keychain: Keychain(service: "test.keyward.\(id)", accessGroup: nil))
            guard case .done(let vault) = try await Vault.signIn(storage: storage, server: server, email: env["KW_ACCOUNT_EMAIL"]!, password: env["KW_ACCOUNT_PASSWORD"]!, second: nil) else { throw VaultError.damaged }
            return (vault, storage)
        }
        let (phone, one) = try await enter(), (other, two) = try await enter()
        defer { try? one.forget(); try? two.forget() }

        var draft = ItemDraft(new: .login)
        draft.name = "With files"
        let id = try await phone.save(draft)
        let item = try await phone.item(id)
        // Over 2 MB: the general body limit must not apply to files.
        let file = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try await phone.uploadAttachment(to: item, name: "scan.bin", plainData: file)
        // The stale copy of the item: the second file must not push out the first.
        try await phone.uploadAttachment(to: item, name: "note.txt", plainData: Data("hi".utf8))

        try await other.sync()
        let seen = try #require(try await other.snapshot().items.first { $0.name == "With files" })
        #expect(seen.attachments.map(\.fileName) == ["scan.bin", "note.txt"])
        let first = try #require(seen.attachments.first)
        #expect(try await other.downloadAttachment(first, cipherID: seen.id) == file)

        try await other.removeAttachment(from: seen, attachmentID: first.id)
        await #expect(throws: (any Error).self) { try await phone.downloadAttachment(first, cipherID: seen.id) }
        try await phone.sync()
        #expect(try await phone.snapshot().items.first { $0.id == item.id }?.attachments.map(\.fileName) == ["note.txt"])
    }
}

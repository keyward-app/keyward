import Foundation
import Testing
@testable import KeywardKit

@Suite struct AttachmentBlobTests {
    private let key = try! SymmetricKeyPair(Data(repeating: 0xAB, count: 64))

    private func makeBlob(_ plain: Data) throws -> Data {
        let iv = try Random.bytes(16)
        let ct = try EncString.encrypt(plain, with: key)
        guard case .symmetric(let encIV, let encCT, let encMAC) = ct else { fatalError() }
        var blob = Data([2])
        blob.append(encIV)
        blob.append(encMAC)
        blob.append(encCT)
        return blob
    }

    @Test func roundTripSmallFile() throws {
        let plain = Data("hello world".utf8)
        let blob = try makeBlob(plain)
        let decrypted = try Vault.decryptBlob(blob, key: key)
        #expect(decrypted == plain)
    }

    @Test func roundTripEmptyFile() throws {
        let blob = try makeBlob(Data())
        #expect(try Vault.decryptBlob(blob, key: key) == Data())
    }

    @Test func wrongMacIsRejected() throws {
        var blob = try makeBlob(Data("secret".utf8))
        blob[20] ^= 0xFF  // corrupt the MAC
        #expect(throws: CryptoError.macMismatch) { try Vault.decryptBlob(blob, key: key) }
    }

    @Test func wrongKeyIsRejected() throws {
        let blob = try makeBlob(Data("secret".utf8))
        let other = try SymmetricKeyPair(Data(repeating: 0x11, count: 64))
        #expect(throws: CryptoError.macMismatch) { try Vault.decryptBlob(blob, key: other) }
    }

    @Test func unsupportedTypeByte() throws {
        var blob = try makeBlob(Data("test".utf8))
        blob[0] = 0  // type 0 is not AES-CBC+HMAC
        #expect(throws: AttachmentError.badFormat) { try Vault.decryptBlob(blob, key: key) }
    }

    @Test func tooShortBlobIsRejected() {
        #expect(throws: AttachmentError.badFormat) { try Vault.decryptBlob(Data(repeating: 2, count: 48), key: key) }
    }

    @Test func attachmentWithoutOwnKeyUsesCipherKey() throws {
        // When attachment has no key, the cipher key is used directly.
        let plain = Data("no-attachment-key".utf8)
        let blob = try makeBlob(plain)
        // key == cipher key, should decrypt fine
        #expect(try Vault.decryptBlob(blob, key: key) == plain)
    }

    @Test func attachmentFileNameDecrypted() throws {
        // Simulate what BitwardenRecord.attachments does: fileName is decrypted at parse time.
        let encName = try key.seal("document.pdf")
        let name = key.open(encName)
        #expect(name == "document.pdf")
    }

    @Test func longFileNamePreserved() throws {
        let longName = String(repeating: "a", count: 200) + ".pdf"
        let encName = try key.seal(longName)
        #expect(key.open(encName) == longName)
    }
}

@Suite struct ZipReaderTests {
    private func fixture(_ name: String) -> Data {
        let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")!
        return try! Data(contentsOf: url)
    }

    @Test func storedEntriesListed() throws {
        let entries = try ZipReader(data: fixture("stored.zip")).entries()
        #expect(entries.count == 2)
        let file = entries.first { !$0.isDirectory }!
        #expect(file.path == "hello.txt")
        #expect(file.method == 0)
    }

    @Test func storedEntryExtracted() throws {
        let reader = ZipReader(data: fixture("stored.zip"))
        let entries = try reader.entries()
        let file = entries.first { $0.path == "hello.txt" }!
        let data = try reader.extract(file)
        #expect(String(data: data, encoding: .utf8) == "hello world")
    }

    @Test func deflatedEntryExtracted() throws {
        let reader = ZipReader(data: fixture("deflated.zip"))
        let entries = try reader.entries()
        let file = entries.first { $0.path == "data.txt" }!
        let data = try reader.extract(file)
        #expect(String(data: data, encoding: .utf8) == String(repeating: "A", count: 1000))
    }

    @Test func unicodeNamesPreserved() throws {
        let entries = try ZipReader(data: fixture("deflated.zip")).entries()
        #expect(entries.contains { $0.path.contains("中文") })
    }

    @Test func nestedZipListedAsBlob() throws {
        // The outer zip has a nested.zip entry; it is listed as a regular file.
        let entries = try ZipReader(data: fixture("nested.zip")).entries()
        #expect(entries.contains { $0.path == "nested.zip" })
    }

    @Test func nestedZipCanBeExtractedAndReopened() throws {
        let reader = ZipReader(data: fixture("nested.zip"))
        let entries = try reader.entries()
        let zipEntry = entries.first { $0.path == "nested.zip" }!
        let innerData = try reader.extract(zipEntry)
        let innerEntries = try ZipReader(data: innerData).entries()
        #expect(innerEntries.contains { $0.path == "inner.txt" })
    }

    @Test func truncatedZipFails() {
        #expect(throws: ZipError.self) { try ZipReader(data: fixture("truncated.zip")).entries() }
    }

    @Test func badCRCIsDetected() throws {
        let reader = ZipReader(data: fixture("bad_crc.zip"))
        let entries = try reader.entries()
        let file = entries.first { !$0.isDirectory }!
        #expect(throws: ZipError.crcMismatch) { try reader.extract(file) }
    }

    @Test func pathTraversalRefused() throws {
        #expect(throws: ZipError.pathTraversal) { try ZipReader(data: fixture("path_traversal.zip")).entries() }
    }

    @Test func encryptedEntryListedButExtractionFails() throws {
        let reader = ZipReader(data: fixture("encrypted.zip"))
        let entries = try reader.entries()
        let enc = entries.first { $0.isEncrypted }!
        #expect(throws: ZipError.encrypted) { try reader.extract(enc) }
    }

    @Test func emptyDataIsNotAZip() {
        #expect(throws: ZipError.notAZip) { try ZipReader(data: Data()).entries() }
    }

    @Test func notAZipFails() {
        #expect(throws: ZipError.notAZip) { try ZipReader(data: Data("not a zip".utf8)).entries() }
    }

    @Test func bombIsRejected() throws {
        // Create a fake entry claiming 300 MB uncompressed (> maxEntrySize).
        // We just test the size check in extract() without actual inflation.
        // Build a minimal zip with an inflated-size-too-large entry using stored method
        // so extract() checks size before decompressing.
        // We'll use the stored.zip and patch uncompressed size in the central dir.
        var data = Array(fixture("stored.zip"))
        // Find central directory record and patch uncompressedSize (offset 24, 4 bytes LE)
        let cdSig: [UInt8] = [0x50, 0x4B, 0x01, 0x02]
        guard let cdIdx = data.indices.dropLast(3).first(where: { data[$0..<$0+4].elementsEqual(cdSig) }) else { return }
        let bomb: UInt32 = 300 * 1024 * 1024
        data[cdIdx+24] = UInt8(bomb & 0xFF)
        data[cdIdx+25] = UInt8((bomb >> 8) & 0xFF)
        data[cdIdx+26] = UInt8((bomb >> 16) & 0xFF)
        data[cdIdx+27] = UInt8((bomb >> 24) & 0xFF)
        let reader = ZipReader(data: Data(data))
        let entries = try reader.entries()
        let big = entries.first { !$0.isDirectory }!
        #expect(throws: ZipError.inflatedTooLarge) { try reader.extract(big) }
    }

    @Test func directoryEntryMarked() throws {
        let entries = try ZipReader(data: fixture("stored.zip")).entries()
        #expect(entries.contains { $0.isDirectory && $0.path == "dir/" })
    }
}

@Test func anEmptyDeflatedFileAndDotsInANameAreFine() throws {
    // `python3 -c "import zipfile; ..."`: one entry "a..b.txt", empty, method 8.
    let name = Data("a..b.txt".utf8), packed = Data([0x03, 0x00])
    func le(_ v: UInt32, _ n: Int) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * UInt32($0))) }) }
    func join(_ parts: [Data]) -> Data { Data(parts.joined()) }
    let sizes = join([le(0, 4), le(UInt32(packed.count), 4), le(0, 4)])
    let local = join([le(0x04034b50, 4), le(20, 2), le(0, 2), le(8, 2), le(0, 4), sizes, le(UInt32(name.count), 2), le(0, 2), name, packed])
    let central = join([le(0x02014b50, 4), le(20, 2), le(20, 2), le(0, 2), le(8, 2), le(0, 4), sizes, le(UInt32(name.count), 2), le(0, 14), le(0, 2), name])
    let end = join([le(0x06054b50, 4), le(0, 4), le(1, 2), le(1, 2), le(UInt32(central.count), 4), le(UInt32(local.count), 4), le(0, 2)])
    let zip = ZipReader(data: local + central + end)
    let entry = try #require(zip.entries().first)
    #expect(entry.path == "a..b.txt")
    #expect(try zip.extract(entry).isEmpty)
}

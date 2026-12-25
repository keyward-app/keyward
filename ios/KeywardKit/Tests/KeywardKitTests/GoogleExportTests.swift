import Foundation
import Testing
@testable import KeywardKit

@Suite struct GoogleExportTests {
    private func varint(_ n: UInt64) -> Data {
        var n = n, out = Data()
        repeat {
            out.append(UInt8(n & 0x7f) | (n > 0x7f ? 0x80 : 0))
            n >>= 7
        } while n > 0
        return out
    }

    private func number(_ field: UInt64, _ value: UInt64) -> Data { varint(field << 3) + varint(value) }
    private func bytes(_ field: UInt64, _ value: Data) -> Data { varint(field << 3 | 2) + varint(UInt64(value.count)) + value }

    private func entry(_ secret: String, name: String, issuer: String = "", algorithm: UInt64 = 1, digits: UInt64 = 1, type: UInt64 = 2) -> Data {
        bytes(1, bytes(1, Data(secret.utf8)) + bytes(2, Data(name.utf8)) + bytes(3, Data(issuer.utf8))
            + number(4, algorithm) + number(5, digits) + number(6, type))
    }

    private func address(_ payload: Data) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return "otpauth-migration://offline?data=" + payload.base64EncodedString().addingPercentEncoding(withAllowedCharacters: allowed)!
    }

    /// The example that circulates with every decoder of this format.
    @Test func knownExport() throws {
        let export = try #require(GoogleExport("otpauth-migration://offline?data=CjEKCkhlbGxvId6tvu8SGEV4YW1wbGU6YWxpY2VAZ29vZ2xlLmNvbRoHRXhhbXBsZTAC"))
        let entry = try #require(export.entries.first)
        #expect(export.entries.count == 1 && entry.issuer == "Example" && entry.account == "alice@google.com")
        #expect(try #require(entry.totp).secret == Data([0x48, 0x65, 0x6c, 0x6c, 0x6f, 0x21, 0xde, 0xad, 0xbe, 0xef]))
    }

    @Test func readsEveryField() throws {
        let export = try #require(GoogleExport(address(
            entry("12345678901234567890", name: "Bank & Co:me+1@x.com", issuer: "Bank & Co", algorithm: 2, digits: 2)
                + number(2, 1) + number(3, 3) + number(4, 1) + number(5, 77))))
        #expect(export.part == 1 && export.parts == 3 && export.batch == 77)
        let totp = try #require(export.entries.first?.totp)
        #expect(totp.algorithm == .sha256 && totp.digits == 8 && totp.period == 30)
        #expect(totp.issuer == "Bank & Co" && totp.account == "me+1@x.com")
        #expect(totp.secret == Data("12345678901234567890".utf8))
    }

    @Test func whatCannotBeKeptIsShownNotDropped() throws {
        let export = try #require(GoogleExport(address(
            entry("a", name: "counter", type: 1) + entry("b", name: "md5", algorithm: 4) + entry("c", name: "good"))))
        #expect(export.entries.map { $0.totp != nil } == [false, false, true])
        #expect(export.entries.map(\.account) == ["counter", "md5", "good"])
    }

    /// A plus sign in base64 survives both ways of writing it.
    @Test func plusInBase64() throws {
        let payload = entry("\u{3e}\u{3e}\u{3e}~~~???", name: "a") + bytes(9, Data([0xfb, 0xef, 0xbe, 0xfb, 0xef, 0xbe]))
        #expect(payload.base64EncodedString().contains("+"))
        #expect(GoogleExport("otpauth-migration://offline?data=" + payload.base64EncodedString()) != nil)
        #expect(GoogleExport(address(payload)) != nil)
    }

    @Test func brokenIsRefused() {
        let whole = entry("12345678901234567890", name: "a")
        #expect(GoogleExport(address(whole.dropLast(3))) == nil)
        #expect(GoogleExport(address(Data([0x0a, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff]))) == nil)
        for text in ["", "otpauth://totp/a?secret=GEZDGNBV", "otpauth-migration://offline", "otpauth-migration://offline?data=", "otpauth-migration://offline?data=%%%"] {
            #expect(GoogleExport(text) == nil)
        }
    }
}

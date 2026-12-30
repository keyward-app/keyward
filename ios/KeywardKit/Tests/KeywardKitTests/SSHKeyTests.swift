import Foundation
import Testing
@testable import KeywardKit

@Suite struct SSHKeyTests {
    private func fixture(_ name: String) throws -> String {
        try String(contentsOf: Bundle.module.resourceURL!.appending(path: "Fixtures/ssh/\(name)"), encoding: .utf8)
    }

    /// The same files and values as in the tests of `crates/sshkey`: the old client shows the same.
    @Test func keysOfTheOldClientsTestsGiveTheSame() throws {
        let key = try SSHKey.read(fixture("ed25519"))
        #expect(key.fingerprint == "SHA256:/isoPc4zsyI5eGGgBTllIrgXx/hHi7HWN3AqKBECz5w")
        #expect(key.publicKey == "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIACnh8bnnktS8RgGbWJqbI4+BOKen7uiuFML8UogMdp+ test@keyward")
        #expect(try SSHKey.read(fixture("rsa_pkcs1")).fingerprint == "SHA256:tR70x1hZkzQ5uhFUie9wTgz8qHeuEh3LeN7j+8lizi4")
        let eight = try SSHKey.read(fixture("rsa_pkcs8"))
        #expect(eight.fingerprint == "SHA256:L1cTqEUTMHxe9NJo3/6hFf92vyHeJUWU86/D79EogJk" && !eight.publicKey.hasSuffix(" "))
        #expect(eight.privateKey.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----\n"))
    }

    @Test func aFieldOfOneLineLosesTheBreaksAndNothingElse() throws {
        let text = try fixture("ed25519")
        #expect(try SSHKey.read(text.replacing("\n", with: " ")).publicKey == SSHKey.read(text).publicKey)
        #expect(try SSHKey.read(text.replacing("\n", with: "")).publicKey == SSHKey.read(text).publicKey)
    }

    @Test func whatIsNotAKeyIsNamed() throws {
        func problem(_ text: String) -> SSHKey.Problem? { do { _ = try SSHKey.read(text); return nil } catch { return error as? SSHKey.Problem } }
        #expect(problem(" \n") == .empty)
        #expect(problem("ssh-ed25519 AAAA me") == .isPublic)
        #expect(problem("hello") == .unsupported)
        #expect(try problem(fixture("ed25519_locked")) == .hasPassphrase)
        #expect(problem("-----BEGIN RSA PRIVATE KEY-----\nProc-Type: 4,ENCRYPTED\n-----END RSA PRIVATE KEY-----") == .hasPassphrase)
        #expect(problem("-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----") == .damaged)
        // Every cut of a file is refused, and none brings the app down.
        let whole = try fixture("ed25519").components(separatedBy: "\n").dropFirst().dropLast(2).joined()
        let bytes = Data(base64Encoded: whole)!
        for length in stride(from: 0, to: bytes.count - 8, by: 3) {
            #expect(problem("-----BEGIN OPENSSH PRIVATE KEY-----\(bytes.prefix(length).base64EncodedString())-----END OPENSSH PRIVATE KEY-----") == .damaged)
        }
    }

    @Test func aPublicHalfOfAnotherKeyIsRefused() throws {
        let mine = try SSHKey.generate(.ed25519), other = try SSHKey.generate(.ed25519)
        func blob(_ key: SSHKey) -> Data { Data(base64Encoded: String(key.publicKey.split(separator: " ")[1]))! }
        var file = Data(base64Encoded: mine.privateKey.components(separatedBy: "\n").dropFirst().dropLast(2).joined())!
        file.replaceSubrange(file.range(of: blob(mine))!, with: blob(other))
        #expect(throws: SSHKey.Problem.damaged) { try SSHKey.read("-----BEGIN OPENSSH PRIVATE KEY-----\(file.base64EncodedString())-----END OPENSSH PRIVATE KEY-----") }
    }

    /// The private numbers of RSA stand between the public ones and the comment, 648 bytes of them in a key of 2048 bits.
    @Test func aDamagedNumberOfRSAIsFound() throws {
        let key = try SSHKey.read(fixture("rsa_pkcs1"))
        let whole = Data(base64Encoded: key.privateKey.components(separatedBy: "\n").dropFirst().dropLast(2).joined())!
        func read(_ file: Data) throws -> SSHKey { try SSHKey.read("-----BEGIN OPENSSH PRIVATE KEY-----\(file.base64EncodedString())-----END OPENSSH PRIVATE KEY-----") }
        #expect(try read(whole).publicKey == key.publicKey)
        for back in stride(from: 40, to: 640, by: 53) {
            var file = whole
            file[file.count - back] ^= 0x10
            #expect(throws: SSHKey.Problem.damaged, "\(back) from the end") { try read(file) }
        }
    }

    #if os(macOS)
    private func keygen(_ arguments: String..., input: Data = Data()) throws -> String {
        let run = Process(), out = Pipe(), into = Pipe()
        run.executableURL = URL(filePath: "/usr/bin/ssh-keygen")
        run.arguments = arguments
        (run.standardOutput, run.standardError, run.standardInput) = (out, FileHandle.nullDevice, into)
        try run.run()
        try into.fileHandleForWriting.write(contentsOf: input)
        try into.fileHandleForWriting.close()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        run.waitUntilExit()
        try #require(run.terminationStatus == 0, "ssh-keygen \(arguments.first ?? "")")
        return text.trimmingCharacters(in: .newlines)
    }

    private func inFolder(_ work: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "keyward-ssh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        try work(folder)
    }

    @Test(arguments: [("ed25519", "256"), ("rsa", "2048"), ("rsa", "3072"), ("ecdsa", "256"), ("ecdsa", "384"), ("ecdsa", "521")])
    func keysOfSshKeygenAreRead(kind: String, bits: String) throws {
        try inFolder { folder in
            let path = folder.appending(path: "key").path
            _ = try keygen("-q", "-t", kind, "-b", bits, "-N", "", "-C", "me@home", "-f", path)
            let key = try SSHKey.read(String(contentsOfFile: path, encoding: .utf8))
            #expect(try key.publicKey == String(contentsOfFile: path + ".pub", encoding: .utf8).trimmingCharacters(in: .newlines))
            #expect(try keygen("-l", "-f", path).split(separator: " ")[1] == key.fingerprint)
            #expect(try SSHKey.read(key.privateKey).publicKey == key.publicKey)
        }
    }

    @Test(arguments: [SSHKey.Algorithm.ed25519, .rsa4096]) func sshTakesTheKeysMadeHere(algorithm: SSHKey.Algorithm) throws {
        let key = try SSHKey.generate(algorithm, comment: " prod\nserver ")
        #expect(key.publicKey.hasSuffix(" prod server"))
        #expect(SSHKey.algorithm(of: key.publicKey) == (algorithm == .ed25519 ? "Ed25519" : "RSA"))
        try inFolder { folder in
            let path = folder.appending(path: "key").path
            #expect(FileManager.default.createFile(atPath: path, contents: Data(key.privateKey.utf8), attributes: [.posixPermissions: 0o600]))
            #expect(try keygen("-y", "-f", path) == key.publicKey)
            let line = try keygen("-l", "-f", path).split(separator: " ")
            #expect(line[0] == (algorithm == .ed25519 ? "256" : "4096") && line[1] == key.fingerprint)
            // The private half really signs for the public one.
            let signed = try keygen("-Y", "sign", "-n", "test", "-f", path, input: Data("words".utf8))
            try Data(signed.utf8 + [10]).write(to: folder.appending(path: "sig"))
            try Data("me \(key.publicKey)\n".utf8).write(to: folder.appending(path: "signers"))
            _ = try keygen("-Y", "verify", "-n", "test", "-I", "me", "-f", folder.appending(path: "signers").path, "-s", folder.appending(path: "sig").path, input: Data("words".utf8))
        }
    }
    #endif
}

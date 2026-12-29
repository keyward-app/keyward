#if os(macOS)
import CryptoKit
import Foundation
import Security

/// Who signed a program, and which build of it this is.
public struct CodeIdentity: Hashable, Sendable {
    public let identifier: String
    /// Of these very bytes: another build has another one.
    public let hash: Data
    /// Signed by the maker of this app, and unchanged since.
    public let isOurs: Bool
    public init(identifier: String, hash: Data, isOurs: Bool) { (self.identifier, self.hash, self.isOurs) = (identifier, hash, isOurs) }
}

/// Whoever holds the service's socket.
public struct ServiceAnswer: Hashable, Sendable {
    public let pid: Int32
    /// The build of the process, not of the file it was started from; nil when the two differ by now, or it is not signed.
    public let hash: Data?
    /// What it says of itself. Nil when it did not answer this app, as one from before the Mac app does not.
    public let version: String?
    public init(pid: Int32, hash: Data?, version: String?) { (self.pid, self.hash, self.version) = (pid, hash, version) }
}

/// What installing the service asks of the Mac besides files. The real one in the app, a recording one in tests.
public protocol ServiceSystem: Sendable {
    /// Whether launchd knows the job. Throws when launchd could not be asked, which is not a no.
    func isLoaded(_ label: String) throws -> Bool
    /// Gives launchd the job. That it runs is told by `answer` alone.
    func load(_ plist: URL, _ label: String) throws
    /// Until the next login, or `load`. Comes back when the job is gone.
    func unload(_ label: String) throws
    func identity(of program: URL) -> CodeIdentity?
    func answer(at socket: URL) -> ServiceAnswer?
    func wait(_ time: Duration)
}

public struct RealServiceSystem: ServiceSystem {
    public init() {}

    private var domain: String { "gui/\(getuid())" }
    /// What launchctl says of a job launchd does not know.
    private static let unknownJob: Set<Int32> = [3, 113]

    @discardableResult private func launchctl(_ words: String...) throws -> Int32 {
        let run = Process(), ended = DispatchSemaphore(value: 0)
        (run.executableURL, run.arguments) = (URL(filePath: "/bin/launchctl"), words)
        (run.standardInput, run.standardOutput, run.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice)
        run.terminationHandler = { _ in ended.signal() }
        do { try run.run() } catch { throw ServiceFault.launchd(error.localizedDescription) }
        guard ended.wait(timeout: .now() + 20) == .success else {
            run.terminate()
            throw ServiceFault.launchd("launchctl \(words[0]): 20 s")
        }
        return run.terminationStatus
    }

    public func isLoaded(_ label: String) throws -> Bool {
        let said = try launchctl("print", "\(domain)/\(label)")
        if said == 0 { return true }
        guard Self.unknownJob.contains(said) else { throw ServiceFault.launchd("launchctl print: \(said)") }
        return false
    }

    public func load(_ plist: URL, _ label: String) throws {
        // One turned off is refused by bootstrap.
        try launchctl("enable", "\(domain)/\(label)")
        let said = try launchctl("bootstrap", domain, plist.path)
        guard try isLoaded(label) else { throw ServiceFault.launchd("launchctl bootstrap: \(said)") }
    }

    public func unload(_ label: String) throws {
        let said = try launchctl("bootout", "\(domain)/\(label)")
        // It answers before the job is gone, and a load in between is lost.
        for _ in 0..<60 {
            if try !isLoaded(label) { return }
            wait(.milliseconds(250))
        }
        throw ServiceFault.launchd("launchctl bootout: \(said)")
    }

    public func wait(_ time: Duration) { usleep(UInt32(time / .microseconds(1))) }

    public func answer(at socket: URL) -> ServiceAnswer? {
        let line = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard line >= 0 else { return nil }
        defer { close(line) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(socket.path.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        let isThere = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(line, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
        }
        guard isThere else { return nil }
        var token = audit_token_t(), size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(line, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 else { return ServiceAnswer(pid: -1, hash: nil, version: nil) }
        let version = (try? DaemonClient.now(["op": "status"]))?["version"].text
        return ServiceAnswer(pid: audit_token_to_pid(token), hash: Self.build(of: token), version: version)
    }

    private static func build(of token: audit_token_t) -> Data? {
        let who = [kSecGuestAttributeAudit: withUnsafeBytes(of: token) { Data($0) }] as CFDictionary
        var code: SecCode?, still: SecStaticCode?, info: CFDictionary?
        // The check holds the file against what the kernel runs: an old process on a new file does not pass for the new one.
        guard SecCodeCopyGuestWithAttributes(nil, who, [], &code) == errSecSuccess, let code, SecCodeCheckValidity(code, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &still) == errSecSuccess, let still, SecCodeCopySigningInformation(still, [], &info) == errSecSuccess else { return nil }
        return (info as? [CFString: Any])?[kSecCodeInfoUnique] as? Data
    }

    public func identity(of program: URL) -> CodeIdentity? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(program as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, [], &info) == errSecSuccess, let info = info as? [CFString: Any],
              let name = info[kSecCodeInfoIdentifier] as? String, let hash = info[kSecCodeInfoUnique] as? Data else { return nil }
        let strict = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        return CodeIdentity(identifier: name, hash: hash, isOurs: Self.own.map { SecStaticCodeCheckValidity(code, strict, $0) == errSecSuccess } ?? false)
    }

    /// Signed with the very certificate of this app: the daemon asks the same of whoever speaks to it. Only a certificate that is its
    /// own root will do for now: the daemon tells its own programs by the root, and Apple's is that of every developer.
    private static var own: SecRequirement? {
        var me: SecCode?, still: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &still) == errSecSuccess, let still,
              SecCodeCopySigningInformation(still, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let chain = (info as? [CFString: Any])?[kSecCodeInfoCertificates] as? [SecCertificate], chain.count == 1, let leaf = chain.first else { return nil }
        let print = SHA1.hex(SecCertificateCopyData(leaf) as Data)
        var made: SecRequirement?
        return SecRequirementCreateWithString("certificate leaf = H\"\(print)\"" as CFString, [], &made) == errSecSuccess ? made : nil
    }
}

private enum SHA1 {
    /// The language of requirements names a certificate by this digest and no other.
    static func hex(_ data: Data) -> String { Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
#endif

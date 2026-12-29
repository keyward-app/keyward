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

/// What installing the service asks of the Mac besides files. The real one in the app, a recording one in tests.
public protocol ServiceSystem: Sendable {
    /// Whether launchd knows the job.
    func isLoaded(_ label: String) -> Bool
    func load(_ plist: URL, _ label: String) throws
    /// Until the next login, or `load`.
    func unload(_ label: String) throws
    func identity(of program: URL) -> CodeIdentity?
}

public struct RealServiceSystem: ServiceSystem {
    public init() {}

    private var domain: String { "gui/\(getuid())" }

    @discardableResult private func launchctl(_ words: String...) -> Int32 {
        let run = Process()
        (run.executableURL, run.arguments) = (URL(filePath: "/bin/launchctl"), words)
        (run.standardOutput, run.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
        do { try run.run() } catch { return -1 }
        run.waitUntilExit()
        return run.terminationStatus
    }

    public func isLoaded(_ label: String) -> Bool { launchctl("print", "\(domain)/\(label)") == 0 }

    public func load(_ plist: URL, _ label: String) throws {
        launchctl("bootstrap", domain, plist.path)
        // A job that was there already refuses the first and takes the second.
        guard launchctl("kickstart", "\(domain)/\(label)") == 0 else { throw ServiceFault.notStarted }
    }

    public func unload(_ label: String) throws {
        launchctl("bootout", "\(domain)/\(label)")
        // It answers before the job is gone, and a load in between is lost.
        for _ in 0..<40 {
            if !isLoaded(label) { return }
            usleep(250_000)
        }
        throw ServiceFault.notStopped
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

    /// Signed with the very certificate of this app: the daemon asks the same of whoever speaks to it.
    private static var own: SecRequirement? {
        var me: SecCode?, still: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &still) == errSecSuccess, let still,
              SecCodeCopySigningInformation(still, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let chain = (info as? [CFString: Any])?[kSecCodeInfoCertificates] as? [SecCertificate], let leaf = chain.first else { return nil }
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

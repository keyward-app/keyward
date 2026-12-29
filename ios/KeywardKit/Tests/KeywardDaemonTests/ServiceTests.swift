#if os(macOS)
import Foundation
import Synchronization
import Testing
@testable import KeywardDaemon

/// launchd and signatures that only write down what was asked of them.
private final class FakeMac: ServiceSystem {
    struct Told { var loaded = false, words: [String] = [], refusals = 0, foreign: Set<String> = [] }
    let told = Mutex(Told())
    var words: [String] { told.withLock { $0.words } }

    func isLoaded(_: String) -> Bool { told.withLock { $0.loaded } }
    func load(_ plist: URL, _ label: String) throws {
        try told.withLock {
            $0.words.append("load \(label)")
            if $0.refusals > 0 { $0.refusals -= 1; throw ServiceFault.notStarted }
            $0.loaded = true
        }
    }
    func unload(_ label: String) throws { told.withLock { $0.words.append("unload \(label)"); $0.loaded = false } }
    /// A program of the tests is its identifier, a space and its build.
    func identity(of program: URL) -> CodeIdentity? {
        guard let body = try? Data(contentsOf: program), let name = String(decoding: body, as: UTF8.self).split(separator: " ").first else { return nil }
        return CodeIdentity(identifier: String(name), hash: body, isOurs: !told.withLock { $0.foreign.contains(String(name)) })
    }
}

@Suite struct ServiceTests {
    private let root: URL, places: ServicePlaces, mac = FakeMac()
    private var files: FileManager { .default }

    init() throws {
        root = URL.temporaryDirectory.appending(path: "kw-service-\(UUID().uuidString)")
        places = ServicePlaces(home: root.appending(path: "home"), carried: root.appending(path: "app"))
        try FileManager.default.createDirectory(at: root.appending(path: "home/Library/Application Support/Arc/User Data"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appending(path: "app"), withIntermediateDirectories: true)
        try carry("one")
    }
    private func carry(_ build: String) throws {
        for (file, name) in ServicePlaces.programs { try Data("\(name) \(build)".utf8).write(to: places.carried.appending(path: file)) }
    }
    private func read(_ file: URL) -> String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
    private var installer: ServiceInstaller { ServiceInstaller(places: places, system: mac) }
    /// As scripts/install.sh leaves it.
    private func oldInstall() throws {
        for folder in [places.bin, places.data, places.plist.deletingLastPathComponent()] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data("me.loper.cli old".utf8).write(to: places.command)
        try PropertyListSerialization.data(fromPropertyList: ["Label": "me.loper", "EnvironmentVariables": ["PATH": "/bin"]], format: .xml, options: 0).write(to: places.plist)
        mac.told.withLock { $0.loaded = true }
    }
    private func done() { try? files.removeItem(at: root) }

    @Test func installsUpdatesStopsAndStarts() throws {
        defer { done() }
        #expect(installer.state() == .none(hasData: false))
        try installer.install()
        #expect(installer.state() == .ours(isCurrent: true, isRunning: true))
        #expect(mac.words == ["load me.loper"])
        #expect(files.isExecutableFile(atPath: places.command.path))
        let job = NSDictionary(contentsOf: places.plist)
        #expect(job?["ProgramArguments"] as? [String] == [places.command.path, "daemon", "--source", "vault"])
        #expect(installer.bridges().map(\.browser) == ["Arc"] && installer.bridges().allSatisfy(\.isReady))

        try carry("two")
        #expect(installer.state() == .ours(isCurrent: false, isRunning: true))
        try installer.install()
        #expect(read(places.command) == "me.loper.cli two")
        #expect(try files.contentsOfDirectory(atPath: places.bin.path).sorted() == ["keyward", "keyward-passkey-host"], "nothing half-made is left")

        try installer.stop()
        #expect(installer.state() == .ours(isCurrent: true, isRunning: false))
        try installer.start()
        #expect(installer.state() == .ours(isCurrent: true, isRunning: true))
    }

    @Test func anInstallOfTheOldWayIsKnownAndLeftAlone() throws {
        defer { done() }
        try oldInstall()
        let plist = read(places.plist)
        #expect(installer.state() == .another(isRunning: true))
        #expect(throws: ServiceFault.anotherInstall) { try installer.install() }
        #expect(read(places.command) == "me.loper.cli old" && read(places.plist) == plist && mac.words.isEmpty)

        try installer.install(replacing: true)
        #expect(installer.state() == .ours(isCurrent: true, isRunning: true))
        #expect(mac.words == ["unload me.loper", "load me.loper"])
        let backup = places.data.appending(path: "backup")
        let kept = try #require(try files.contentsOfDirectory(at: backup, includingPropertiesForKeys: nil).first)
        #expect(read(kept.appending(path: "keyward")) == "me.loper.cli old" && read(kept.appending(path: "me.loper.plist")) == plist)
    }

    @Test func aCommandOrItsLeftoverDataAreSeen() throws {
        defer { done() }
        try files.createDirectory(at: places.data, withIntermediateDirectories: true)
        #expect(installer.state() == .none(hasData: true))
        try files.createDirectory(at: places.bin, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: places.command, withDestinationURL: root.appending(path: "gone"))
        #expect(installer.state() == .another(isRunning: false), "a link to nowhere is somebody's too")
    }

    @Test func theFormerOneComesBackWhenTheNewOneDoesNotStart() throws {
        defer { done() }
        try oldInstall()
        let plist = read(places.plist)
        mac.told.withLock { $0.refusals = 1 }
        #expect(throws: ServiceFault.notStarted) { try installer.install(replacing: true) }
        #expect(read(places.command) == "me.loper.cli old" && read(places.plist) == plist)
        #expect(!files.fileExists(atPath: places.bin.appending(path: "keyward-passkey-host").path))
        #expect(installer.state() == .another(isRunning: true))
    }

    @Test func aProgramOfAnotherMakerIsNotInstalled() throws {
        defer { done() }
        mac.told.withLock { $0.foreign = ["me.loper.passkey-host"] }
        #expect(throws: ServiceFault.notOurs("keyward-passkey-host")) { try installer.install() }
        try Data("me.other one".utf8).write(to: places.carried.appending(path: "keyward"))
        #expect(throws: ServiceFault.notOurs("keyward")) { try installer.install() }
        #expect(!files.fileExists(atPath: places.command.path) && mac.words.isEmpty)
        #expect(try files.contentsOfDirectory(atPath: places.bin.path).isEmpty)
    }

    @Test func anAppWithoutAServiceSaysSo() throws {
        defer { done() }
        try files.removeItem(at: places.carried)
        #expect(!installer.carriesService)
        #expect(throws: ServiceFault.nothingToInstall) { try installer.install() }
    }
}
#endif

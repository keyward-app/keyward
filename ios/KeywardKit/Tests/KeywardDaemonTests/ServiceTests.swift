#if os(macOS)
import Foundation
import Synchronization
import Testing
@testable import KeywardDaemon

/// launchd, signatures and processes, invented. A program of the tests is its identifier, a space and its build.
private final class FakeMac: ServiceSystem {
    struct Told {
        var jobs: [String: Data] = [:], words: [String] = [], foreign: Set<String> = [], pids: Int32 = 100
        /// Builds that do not start, that die after their first word, and that do not speak to this app.
        var broken: Set<String> = [], dying: Set<String> = [], mute: Set<String> = []
        var byHand: Data?, version = "1.0.0", isOut = false, launchdIsSilent = false
    }
    let told = Mutex(Told())
    var words: [String] { told.withLock { $0.words } }
    var jobs: [String] { told.withLock { $0.jobs.keys.sorted() } }

    private func on(_ told: borrowing Told) throws { if told.isOut { throw PowerOut() } }
    func isLoaded(_ label: String) throws -> Bool {
        try told.withLock { try on($0); if $0.launchdIsSilent { throw ServiceFault.launchd("silent") }; return $0.jobs[label] != nil }
    }
    func load(_ plist: URL, _ label: String) throws {
        try told.withLock {
            try on($0)
            $0.words.append("load \(label)")
            guard let program = (NSDictionary(contentsOf: plist)?["ProgramArguments"] as? [String])?.first, let body = try? Data(contentsOf: URL(filePath: program)) else { throw ServiceFault.launchd("no program") }
            $0.jobs[label] = body
            $0.pids += 1
        }
    }
    func unload(_ label: String) throws { try told.withLock { try on($0); $0.words.append("unload \(label)"); $0.jobs[label] = nil } }
    func identity(of program: URL) -> CodeIdentity? {
        guard let body = try? Data(contentsOf: program), let name = Self.words(body).first else { return nil }
        return CodeIdentity(identifier: name, hash: body, isOurs: !told.withLock { $0.foreign.contains(name) })
    }
    func answer(at _: URL) -> ServiceAnswer? {
        told.withLock {
            if let body = $0.byHand { return ServiceAnswer(pid: 7, hash: body, version: "1.0.0") }
            guard !$0.isOut, let body = $0.jobs.values.first, let build = Self.words(body).last, !$0.broken.contains(build) else { return nil }
            if $0.dying.contains(build) { $0.pids += 1 }
            return ServiceAnswer(pid: $0.pids, hash: body, version: $0.mute.contains(build) ? nil : $0.version)
        }
    }
    func wait(_: Duration) {}
    private static func words(_ body: Data) -> [String] { String(decoding: body, as: UTF8.self).split(separator: " ").map(String.init) }
}
private struct PowerOut: Error {}

@Suite struct ServiceTests {
    private let root: URL, places: ServicePlaces, mac = FakeMac()
    private var files: FileManager { .default }

    init() throws {
        root = URL.temporaryDirectory.appending(path: "kw-service-\(UUID().uuidString)")
        places = ServicePlaces(home: root.appending(path: "home"), carried: root.appending(path: "app"), stamp: root.appending(path: "service.json"))
        try FileManager.default.createDirectory(at: root.appending(path: "home/Library/Application Support/Arc/User Data"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appending(path: "app"), withIntermediateDirectories: true)
        try carry("one", at: 1)
    }
    private func carry(_ build: String, version: String = "1.0.0", at: Int) throws {
        for (file, name) in ServicePlaces.programs { try Data("\(name) \(build)".utf8).write(to: places.carried.appending(path: file)) }
        try JSONEncoder().encode(ServiceStamp(version: version, at: at, commit: build)).write(to: places.stamp)
        mac.told.withLock { $0.version = version }
    }
    private func read(_ file: URL) -> String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
    private var installer: ServiceInstaller { ServiceInstaller(places: places, system: mac) }
    private var arc: URL { places.browsers[0].manifest }
    /// As scripts/install.sh leaves it.
    private func oldInstall(_ environment: [String: String] = ["PATH": "/bin", "MINE": "1"], words: [String] = ["daemon", "--source", "vault"]) throws {
        for folder in [places.bin, places.data, places.plist.deletingLastPathComponent(), arc.deletingLastPathComponent()] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data("me.loper.cli old".utf8).write(to: places.command)
        try Data("{\"name\":\"me.loper\",\"path\":\"/elsewhere\"}".utf8).write(to: arc)
        try PropertyListSerialization.data(fromPropertyList: ["Label": "me.loper", "ProgramArguments": [places.command.path] + words, "EnvironmentVariables": environment] as [String: Any], format: .xml, options: 0).write(to: places.plist)
        mac.told.withLock { $0.mute = ["old"] }
        try mac.load(places.plist, ServicePlaces.label)
        mac.told.withLock { $0.words = [] }
    }
    /// Every file of the home folder but the installer's own notes, and what launchd runs.
    private func everything() throws -> [String: String] {
        var all: [String: String] = [:]
        for path in try files.subpathsOfDirectory(atPath: places.home.path) where !path.hasPrefix(".keyward/service") && !path.hasPrefix(".keyward/backup") {
            let file = places.home.appending(path: path)
            var isFolder: ObjCBool = false
            if files.fileExists(atPath: file.path, isDirectory: &isFolder), isFolder.boolValue { continue }
            all[path] = read(file)
        }
        for (label, body) in mac.told.withLock({ $0.jobs }) { all["job \(label)"] = String(decoding: body, as: UTF8.self) }
        return all
    }
    enum Case: CaseIterable { case fresh, replace, update }
    private func prepare(_ what: Case) throws {
        switch what {
        case .fresh: break
        case .replace: try oldInstall()
        case .update: try installer.install(); try carry("two", at: 2)
        }
    }
    private func done() { try? files.removeItem(at: root) }

    @Test func installsUpdatesStopsAndStarts() throws {
        defer { done() }
        #expect(installer.state() == .none(hasData: false))
        try installer.install()
        #expect(installer.state() == .ours(.current, .runs))
        #expect(mac.words == ["load me.loper"] && !installer.hasPrevious)
        #expect((NSDictionary(contentsOf: places.plist)?["ProgramArguments"] as? [String]) == [places.command.path, "daemon", "--source", "vault"])
        #expect(installer.bridges().map(\.browser) == ["Arc"] && installer.bridges().allSatisfy(\.isReady))

        try carry("two", at: 2)
        #expect(installer.state() == .ours(.older, .runs))
        try installer.install()
        #expect(read(places.command) == "me.loper.cli two" && installer.hasPrevious)
        #expect(try files.contentsOfDirectory(atPath: places.bin.path).sorted() == ["keyward", "keyward-passkey-host"], "nothing half-made is left")

        try installer.stop()
        #expect(installer.state() == .ours(.current, .stopped))
        try installer.start()
        #expect(installer.state() == .ours(.current, .runs))
        try installer.bringBack()
        #expect(read(places.command) == "me.loper.cli one" && installer.state() == .ours(.older, .runs))
        try installer.bringBack()
        #expect(read(places.command) == "me.loper.cli two")
    }

    @Test func anInstallOfTheOldWayIsKnownLeftAloneAndComesBack() throws {
        defer { done() }
        try oldInstall()
        let before = try everything()
        #expect(installer.state() == .another(found: ["Library/LaunchAgents/me.loper.plist", ".local/bin/keyward", places.short(arc)], .runs))
        #expect(throws: ServiceFault.anotherInstall) { try installer.install() }
        #expect(try everything() == before && mac.words.isEmpty)

        try installer.install(replacing: true)
        #expect(installer.state() == .ours(.current, .runs) && mac.words == ["unload me.loper", "load me.loper"])
        #expect(installer.bridges().map(\.isReady) == [true])
        // Two updates later it is still kept: nobody else has it.
        for (at, build) in ["two", "three"].enumerated() { try carry(build, at: at + 2); try installer.install() }
        let kept = try files.subpathsOfDirectory(atPath: places.backups.path).filter { $0.hasSuffix("-keyward") }.map { read(places.backups.appending(path: $0)) }.sorted()
        #expect(kept == ["me.loper.cli old", "me.loper.cli two"], "and of our own just the last")
    }

    @Test func theOldOneIsBackAfterOneButton() throws {
        defer { done() }
        try oldInstall()
        let before = try everything()
        try installer.install(replacing: true)
        try installer.bringBack()
        #expect(try everything() == before)
    }

    @Test func whatAPersonChangedInTheJobGoesOn() throws {
        defer { done() }
        try oldInstall(words: ["daemon", "--source", "vault", "--verbose"])
        try installer.install(replacing: true)
        let job = NSDictionary(contentsOf: places.plist), environment = job?["EnvironmentVariables"] as? [String: String]
        #expect(environment?["PATH"] == "/bin" && environment?["MINE"] == "1")
        #expect((job?["ProgramArguments"] as? [String])?.last == "--verbose")
    }

    @Test func theFormerLabelIsTakenOver() throws {
        defer { done() }
        try oldInstall()
        try files.moveItem(at: places.plist, to: places.plist(ServicePlaces.formerLabel))
        mac.told.withLock { $0.jobs = [ServicePlaces.formerLabel: Data("me.loper.cli old".utf8)] }
        let before = try everything()
        guard case .another(_, .runs) = installer.state() else { Issue.record("\(installer.state())"); return }
        mac.told.withLock { $0.broken = ["one"] }
        #expect(throws: ServiceFault.undone(.notStarted)) { try installer.install(replacing: true) }
        #expect(try everything() == before)
        mac.told.withLock { $0.broken = [] }
        try installer.install(replacing: true)
        #expect(mac.jobs == [ServicePlaces.label] && !files.fileExists(atPath: places.plist(ServicePlaces.formerLabel).path))
    }

    /// Whatever step fails, the former one is back, to the byte.
    @Test(arguments: Case.allCases) func aFailureAtAnyStepLeavesWhatWasHere(what: Case) throws {
        defer { done() }
        try prepare(what)
        let before = try everything()
        var isDone = false, at = 0
        while !isDone {
            let left = Mutex(at)
            let shaky = ServiceInstaller(places: places, system: mac) { _ in if left.withLock({ $0 -= 1; return $0 == -1 }) { throw CocoaError(.fileWriteOutOfSpace) } }
            do { try shaky.install(replacing: true); isDone = true } catch {
                #expect(try everything() == before, "step \(at): \(error)")
                #expect(!files.fileExists(atPath: places.notes.appending(path: "journal.json").path))
            }
            at += 1
        }
        #expect(at > 12 && installer.state() == .ours(.current, .runs))
    }

    /// The power goes at any step, so that not even the undoing works; the next start of the app sets it right.
    @Test(arguments: Case.allCases) func whenThePowerGoesTheNextStartSetsItRight(what: Case) throws {
        defer { done() }
        try prepare(what)
        let before = try everything()
        var isDone = false, at = 0
        while !isDone {
            let left = Mutex(at), mac = mac
            let shaky = ServiceInstaller(places: places, system: mac) { _ in
                if left.withLock({ $0 -= 1; return $0 < 0 }) { mac.told.withLock { $0.isOut = true }; throw PowerOut() }
            }
            do { try shaky.install(replacing: true); isDone = true } catch {}
            mac.told.withLock { $0.isOut = false }
            try installer.recover()
            if installer.state() == .ours(.current, .runs) { isDone = true } else { #expect(try everything() == before, "step \(at)") }
            at += 1
        }
        #expect(at > 8)
    }

    @Test(arguments: ["broken", "dying"]) func oneThatDoesNotStayUpIsTakenBack(how: String) throws {
        defer { done() }
        try installer.install()
        let before = try everything()
        try carry("two", at: 2)
        mac.told.withLock { if how == "broken" { $0.broken = ["two"] } else { $0.dying = ["two"] } }
        #expect(throws: ServiceFault.undone(.notStarted)) { try installer.install() }
        #expect(try everything() == before)
    }

    @Test func oneThatIsOlderOrTheSameAgeIsNotPutOver() throws {
        defer { done() }
        try carry("new", at: 5)
        try installer.install()
        try carry("old", at: 4)
        #expect(installer.state() == .ours(.notOlder, .runs))
        #expect(throws: ServiceFault.notNewer) { try installer.install() }
        try carry("numbers", version: "1.10.0", at: 1)
        #expect(installer.state() == .ours(.older, .runs), "10 is after 9")
    }

    @Test func aChangeByHandIsNoLongerOurs() throws {
        defer { done() }
        try installer.install()
        try Data("me.loper.cli mine".utf8).write(to: places.command)
        guard case .another = installer.state() else { Issue.record("\(installer.state())"); return }
        #expect(throws: ServiceFault.anotherInstall) { try installer.uninstall() }
    }

    @Test func aDaemonStartedByHandIsNotFoughtWith() throws {
        defer { done() }
        mac.told.withLock { $0.byHand = Data("me.loper.cli dev".utf8) }
        #expect(installer.state() == .byHand(7))
        #expect(throws: ServiceFault.byHand(7)) { try installer.install(replacing: true) }
        #expect(!files.fileExists(atPath: places.command.path) && mac.words.isEmpty)
    }

    @Test func dataInAnotherFolderAreNotLeftBehind() throws {
        defer { done() }
        try oldInstall(["KEYWARD_HOME": "/elsewhere"])
        #expect(installer.state() == .otherHome("/elsewhere"))
        #expect(throws: ServiceFault.otherHome("/elsewhere")) { try installer.install(replacing: true) }
    }

    @Test func launchdThatDoesNotAnswerIsNotANo() throws {
        defer { done() }
        mac.told.withLock { $0.launchdIsSilent = true }
        #expect(installer.state() == .unknown(.launchd("silent")))
        #expect(throws: ServiceFault.self) { try installer.install() }
        #expect(!files.fileExists(atPath: places.command.path))
    }

    @Test func twoCopiesOfTheAppDoNotChangeItAtOnce() throws {
        defer { done() }
        try installer.install()
        let lock = open(places.notes.appending(path: "lock").path, O_RDWR)
        defer { close(lock) }
        #expect(flock(lock, LOCK_EX) == 0)
        #expect(throws: ServiceFault.busy) { try installer.stop() }
        try installer.recover()
    }

    @Test func removingTakesJustWhatWasPutAndCanBeUndone() throws {
        defer { done() }
        try installer.install()
        try Data("x".utf8).write(to: places.data.appending(path: "accounts.json"))
        let before = try everything()
        try installer.uninstall()
        #expect(installer.state() == .none(hasData: true) && mac.jobs.isEmpty)
        #expect(try everything().keys.sorted() == [".keyward/accounts.json"])
        try installer.bringBack()
        #expect(try everything() == before)
    }

    @Test func aBrowserThatWasToldOfAnotherBridgeIsAskedAbout() throws {
        defer { done() }
        try installer.install()
        try Data("{\"name\":\"me.loper\",\"path\":\"/elsewhere\"}".utf8).write(to: arc)
        #expect(installer.bridges().map(\.isReady) == [false])
        #expect(throws: ServiceFault.anotherBridge(["Arc"])) { try installer.connectBrowsers() }
        #expect(read(arc).contains("elsewhere"))
        try installer.connectBrowsers(replacing: true)
        #expect(installer.bridges().map(\.isReady) == [true])
        #expect(try files.subpathsOfDirectory(atPath: places.backups.path).contains { $0.hasSuffix("Arc.json") })
    }

    @Test func aCommandOrItsLeftoverDataAreSeen() throws {
        defer { done() }
        try files.createDirectory(at: places.data, withIntermediateDirectories: true)
        #expect(installer.state() == .none(hasData: false))
        try Data().write(to: places.data.appending(path: "accounts.json"))
        #expect(installer.state() == .none(hasData: true))
        try files.createDirectory(at: places.bin, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: places.command, withDestinationURL: root.appending(path: "gone"))
        #expect(installer.state() == .another(found: [".local/bin/keyward"], .stopped), "a link to nowhere is somebody's too")
    }

    @Test func aProgramOfAnotherMakerIsNotInstalled() throws {
        defer { done() }
        mac.told.withLock { $0.foreign = ["me.loper.passkey-host"] }
        #expect(throws: ServiceFault.notOurs("keyward-passkey-host")) { try installer.install() }
        try Data("me.other one".utf8).write(to: places.carried.appending(path: "keyward"))
        #expect(throws: ServiceFault.notOurs("keyward")) { try installer.install() }
        #expect(!files.fileExists(atPath: places.bin.path) && mac.words.isEmpty)
    }

    @Test func anAppWithoutAServiceSaysSo() throws {
        defer { done() }
        try files.removeItem(at: places.carried)
        #expect(!installer.carriesService)
        #expect(throws: ServiceFault.nothingToInstall) { try installer.install() }
    }
}
#endif

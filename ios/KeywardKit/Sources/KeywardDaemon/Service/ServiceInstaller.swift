#if os(macOS)
import CryptoKit
import Foundation

public indirect enum ServiceFault: Error, Hashable, Sendable {
    /// This build of the app carries no service.
    case nothingToInstall
    /// The program in the app is not signed as this app is, or not whole.
    case notOurs(String)
    /// One that this app did not install is there; replacing it has to be asked for.
    case anotherInstall
    /// Browsers were told of another bridge; replacing that has to be asked for.
    case anotherBridge([String])
    /// The one that is here is newer, or as new.
    case notNewer
    /// A daemon that launchd did not start holds the socket. Whoever started it has to stop it.
    case byHand(Int32)
    /// The service that is here keeps its data in another folder, where this app would not find it.
    case otherHome(String)
    /// This app, or another copy of it, is changing the service right now.
    case busy
    /// There is no job to start.
    case noJob
    case notStarted, notStopped
    /// The change failed for this reason, and what was here before is in its place.
    case undone(ServiceFault)
    /// It failed, and so did putting the former one back. Its programs are in the folder.
    case notUndone(ServiceFault, backup: String)
    /// A change was broken off, and since then somebody else has changed these files, so nothing of it is undone. `keep` ends it.
    case changedSince([String])
    /// The list of the former services cannot be read. Without it nobody knows which copies are of use, so none is touched.
    case backupsUnknown(String)
    case launchd(String)
    case files(String)
}

private extension ServiceFault { var isForeign: Bool { if case .changedSince = self { true } else { false } } }

/// The service as it is found on this Mac.
public enum ServiceState: Hashable, Sendable {
    public enum Life: Hashable, Sendable {
        case runs, stopped
        /// launchd has the job, and nobody answers as the service does.
        case silent
    }
    public enum Build: Hashable, Sendable {
        case current, older
        /// Another copy of the app has put a build here that is newer than the one of this app, or as new.
        case notOlder
    }
    /// None. `hasData`: a former one has left its data, and a new one goes on with them.
    case none(hasData: Bool)
    /// Installed by this app, and unchanged since.
    case ours(Build, Life)
    /// Installed by the keyward app before this one, or by hand, or changed after this app. `found`: where, from the home folder.
    case another(found: [String], Life)
    case byHand(Int32)
    case otherHome(String)
    /// A change was broken off, and could not be undone yet. `changed`: what somebody else has changed since, from the home folder.
    case unfinished(changed: [String], backup: String)
    case unknown(ServiceFault)
}

/// Which build of the service: written by scripts/mac-service-payload.sh.
struct ServiceStamp: Codable, Hashable, Comparable {
    let version: String
    /// Of the last commit it is made of, in seconds.
    let at: Int
    let commit: String

    static func < (a: Self, b: Self) -> Bool {
        switch a.version.compare(b.version, options: .numeric) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: a.at < b.at
        }
    }
}

public struct ServicePlaces: Sendable {
    public static let label = "me.loper"
    /// The label before that one. Left loaded, it takes the socket from the new one.
    static let formerLabel = "net.0x2c.keyward"
    /// The programs this app carries: the service, which is the `keyward` command too, and the bridge for browsers.
    static let programs = [(file: "keyward", identifier: "me.loper.cli"), (file: "keyward-passkey-host", identifier: "me.loper.passkey-host")]

    let home: URL, carried: URL, stamp: URL
    public init(home: URL = .homeDirectory, carried: URL = Bundle.main.bundleURL.appending(path: "Contents/Helpers"),
                stamp: URL = Bundle.main.bundleURL.appending(path: "Contents/Resources/service.json")) { (self.home, self.carried, self.stamp) = (home, carried, stamp) }

    var bin: URL { home.appending(path: ".local/bin") }
    var data: URL { home.appending(path: ".keyward") }
    var socket: URL { data.appending(path: "d.sock") }
    var backups: URL { data.appending(path: "backup") }
    /// What the installer knows of itself: the lock, the change under way, the last backup.
    var notes: URL { data.appending(path: "service") }
    func plist(_ label: String) -> URL { home.appending(path: "Library/LaunchAgents/\(label).plist") }
    var plist: URL { plist(Self.label) }
    public var command: URL { bin.appending(path: "keyward") }
    var bridge: URL { bin.appending(path: Self.programs[1].file) }

    /// The browsers of the Chromium family that are on this Mac, by the folder of their profiles.
    var browsers: [(name: String, manifest: URL)] {
        [("Chrome", "Google/Chrome"), ("Chrome Beta", "Google/Chrome Beta"), ("Chrome Canary", "Google/Chrome Canary"), ("Chromium", "Chromium"), ("Arc", "Arc/User Data"),
         ("Brave", "BraveSoftware/Brave-Browser"), ("Edge", "Microsoft Edge"), ("Vivaldi", "Vivaldi")].compactMap { name, path in
            let folder = home.appending(path: "Library/Application Support/\(path)")
            return FileManager.default.fileExists(atPath: folder.path) ? (name, folder.appending(path: "NativeMessagingHosts/\(Self.label).json")) : nil
        }
    }
    func short(_ file: URL) -> String { file.path.hasPrefix(home.path + "/") ? String(file.path.dropFirst(home.path.count + 1)) : file.path }
}

/// Puts the service in place, as scripts/install.sh of the first app does: the same label, command and data, so that ssh and
/// the browsers find it where it was. An install this app has not made is replaced only when told so.
///
/// Every change goes one way, `change`: the new files are laid beside their places and looked at, the former ones are copied away, a
/// note of what is under way is written, and only then is anything touched. Until the new service has answered, the note stands, and
/// whoever finds it, after a failure or after the power went, puts the former one back.
public struct ServiceInstaller: Sendable {
    /// In the plist's environment, for launchd keeps no words of others: who installed it, which build, and what the programs were.
    /// scripts/install.sh writes the plist anew without them.
    enum Mark { static let by = "KEYWARD_INSTALLED_BY", app = "app.keyward.mac", build = "KEYWARD_INSTALLED_BUILD", hashes = "KEYWARD_INSTALLED_HASHES" }
    /// The extensions that may start the bridge, which checks them itself too: `ALLOWED` in crates/passkey-host/src/main.rs.
    static let extensions = ["chrome-extension://cblgcmdaededmmnlihjkalbkhdeegehl/", "chrome-extension://codlckblccbcnadacdnoieimkmdieajg/"]

    public let places: ServicePlaces
    private let system: any ServiceSystem
    /// Told before anything is changed on the disk; what it throws is a failure of that very step. For tests.
    private let step: @Sendable (String) throws -> Void
    private var files: FileManager { .default }

    public init(places: ServicePlaces = ServicePlaces(), system: any ServiceSystem = RealServiceSystem()) { self.init(places: places, system: system) { _ in } }
    init(places: ServicePlaces, system: any ServiceSystem, step: @escaping @Sendable (String) throws -> Void) { (self.places, self.system, self.step) = (places, system, step) }

    public var carriesService: Bool { carriedStamp != nil && ServicePlaces.programs.allSatisfy { exists(places.carried.appending(path: $0.file)) } }
    private var carriedStamp: ServiceStamp? { read(places.stamp) }

    // MARK: What is there

    public func state() -> ServiceState {
        do {
            if exists(journal) {
                guard !isLocked else { return .unknown(.busy) }
                let under: Journal? = read(journal), folder = under.map { places.backups.appending(path: $0.folder) } ?? places.backups
                return .unfinished(changed: under.map { foreign(to: $0) } ?? [], backup: folder.path)
            }
            let loaded = try [ServicePlaces.label, ServicePlaces.formerLabel].filter(system.isLoaded), answer = system.answer(at: places.socket)
            let environment = Self.environment(places.plist)
            if let home = otherHome { return .otherHome(home) }
            if loaded.isEmpty, let answer { return .byHand(answer.pid) }
            if environment[Mark.by] == Mark.app, let hashes = here, environment[Mark.hashes] == hashes, let stamp = environment[Mark.build].flatMap({ try? JSONDecoder().decode(ServiceStamp.self, from: Data($0.utf8)) }),
               !loaded.contains(ServicePlaces.formerLabel), !exists(places.plist(ServicePlaces.formerLabel)) {
                if let answer, let hash = answer.hash, hash != system.identity(of: places.command)?.hash { return .byHand(answer.pid) }
                return .ours(build(stamp, hashes), loaded.isEmpty ? .stopped : answer?.version == nil ? .silent : .runs)
            }
            // A command without a job is somebody's too, and a link to nowhere is a command.
            var found = [places.plist, places.plist(ServicePlaces.formerLabel), places.command, places.bridge].filter(exists)
            found += foreignManifests.map(\.manifest)
            if !loaded.isEmpty || !found.isEmpty { return .another(found: found.map(places.short), answer != nil ? .runs : loaded.isEmpty ? .stopped : .silent) }
            let left = (try? files.contentsOfDirectory(atPath: places.data.path)) ?? []
            return .none(hasData: !Set(left).subtracting([places.notes.lastPathComponent, places.backups.lastPathComponent]).isEmpty)
        } catch { return .unknown(error as? ServiceFault ?? .files(error.localizedDescription)) }
    }

    private func build(_ stamp: ServiceStamp, _ hashes: String) -> ServiceState.Build {
        // Nothing carried is nothing newer.
        guard carriesService, let new = carriedStamp, hashes != self.hashes(places.carried) else { return .current }
        return stamp < new ? .older : .notOlder
    }
    private var here: String? { hashes(places.bin) }
    private func hashes(_ folder: URL) -> String? {
        let all = ServicePlaces.programs.compactMap { system.identity(of: folder.appending(path: $0.file))?.hash }
        return all.count == ServicePlaces.programs.count ? all.map { $0.map { String(format: "%02x", $0) }.joined() }.joined(separator: " ") : nil
    }
    private func exists(_ file: URL) -> Bool { (try? files.attributesOfItem(atPath: file.path)) != nil }

    private static func job(_ plist: URL) -> [String: Any] { NSDictionary(contentsOf: plist) as? [String: Any] ?? [:] }
    private static func environment(_ plist: URL) -> [String: String] { job(plist)["EnvironmentVariables"] as? [String: String] ?? [:] }
    private var otherHome: String? {
        [places.plist, places.plist(ServicePlaces.formerLabel)].compactMap { Self.environment($0)["KEYWARD_HOME"] }
            .first { URL(filePath: $0).standardizedFileURL.path != places.data.standardizedFileURL.path }
    }

    /// The browsers here, and whether each knows where the bridge is.
    public func bridges() -> [(browser: String, isReady: Bool)] {
        places.browsers.map { ($0.name, says($0.manifest) == .ours && files.isExecutableFile(atPath: places.bridge.path)) }
    }
    private enum Says { case nothing, ours, another }
    private func says(_ manifest: URL) -> Says {
        guard exists(manifest) else { return .nothing }
        guard let said = (try? Data(contentsOf: manifest)).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) else { return .another }
        let isOurs = said["name"] as? String == ServicePlaces.label && said["type"] as? String == "stdio" && said["path"] as? String == places.bridge.path
            && Set(said["allowed_origins"] as? [String] ?? []) == Set(Self.extensions)
        return isOurs ? .ours : .another
    }
    private var foreignManifests: [(name: String, manifest: URL)] { places.browsers.filter { says($0.manifest) == .another } }

    // MARK: Changing it

    /// Installs or updates. `replacing`: the person was told of another install and wants this one in its place.
    public func install(replacing: Bool = false) throws {
        guard let stamp = carriedStamp, carriesService else { throw ServiceFault.nothingToInstall }
        try alone {
            let before = state()
            switch before {
            case .none, .ours(.current, _), .ours(.older, _): break
            case .ours(.notOlder, _): throw ServiceFault.notNewer
            case .another: if !replacing { throw ServiceFault.anotherInstall }
            case .byHand(let pid): throw ServiceFault.byHand(pid)
            case .otherHome(let home): throw ServiceFault.otherHome(home)
            case .unfinished(_, let backup): throw ServiceFault.notUndone(.notStopped, backup: backup)
            case .unknown(let fault): throw fault
            }
            if let version = system.answer(at: places.socket)?.version, stamp.version.compare(version, options: .numeric) == .orderedAscending { throw ServiceFault.notNewer }

            for program in ServicePlaces.programs {
                guard let who = system.identity(of: places.carried.appending(path: program.file)), who.isOurs, who.identifier == program.identifier else { throw ServiceFault.notOurs(program.file) }
            }
            guard let hashes = hashes(places.carried), let build = system.identity(of: places.carried.appending(path: "keyward"))?.hash else { throw ServiceFault.notOurs("keyward") }
            var new: [(URL, Content)] = ServicePlaces.programs.map { (places.bin.appending(path: $0.file), .program(places.carried.appending(path: $0.file))) }
            new.append((places.plist, .data(try job(stamp, hashes))))
            new.append((places.plist(ServicePlaces.formerLabel), .nothing))
            // Of its own update a browser's word that is another's is left, and shown by `bridges`.
            for browser in places.browsers where replacing || says(browser.manifest) != .another { new.append((browser.manifest, .data(try manifest()))) }
            let isAnother = if case .another = before { true } else { false }
            try change(new, load: [ServicePlaces.label], build: build, version: stamp.version, keep: isAnother)
        }
    }

    /// Takes away what `install` has put, and only that. The data stay, and `bringBack` puts the programs back.
    public func uninstall() throws {
        try alone {
            guard case .ours = state() else { throw ServiceFault.anotherInstall }
            let bridges = places.browsers.filter { says($0.manifest) == .ours }.map(\.manifest)
            try change(([places.command, places.bridge, places.plist] + bridges).map { ($0, .nothing) }, load: [], build: nil, version: nil, keep: false)
        }
    }

    /// Whether there is a former service to bring back.
    /// A list that cannot be read may name one: `bringBack` says what is wrong with it.
    public var hasPrevious: Bool { do { return try previous() != nil } catch { return true } }
    private func previous() throws -> (folder: URL, kept: Kept)? {
        guard let last = try backups()?.last else { return nil }
        let folder = places.backups.appending(path: last)
        return (read(folder.appending(path: Self.kept)) as Kept?).map { (folder, $0) }
    }

    /// The former service in place of the present one, which becomes the former.
    public func bringBack() throws {
        try alone {
            if case .byHand(let pid) = state() { throw ServiceFault.byHand(pid) }
            guard let (folder, kept) = try previous() else { throw ServiceFault.nothingToInstall }
            let new = kept.files.map { (places.home.appending(path: $0.path), $0.name.map { Content.former(folder.appending(path: $0)) } ?? .nothing) }
            let command = kept.files.first { $0.path == places.short(places.command) }?.name.map { folder.appending(path: $0) }
            let isAnother = if case .another = state() { true } else { false }
            try change(new, load: kept.jobs, build: command.flatMap { system.identity(of: $0)?.hash }, version: nil, keep: isAnother)
        }
    }

    /// Finishes with a change that was broken off, when there is one. To be called when the app starts.
    public func recover() throws {
        guard exists(places.notes) else { return }
        try alone {}
    }

    /// Ends a change that was broken off by leaving everything as it is now. What was here before it can still be brought back.
    public func keep() throws {
        try locked {
            guard exists(journal) else { return }
            if let under: Journal = read(journal), let kept: Kept = read(places.backups.appending(path: under.folder).appending(path: Self.kept)) {
                // All of it was put back already: the copy is of what is here, and the former one is still the one before it.
                return try told { if isBack(kept, under.folder) { try forget(under) } else { try commit(under.folder) } }
            }
            // Which copy was the one is not known any more: all of them stay.
            var all = try backups() ?? Shelf()
            all.others += copies.filter { $0 != all.last && !all.others.contains($0) }
            try told { try put(JSONEncoder().encode(all), shelf); try remove(journal) }
        }
    }

    public func start() throws {
        try alone {
            guard let label = [ServicePlaces.label, ServicePlaces.formerLabel].first(where: { exists(places.plist($0)) }) else { throw ServiceFault.noJob }
            // One that dies at once and is started again and again is begun anew.
            if try system.isLoaded(label) { try system.unload(label) }
            if let other = holder() { throw ServiceFault.byHand(other) }
            try system.load(places.plist(label), label)
            guard answers(nil, nil) else { throw ServiceFault.notStarted }
        }
    }
    /// Until the next login or `start`. ssh stops with it.
    public func stop() throws {
        try alone {
            for label in [ServicePlaces.label, ServicePlaces.formerLabel] where try system.isLoaded(label) { try system.unload(label) }
            if holder() != nil { throw ServiceFault.notStopped }
        }
    }

    /// Tells every browser on this Mac where the bridge is. What another install told them is kept in ~/.keyward/backup.
    public func connectBrowsers(replacing: Bool = false) throws {
        try alone {
            guard files.isExecutableFile(atPath: places.bridge.path) else { throw ServiceFault.nothingToInstall }
            let foreign = foreignManifests
            guard foreign.isEmpty || replacing else { throw ServiceFault.anotherBridge(foreign.map(\.name)) }
            let body = try manifest()
            try told {
                let folder = places.backups.appending(path: "browsers-" + Self.name())
                if !foreign.isEmpty { try make(folder) }
                for (name, file) in foreign { try settle(copy(file, folder.appending(path: "\(name).json"))) }
                for (_, file) in places.browsers where says(file) != .ours { try put(body, file) }
            }
        }
    }

    // MARK: One change

    private enum Content { case program(URL), former(URL), data(Data), nothing }
    /// What was here before a change, in a folder of its own. Paths are from the home folder.
    struct Kept: Codable {
        struct File: Codable { let path: String; /// Nil: there was none.
            let name: String? }
        var files: [File], jobs: [String]
        /// Of another install: never thrown away.
        var isAnothers: Bool
        /// Whether it answered. One that did not is not asked to when it is put back.
        var answered: Bool?
    }
    /// The change under way.
    struct Journal: Codable {
        let folder: String; let build: Data?; let version: String?
        /// What the change puts at every place, and the jobs that run after it.
        var puts: [String: String]?, jobs: [String]?
        /// The last backup before this one.
        var last: String?
    }
    /// The backups that are of use: the last one, and those of other installs.
    struct Shelf: Codable { var last: String?; var others: [String] = [] }

    private static let kept = "kept.json"
    private var journal: URL { places.notes.appending(path: "journal.json") }
    private var shelf: URL { places.notes.appending(path: "backups.json") }
    /// Nil: there is no list yet.
    private func backups() throws -> Shelf? {
        guard exists(shelf) else { return nil }
        guard let all: Shelf = read(shelf) else { throw ServiceFault.backupsUnknown(places.short(shelf)) }
        return all
    }
    /// The finished copies of former services.
    private var copies: [String] {
        ((try? files.contentsOfDirectory(atPath: places.backups.path)) ?? []).filter { exists(places.backups.appending(path: $0).appending(path: Self.kept)) }.sorted()
    }
    /// What lies at a place, in a word that can be compared.
    private func mark(_ place: URL) -> String {
        guard exists(place) else { return "nothing" }
        if let to = try? files.destinationOfSymbolicLink(atPath: place.path) { return "link \(to)" }
        return (try? Data(contentsOf: place)).map { "file " + SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? "unreadable"
    }
    /// Places that hold neither what was there before the change nor what it puts there: somebody else's by now.
    private func foreign(to under: Journal) -> [String] {
        let folder = places.backups.appending(path: under.folder)
        guard let kept: Kept = read(folder.appending(path: Self.kept)) else { return [] }
        return kept.files.filter { one in
            let now = mark(places.home.appending(path: one.path))
            return now != one.name.map { mark(folder.appending(path: $0)) } ?? "nothing" && now != under.puts?[one.path]
        }.map(\.path)
    }
    /// Whether every place holds what was there before the change.
    private func isBack(_ kept: Kept, _ name: String) -> Bool {
        let folder = places.backups.appending(path: name)
        return kept.files.allSatisfy { mark(places.home.appending(path: $0.path)) == $0.name.map { mark(folder.appending(path: $0)) } ?? "nothing" }
    }
    /// Whether the whole change is on the disk and launchd has its jobs and no others.
    private func isWhole(_ under: Journal) throws -> Bool {
        guard let puts = under.puts, let jobs = under.jobs, !jobs.isEmpty else { return false }
        return try puts.allSatisfy { mark(places.home.appending(path: $0)) == $1 } && Set([ServicePlaces.label, ServicePlaces.formerLabel].filter(system.isLoaded)) == Set(jobs)
    }
    /// Like 2026-12-30T01-02-03.456Z-AB12. The first ones had no date.
    private static func isName(_ name: String) -> Bool { name.wholeMatch(of: /(\d{4}-\d\d-\d\dT)?\d\d-\d\d-\d\d\.\d+Z?-[0-9A-F]{4}/) != nil }
    private static func name() -> String { Date.now.ISO8601Format(.init(includingFractionalSeconds: true)).replacing(":", with: "-") + "-" + UUID().uuidString.prefix(4) }

    /// `load`: the jobs to run after it. `build` and `version`: whose answer means that it worked, where known.
    private func change(_ new: [(place: URL, content: Content)], load: [String], build: Data?, version: String?, keep: Bool) throws {
        let former = try backups(), jobs = try [ServicePlaces.label, ServicePlaces.formerLabel].filter(system.isLoaded)
        let folder = places.backups.appending(path: Self.name())
        var laid: [(from: URL, place: URL)] = []
        defer { for one in laid { try? files.removeItem(at: one.from) } }
        var under = Journal(folder: folder.lastPathComponent, build: load.isEmpty ? nil : build, version: version, puts: [:], jobs: load, last: former?.last)
        do { try told {
            for (place, content) in new {
                if case .nothing = content { continue }
                try make(place.deletingLastPathComponent())
                let beside = Self.beside(place)
                laid.append((beside, place))
                switch content {
                case .program(let from):
                    try settle(copy(from, beside))
                    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: beside.path)
                case .former(let from): try settle(copy(from, beside))
                case .data(let body): try step("lay \(place.lastPathComponent)"); try body.write(to: beside); settle(beside)
                case .nothing: break
                }
            }
            // Looked at where nobody else puts anything any more.
            if let build {
                let command = laid.first { $0.place == places.command }?.from
                guard command.flatMap({ system.identity(of: $0)?.hash }) == build else { throw ServiceFault.notOurs("keyward") }
            }
            try make(folder, mode: 0o700)
            var kept = Kept(files: [], jobs: jobs, isAnothers: keep, answered: !jobs.isEmpty && stays())
            for (at, one) in new.enumerated() {
                let name = exists(one.place) ? "\(at)-\(one.place.lastPathComponent)" : nil
                if let name { try settle(copy(one.place, folder.appending(path: name))) }
                kept.files.append(.init(path: places.short(one.place), name: name))
                under.puts?[places.short(one.place)] = laid.first { $0.place == one.place }.map { mark($0.from) } ?? "nothing"
            }
            try put(JSONEncoder().encode(kept), folder.appending(path: Self.kept))
            try put(JSONEncoder().encode(under), journal)
        } } catch {
            // Nothing was touched, so a copy that is not whole, on a full disk maybe, is of no use.
            if !exists(journal) { try? remove(folder) }
            throw error
        }
        var touched = false
        do {
            for label in jobs { try system.unload(label) }
            if let other = holder() { throw ServiceFault.byHand(other) }
            touched = true
            try told {
                for one in laid { try take(one.from, one.place) }
                for case (let place, .nothing) in new { try remove(place) }
            }
            for label in load { try system.load(places.plist(label), label) }
            if !load.isEmpty, !answers(build, version) { throw ServiceFault.notStarted }
            try told { try commit(folder.lastPathComponent) }
        } catch {
            let fault = error as? ServiceFault ?? .files(error.localizedDescription)
            do { try undo(under, files: touched) } catch let left as ServiceFault where left.isForeign { throw left } catch { throw ServiceFault.notUndone(fault, backup: folder.path) }
            throw ServiceFault.undone(fault)
        }
    }

    /// The new one is the service from here on.
    private func commit(_ folder: String) throws {
        // Without a list every copy that is here is of use.
        var all = try backups() ?? Shelf(others: copies.filter { $0 != folder })
        let kept: Kept? = read(places.backups.appending(path: folder).appending(path: Self.kept))
        if all.last != folder {
            if let last = all.last, (read(places.backups.appending(path: last).appending(path: Self.kept)) as Kept?)?.isAnothers == true { all.others.append(last) }
            // Before a first install there was nothing to bring back.
            all.last = kept?.files.contains { $0.name != nil } == true ? folder : nil
        }
        try put(JSONEncoder().encode(all), shelf)
        try remove(journal)
        tidy()
    }

    /// What was here before, once more. Every step may be done twice: the one before may have been broken off anywhere.
    private func undo(_ under: Journal, files isTouched: Bool = true) throws {
        let folder = places.backups.appending(path: under.folder)
        guard let kept: Kept = read(folder.appending(path: Self.kept)) else { throw ServiceFault.files(folder.path) }
        if isTouched {
            let foreign = foreign(to: under)
            guard foreign.isEmpty else { throw ServiceFault.changedSince(foreign) }
            for label in [ServicePlaces.label, ServicePlaces.formerLabel] where try system.isLoaded(label) { try system.unload(label) }
            try told {
                for one in kept.files {
                    let place = places.home.appending(path: one.path)
                    guard let from = one.name.map({ folder.appending(path: $0) }) else { try remove(place); continue }
                    let beside = Self.beside(place)
                    defer { try? files.removeItem(at: beside) }
                    try settle(copy(from, beside))
                    try take(beside, place)
                }
            }
        }
        for label in kept.jobs where try !system.isLoaded(label) { try system.load(places.plist(label), label) }
        if !kept.jobs.isEmpty, kept.answered != false, !answers(nil, nil) { throw ServiceFault.notStarted }
        try told { try forget(under) }
    }

    /// The change never was, and its copy is of no use.
    private func forget(_ under: Journal) throws {
        if var all = try backups(), all.last == under.folder {
            all.last = under.last
            try put(JSONEncoder().encode(all), shelf)
        }
        try remove(journal)
        try? remove(places.backups.appending(path: under.folder))
        tidy()
    }

    /// Up to fifteen seconds for the first word, and a moment later still there: one that dies at once is started by launchd again and again.
    private func answers(_ build: Data?, _ version: String?) -> Bool {
        func right() -> ServiceAnswer? {
            guard let answer = system.answer(at: places.socket), build == nil || answer.hash == build, version == nil || answer.version == version else { return nil }
            return answer
        }
        for _ in 0..<30 {
            if let first = right() {
                system.wait(.seconds(3))
                return right()?.pid == first.pid
            }
            system.wait(.milliseconds(500))
        }
        return false
    }

    /// Whether somebody answers now and still does a moment later.
    private func stays() -> Bool {
        guard let first = system.answer(at: places.socket) else { return false }
        system.wait(.seconds(3))
        return system.answer(at: places.socket)?.pid == first.pid
    }

    /// Whoever holds the socket when no job does. One just told to stop is given a moment.
    private func holder() -> Int32? {
        for _ in 0..<10 {
            guard system.answer(at: places.socket) != nil else { return nil }
            system.wait(.milliseconds(500))
        }
        return system.answer(at: places.socket)?.pid
    }

    /// One change at a time among all copies of the app, and none over one that was broken off.
    private func alone<T>(_ work: () throws -> T) throws -> T {
        try locked {
            if exists(journal) {
                // Unreadable, it says nothing of what was here: better to stop than to guess.
                guard let under: Journal = read(journal) else { throw ServiceFault.notUndone(.files(journal.path), backup: places.backups.path) }
                if try isWhole(under), answers(under.build, under.version) { try told { try commit(under.folder) } }
                else {
                    do { try undo(under) } catch let left as ServiceFault where left.isForeign { throw left } catch {
                        throw ServiceFault.notUndone(error as? ServiceFault ?? .files(error.localizedDescription), backup: places.backups.appending(path: under.folder).path)
                    }
                }
            } else { tidy() }
            return try work()
        }
    }
    /// Whether another copy of the app is at it now.
    private var isLocked: Bool {
        let lock = open(places.notes.appending(path: "lock").path, O_RDONLY | O_CLOEXEC)
        guard lock >= 0 else { return false }
        defer { close(lock) }
        return flock(lock, LOCK_SH | LOCK_NB) != 0
    }
    private func locked<T>(_ work: () throws -> T) throws -> T {
        try told { try files.createDirectory(at: places.notes, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        let lock = open(places.notes.appending(path: "lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw ServiceFault.files(String(cString: strerror(errno))) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw ServiceFault.busy }
        return try work()
    }

    /// Leftovers of a change that was broken off before its note, and backups nobody will ask for.
    private func tidy() {
        if let all = try? backups() ?? Shelf(others: copies) {
            // Without its list a copy was never finished: a change begins after that.
            for name in (try? files.contentsOfDirectory(atPath: places.backups.path)) ?? [] where Self.isName(name) && name != all.last && !all.others.contains(name) {
                try? files.removeItem(at: places.backups.appending(path: name))
            }
        }
        let own = [places.command, places.bridge, places.plist, places.plist(ServicePlaces.formerLabel), journal, shelf] + places.browsers.map(\.manifest)
        for place in own {
            for one in (try? files.contentsOfDirectory(atPath: place.deletingLastPathComponent().path)) ?? [] where one.hasPrefix(".\(place.lastPathComponent).") && UUID(uuidString: String(one.suffix(36))) != nil {
                try? files.removeItem(at: place.deletingLastPathComponent().appending(path: one))
            }
        }
    }

    // MARK: What the files say

    private func manifest() throws -> Data {
        try JSONSerialization.data(withJSONObject: ["name": ServicePlaces.label, "description": "keyward: passkeys from your vault", "path": places.bridge.path, "type": "stdio", "allowed_origins": Self.extensions] as [String: Any],
                                   options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// What a person has changed in the job that was here goes on: its environment and what the daemon is started with.
    private func job(_ stamp: ServiceStamp, _ hashes: String) throws -> Data {
        let before = [places.plist, places.plist(ServicePlaces.formerLabel)].first(where: exists).map(Self.job) ?? [:]
        let words = before["ProgramArguments"] as? [String] ?? []
        let environment = ["PATH": "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"].merging(before["EnvironmentVariables"] as? [String: String] ?? [:]) { $1 }
            .merging([Mark.by: Mark.app, Mark.build: String(decoding: try JSONEncoder().encode(stamp), as: UTF8.self), Mark.hashes: hashes]) { $1 }
        let log = places.data.appending(path: "daemon.log").path
        return try PropertyListSerialization.data(fromPropertyList: [
            "Label": ServicePlaces.label,
            "ProgramArguments": [places.command.path] + (words.dropFirst().first == "daemon" ? Array(words.dropFirst()) : ["daemon", "--source", "vault"]),
            "EnvironmentVariables": environment, "RunAtLoad": true, "KeepAlive": true, "StandardOutPath": log, "StandardErrorPath": log,
        ] as [String: Any], format: .xml, options: 0)
    }

    // MARK: Files

    private func read<T: Decodable>(_ file: URL) -> T? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
    private static func beside(_ place: URL) -> URL { place.deletingLastPathComponent().appending(path: ".\(place.lastPathComponent).\(UUID().uuidString)") }

    private func make(_ folder: URL, mode: Int = 0o755) throws {
        guard !exists(folder) else { return }
        try step("make \(folder.lastPathComponent)")
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: mode])
    }
    /// With its rights; a link as a link.
    private func copy(_ from: URL, _ to: URL) throws -> URL {
        try step("copy \(from.lastPathComponent)")
        try files.copyItem(at: from, to: to)
        return to
    }
    private func put(_ body: Data, _ place: URL) throws {
        try make(place.deletingLastPathComponent())
        let beside = Self.beside(place)
        defer { try? files.removeItem(at: beside) }
        try body.write(to: beside)
        settle(beside)
        try take(beside, place)
    }
    /// In one step: a program that runs is not written over, and a link is replaced, not followed.
    private func take(_ new: URL, _ place: URL) throws {
        try step("take \(place.lastPathComponent)")
        guard rename(new.path, place.path) == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: place.path]) }
        settle(place.deletingLastPathComponent())
    }
    private func remove(_ place: URL) throws {
        guard exists(place) else { return }
        try step("remove \(place.lastPathComponent)")
        try files.removeItem(at: place)
        settle(place.deletingLastPathComponent())
    }
    /// Down to the disk itself: the note must not outlive the copies it speaks of when the power goes.
    private func settle(_ file: URL) {
        let one = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard one >= 0 else { return }
        if fcntl(one, F_FULLFSYNC) != 0 { fsync(one) }
        close(one)
    }

    private func told(_ work: () throws -> Void) throws {
        do { try work() } catch let fault as ServiceFault { throw fault } catch { throw ServiceFault.files(error.localizedDescription) }
    }
}
#endif

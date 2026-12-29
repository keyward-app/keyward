#if os(macOS)
import Foundation

public enum ServiceFault: Error, Hashable, Sendable {
    /// This build of the app carries no service.
    case nothingToInstall
    /// The program in the app is not signed as this app is, or not whole.
    case notOurs(String)
    /// One that this app did not install is there; replacing it has to be asked for.
    case anotherInstall
    case notStarted, notStopped
    case files(String)
}

/// The service as it is found on this Mac.
public enum ServiceState: Hashable, Sendable {
    /// None. `hasData`: a former one has left its data, and a new one goes on with them.
    case none(hasData: Bool)
    /// Installed by this app. `isCurrent`: the build the app carries.
    case ours(isCurrent: Bool, isRunning: Bool)
    /// Installed by the keyward app before this one, or by hand.
    case another(isRunning: Bool)
}

public struct ServicePlaces: Sendable {
    public static let label = "me.loper"
    /// The programs this app carries: the service, which is the `keyward` command too, and the bridge for browsers.
    static let programs = [(file: "keyward", identifier: "me.loper.cli"), (file: "keyward-passkey-host", identifier: "me.loper.passkey-host")]

    let home: URL, carried: URL
    public init(home: URL = .homeDirectory, carried: URL = Bundle.main.bundleURL.appending(path: "Contents/Helpers")) { (self.home, self.carried) = (home, carried) }

    var bin: URL { home.appending(path: ".local/bin") }
    var data: URL { home.appending(path: ".keyward") }
    var plist: URL { home.appending(path: "Library/LaunchAgents/\(Self.label).plist") }
    public var command: URL { bin.appending(path: "keyward") }

    /// The browsers of the Chromium family that are on this Mac, by the folder of their profiles.
    var browsers: [(name: String, hosts: URL)] {
        [("Chrome", "Google/Chrome"), ("Chrome Beta", "Google/Chrome Beta"), ("Chrome Canary", "Google/Chrome Canary"), ("Chromium", "Chromium"), ("Arc", "Arc/User Data"),
         ("Brave", "BraveSoftware/Brave-Browser"), ("Edge", "Microsoft Edge"), ("Vivaldi", "Vivaldi")].compactMap { name, path in
            let folder = home.appending(path: "Library/Application Support/\(path)")
            return FileManager.default.fileExists(atPath: folder.path) ? (name, folder.appending(path: "NativeMessagingHosts")) : nil
        }
    }
}

/// Puts the service in place, as scripts/install.sh of the first app does: the same label, command and data, so that ssh and
/// the browsers find it where it was. An install this app has not made is known by its plist, and replaced only when told so.
public struct ServiceInstaller: Sendable {
    /// In the plist's environment, for launchd keeps no words of others. scripts/install.sh writes the plist anew without it.
    static let mark = (key: "KEYWARD_INSTALLED_BY", value: "app.keyward.mac")
    /// The extensions that may start the bridge, which checks them itself too: `ALLOWED` in crates/passkey-host/src/main.rs.
    static let extensions = ["chrome-extension://cblgcmdaededmmnlihjkalbkhdeegehl/", "chrome-extension://codlckblccbcnadacdnoieimkmdieajg/"]

    public let places: ServicePlaces
    private let system: any ServiceSystem
    private var files: FileManager { .default }

    public init(places: ServicePlaces = ServicePlaces(), system: any ServiceSystem = RealServiceSystem()) { (self.places, self.system) = (places, system) }

    public var carriesService: Bool { files.fileExists(atPath: carried(0).path) }
    private func carried(_ at: Int) -> URL { places.carried.appending(path: ServicePlaces.programs[at].file) }

    // MARK: What is there

    public func state() -> ServiceState {
        let runs = system.isLoaded(ServicePlaces.label)
        let environment = (NSDictionary(contentsOf: places.plist)?["EnvironmentVariables"] as? [String: String]) ?? [:]
        if environment[Self.mark.key] == Self.mark.value { return .ours(isCurrent: isCurrent, isRunning: runs) }
        // A command without a job is somebody's too, and a link to nowhere is a command.
        if runs || exists(places.plist) || exists(places.command) { return .another(isRunning: runs) }
        return .none(hasData: exists(places.data))
    }

    /// Nothing carried is nothing newer.
    private var isCurrent: Bool {
        ServicePlaces.programs.indices.allSatisfy { at in
            guard let new = system.identity(of: carried(at)) else { return true }
            return new.hash == system.identity(of: places.bin.appending(path: ServicePlaces.programs[at].file))?.hash
        }
    }
    private func exists(_ file: URL) -> Bool { (try? files.attributesOfItem(atPath: file.path)) != nil }

    /// The browsers here, and whether each knows where the bridge is.
    public func bridges() -> [(browser: String, isReady: Bool)] {
        let host = places.bin.appending(path: ServicePlaces.programs[1].file)
        return places.browsers.map { name, hosts in
            let manifest = (try? Data(contentsOf: manifest(in: hosts))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            return (name, manifest?["path"] as? String == host.path && files.isExecutableFile(atPath: host.path))
        }
    }

    // MARK: Changing it

    /// Installs or updates. `replacing`: the person was told of another install and wants this one in its place; what was there is
    /// kept in ~/.keyward/backup. When the new one does not start, the former one is put back.
    public func install(replacing: Bool = false) throws {
        guard carriesService else { throw ServiceFault.nothingToInstall }
        let before = state()
        if case .another = before, !replacing { throw ServiceFault.anotherInstall }
        let wasRunning = switch before { case .none: false; case .ours(_, let runs), .another(let runs): runs }
        try told { for folder in [places.bin, places.data, places.plist.deletingLastPathComponent()] { try files.createDirectory(at: folder, withIntermediateDirectories: true) } }

        // Each is looked at where nobody else puts anything any more, and only then takes its place.
        var fresh: [(new: URL, place: URL)] = []
        defer { for one in fresh { try? files.removeItem(at: one.new) } }
        for (at, program) in ServicePlaces.programs.enumerated() where exists(carried(at)) {
            let new = places.bin.appending(path: ".\(program.file).\(UUID().uuidString)")
            fresh.append((new, places.bin.appending(path: program.file)))
            try told {
                try files.copyItem(at: carried(at), to: new)
                try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: new.path)
            }
            guard let who = system.identity(of: new), who.isOurs, who.identifier == program.identifier else { throw ServiceFault.notOurs(program.file) }
        }

        let kept = places.data.appending(path: "backup/\(ISO8601DateFormatter().string(from: .now).replacing(":", with: "-"))-\(UUID().uuidString.prefix(4))")
        let touched = fresh.map(\.place) + [places.plist]
        try told {
            try files.createDirectory(at: kept, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for file in touched where exists(file) { try files.copyItem(at: file, to: kept.appending(path: file.lastPathComponent)) }
        }
        do {
            if wasRunning { try system.unload(ServicePlaces.label) }
            try told {
                for one in fresh { try take(one.new, one.place) }
                try job().write(to: places.plist, options: .atomic)
            }
            try system.load(places.plist, ServicePlaces.label)
        } catch {
            try? system.unload(ServicePlaces.label)
            for file in touched {
                let old = kept.appending(path: file.lastPathComponent)
                try? files.removeItem(at: file)
                if exists(old) { try? files.copyItem(at: old, to: file) }
            }
            if wasRunning { try? system.load(places.plist, ServicePlaces.label) }
            throw error
        }
        // Of its own updates nobody needs a copy.
        if case .another = before {} else { try? files.removeItem(at: kept) }
        if fresh.count > 1 { try connectBrowsers() }
    }

    public func start() throws { try system.load(places.plist, ServicePlaces.label) }
    /// Until the next login or `start`. ssh stops with it.
    public func stop() throws { try system.unload(ServicePlaces.label) }

    /// Tells every browser on this Mac where the bridge is.
    public func connectBrowsers() throws {
        let host = places.bin.appending(path: ServicePlaces.programs[1].file)
        guard files.isExecutableFile(atPath: host.path) else { throw ServiceFault.nothingToInstall }
        let manifest: [String: Any] = ["name": ServicePlaces.label, "description": "keyward: passkeys from your vault", "path": host.path, "type": "stdio", "allowed_origins": Self.extensions]
        try told {
            let body = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            for (_, hosts) in places.browsers {
                try files.createDirectory(at: hosts, withIntermediateDirectories: true)
                try body.write(to: self.manifest(in: hosts), options: .atomic)
            }
        }
    }

    private func manifest(in hosts: URL) -> URL { hosts.appending(path: "\(ServicePlaces.label).json") }

    /// In one step: a program that runs is not written over, and a link is replaced, not followed.
    private func take(_ new: URL, _ place: URL) throws {
        guard rename(new.path, place.path) == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: place.path]) }
    }

    private func job() throws -> Data {
        let log = places.data.appending(path: "daemon.log").path
        return try PropertyListSerialization.data(fromPropertyList: [
            "Label": ServicePlaces.label,
            "ProgramArguments": [places.command.path, "daemon", "--source", "vault"],
            "EnvironmentVariables": ["PATH": "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin", Self.mark.key: Self.mark.value],
            "RunAtLoad": true, "KeepAlive": true, "StandardOutPath": log, "StandardErrorPath": log,
        ] as [String: Any], format: .xml, options: 0)
    }

    private func told(_ work: () throws -> Void) throws {
        do { try work() } catch let fault as ServiceFault { throw fault } catch { throw ServiceFault.files(error.localizedDescription) }
    }
}
#endif

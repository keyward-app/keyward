// swift-tools-version: 6.0
import Foundation
import PackageDescription

// ios/Kit13 is this same package for the build for macOS 13: links to the manifest and the sources, libraries of its own.
let isFor13 = Context.packageDirectory.hasSuffix("/Kit13")

let package = Package(
    name: "KeywardKit",
    platforms: isFor13 ? [.macOS(.v13)] : [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "KeywardKit", targets: ["KeywardKit"]),
        // Separate from KeywardKit and linked by the app only: the AutoFill extension's memory limit is tight.
        .library(name: "KeywardKdbx", targets: ["KeywardKdbx"]),
        // Filling into other applications: macOS only, empty when built for iOS.
        .library(name: "KeywardFill", targets: ["KeywardFill"]),
        // What the screens of the Mac app decide, without the screens: macOS only as well.
        .library(name: "KeywardDesk", targets: ["KeywardDesk"]),
        // The screens plugins declare, the sealed road to them and the map's layout: no daemon and no UI in it.
        .library(name: "KeywardPlugins", targets: ["KeywardPlugins"]),
    ],
    targets: [
        .target(name: "CArgon2", cSettings: [.define("ARGON2_NO_THREADS")]),
        .target(name: "CSealedBox", dependencies: ["CArgon2"]),
        // If SwiftPM says Frameworks/Kdbxffi.xcframework does not exist, run scripts/ios-kdbx-xcframework.sh
        // from the repository root (it also generates Sources/KeywardKdbx/Generated).
        .binaryTarget(name: "kdbxffiFFI", path: "Frameworks/Kdbxffi.xcframework"),
        .target(name: "KeywardKdbx", dependencies: ["kdbxffiFFI"]),
        .target(name: "KeywardKit", dependencies: ["CArgon2", "CSealedBox"], resources: [.copy("Resources/eff_large_wordlist.txt")]),
        .target(name: "KeywardFill", dependencies: ["KeywardKit"]),
        .target(name: "KeywardDesk", dependencies: ["KeywardFill", "KeywardKit"]),
        .testTarget(name: "KeywardKitTests", dependencies: ["KeywardKit"], exclude: ["recovery_live.mjs"], resources: [.copy("Fixtures")]),
        .testTarget(name: "KeywardKdbxTests", dependencies: ["KeywardKdbx", "KeywardKit"], resources: [.copy("Fixtures")]),
        .testTarget(name: "KeywardFillTests", dependencies: ["KeywardFill", "KeywardKit"]),
        .testTarget(name: "KeywardDeskTests", dependencies: ["KeywardDesk", "KeywardFill", "KeywardKit"]),
        .target(name: "KeywardPlugins", dependencies: ["KeywardKit"]),
        .testTarget(name: "KeywardPluginsTests", dependencies: ["KeywardPlugins", "KeywardKit"], exclude: ["Tools"], resources: [.copy("Fixtures")]),
    ]
)

// The road to keyward's daemon, for the Mac app only. Its library is built by scripts/mac-daemon-xcframework.sh; without
// it the package is as it was, so that iOS needs neither the script nor the library.
if FileManager.default.fileExists(atPath: Context.packageDirectory + "/Frameworks/Daemonffi.xcframework") {
    package.products.append(.library(name: "KeywardDaemon", targets: ["KeywardDaemon"]))
    package.targets += [
        .binaryTarget(name: "daemonffiFFI", path: "Frameworks/Daemonffi.xcframework"),
        .target(name: "KeywardDaemon", dependencies: [
            .target(name: "daemonffiFFI", condition: .when(platforms: [.macOS])), "KeywardKit", "KeywardPlugins",
        ], linkerSettings: [.linkedFramework("Security", .when(platforms: [.macOS])), .linkedFramework("AppKit", .when(platforms: [.macOS])), .linkedLibrary("bsm", .when(platforms: [.macOS]))]),
        // KeywardKdbx too: both Rust libraries in one program is what the app links.
        .testTarget(name: "KeywardDaemonTests", dependencies: ["KeywardDaemon", "KeywardKdbx", "KeywardKit", "KeywardPlugins"]),
        // The signed client of scripts/mac-daemon-stand.sh. No product: the app does not carry it.
        .executableTarget(name: "daemon-stand", dependencies: ["KeywardDaemon", "KeywardKdbx", "KeywardKit", "KeywardPlugins"], path: "Tools/daemon-stand"),
    ]
}

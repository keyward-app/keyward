// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "KeywardKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "KeywardKit", targets: ["KeywardKit"])],
    targets: [
        .target(name: "CArgon2", cSettings: [.define("ARGON2_NO_THREADS")]),
        .target(name: "CSealedBox", dependencies: ["CArgon2"]),
        .target(name: "KeywardKit", dependencies: ["CArgon2", "CSealedBox"]),
        .testTarget(name: "KeywardKitTests", dependencies: ["KeywardKit"], resources: [.copy("Fixtures")]),
    ]
)

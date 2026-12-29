#!/usr/bin/env bash
# Builds crates/daemon-ffi for macOS arm64, the xcframework and the generated Swift.
# Output (both git-ignored):
#   ios/KeywardKit/Frameworks/Daemonffi.xcframework
#   ios/KeywardKit/Sources/KeywardDaemon/Generated/daemonffi.swift
# The package has its KeywardDaemon target only when the first is there: run this once before building the Mac app,
# and then File > Packages > Reset Package Caches if Xcode was open. iOS needs none of it.
set -euo pipefail
cd "$(dirname "$0")/.."

target=aarch64-apple-darwin
kit=ios/KeywardKit
MACOSX_DEPLOYMENT_TARGET=15.0 cargo build --profile ios-size -p keyward-daemon-ffi --lib --locked --target "$target"

lib="${CARGO_TARGET_DIR:-target}/$target/ios-size/libdaemonffi.a"
gen=$(mktemp -d)
trap 'rm -rf "$gen"' EXIT
# The generator is kdbx-ffi's: it reads any library made with the same UniFFI.
cargo run --release --locked -p keyward-kdbx-ffi --features bindgen --bin uniffi-bindgen -- \
  generate --library "$lib" --language swift --out-dir "$gen"

mkdir -p "$gen/headers/daemonffiFFI" "$kit/Sources/KeywardDaemon/Generated" "$kit/Frameworks"
# In a folder of its own: Xcode puts the headers of every static library into one place, and two module.modulemap clash.
cp "$gen/daemonffiFFI.h" "$gen/headers/daemonffiFFI/"
cp "$gen/daemonffiFFI.modulemap" "$gen/headers/daemonffiFFI/module.modulemap"
cp "$gen/daemonffi.swift" "$kit/Sources/KeywardDaemon/Generated/daemonffi.swift"

rm -rf "$kit/Frameworks/Daemonffi.xcframework"
xcodebuild -create-xcframework -library "$lib" -headers "$gen/headers" -output "$kit/Frameworks/Daemonffi.xcframework"

#!/usr/bin/env bash
# Builds crates/kdbx-ffi for iOS (device, simulator) and macOS (swift test), the xcframework
# and the generated Swift. Output (both git-ignored):
#   ios/KeywardKit/Frameworks/Kdbxffi.xcframework
#   ios/KeywardKit/Sources/KeywardKdbx/Generated/kdbxffi.swift
# Run it once before opening ios/ in Xcode or running `swift test` in ios/KeywardKit.
set -euo pipefail
cd "$(dirname "$0")/.."

targets=(aarch64-apple-ios aarch64-apple-ios-sim aarch64-apple-darwin)
rustup target add "${targets[@]}"
for t in "${targets[@]}"; do
  IPHONEOS_DEPLOYMENT_TARGET=18.0 MACOSX_DEPLOYMENT_TARGET=15.0 \
    cargo build --profile ios-size -p keyward-kdbx-ffi --lib --locked --target "$t"
done

target_dir="${CARGO_TARGET_DIR:-target}"
lib() { echo "$target_dir/$1/ios-size/libkdbxffi.a"; }
gen=$(mktemp -d)
trap 'rm -rf "$gen"' EXIT
cargo run --release --locked -p keyward-kdbx-ffi --features bindgen --bin uniffi-bindgen -- \
  generate --library "$(lib aarch64-apple-darwin)" --language swift --out-dir "$gen"

mkdir -p "$gen/headers" ios/KeywardKit/Sources/KeywardKdbx/Generated ios/KeywardKit/Frameworks
cp "$gen/kdbxffiFFI.h" "$gen/headers/"
cp "$gen/kdbxffiFFI.modulemap" "$gen/headers/module.modulemap"
cp "$gen/kdbxffi.swift" ios/KeywardKit/Sources/KeywardKdbx/Generated/kdbxffi.swift

rm -rf ios/KeywardKit/Frameworks/Kdbxffi.xcframework
args=()
for t in "${targets[@]}"; do args+=(-library "$(lib "$t")" -headers "$gen/headers"); done
xcodebuild -create-xcframework "${args[@]}" -output ios/KeywardKit/Frameworks/Kdbxffi.xcframework

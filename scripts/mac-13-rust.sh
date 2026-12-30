#!/usr/bin/env bash
# Everything in Rust that the build for macOS 13 carries (ios/project.mac13.yml), for Macs with Intel:
#   ios/Kit13/Frameworks/{Kdbxffi,Daemonffi}.xcframework and the generated Swift, which is the one of the package
#   ios/Mac/Service13.payload
# The ordinary build has its own, of scripts/ios-kdbx-xcframework.sh and scripts/mac-daemon-xcframework.sh, and
# the two never meet. Another processor: KEYWARD_MAC13_TARGET=aarch64-apple-darwin.
set -euo pipefail
cd "$(dirname "$0")/.."

target="${KEYWARD_MAC13_TARGET:-x86_64-apple-darwin}"
export MACOSX_DEPLOYMENT_TARGET=13.0
rustup target add "$target"
cargo build --profile ios-size -p keyward-kdbx-ffi -p keyward-daemon-ffi --lib --locked --target "$target"

built="${CARGO_TARGET_DIR:-target}/$target/ios-size"
kit=ios/KeywardKit
gen=$(mktemp -d)
trap 'rm -rf "$gen"' EXIT
mkdir -p ios/Kit13/Frameworks
framework() { # <name of the library> <module of the package> <name of the framework>
  cargo run --release --locked -p keyward-kdbx-ffi --features bindgen --bin uniffi-bindgen -- \
    generate --library "$built/lib$1.a" --language swift --out-dir "$gen/$1"
  # In a folder of its own: two module.modulemap in one place clash.
  mkdir -p "$gen/$1/headers/$1FFI" "$kit/Sources/$2/Generated"
  cp "$gen/$1/$1FFI.h" "$gen/$1/headers/$1FFI/"
  cp "$gen/$1/$1FFI.modulemap" "$gen/$1/headers/$1FFI/module.modulemap"
  cp "$gen/$1/$1.swift" "$kit/Sources/$2/Generated/$1.swift"
  rm -rf "ios/Kit13/Frameworks/$3.xcframework"
  xcodebuild -create-xcframework -library "$built/lib$1.a" -headers "$gen/$1/headers" -output "ios/Kit13/Frameworks/$3.xcframework"
}
framework kdbxffi KeywardKdbx Kdbxffi
framework daemonffi KeywardDaemon Daemonffi

KEYWARD_SERVICE_TARGET="$target" KEYWARD_SERVICE_PAYLOAD=ios/Mac/Service13.payload scripts/mac-service-payload.sh

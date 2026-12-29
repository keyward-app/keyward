#!/usr/bin/env bash
# Lays the service out for the Mac app to carry: the daemon, which is the
# `keyward` command too, and the bridge for browsers. The next build of the app
# takes them into Contents/Helpers.
#
# They have to be signed by the same certificate as the app: the app installs
# nothing else, and the daemon answers nobody else. So say which:
#
#   KEYWARD_SIGN_IDENTITY="<the identity the app is signed with>" scripts/mac-service-payload.sh
set -euo pipefail
cd "$(dirname "$0")/.."
: "${KEYWARD_SIGN_IDENTITY:?the identity the Mac app is signed with}"
to=ios/Mac/Service.payload
target="${CARGO_TARGET_DIR:-target}/release"
cargo build --release --locked -p keyward-cli -p keyward-passkey-host
rm -rf "$to" && mkdir -p "$to"
install -m 0755 "$target/keyward" "$target/keyward-passkey-host" "$to/"
codesign --force --sign "$KEYWARD_SIGN_IDENTITY" --identifier me.loper.cli --options runtime --timestamp=none "$to/keyward"
codesign --force --sign "$KEYWARD_SIGN_IDENTITY" --identifier me.loper.passkey-host --options runtime --timestamp=none "$to/keyward-passkey-host"
codesign --verify --strict "$to/keyward" "$to/keyward-passkey-host"

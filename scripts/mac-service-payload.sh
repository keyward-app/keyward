#!/usr/bin/env bash
# Lays the service out for the Mac app to carry: the daemon, which is the
# `keyward` command too, and the bridge for browsers. The next build of the app
# takes them in (scripts/mac-service-embed.sh).
#
# App and service have to be signed with one certificate, and with one of our
# own making: the daemon knows its programs by the root of their certificate,
# and the root of what Apple issues is that of every developer. The default is
# the certificate of scripts/signing.sh, which the project of the app names
# too.
#
#   scripts/mac-service-payload.sh
set -euo pipefail
cd "$(dirname "$0")/.."
identity="${KEYWARD_SIGN_IDENTITY:-keyward-dev}"
# scripts/mac-13-rust.sh names another place and another processor.
to="${KEYWARD_SERVICE_PAYLOAD:-ios/Mac/Service.payload}"
triple="${KEYWARD_SERVICE_TARGET:-}"
target="${CARGO_TARGET_DIR:-target}/${triple:+$triple/}release"
cargo build --release --locked ${triple:+--target "$triple"} -p keyward-cli -p keyward-passkey-host

# Beside its place, and there in one step: a build of the app never sees half.
tmp="$(mktemp -d "$to.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
sign() {
  install -m 0755 "$target/$1" "$tmp/$1"
  codesign --force --sign "$identity" --identifier "$2" --options runtime --timestamp=none "$tmp/$1"
  codesign --verify --strict "$tmp/$1"
  # One of our own is its own root, so it stands alone.
  if [ "$(codesign -d --verbose=2 "$tmp/$1" 2>&1 | grep -c '^Authority=')" != 1 ]; then
    echo "\"$identity\" was issued by somebody else. Until the daemon asks for more than the root, only a self-signed certificate will do: scripts/signing.sh ensure" >&2
    exit 1
  fi
}
sign keyward me.loper.cli
sign keyward-passkey-host me.loper.passkey-host

source scripts/mac-service-stamp.sh
version="$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)"
printf '{"version":"%s","at":%s,"commit":"%s"}\n' "$version" "$(service_at)" "$(service_commit)" > "$tmp/service.json"
rm -rf "$to"
mv "$tmp" "$to"
trap - EXIT
echo "$to: $(cat "$to/service.json")"

#!/usr/bin/env bash
# The Mac app's road to the daemon, proven against a real one: a temporary daemon signed with a certificate made for the
# run, an invented server and vault, and the Swift client under several signatures.
#
#   scripts/mac-daemon-xcframework.sh      # once before
#   scripts/mac-daemon-stand.sh [--old-daemon <keyward of a version before the Mac app>]
#
# The user's own keyward is not touched: HOME and KEYWARD_HOME are directories of the run, the keychain is made in that
# HOME and passed to codesign by name, only processes started here are stopped. Nothing asks for a finger. After the build
# everything runs in a sandbox without the user's keyward, keys and keychains. The sandbox does not hold back every dialog:
# `securityd` works outside it and opens its own when a keychain item may not be read or changed by the program that asks.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo"
old=""
[[ "${1:-}" != --old-daemon ]] || old="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"

die() { echo "$*" >&2; exit 1; }
# It signs from a keychain of its own, and that goes through the system's one `securityd`. While it was written, a hung
# request there ended with securityd aborting and the user's login keychain locked. So it runs only when told to.
[[ "${STAND_MAY_USE_SECURITYD:-}" == yes ]] || die "this makes a temporary keychain and signs with it; run it with STAND_MAY_USE_SECURITYD=yes if the owner agreed"
say() { printf '\n== %s\n' "$*"; }
real_home="$HOME"
target="${CARGO_TARGET_DIR:-$repo/target}"
scratch="${STAND_SWIFT_SCRATCH:-$repo/ios/KeywardKit/.build}"

if [[ -z "${STAND_IN_SANDBOX:-}" ]]; then
  say "building"
  cargo build --locked -p keyward-cli -p keyward-plugin-ssh
  swift build --package-path ios/KeywardKit --scratch-path "$scratch" --product daemon-stand 2>&1 | tail -3
  STAND_IN_SANDBOX=1 exec sandbox-exec -p "(version 1)(allow default)
    (deny file-write* (subpath \"$real_home/Library\"))
    (deny file* (subpath \"$real_home/.keyward\") (subpath \"$real_home/.ssh\") (subpath \"$real_home/Library/Keychains\"))
    (deny mach-lookup (global-name \"com.apple.authd\") (global-name-prefix \"com.apple.CoreAuthentication\") (global-name-prefix \"com.apple.security.agent\"))
    (deny network-outbound (remote unix-socket (subpath \"$real_home/.keyward\")))" "$0" "$@"
fi
swift_bin="$scratch/debug/daemon-stand"

# A socket's path holds 104 bytes, so the directory is short.
mkdir -p "$real_home/.cache/kwd"
run="$(mktemp -d "$real_home/.cache/kwd/s.XXXX")"
daemon="" server=""
stop_daemon() {
  [[ -n "$daemon" ]] || return 0
  # A `security` still waiting would keep its dialog and the plugin's pipe open after the daemon.
  local child; for child in $(pgrep -P "$daemon"); do kill "$child" 2>/dev/null || true; done
  kill "$daemon" 2>/dev/null || true
  wait "$daemon" 2>/dev/null || true
  daemon=""
}
cleanup() {
  local code=$?
  stop_daemon
  [[ -z "$server" ]] || { kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; }
  if [[ $code -ne 0 && -f "$run/daemon.log" ]]; then echo "-- the daemon's log"; tail -40 "$run/daemon.log"; fi
  rm -rf "$run"
  exit $code
}
trap cleanup EXIT
mkdir -p "$run/h/Library/Keychains" "$run/h/Library/Preferences" "$run/k" "$run/bin"
export HOME="$run/h" KEYWARD_HOME="$run/k" CFFIXED_USER_HOME="$run/h"
touch "$KEYWARD_HOME/this-is-the-stand"

say "a keychain and two certificates of the run"
# `security` keeps its list of keychains under HOME. Before anything is made there, make sure it looks there: the user's
# own keychain must not be on the list.
! security list-keychains | grep -q "$real_home/Library/Keychains" || die "security does not follow HOME; stopped before touching anything"
keychain="$HOME/Library/Keychains/keyward-test.keychain-db"
# The daemon keeps the key of its session through `security`, in the default keychain of its HOME. With none there the
# system asks in a dialog where to put it. The preferences are a plain file, so nothing but this HOME hears of it.
python3 - "$HOME/Library/Preferences/com.apple.security.plist" "$keychain" <<'PY'
import plistlib, sys
one = {"DbName": sys.argv[2], "GUID": "{87191ca3-0fc9-11d4-849a-000502b52122}", "SubserviceType": 6}
plistlib.dump({"DLDBSearchList": [one], "DefaultKeychain": [one]}, open(sys.argv[1], "wb"))
PY
security create-keychain -p stand "$keychain"
security set-keychain-settings "$keychain"
security unlock-keychain -p stand "$keychain"
security default-keychain | grep -qF "$keychain" || die "the keychain of the run is not the default one there"
identity() { # name -> its hash
  cat > "$run/$1.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $1
[ext]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
subjectKeyIdentifier = hash
CNF
  openssl req -x509 -newkey rsa:2048 -nodes -days 2 -keyout "$run/$1.key" -out "$run/$1.pem" -config "$run/$1.cnf" >/dev/null 2>&1
  openssl pkcs12 -export -inkey "$run/$1.key" -in "$run/$1.pem" -macalg sha1 -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES \
    -out "$run/$1.p12" -passout pass:stand -name "$1" >/dev/null 2>&1
  security import "$run/$1.p12" -k "$keychain" -P stand -T /usr/bin/codesign >/dev/null
  openssl x509 -in "$run/$1.pem" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d :
}
ours="$(identity keyward-test)"
foreign="$(identity keyward-test-foreign)"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k stand "$keychain" >/dev/null 2>&1
sign() { # from, to, identity, identifier, more...
  local from="$1" to="$2" who="$3" id="$4"; shift 4
  cp "$from" "$to"
  codesign --force --sign "$who" --keychain "$keychain" --identifier "$id" --options runtime --timestamp=none "$@" "$to" 2>&1 | grep -v "replacing existing" || true
  codesign --verify "$to" 2>/dev/null || codesign -dv "$to" 2>&1 | grep -q "^Identifier=$id" || die "$to was not signed"
}
cat > "$run/debuggable.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.get-task-allow</key><true/></dict></plist>
PLIST
b="$run/bin"
cp "$target/debug/keyward" "$b/keyward-unsigned"
sign "$target/debug/keyward" "$b/keyward" "$ours" me.loper.cli
sign "$swift_bin" "$b/client" "$ours" app.keyward.mac
sign "$swift_bin" "$b/client-debuggable" "$ours" app.keyward.mac --entitlements "$run/debuggable.plist"
sign "$swift_bin" "$b/client-foreign" "$foreign" app.keyward.mac
sign "$swift_bin" "$b/client-other-id" "$ours" app.keyward.other
cp "$swift_bin" "$b/client-unsigned"
cp "$swift_bin" "$b/client-soft"
codesign --force --sign "$ours" --keychain "$keychain" --identifier app.keyward.mac --timestamp=none "$b/client-soft" 2>/dev/null

say "an invented server and account"
ssh-keygen -q -t ed25519 -N '' -C stand -f "$run/key"
fixture="$repo/crates/vault/tests/fixtures/crypto-compat.json"
mkfifo "$run/hold"
node scripts/mac-daemon-stand-server.mjs "$fixture" "$run/key" "$run/key.pub" <> "$run/hold" > "$run/url" & server=$!
for _ in $(seq 100); do [[ -s "$run/url" ]] && break; sleep 0.1; done
STAND_SERVER="$(cat "$run/url")"
STAND_EMAIL="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["email"])' "$fixture")"
STAND_PASSWORD="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["password"])' "$fixture")"
export STAND_SERVER STAND_EMAIL STAND_PASSWORD STAND_ROUTE=host/stand.example.test:22
python3 - "$KEYWARD_HOME" "$STAND_SERVER" "$STAND_EMAIL" <<'PY'
import json, sys, uuid
home, url, email = sys.argv[1:]
id = f"{email}@{url}"
json.dump({"accounts": [{"id": id, "base_url": url, "email": email, "identity_url": url + "/identity"}], "active": id}, open(home + "/accounts.json", "w"))
open(home + "/device-id", "w").write(str(uuid.uuid4()))
open(home + "/mappings.json", "w").write("[]")
PY
start_daemon() { # program, source
  "$1" daemon --source "$2" >> "$run/daemon.log" 2>&1 & daemon=$!
  for _ in $(seq 100); do
    [[ -S "$KEYWARD_HOME/$(basename "$socket")" ]] && return 0
    kill -0 "$daemon" 2>/dev/null || die "the daemon ended"
    sleep 0.1
  done
  die "the daemon did not come up"
}
socket="$(sed -n '/pub fn control_socket/,/}/s/.*join("\([^"]*\)").*/\1/p' crates/core/src/paths.rs)"
[[ -n "$socket" ]] || die "the socket's name is not found"

# Installing asks for a finger from a signed program, and an unsigned one has nothing to check with. So the plugin and
# the login are made by an unsigned daemon, and the signed one comes up on what it left.
package="$run/ssh"
mkdir -p "$package"
cp "$target/debug/keyward-plugin-ssh" "$package/"
cp -R crates/plugins/ssh/i18n "$package/i18n"
python3 - crates/plugins/ssh/plugin.json "$package/plugin.json" "$(rustc -vV | awk '/^host:/{print $2}')" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))
m.update(version="0.0.1", platform=sys.argv[3], exec="keyward-plugin-ssh")
json.dump(m, open(sys.argv[2], "w"))
PY
start_daemon "$b/keyward-unsigned" file
"$b/keyward-unsigned" plugin install "$package"
"$b/keyward-unsigned" plugin enable ssh
stop_daemon; rm -f "$KEYWARD_HOME/$socket"
start_daemon "$b/keyward-unsigned" vault
printf '%s\n' "$STAND_PASSWORD" | perl -e 'alarm 15; exec @ARGV' python3 scripts/native-vault-password.py "$b/keyward-unsigned" login
stop_daemon; rm -f "$KEYWARD_HOME/$socket"

failed=0
expect() { local mode="$1" program="$2"; "$b/$program" "$mode" || failed=1; }

say "no daemon at all"
expect expect-absent client

say "the signed daemon and the signed client"
start_daemon "$b/keyward" vault
expect all client
say "a client open to a debugger"
expect expect-not-trusted client-debuggable
say "a client without the hardened runtime"
expect expect-not-trusted client-soft
say "a client signed by somebody else"
expect expect-not-trusted client-foreign
say "a client of ours under another identifier"
expect expect-not-trusted client-other-id
say "an unsigned client"
expect expect-not-trusted client-unsigned
say "the daemon's own check, with a program that does not make one: the unsigned CLI"
if out="$("$b/keyward-unsigned" status 2>&1)"; then echo "FAIL  it was answered: $out"; failed=1; else echo "ok    refused: $out"; fi
stop_daemon; rm -f "$KEYWARD_HOME/$socket"

if [[ -n "$old" ]]; then
  say "a daemon from before the Mac app"
  sign "$old" "$b/keyward-old" "$ours" me.loper.cli
  start_daemon "$b/keyward-old" vault
  expect expect-too-old client
fi
[[ $failed -eq 0 ]] || die "the stand FAILED"
say "the stand passed"

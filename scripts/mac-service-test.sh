#!/usr/bin/env bash
# The two scripts that put the service into the Mac app, with a cargo and a
# codesign that are invented: no key is used, and nothing outside a temporary
# clone is written.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/repo/scripts" "$tmp/repo/crates" "$tmp/repo/i18n" "$tmp/repo/ios/Mac"
cp "$root"/scripts/mac-service-*.sh "$tmp/repo/scripts/"
cat > "$tmp/bin/cargo" <<'F'
#!/bin/sh
[ -z "$FAIL_BUILD" ] || exit 1
mkdir -p target/release; echo one > target/release/keyward; echo two > target/release/keyward-passkey-host
F
# A signature is a line at the end: the name of the certificate. "apple" is issued by somebody.
cat > "$tmp/bin/codesign" <<'F'
#!/bin/bash
file="${!#}"; signer="$(sed -n 's/^signed //p' "$file" | tail -1)"
case "$1" in
  --force) echo "signed $3" >> "$file" ;;
  --verify) [ -n "$signer" ] ;;
  -d) case "$2" in
    --verbose*) echo "Authority=$signer" >&2; [ "$signer" != apple ] || echo "Authority=root" >&2 ;;
    *) printf %s "$signer" > "${2#*=}0"; [ "$signer" != apple ] || echo root > "${2#*=}1" ;;
  esac ;;
esac
F
chmod +x "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" SRCROOT="$tmp/repo/ios" TARGET_BUILD_DIR="$tmp/app" CONTENTS_FOLDER_PATH=Contents
unset CARGO_TARGET_DIR KEYWARD_SIGN_IDENTITY
cd "$tmp/repo"
git init -q; printf 'version = "1.2.3"\n' > Cargo.toml; touch Cargo.lock crates/a; printf 'target/\n*.payload*\n' > .gitignore
save() { git add -A; git -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -qm "$1"; }
save one
sha() { printf %s "$1" | shasum | cut -d' ' -f1 | tr a-f A-F; }
embed() { EXPANDED_CODE_SIGN_IDENTITY="$(sha "$1")" scripts/mac-service-embed.sh; }
no() { if "$@" >/dev/null 2>&1; then echo "✘ went through: $*"; exit 1; fi; }
has() { [ -e "$tmp/app/Contents/Helpers/keyward" ] && [ -e "$tmp/app/Contents/Resources/service.json" ]; }

embed keyward-dev; no has
scripts/mac-service-payload.sh >/dev/null
grep -q '"version":"1.2.3"' ios/Mac/Service.payload/service.json
embed keyward-dev; has
no embed apple; no has                                       # the app is signed with another one
CODE_SIGNING_ALLOWED=NO embed none >/dev/null; no has
export KEYWARD_SIGN_IDENTITY=apple
no scripts/mac-service-payload.sh; unset KEYWARD_SIGN_IDENTITY # issued by somebody
embed keyward-dev; has                                       # and the former one still lies there whole
export FAIL_BUILD=1; no scripts/mac-service-payload.sh; unset FAIL_BUILD
embed keyward-dev; has
echo x > crates/a; no embed keyward-dev                      # a tree with changes
scripts/mac-service-payload.sh >/dev/null; embed keyward-dev
echo y > crates/a; no embed keyward-dev                      # and with others
echo x > crates/a; embed keyward-dev
echo z > crates/new; no embed keyward-dev                    # a new file alone, and what is in it
scripts/mac-service-payload.sh >/dev/null; embed keyward-dev
echo w > crates/new; no embed keyward-dev
scripts/mac-service-payload.sh >/dev/null; embed keyward-dev
echo t > i18n/en.json; no embed keyward-dev                  # the daemon's own words
scripts/mac-service-payload.sh >/dev/null
# How old a build is: with changes, when they were written; committed later, the same state is not older.
at() { scripts/mac-service-payload.sh >/dev/null; sed 's/.*"at":\([0-9]*\).*/\1/' ios/Mac/Service.payload/service.json; }
touch -t 203001010000 crates/new; changed="$(at)"
[ "$changed" = "$(stat -f %m crates/new)" ] || { echo "✘ a build with changes says $changed"; exit 1; }
git add -A; GIT_COMMITTER_DATE="@$((changed + 60)) +0000" git -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -qm changed
[ "$(at)" -gt "$changed" ] || { echo "✘ the same state is older once it is committed"; exit 1; }
rm i18n/en.json; [ "$(at)" -gt "$((changed + 60))" ] || { echo "✘ a file taken away does not make it newer"; exit 1; }
save two; no embed keyward-dev                               # a later commit
scripts/mac-service-payload.sh >/dev/null; embed keyward-dev; has
[ "$(ls -d ios/Mac/Service.payload*)" = ios/Mac/Service.payload ]
echo "✔ the service goes into the app only whole, of this tree and signed as the app"

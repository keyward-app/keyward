#!/usr/bin/env bash
# A step of the build of the Mac app: takes in the service that
# scripts/mac-service-payload.sh has laid out. Without one the app is built
# without a service, and says so itself. One that is not of this tree, or not
# signed as the app will be, stops the build: the app would refuse to install
# it, or install an old one as new.
set -euo pipefail
cd "$SRCROOT/.."
contents="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH"
from="${KEYWARD_SERVICE_PAYLOAD:-ios/Mac/Service.payload}"
rm -rf "$contents/Helpers" "$contents/Resources/service.json"
[ -d "$from" ] || exit 0
if [ "${CODE_SIGNING_ALLOWED:-YES}" = NO ]; then
  echo "warning: the app is not signed, so it carries no service"
  exit 0
fi
again="run ${KEYWARD_SERVICE_SCRIPT:-scripts/mac-service-payload.sh} again, or remove $from"
source scripts/mac-service-stamp.sh
commit="$(service_commit)"
if ! grep -qF "\"commit\":\"$commit\"" "$from/service.json"; then
  echo "error: the service in $from is not of this tree ($commit): $again"
  exit 1
fi
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
for program in keyward keyward-passkey-host; do
  codesign --verify --strict "$from/$program" || { echo "error: $program is not whole: $again"; exit 1; }
  # The first is the certificate itself; the ones after it are its issuers.
  codesign -d --extract-certificates="$tmp/$program." "$from/$program" 2>/dev/null
  if [ "$(shasum "$tmp/$program.0" | cut -d' ' -f1 | tr a-f A-F)" != "${EXPANDED_CODE_SIGN_IDENTITY:-}" ] || [ -e "$tmp/$program.1" ]; then
    echo "error: $program and the app are not signed with one certificate of our own (the app: ${EXPANDED_CODE_SIGN_IDENTITY_NAME:-none}): $again"
    exit 1
  fi
done
mkdir -p "$contents/Helpers" "$contents/Resources"
cp "$from/keyward" "$from/keyward-passkey-host" "$contents/Helpers/"
cp "$from/service.json" "$contents/Resources/"

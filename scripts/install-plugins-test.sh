#!/usr/bin/env bash
# The plugins' part of install.sh, taken out of it and run in a home of its
# own with a keyward and a packer that are invented.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/home/.keyward/plugins" "$tmp/repo/scripts" "$tmp/state"
export HOME="$tmp/home" STATE="$tmp/state"
BIN_DIR="$tmp/bin"; dir="$HOME/.keyward/plugins"
# The daemon in short: a plugin's state is a word in a file.
cat > "$BIN_DIR/keyward" <<'F'
#!/bin/bash
set -e
dir="$HOME/.keyward/plugins"
case "$2" in
  state) cat "$STATE/$3" 2>/dev/null || echo absent ;;
  remove) rm -rf "$dir/$3" "$dir/$3.json" "$STATE/$3" ;;
  install) id="$(basename "$3" -1.tar.gz)"; mkdir "$dir/$id"; tar -xzf "$3" -C "$dir/$id"; echo off > "$STATE/$id" ;;
  enable) echo on > "$STATE/$3" ;;
esac
F
cat > "$tmp/repo/scripts/plugin-package.sh" <<'F'
#!/bin/bash
p="dist/packages/$1"; mkdir -p "$p"
echo '{"exec":"run"}' > "$p/plugin.json"; echo new > "$p/run"
tar -czf "$p-1.tar.gz" -C "$p" .
F
chmod +x "$BIN_DIR/keyward" "$tmp/repo/scripts/plugin-package.sh"
say() { :; }
note() { printf '%s\n' "$*"; }
eval "$(sed -n '/^do_plugins() {$/,/^}$/p' "$root/scripts/install.sh")"
cd "$tmp/repo"

for id in on off found same; do
  mkdir -p "$dir/$id"; echo old > "$dir/$id/run"
  echo "a.test ssh-ed25519 AAAA" > "$dir/$id/known_hosts"; echo code > "$dir/$id/json.py"; echo '{"addr":"x"}' > "$dir/$id.json"
  echo "$id" > "$STATE/$id"
done
echo on > "$STATE/same"; echo new > "$dir/same/run"; echo kept > "$dir/same/plugin.json"
said="$(PLUGINS="on off found same fresh" do_plugins)"

is() { [ "$(cat "$STATE/$1")" = "$2" ] || { echo "✘ $1 is $(cat "$STATE/$1"), not $2"; exit 1; }; }
# Put in through the daemon: its files and its state stay.
for id in on off; do
  is "$id" "$id"
  [ "$(cat "$dir/$id/run")" = new ] && [ -f "$dir/$id/known_hosts" ] && [ -f "$dir/$id/json.py" ] && [ -f "$dir/$id.json" ] || { echo "✘ $id lost what was its own"; exit 1; }
done
is same on; [ "$(cat "$dir/same/plugin.json")" = kept ] || { echo "✘ one up to date was touched"; exit 1; }
is fresh off
# Found: nobody knows whose it was.
is found off
[ "$(cat "$dir/found/run")" = new ] || { echo "✘ the found one was not put in anew"; exit 1; }
for file in found/known_hosts found/json.py found.json; do
  [ ! -e "$dir/$file" ] || { echo "✘ $file was carried over from a folder nobody installed"; exit 1; }
done
kept="$(printf '%s\n' "$said" | sed -n 's/^found: .* kept in //p')"
[ -f "$kept/own/known_hosts" ] && [ -f "$kept/settings.json" ] || { echo "✘ it is not said where the former files are"; exit 1; }
rm -rf "$kept"
echo "✔ an update keeps what was installed as it was, and takes nothing from a folder that was found"

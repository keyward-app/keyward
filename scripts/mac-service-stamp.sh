# Which build of the service the tree makes. For scripts/mac-service-payload.sh
# and scripts/mac-service-embed.sh, from the root of the repository.
# The words of the daemon are compiled into it.
service_sources=(crates i18n Cargo.toml Cargo.lock)
service_is_changed() { [ -n "$(git status --porcelain -- "${service_sources[@]}")" ]; }
# With changes nobody has committed: what they are, too.
service_commit() {
  local commit; commit="$(git log -1 --format=%h -- "${service_sources[@]}")"
  if service_is_changed; then
    commit="$commit+$({ git diff HEAD -- "${service_sources[@]}"; git ls-files -o --exclude-standard -z -- "${service_sources[@]}" | xargs -0 shasum; } | shasum | cut -c1-8)"
  fi
  echo "$commit"
}
# With changes: when the last of them was written, which is before they are
# committed, so that the same state once committed is never the older one.
service_at() {
  local at; at="$(git log -1 --format=%ct -- "${service_sources[@]}")"
  if service_is_changed; then
    at=$((at + 1))
    local file written
    while IFS= read -r -d '' file; do
      [ -e "$file" ] || continue
      written="$(stat -f %m "$file")"
      if [ "$written" -gt "$at" ]; then at="$written"; fi
    done < <(git diff HEAD --name-only -z -- "${service_sources[@]}"; git ls-files -o --exclude-standard -z -- "${service_sources[@]}")
  fi
  echo "$at"
}

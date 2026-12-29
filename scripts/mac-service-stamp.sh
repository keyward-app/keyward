# Which build of the service the tree makes. For scripts/mac-service-payload.sh
# and scripts/mac-service-embed.sh, from the root of the repository.
service_sources=(crates Cargo.toml Cargo.lock)
service_is_changed() { [ -n "$(git status --porcelain -- "${service_sources[@]}")" ]; }
# With changes nobody has committed: what they are, too.
service_commit() {
  local commit; commit="$(git log -1 --format=%h -- "${service_sources[@]}")"
  if service_is_changed; then
    commit="$commit+$({ git diff HEAD -- "${service_sources[@]}"; git ls-files -o --exclude-standard -z -- "${service_sources[@]}" | xargs -0 shasum </dev/null; } | shasum | cut -c1-8)"
  fi
  echo "$commit"
}
service_at() { if service_is_changed; then date +%s; else git log -1 --format=%ct -- "${service_sources[@]}"; fi; }

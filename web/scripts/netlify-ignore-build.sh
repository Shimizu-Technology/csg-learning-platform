#!/usr/bin/env bash

# Netlify treats exit 0 as "skip this build" and exit 1 as "build it".
# Fail open so missing or invalid build metadata never suppresses a deployment.
set -u

if [[ -z "${CACHED_COMMIT_REF:-}" || -z "${COMMIT_REF:-}" ]]; then
  echo "Netlify commit metadata is unavailable; running the build."
  exit 1
fi

repository_root="$(git rev-parse --show-toplevel 2>/dev/null)" || {
  echo "Unable to locate the Git repository; running the build."
  exit 1
}

if ! cached_commit="$(git -C "$repository_root" rev-parse --verify --quiet --end-of-options "${CACHED_COMMIT_REF}^{commit}")" ||
  ! current_commit="$(git -C "$repository_root" rev-parse --verify --quiet --end-of-options "${COMMIT_REF}^{commit}")"; then
  echo "A Netlify commit reference is unavailable; running the build."
  exit 1
fi

# Netlify sets both references to the same commit when no build cache is available.
if [[ "$cached_commit" == "$current_commit" ]]; then
  echo "Netlify did not provide a distinct cached commit; running the build."
  exit 1
fi

git -C "$repository_root" diff --quiet \
  "$cached_commit" \
  "$current_commit" \
  -- \
  web \
  api/config/record_destination_aliases.json \
  netlify.toml \
  .nvmrc \
  .node-version

diff_status=$?

if [[ "$diff_status" -eq 0 ]]; then
  echo "No frontend or Netlify configuration changes detected; skipping the build."
  exit 0
fi

if [[ "$diff_status" -eq 1 ]]; then
  echo "Frontend or Netlify configuration changed; running the build."
  exit 1
fi

echo "Unable to compare Netlify commits; running the build."
exit 1

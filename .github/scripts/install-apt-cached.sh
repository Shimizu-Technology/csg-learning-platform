#!/usr/bin/env bash
set -euo pipefail

# Install an apt package offline from cached .deb files when available, falling
# back to a retried apt-get download that repopulates the cache directory.
#
# Usage: install-apt-cached.sh <cache-dir> <package> [verify-command...]
# Optional env:
#   CACHE_MATCHED_KEY - matched key output from actions/cache/restore
#   CACHE_KEY_PREFIX  - key prefix before "-<installed-version>"

if [ "$#" -lt 2 ]; then
  echo "Usage: $0 <cache-dir> <package> [verify-command...]" >&2
  exit 2
fi

CACHE_DIR="$1"
PACKAGE="$2"
shift 2
VERIFY_CMD=("$@")

CACHE_MATCHED_KEY="${CACHE_MATCHED_KEY:-}"
CACHE_KEY_PREFIX="${CACHE_KEY_PREFIX:-}"

write_apt_resilience_conf() {
  sudo tee /etc/apt/apt.conf.d/99-ci-resilience >/dev/null <<'EOF'
Acquire::Retries "5";
Acquire::http::Timeout "30";
Acquire::https::Timeout "30";
Acquire::http::Pipeline-Depth "0";
EOF
}

is_installed() {
  dpkg-query -W -f='${Status}\n' "$PACKAGE" 2>/dev/null | grep -qx "install ok installed"
}

verify_package() {
  is_installed || return 1
  if [ "${#VERIFY_CMD[@]}" -gt 0 ]; then
    "${VERIFY_CMD[@]}" >/dev/null
  fi
}

has_cached_debs() {
  compgen -G "$CACHE_DIR/*.deb" >/dev/null
}

emit_output() {
  local name="$1"
  local value="$2"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf '%s=%s\n' "$name" "$value" >> "$GITHUB_OUTPUT"
  fi
}

installed_offline=false
if has_cached_debs; then
  echo "Attempting offline install of $PACKAGE from $CACHE_DIR"
  if sudo DEBIAN_FRONTEND=noninteractive dpkg -i "$CACHE_DIR"/*.deb && verify_package; then
    echo "Installed $PACKAGE offline from cached .deb files"
    installed_offline=true
  else
    echo "::warning::Offline install of $PACKAGE from cached .deb files failed; clearing cache and falling back to apt-get"
    sudo DEBIAN_FRONTEND=noninteractive dpkg --purge "$PACKAGE" 2>/dev/null || true
    sudo DEBIAN_FRONTEND=noninteractive dpkg --configure -a 2>/dev/null || true
  fi
fi

if [ "$installed_offline" != "true" ]; then
  write_apt_resilience_conf
  rm -rf "$CACHE_DIR"
  mkdir -p "$CACHE_DIR/partial"

  downloaded=false
  for attempt in 1 2 3; do
    echo "Downloading $PACKAGE via apt-get (attempt $attempt/3)"
    if sudo DEBIAN_FRONTEND=noninteractive apt-get update -qq \
      && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
        --fix-broken \
        --no-install-recommends \
        --download-only \
        -o "Dir::Cache::archives=$CACHE_DIR" \
        "$PACKAGE"; then
      downloaded=true
      break
    fi

    if [ "$attempt" -lt 3 ]; then
      delay=$((attempt * 5))
      echo "::warning::apt-get failed for $PACKAGE on attempt $attempt/3; retrying in ${delay}s"
      sleep "$delay"
    fi
  done

  if [ "$downloaded" != "true" ]; then
    echo "::error::Failed to download $PACKAGE after 3 attempts"
    exit 1
  fi

  rm -rf "$CACHE_DIR/partial" "$CACHE_DIR/lock"
  sudo chown -R "$(id -u):$(id -g)" "$CACHE_DIR"

  if ! (has_cached_debs && sudo DEBIAN_FRONTEND=noninteractive dpkg -i "$CACHE_DIR"/*.deb && verify_package); then
    echo "::warning::Offline dpkg install of freshly downloaded $PACKAGE debs failed; falling back to apt-get install -f"
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends -f "$PACKAGE"
    verify_package
  fi
fi

installed_version=$(dpkg-query -W -f='${Version}' "$PACKAGE" | tr ', ' '__')
echo "Verified $PACKAGE version $installed_version"

emit_output "installed_version" "$installed_version"

if [ -n "$CACHE_KEY_PREFIX" ] && has_cached_debs; then
  exact_key="${CACHE_KEY_PREFIX}-${installed_version}"
  emit_output "cache_key" "$exact_key"
  if [ "$installed_offline" = "true" ] && [ "$CACHE_MATCHED_KEY" = "$exact_key" ]; then
    emit_output "save_cache" "false"
  else
    emit_output "save_cache" "true"
  fi
else
  emit_output "save_cache" "false"
fi

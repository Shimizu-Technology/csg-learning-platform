#!/usr/bin/env bash
set -euo pipefail

# Install Playwright Chromium without unconditionally hitting Ubuntu mirrors for
# system fonts/deps. GitHub's Ubuntu runners already ship Chromium's shared
# libraries; only fall back to cached .deb files / retried apt install-deps if
# headless Chromium cannot actually launch.
#
# Usage: install-playwright-chromium.sh <apt-cache-dir>
# Optional env:
#   CACHE_MATCHED_KEY - matched key output from actions/cache/restore
#   CACHE_KEY         - exact key to save under if apt fallback populates debs

if [ "$#" -lt 1 ]; then
  echo "Usage: $0 <apt-cache-dir>" >&2
  exit 2
fi

APT_CACHE_DIR="$1"
CACHE_MATCHED_KEY="${CACHE_MATCHED_KEY:-}"
CACHE_KEY="${CACHE_KEY:-}"

emit_output() {
  local name="$1"
  local value="$2"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf '%s=%s\n' "$name" "$value" >> "$GITHUB_OUTPUT"
  fi
}

has_cached_debs() {
  compgen -G "$APT_CACHE_DIR/*.deb" >/dev/null
}

can_launch_chromium() {
  node --input-type=module -e "import { chromium } from '@playwright/test'; const browser = await chromium.launch({ headless: true }); await browser.close();"
}

write_apt_resilience_conf() {
  local archive_dir="${1:-}"
  if [ -n "$archive_dir" ]; then
    sudo tee /etc/apt/apt.conf.d/99-ci-resilience >/dev/null <<EOF
Acquire::Retries "5";
Acquire::http::Timeout "30";
Acquire::https::Timeout "30";
Acquire::http::Pipeline-Depth "0";
Dir::Cache::archives "$archive_dir";
APT::Keep-Downloaded-Packages "true";
EOF
  else
    sudo tee /etc/apt/apt.conf.d/99-ci-resilience >/dev/null <<'EOF'
Acquire::Retries "5";
Acquire::http::Timeout "30";
Acquire::https::Timeout "30";
Acquire::http::Pipeline-Depth "0";
EOF
  fi
}

installed_browser=false
for attempt in 1 2; do
  if npx playwright install chromium; then
    installed_browser=true
    break
  fi
  if [ "$attempt" -lt 2 ]; then
    echo "::warning::playwright install chromium failed on attempt $attempt/2; retrying in 5s"
    sleep 5
  fi
done

if [ "$installed_browser" != "true" ]; then
  echo "::error::Failed to install Playwright Chromium binary"
  exit 1
fi

if can_launch_chromium; then
  echo "Playwright Chromium launched with preinstalled runner libraries; skipping apt install-deps"
  emit_output "save_cache" "false"
  exit 0
fi

echo "Chromium launch check failed with preinstalled libraries; installing missing OS dependencies"

if has_cached_debs; then
  echo "Attempting offline install of Playwright OS deps from $APT_CACHE_DIR"
  if sudo DEBIAN_FRONTEND=noninteractive dpkg -i "$APT_CACHE_DIR"/*.deb && can_launch_chromium; then
    echo "Installed Playwright OS deps offline from cached .deb files"
    if [ -n "$CACHE_KEY" ] && [ "$CACHE_MATCHED_KEY" != "$CACHE_KEY" ]; then
      emit_output "save_cache" "true"
    else
      emit_output "save_cache" "false"
    fi
    exit 0
  fi
  echo "::warning::Offline install of cached Playwright OS deps did not satisfy Chromium; falling back to retried install-deps"
  sudo DEBIAN_FRONTEND=noninteractive dpkg --configure -a 2>/dev/null || true
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -f 2>/dev/null || true
fi

rm -rf "$APT_CACHE_DIR"
mkdir -p "$APT_CACHE_DIR/partial"
write_apt_resilience_conf "$APT_CACHE_DIR"

installed_deps=false
for attempt in 1 2 3; do
  echo "Running playwright install-deps chromium (attempt $attempt/3)"
  if sudo DEBIAN_FRONTEND=noninteractive env "PATH=$PATH" npx playwright install-deps chromium; then
    installed_deps=true
    break
  fi
  if [ "$attempt" -lt 3 ]; then
    delay=$((attempt * 5))
    echo "::warning::playwright install-deps chromium failed on attempt $attempt/3; retrying in ${delay}s"
    sleep "$delay"
  fi
done

# Restore standard apt archive location after capturing downloaded .debs.
write_apt_resilience_conf
rm -rf "$APT_CACHE_DIR/partial" "$APT_CACHE_DIR/lock"
sudo chown -R "$(id -u):$(id -g)" "$APT_CACHE_DIR"

if [ "$installed_deps" != "true" ]; then
  echo "::error::Failed to install Playwright OS dependencies after 3 attempts"
  exit 1
fi

can_launch_chromium

if [ -n "$CACHE_KEY" ] && has_cached_debs; then
  emit_output "save_cache" "true"
else
  emit_output "save_cache" "false"
fi

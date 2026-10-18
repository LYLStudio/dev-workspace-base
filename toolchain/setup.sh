#!/usr/bin/env bash
#
# setup.sh — Portable dev-toolchain bootstrap (WSL / any Linux)
#
# Installs a SELF-CONTAINED toolchain into <workspace>/tools (one level up
# from this script), so the whole workspace can be copied to any other WSL
# or Linux machine and rebuilt with:   bash toolchain/setup.sh
#
# Toolchain (all "latest stable" as of build time, resolved dynamically):
#   - .NET 10 SDK          (channel 10.0, latest GA build)
#   - JDK 25  (Temurin)    (Eclipse Adoptium — non-Oracle, commercially friendly,
#                           security-maintained OpenJDK distribution)
#   - Node.js  (latest)    (nodejs.org official build)
#
# Design goals:
#   * Idempotent        — safe to re-run; skips already-installed tools (use FORCE=1 to rebuild)
#   * Architecture-aware— auto-detects x64 / arm64
#   * No system writes  — never edits ~/.bashrc; environment is provided by activate.sh
#   * Reproducible      — resolved versions are recorded in tools/versions.txt
#
# Env overrides (optional):
#   FORCE=1            Force a clean reinstall of all tools
#   DOTNET_CHANNEL=10.0
#   JDK_VERSION=25     Temurin major line to install (default 25)
#   NODE_VERSION=      Pin an exact Node version, e.g. 26.12.0 (default: latest)
#   OFFLINE=1          Skip downloads; only validate what is already present
#
set -euo pipefail

# ---------------------------------------------------------------------------
# 0. This script lives in <workspace>/toolchain/; workspace root is one up
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TOOLS_DIR="$ROOT_DIR/tools"
LOG()  { printf '\033[1;34m[setup]\033[0m %s\n' "$*"; }
OK()   { printf '\033[1;32m[ ok ]\033[0m %s\n' "$*"; }
WARN() { printf '\033[1;33m[warn]\033[0m %s\n' "$*"; }
ERR()  { printf '\033[1;31m[fail]\033[0m %s\n' "$*" >&2; }

# ---------------------------------------------------------------------------
# 1. Architecture detection  (x86_64 -> x64, aarch64/arm64 -> arm64)
# ---------------------------------------------------------------------------
detect_arch() {
  local m
  m="$(uname -m)"
  case "$m" in
    x86_64|amd64)       echo "x64" ;;
    aarch64|arm64)      echo "arm64" ;;
    *) ERR "Unsupported CPU architecture: $m"; return 1 ;;
  esac
}
ARCH="$(detect_arch)"
LOG "CPU architecture: $ARCH"

# ---------------------------------------------------------------------------
# 2. Dependency checks
# ---------------------------------------------------------------------------
need() { command -v "$1" >/dev/null 2>&1 || { ERR "required tool missing: $1 (install it and retry)"; exit 1; }; }
if [[ "${OFFLINE:-0}" != "1" ]]; then
  need curl; need tar; need gunzip
fi
mkdir -p "$TOOLS_DIR"
VERSIONS_FILE="$TOOLS_DIR/versions.txt"
record_version() { printf '%s=%s\n' "$1" "$2" >> "$VERSIONS_FILE"; }

# ---------------------------------------------------------------------------
# 3. .NET 10 SDK  (via official dotnet-install.sh, installed into ./tools/dotnet)
# ---------------------------------------------------------------------------
install_dotnet() {
  local dest="$TOOLS_DIR/dotnet"
  if [[ -x "$dest/dotnet" && "${FORCE:-0}" != "1" ]]; then
    OK ".NET SDK already installed ($( "$dest/dotnet" --version 2>/dev/null ))"
    return 0
  fi
  LOG "Installing .NET SDK (channel ${DOTNET_CHANNEL:-10.0}) -> $dest"
  local dl="$TOOLS_DIR/.dotnet-install.sh"
  curl -fsSL "https://dot.net/v1/dotnet-install.sh" -o "$dl"
  chmod +x "$dl"
  DOTNET_INSTALL_SKIP_UPDATE_CHECK=1 bash "$dl" \
      --channel "${DOTNET_CHANNEL:-10.0}" \
      --arch "$ARCH" \
      --install-dir "$dest"
  OK ".NET SDK installed: $( "$dest/dotnet" --version )"
  record_version "dotnet" "$( "$dest/dotnet" --version )"
}

# ---------------------------------------------------------------------------
# 4. JDK 25  (Eclipse Temurin — the non-Oracle, commercially-friendly OpenJDK)
#    Resolves the LATEST GA of the requested major line from the Adoptium API.
# ---------------------------------------------------------------------------
install_jdk() {
  local dest="$TOOLS_DIR/jdk"
  local major="${JDK_VERSION:-25}"
  local current="$dest/current/bin/java"
  if [[ -x "$current" && "${FORCE:-0}" != "1" ]]; then
    OK "JDK already installed ($( "$current" -version 2>&1 | head -1 ))"
    return 0
  fi
  LOG "Resolving latest Temurin JDK ${major} (linux/$ARCH) via Adoptium API..."
  # Adoptium API returns JSON array; we pull the first (latest GA) "link".
  local json url
  json="$(curl -fsSL "https://api.adoptium.net/v3/assets/latest/${major}/hotspot?architecture=${ARCH}&image_type=jdk&os=linux")" || {
    ERR "Failed to query Adoptium API for JDK ${major}"; return 1; }
  url="$(printf '%s' "$json" | grep -oE 'https://[^"]*tar\.gz' | head -1)"
  [[ -n "$url" ]] || { ERR "No JDK ${major} download URL found"; return 1; }
  LOG "Downloading: $url"
  local tmp; tmp="$(mktemp -d)"
  curl -fsSL "$url" -o "$tmp/jdk.tar.gz"
  local ver; ver="$(basename "$url" .tar.gz)"          # e.g. OpenJDK25U-jdk_x64_linux_hotspot_25.0.4.1_1
  mkdir -p "$dest"
  # Note: the versioned inner dir is only known AFTER extraction (see below);
  # re-extracting over a stale same-version copy is safe — tar overwrites
  # files and the `current` symlink is re-pointed afterwards.
  tar -xzf "$tmp/jdk.tar.gz" -C "$dest"
  # The tarball's inner directory name (e.g. jdk-25.0.4.1+1) does not always
  # match the download URL name — resolve the REAL directory on disk.
  local verpat; verpat="$(printf '%s' "$ver" | grep -oE '[0-9][0-9.]*_[0-9]+$' | sed 's/_/+/g')"
  dir="$(ls -1 "$dest" | grep -vE '^(current|\..*|.*\.)$' | grep -F "$verpat" | head -1)"
  [[ -n "$dir" ]] || { ERR "JDK extraction layout unexpected in $dest"; ls -1 "$dest"; return 1; }
  rm -rf "$dest/current" && ln -s "$dir" "$dest/current"
  rm -rf "$tmp"
  OK "JDK installed: $( "$dest/current/bin/java" -version 2>&1 | head -1 )"
  record_version "jdk" "$ver"
}

# ---------------------------------------------------------------------------
# 5. Node.js  (latest official build, or a pinned version via NODE_VERSION)
# ---------------------------------------------------------------------------
install_node() {
  local dest="$TOOLS_DIR/node"
  local current="$dest/current/bin/node"
  if [[ -x "$current" && "${FORCE:-0}" != "1" ]]; then
    OK "Node.js already installed ($( "$current" --version ))"
    return 0
  fi
  local ver
  if [[ -n "${NODE_VERSION:-}" ]]; then
    ver="v${NODE_VERSION#v}"
  else
    LOG "Resolving latest Node.js version from nodejs.org..."
    local njson; njson="$(mktemp)"
    curl -fsSL https://nodejs.org/dist/index.json -o "$njson"
    ver="$(grep -oE '"version":"v[0-9.]+"' "$njson" | head -1 | sed 's/"version"://')"
    rm -f "$njson"
    [[ -n "$ver" ]] || { ERR "Could not resolve latest Node version"; return 1; }
  fi
  LOG "Installing Node.js $ver -> $dest"
  local url="https://nodejs.org/dist/${ver}/node-${ver}-linux-${ARCH}.tar.xz"
  local tmp; tmp="$(mktemp -d)"
  mkdir -p "$dest"
  if ! curl -fsSL "$url" -o "$tmp/node.tar.xz"; then
    # Fallback: some very new builds only ship .tar.gz
    url="https://nodejs.org/dist/${ver}/node-${ver}-linux-${ARCH}.tar.gz"
    curl -fsSL "$url" -o "$tmp/node.tar.gz"
  fi
  if [[ -f "$tmp/node.tar.xz" ]]; then
    tar -xJf "$tmp/node.tar.xz" -C "$dest"
  else
    tar -xzf "$tmp/node.tar.gz" -C "$dest"
  fi
  local dir; dir="$(ls -1 "$dest" | grep "^node-${ver}-linux" | head -1)"
  rm -rf "$dest/current" && ln -s "$dir" "$dest/current"
  rm -rf "$tmp"
  OK "Node.js installed: $( "$dest/current/bin/node" --version ) (npm $( "$dest/current/bin/npm" --version ))"
  record_version "node" "$ver"
}

# ---------------------------------------------------------------------------
# 6. Run (unless OFFLINE), then write a manifest header
# ---------------------------------------------------------------------------
: > "$VERSIONS_FILE"
printf '# Portable toolchain manifest — generated by setup.sh\n' >> "$VERSIONS_FILE"
printf '# workspace: %s\n' "$ROOT_DIR" >> "$VERSIONS_FILE"
printf '# arch: %s   date: %s\n\n' "$ARCH" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$VERSIONS_FILE"

if [[ "${OFFLINE:-0}" == "1" ]]; then
  WARN "OFFLINE=1 — skipping downloads. Only validating existing installs."
fi

if [[ "${OFFLINE:-0}" != "1" ]]; then
  install_dotnet
  install_jdk
  install_node
fi

# Record whatever is present (for OFFLINE or partial states)
[[ -x "$TOOLS_DIR/dotnet/dotnet" ]] && grep -q '^dotnet=' "$VERSIONS_FILE" 2>/dev/null || record_version "dotnet" "$("$TOOLS_DIR/dotnet/dotnet" --version 2>/dev/null || echo 'unknown')"
[[ -x "$TOOLS_DIR/jdk/current/bin/java" ]] && grep -q '^jdk=' "$VERSIONS_FILE" 2>/dev/null || record_version "jdk" "$("$TOOLS_DIR/jdk/current/bin/java" -version 2>&1 | head -1 | tr -d '\n')"
[[ -x "$TOOLS_DIR/node/current/bin/node" ]] && grep -q '^node=' "$VERSIONS_FILE" 2>/dev/null || record_version "node" "$("$TOOLS_DIR/node/current/bin/node" --version 2>/dev/null || echo 'unknown')"

echo
OK "Toolchain ready under: $TOOLS_DIR"
LOG "Activate with:  source toolchain/activate.sh"
LOG "Verify with:    bash toolchain/verify.sh"

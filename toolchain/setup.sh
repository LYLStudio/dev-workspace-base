#!/usr/bin/env bash
#
# setup.sh — Portable dev-toolchain bootstrap (WSL / any Linux)
#
# Installs a SELF-CONTAINED toolchain into a SHARED user-level directory
# (default: ~/.devtoolchain; override with DEVTOOLCHAIN_HOME=/custom/path),
# so ALL projects on this machine share one toolchain. Re-run on a new
# machine to rebuild:   bash toolchain/setup.sh
#
# Usage:
#   bash toolchain/setup.sh                  Install ALL tools (dotnet, jdk, node, python)
#   bash toolchain/setup.sh jdk node         Install only the selected tools
#   bash toolchain/setup.sh python           (aliases: java->jdk, py->python, net->dotnet)
#
# Toolchain (all "latest stable" as of build time, resolved dynamically):
#   - .NET 10 SDK          (channel 10.0, latest GA build)
#   - JDK 25  (Temurin)    (Eclipse Adoptium — non-Oracle, commercially friendly,
#                           security-maintained OpenJDK distribution)
#   - Node.js  (latest)    (nodejs.org official build)
#   - Python   (uv-managed) (astral.sh/uv — fast Python manager; installs an
#                           interpreter into the toolchain dir so the install
#                           is fully self-contained and supports venv switching)
#
# Design goals:
#   * Idempotent        — safe to re-run; skips already-installed tools (use FORCE=1 to rebuild)
#   * Architecture-aware— auto-detects x64 / arm64
#   * No system writes  — never edits ~/.bashrc; environment is provided by activate.sh
#   * Reproducible      — resolved versions are recorded in <toolchain>/versions.txt
#
# Env overrides (optional):
#   FORCE=1            Force a clean reinstall of selected tools
#   DEVTOOLCHAIN_HOME= Install location (default: $HOME/.devtoolchain)
#   DOTNET_CHANNEL=10.0
#   JDK_VERSION=25     Temurin major line to install (default 25)
#   NODE_VERSION=      Pin an exact Node version, e.g. 26.12.0 (default: latest)
#   PYTHON_VERSION=    Pin an exact Python version, e.g. 3.13 (default: latest stable)
#   OFFLINE=1          Skip downloads; only validate what is already present
#   TOOLS=             Comma-separated tool list (env form of the CLI arg),
#                      e.g. TOOLS="jdk,node". CLI arguments take precedence.
#
set -euo pipefail

# ---------------------------------------------------------------------------
# 0. Locations.
#    Toolchain installs into the SHARED user-level dir so every project on
#    this machine reuses one install (default: ~/.devtoolchain).
#    Override with:  DEVTOOLCHAIN_HOME=/custom/path bash toolchain/setup.sh
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TOOLS_DIR="${DEVTOOLCHAIN_HOME:-$HOME/.devtoolchain}"
LOG()  { printf '\033[1;34m[setup]\033[0m %s\n' "$*"; }
OK()   { printf '\033[1;32m[ ok ]\033[0m %s\n' "$*"; }
WARN() { printf '\033[1;33m[warn]\033[0m %s\n' "$*"; }
ERR()  { printf '\033[1;31m[fail]\033[0m %s\n' "$*" >&2; }

# ---------------------------------------------------------------------------
# 1. OS + architecture detection
#    OS:  linux | darwin (macOS)  — everything else is rejected up front.
#    Arch: x86_64 -> x64, aarch64/arm64 -> arm64
# ---------------------------------------------------------------------------
detect_os() {
  local s
  s="$(uname -s)"
  case "$s" in
    Linux)  echo "linux" ;;
    Darwin) echo "darwin" ;;
    *) ERR "Unsupported operating system: $s (supported: Linux, macOS)"; return 1 ;;
  esac
}
detect_arch() {
  local m
  m="$(uname -m)"
  case "$m" in
    x86_64|amd64)       echo "x64" ;;
    aarch64|arm64)      echo "arm64" ;;
    *) ERR "Unsupported CPU architecture: $m"; return 1 ;;
  esac
}
OS="$(detect_os)"
ARCH="$(detect_arch)"
LOG "OS: $OS   CPU architecture: $ARCH"

# ---------------------------------------------------------------------------
# 2b. Help / usage  (defined early so --help can exit before heavy work)
# ---------------------------------------------------------------------------
usage() {
  cat <<'EOF'
Usage: bash toolchain/setup.sh [tool ...]

Install a self-contained dev toolchain into the shared user-level
directory ~/.devtoolchain (override: DEVTOOLCHAIN_HOME=/custom/path),
shared by every project on this machine.

  tool (one or more, order-independent):
    dotnet    .NET SDK          (aliases: net)
    jdk       JDK (Temurin)     (alias: java)
    node      Node.js + npm     (aliases: nodejs, npm)
    python    Python + uv venv  (aliases: py, uv)
    all       everything        (alias: *)

  No arguments            install ALL tools (default)
  --help, -h, help        show this message

Flags:
  --check-updates, -u   Compare installed versions with upstream releases and
                        report which tools are behind, then exit (no install)
  --upgrade, -U         Same check, then FORCE-reinstall only the tools that
                        are behind upstream

Examples:
  bash toolchain/setup.sh                 # install everything
  bash toolchain/setup.sh jdk node        # only JDK and Node.js
  bash toolchain/setup.sh python          # only the Python/uv toolchain
  bash toolchain/setup.sh --check-updates # am I behind upstream? (exit 1 if so)
  bash toolchain/setup.sh --upgrade node  # auto-upgrade Node.js if behind
  FORCE=1 bash toolchain/setup.sh jdk     # force-clean reinstall of JDK

Env overrides (optional):
  FORCE=1             Force a clean reinstall of selected tools
  DEVTOOLCHAIN_HOME=  Install location (default: $HOME/.devtoolchain)
  TOOLS="jdk,node"    Tool list as a comma-separated env var (CLI args win)
  OFFLINE=1           Skip downloads; only validate what is already present
  CHECK_UPDATES=1     Env form of --check-updates
  UPGRADE=1           Env form of --upgrade
  DOTNET_CHANNEL=     .NET channel (default 10.0)
  JDK_VERSION=        Temurin major line (default 25)
  NODE_VERSION=       Exact Node version, e.g. 26.12.0 (default: latest)
  PYTHON_VERSION=     Exact Python version (default: 3.13)
EOF
}

# Early flag scan: --help / --check-updates / --upgrade
CHECK_UPDATES="${CHECK_UPDATES:-0}"
UPGRADE="${UPGRADE:-0}"
for _arg in "$@"; do
  case "$(printf '%s' "$_arg" | tr '[:upper:]' '[:lower:]')" in
    -h|--help|help) usage; exit 0 ;;
    -u|--check-updates) CHECK_UPDATES=1 ;;
    -U|--upgrade)       UPGRADE=1 ;;
  esac
done

# ---------------------------------------------------------------------------
# 2. Dependency checks
# ---------------------------------------------------------------------------
need() { command -v "$1" >/dev/null 2>&1 || { ERR "required tool missing: $1 (install it and retry)"; exit 1; }; }
if [[ "${OFFLINE:-0}" != "1" ]]; then
  need curl; need tar
fi

# Portable SHA-256 (Linux: sha256sum, macOS: shasum, fallback: openssl).
sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    openssl dgst -sha256 -r "$1" | awk '{print $1}'
  fi
}
mkdir -p "$TOOLS_DIR"
VERSIONS_FILE="$TOOLS_DIR/versions.txt"

# ---------------------------------------------------------------------------
# 2c. Tool selection — which of {dotnet, jdk, node, python} to install
#     Source: CLI args (bash toolchain/setup.sh jdk node), else $TOOLS env,
#     else everything.
# ---------------------------------------------------------------------------
ALL_TOOLS=(dotnet jdk node python)

# Default Python line when PYTHON_VERSION is not set. Single source of truth
# for both the installer (install_python) and the upstream check
# (upstream_python) so the two can never drift apart.
DEFAULT_PYTHON_VERSION="${PYTHON_VERSION:-3.13}"

# Normalise aliases: java->jdk, py/python3->python, net->dotnet
normalize_tool() {
  case "$1" in
    dotnet|.net|net)     echo "dotnet" ;;
    jdk|java)            echo "jdk" ;;
    node|nodejs|js|npm)  echo "node" ;;
    python|py|python3|uv) echo "python" ;;
    all|"*")             echo "all" ;;
    -h|--help|help)      echo "help" ;;
    "")                  echo "" ;;
    *) echo "unknown" ;;
  esac
}

SELECTED_TOOLS=()
if [[ $# -gt 0 ]]; then
  for arg in "$@"; do
    case "$(printf '%s' "$arg" | tr '[:upper:]' '[:lower:]')" in
      -u|--check-updates|-U|--upgrade|-h|--help) continue ;;
    esac
    t="$(normalize_tool "$(printf '%s' "$arg" | tr '[:upper:]' '[:lower:]')")"
    case "$t" in
      help)
        usage; exit 0 ;;
      all)
        SELECTED_TOOLS=("${ALL_TOOLS[@]}"); break ;;
      "")
        continue ;;
      unknown)
        ERR "Unknown tool: '$arg'  (valid: ${ALL_TOOLS[*]}, aliases: java, py, net, all)"
        exit 1 ;;
      *)
        SELECTED_TOOLS+=("$t") ;;
    esac
  done
elif [[ -n "${TOOLS:-}" ]]; then
  IFS=',' read -ra _tool_list <<< "${TOOLS//[[:space:]]/}"
  for arg in "${_tool_list[@]}"; do
    t="$(normalize_tool "$arg")"
    [[ "$t" == "unknown" ]] && { ERR "Unknown tool in TOOLS: '$arg' (valid: ${ALL_TOOLS[*]})"; exit 1; }
    [[ -z "$t" || "$t" == "all" ]] && continue
    SELECTED_TOOLS+=("$t")
  done
fi

# De-duplicate, preserve canonical order
if [[ ${#SELECTED_TOOLS[@]} -eq 0 ]]; then
  SELECTED_TOOLS=("${ALL_TOOLS[@]}")
else
  _seen=" "
  _dedup=()
  for t in "${ALL_TOOLS[@]}"; do
    for s in "${SELECTED_TOOLS[@]}"; do
      if [[ "$s" == "$t" && "$_seen" != *" $t "* ]]; then
        _dedup+=("$t"); _seen="${_seen}$t "; break
      fi
    done
  done
  SELECTED_TOOLS=("${_dedup[@]}")
fi

tool_selected() {
  local t; for t in "${SELECTED_TOOLS[@]}"; do [[ "$t" == "$1" ]] && return 0; done
  return 1
}
LOG "Selected tools: ${SELECTED_TOOLS[*]}"

# ---------------------------------------------------------------------------
# 2d. Shared-library health check
#     On minimal Linux distros (RHEL/Alma/Rocky base images, slim containers)
#     the SDK binaries reference SYSTEM shared libraries that are not
#     installed — e.g. Node needs libatomic.so.1, .NET needs libicu. The
#     install "succeeds" (files extract fine) but the binary then crashes
#     with "error while loading shared libraries". `ldd` lists every
#     dependency and marks each missing one as "libX.so => not found"; we
#     collect ALL of them at once so the user installs everything in a
#     single command instead of discovering one missing library per re-run.
# ---------------------------------------------------------------------------
# Map a missing shared-library filename to the most likely system package
# name(s). Best-effort: exact names for the libs this toolchain actually
# needs; anything else falls back to the lib's base name (which matches the
# RHEL package name in the common cases).
lib_pkg_hint() {
  case "$1" in
    libatomic.so*)                          echo "libatomic" ;;
    libicu*.so*)                            echo "libicu" ;;
    libstdc++.so*)                          echo "libstdc++" ;;
    libgcc_s.so*)                           echo "libgcc" ;;
    libz.so*)                               echo "zlib" ;;
    libnss3.so*|libnspr4.so*|libplc4.so*|libplds4.so*) echo "nss nspr" ;;
    *)                                      echo "${1%%.so*}" ;;
  esac
}

# check_shared_libs <binary> <label>
#   Prints a clear, actionable error listing EVERY missing shared library
#   (with the distro package to install) and returns 1 if any are missing.
#   Returns 0 when all dependencies resolve, or when ldd is unavailable
#   (e.g. macOS) — the binary-run check still catches real failures there.
check_shared_libs() {
  local bin="$1" label="$2"
  command -v ldd >/dev/null 2>&1 || return 0
  local -a missing=()
  local line lib
  while IFS= read -r line; do
    [[ "$line" == *"not found"* ]] || continue
    lib="$(printf '%s' "$line" | awk '{print $1}')"
    [[ -n "$lib" ]] && missing+=("$lib")
  done < <(ldd "$bin" 2>/dev/null)
  [[ ${#missing[@]} -gt 0 ]] || return 0
  local allpkgs="" p
  for lib in "${missing[@]}"; do
    for p in $(lib_pkg_hint "$lib"); do
      case " $allpkgs " in *" $p "*) ;; *) allpkgs+="${allpkgs:+ }$p" ;; esac
    done
  done
  ERR "$label cannot run — missing system shared libraries: ${missing[*]}"
  ERR "This is a missing SYSTEM library (typical on minimal RHEL/Alma/Rocky base images), not a toolchain bug."
  ERR "Install them, then re-run setup:"
  ERR "  RHEL/Fedora/Alma/Rocky:  sudo dnf install ${allpkgs}"
  ERR "  Debian/Ubuntu:           sudo apt install ${allpkgs}"
  return 1
}

# ---------------------------------------------------------------------------
# 3. .NET 10 SDK  (via official dotnet-install.sh, installed into <toolchain>/dotnet)
# ---------------------------------------------------------------------------
install_dotnet() {
  local dest="$TOOLS_DIR/dotnet"
  if [[ -x "$dest/dotnet" && "${FORCE:-0}" != "1" ]]; then
    OK ".NET SDK already installed ($( "$dest/dotnet" --version 2>/dev/null ))"
    return 0
  fi
  # FORCE: remove the previous install first so no stale SDKs linger.
  [[ "${FORCE:-0}" == "1" ]] && rm -rf "$dest"
  LOG "Installing .NET SDK (channel ${DOTNET_CHANNEL:-10.0}) -> $dest"
  local dl="$TOOLS_DIR/.dotnet-install.sh"
  curl -fsSL "https://dot.net/v1/dotnet-install.sh" -o "$dl"
  chmod +x "$dl"
  DOTNET_INSTALL_SKIP_UPDATE_CHECK=1 bash "$dl" \
      --channel "${DOTNET_CHANNEL:-10.0}" \
      --arch "$ARCH" \
      --install-dir "$dest"
  # Verify the SDK actually RUNS (not just that files were extracted). A common
  # failure on minimal Linux distros is a missing ICU library, which makes
  # `dotnet --version` crash with "Couldn't find a valid ICU package" — the
  # install "succeeds" but the SDK is unusable. Fail loudly instead of
  # printing an empty "[ ok ] .NET SDK installed:".
  check_shared_libs "$dest/dotnet" ".NET SDK" || return 1
  local dv
  dv="$( "$dest/dotnet" --version 2>&1 )" || {
    ERR ".NET SDK installed but cannot run: $dv"
    ERR "On minimal Linux distros this is usually a missing ICU library."
    ERR "Fix: install libicu (RHEL/Fedora: 'sudo dnf install libicu';"
    ERR "     Debian/Ubuntu: 'sudo apt install libicu-dev'), then re-run setup."
    return 1; }
  [[ -n "$dv" ]] || { ERR ".NET SDK installed but '--version' returned empty output"; return 1; }
  OK ".NET SDK installed: $dv"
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
  LOG "Resolving latest Temurin JDK ${major} (${OS}/${ARCH}) via Adoptium API..."
  # Adoptium API returns JSON array; we pull the first (latest GA) "link".
  local json url
  json="$(curl -fsSL "https://api.adoptium.net/v3/assets/latest/${major}/hotspot?architecture=${ARCH}&image_type=jdk&os=${OS}")" || {
    ERR "Failed to query Adoptium API for JDK ${major}"; return 1; }
  # `|| true`: under `set -o pipefail` a no-match grep would abort the script
  # before the friendly error below could fire.
  url="$(printf '%s' "$json" | grep -oE 'https://[^"]*tar\.gz' | head -1 || true)"
  [[ -n "$url" ]] || { ERR "No JDK ${major} download URL found"; return 1; }
  # SHA-256 published by the API for the same (first/latest) entry.
  local expected_sha
  expected_sha="$(printf '%s' "$json" | grep -oE '"checksum": *"[a-f0-9]{64}"' | head -1 | grep -oE '[a-f0-9]{64}' || true)"
  # FORCE: remove the previous install first so no stale JDKs linger.
  [[ "${FORCE:-0}" == "1" ]] && rm -rf "$dest"
  LOG "Downloading: $url"
  local tmp; tmp="$(mktemp -d)"
  curl -fsSL "$url" -o "$tmp/jdk.tar.gz"
  if [[ -n "$expected_sha" ]]; then
    local actual_sha
    actual_sha="$(sha256_of "$tmp/jdk.tar.gz")"
    if [[ "$actual_sha" != "$expected_sha" ]]; then
      ERR "JDK SHA-256 mismatch (expected $expected_sha, got $actual_sha)"
      rm -rf "$tmp"; return 1
    fi
    OK "JDK SHA-256 verified"
  else
    WARN "No checksum in Adoptium response — skipping JDK SHA-256 verification"
  fi
  local ver; ver="$(basename "$url" .tar.gz)"          # e.g. OpenJDK25U-jdk_x64_linux_hotspot_25.0.4.1_1
  mkdir -p "$dest"
  # Note: the versioned inner dir is only known AFTER extraction (see below);
  # re-extracting over a stale same-version copy is safe — tar overwrites
  # files and the `current` symlink is re-pointed afterwards.
  tar -xzf "$tmp/jdk.tar.gz" -C "$dest"
  # The tarball's inner directory name (e.g. jdk-25.0.4.1+1) does not always
  # match the download URL name — resolve the REAL directory on disk.
  local verpat dir="" d base
  verpat="$(printf '%s' "$ver" | grep -oE '[0-9][0-9.]*_[0-9]+$' | sed 's/_/+/g')"
  for d in "$dest"/*; do
    [[ -d "$d" ]] || continue
    base="${d##*/}"
    [[ "$base" == "jdk-${verpat}" ]] && { dir="$base"; break; }
  done
  # Fallback: substring match (covers unusual inner-dir naming).
  if [[ -z "$dir" ]]; then
    for d in "$dest"/*; do
      [[ -d "$d" ]] || continue
      base="${d##*/}"
      case "$base" in
        current|.*) continue ;;
        *"$verpat"*) dir="$base"; break ;;
      esac
    done
  fi
  [[ -n "$dir" ]] || { ERR "JDK extraction layout unexpected in $dest"; ls -1 "$dest"; return 1; }
  rm -rf "$dest/current" && ln -s "$dir" "$dest/current"
  rm -rf "$tmp"
  OK "JDK installed: $( "$dest/current/bin/java" -version 2>&1 | head -1 )"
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
    LOG "Resolving latest stable Node.js version from nodejs.org..."
    local njson; njson="$(mktemp)"
    # `|| { ERR ...; return 1; }`: under `set -euo pipefail` a failed curl here
    # would otherwise abort the whole script SILENTLY (no error shown), which
    # looks like the script just "stopped" after this log line.
    curl -fsSL https://nodejs.org/dist/index.json -o "$njson" || {
      ERR "Failed to download https://nodejs.org/dist/index.json (network/proxy issue?)"
      ERR "Tip: pin a version instead with:  NODE_VERSION=26.15.1 bash toolchain/setup.sh node"
      rm -f "$njson"; return 1; }
    # Prefer the newest STABLE entry (lts != false); index.json may list
    # pre-releases first. Fall back to the first entry if none is stable.
    # `|| true` on each grep: under pipefail a no-match grep would abort the
    # script before the friendly error below could fire.
    # NOTE: strip BOTH the `"version":` prefix AND the surrounding quotes,
    # otherwise $ver ends up as `"v26.15.1"` (with quotes) and the download
    # URL becomes .../dist/"v26.15.1"/... which 404s.
    ver="$(tr '}' '\n' < "$njson" | grep -E '"lts":"[^f]' \
           | grep -oE '"version":"v[0-9.]+"' | head -1 | sed 's/"version":"//;s/"$//' || true)"
    [[ -n "$ver" ]] || ver="$(grep -oE '"version":"v[0-9.]+"' "$njson" | head -1 | sed 's/"version":"//;s/"$//' || true)"
    rm -f "$njson"
    [[ -n "$ver" ]] || { ERR "Could not resolve latest Node version from index.json"; return 1; }
  fi
  LOG "Installing Node.js $ver -> $dest"
  # FORCE: remove the previous install first so no stale Node builds linger.
  [[ "${FORCE:-0}" == "1" ]] && rm -rf "$dest"
  local tmp; tmp="$(mktemp -d)"
  mkdir -p "$dest"
  # Download using the SAME filename the rest of this function expects.
  # BUG FIX (previous versions): the archive was saved as "$tmp/node.tar.xz"
  # but the SHA-256 step and the tar step looked for "$tmp/node-${ver}-${OS}-${ARCH}.tar.xz"
  # — two different names. The download succeeded, yet sha256_of then failed
  # with "No such file or directory" even though the URL was perfectly valid.
  # Using one consistent local name ($dl) for download / checksum / extract
  # removes that whole class of mismatch.
  local ext dl
  ext="tar.xz"
  dl="node-${ver}-${OS}-${ARCH}.tar.xz"
  if ! curl -fsSL "https://nodejs.org/dist/${ver}/${dl}" -o "$tmp/$dl"; then
    WARN ".tar.xz not available for $ver — trying .tar.gz fallback"
    ext="tar.gz"
    dl="node-${ver}-${OS}-${ARCH}.tar.gz"
    curl -fsSL "https://nodejs.org/dist/${ver}/${dl}" -o "$tmp/$dl" || {
      ERR "Failed to download Node.js $ver for ${OS}-${ARCH} (tried .tar.xz and .tar.gz)"
      ERR "Check: https://nodejs.org/dist/${ver}/"
      rm -rf "$tmp"; return 1; }
  fi
  # Verify against the official SHASUMS256.txt (best effort: warn if the
  # checksum file itself cannot be fetched).
  if curl -fsSL "https://nodejs.org/dist/${ver}/SHASUMS256.txt" -o "$tmp/SHASUMS256.txt"; then
    local expected_sha actual_sha
    expected_sha="$(awk -v f="$dl" '$2 == f {print $1}' "$tmp/SHASUMS256.txt" | head -1)"
    if [[ -n "$expected_sha" ]]; then
      actual_sha="$(sha256_of "$tmp/$dl")"
      if [[ "$actual_sha" != "$expected_sha" ]]; then
        ERR "Node.js SHA-256 mismatch (expected $expected_sha, got $actual_sha)"
        rm -rf "$tmp"; return 1
      fi
      OK "Node.js SHA-256 verified"
    else
      WARN "No checksum entry for $dl — skipping Node.js SHA-256 verification"
    fi
  else
    WARN "Could not fetch SHASUMS256.txt — skipping Node.js SHA-256 verification"
  fi
  if [[ "$ext" == "tar.xz" ]]; then
    tar -xJf "$tmp/$dl" -C "$dest"
  else
    tar -xzf "$tmp/$dl" -C "$dest"
  fi
  local dir="" d base
  for d in "$dest"/*; do
    [[ -d "$d" ]] || continue
    base="${d##*/}"
    case "$base" in
      current|.*) continue ;;
      "node-${ver}-${OS}"*) dir="$base"; break ;;
    esac
  done
  [[ -n "$dir" ]] || { ERR "Node.js extraction layout unexpected in $dest"; ls -1 "$dest"; return 1; }
  rm -rf "$dest/current" && ln -s "$dir" "$dest/current"
  rm -rf "$tmp"
  # Verify the binaries actually run (not just that files were extracted).
  # check_shared_libs lists EVERY missing system library at once (e.g.
  # libatomic.so.1 on minimal RHEL) so the user installs them all in one go.
  check_shared_libs "$dest/current/bin/node" "Node.js" || return 1
  local nv npmv
  nv="$( "$dest/current/bin/node" --version 2>&1 )" || {
    ERR "Node.js installed but cannot run: $nv"; return 1; }
  # npm/npx/corepack are shell scripts with a `#!/usr/bin/env node` shebang,
  # so they resolve `node` via PATH. The toolchain bin dir is NOT on PATH
  # during setup, so `npm --version` would fail with
  # "/usr/bin/env: 'node': No such file or directory". Prepend the bin dir
  # just for this invocation so `env node` finds OUR node.
  npmv="$( PATH="$dest/current/bin:$PATH" "$dest/current/bin/npm" --version 2>&1 )" || {
    ERR "Node.js installed but npm cannot run: $npmv"; return 1; }
  OK "Node.js installed: $nv (npm $npmv)"
}

# ---------------------------------------------------------------------------
# 6. Python  (managed by `uv` — self-contained interpreter + default venv)
#    * uv is installed into <toolchain>/uv  (single static binary, no system writes)
#    * uv manages Python interpreters in <toolchain>/python (UV_PYTHON_INSTALL_DIR)
#    * a default virtualenv is created at <toolchain>/python/.venv and exposed
#      via the `python/current` symlink — `venvswitch <name>` re-points it
# ---------------------------------------------------------------------------
install_python() {
  local dest="$TOOLS_DIR/python"
  local uv_dir="$TOOLS_DIR/uv"
  local want="${PYTHON_VERSION:-}"

  # 6a. Ensure `uv` itself is present.
  #     The official installer may place the binary at $uv_dir/uv (newer)
  #     or $uv_dir/bin/uv (older). Normalise to $uv_dir/bin/uv so the rest
  #     of the script can rely on a single path.
  if [[ "${FORCE:-0}" == "1" ]]; then
    rm -rf "$uv_dir"
  fi
  if [[ ! -x "$uv_dir/uv" && ! -x "$uv_dir/bin/uv" ]]; then
    LOG "Installing uv (Python package manager) -> $uv_dir"
    # --no-modify-path: never let the installer touch shell rc files
    # (design goal: no system writes; PATH is provided by activate.sh).
    curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR="$uv_dir" sh -s -- --no-modify-path
  fi
  if [[ -x "$uv_dir/uv" && ! -x "$uv_dir/bin/uv" ]]; then
    mkdir -p "$uv_dir/bin"
    mv -f "$uv_dir/uv" "$uv_dir/bin/uv"
    [[ -f "$uv_dir/uvx" ]] && mv -f "$uv_dir/uvx" "$uv_dir/bin/uvx"
  fi
  local uvbin="$uv_dir/bin/uv"
  [[ -x "$uvbin" ]] || { ERR "uv install layout unexpected in $uv_dir"; ls -la "$uv_dir"; return 1; }
  export PATH="$uv_dir/bin:$PATH"
  export UV_PYTHON_INSTALL_DIR="$dest"
  OK "uv: $( "$uvbin" --version )"

  # 6b. Ensure a Python interpreter is available (managed by uv, i.e. a
  #     self-contained download under UV_PYTHON_INSTALL_DIR — NOT the system
  #     python). We pin to a recent stable CPython so the workspace is
  #     portable; override with PYTHON_VERSION=3.12 etc. if you need another.
  if [[ -z "$want" ]]; then
    want="$DEFAULT_PYTHON_VERSION"     # default: a recent stable line
  fi
  LOG "Ensuring uv-managed Python $want is available..."
  "$uvbin" python install "$want" >/dev/null
  local pyver
  pyver="$("$uvbin" python find "$want" 2>/dev/null || true)"
  [[ -n "$pyver" ]] || { ERR "Could not provision a Python interpreter via uv (wanted: $want)"; return 1; }
  OK "Python interpreter: $( "$pyver" --version 2>&1 )  ->  $pyver"

  # 6c. Default virtualenv  (<toolchain>/python/.venv  <-  python/current)
  local venv="$dest/.venv"
  local cur="$dest/current"
  if [[ ! -x "$venv/bin/python" || "${FORCE:-0}" == "1" ]]; then
    LOG "Creating default virtualenv -> $venv"
    VIRTUAL_ENV="" "$uvbin" venv --python "$pyver" "$venv"
  fi
  ln -sfn .venv "$cur"
  OK "Default venv ready: $cur  ($( "$venv/bin/python" --version 2>&1 ))"
}

# ---------------------------------------------------------------------------
# 6.5. Upstream comparison — detect tools that are behind upstream
#      Resolves the LATEST upstream release for each installed tool and
#      compares it with what is on disk. Prints a report; returns 1 if any
#      selected tool is behind (so callers can use it in CI/conditionals).
#      Used by:  --check-updates  (report only)
#                --upgrade        (report + FORCE-reinstall laggards)
# ---------------------------------------------------------------------------

# --- Per-tool upstream resolvers (echo "version|label"; empty = unknown) ---
upstream_dotnet() {
  # releases.json exposes latest-sdk (SDK line) and latest-release (runtime);
  # the security flag marks the newest release as a security patch.
  local ch="${DOTNET_CHANNEL:-10.0}" j
  j="$(curl -fsSL --max-time 15 "https://builds.dotnet.microsoft.com/dotnet/release-metadata/${ch}/releases.json" 2>/dev/null)" || return 1
  local sdk rt sec
  sdk="$(printf '%s' "$j" | sed -n 's/.*"latest-sdk": "\([^"]*\)".*/\1/p')"
  rt="$(printf '%s' "$j" | sed -n 's/.*"latest-release": "\([^"]*\)".*/\1/p')"
  sec="$(printf '%s' "$j" | sed -n 's/.*"latest-release-security": \(true\|false\).*/\1/p')"
  [[ -n "$sdk" ]] || return 1
  printf '%s | SDK %s (runtime %s%s)\n' "$ch" "$sdk" "$rt" "${sec:+  [security release]}"
}

upstream_jdk() {
  local major="${JDK_VERSION:-25}" j ver
  j="$(curl -fsSL --max-time 15 "https://api.adoptium.net/v3/assets/latest/${major}/hotspot?architecture=${ARCH}&image_type=jdk&os=${OS}" 2>/dev/null)" || return 1
  ver="$(printf '%s' "$j" | sed -n 's/.*"semver": "\([^"]*\)".*/\1/p' | head -1)"
  [[ -n "$ver" ]] || return 1
  printf 'Temurin %s (major %s)\n' "$ver" "$major"
}

upstream_node() {
  if [[ -n "${NODE_VERSION:-}" ]]; then
    printf 'pinned %s (locked by NODE_VERSION)\n' "${NODE_VERSION#v}"; return 0
  fi
  # index.json entries: {"version":"vX.Y.Z","lts":"..."|false,...}
  # First entry with "lts" (non-false) is the newest stable; fall back to #1.
  local j ver
  j="$(curl -fsSL --max-time 15 https://nodejs.org/dist/index.json 2>/dev/null)" || return 1
  ver="$(printf '%s' "$j" | tr '}' '\n' \
        | grep -E '"lts":"[^f]' \
        | grep -oE '"version": *"v[0-9.]+"' | head -1 | sed 's/.*"v\([0-9.]*\)".*/\1/')"
  [[ -n "$ver" ]] || ver="$(printf '%s' "$j" | grep -oE '"version": *"v[0-9.]+"' | head -1 | sed 's/.*"v\([0-9.]*\)".*/\1/')"
  [[ -n "$ver" ]] || return 1
  printf 'v%s (stable)\n' "$ver"
}

upstream_python() {
  local want="${PYTHON_VERSION:-$DEFAULT_PYTHON_VERSION}"
  if [[ -n "${PYTHON_VERSION:-}" ]]; then
    printf 'pinned %s (locked by PYTHON_VERSION)\n' "${PYTHON_VERSION}"; return 0
  fi
  # python.org API filters are unreliable (version field is numeric); fetch
  # all releases and pick the newest point release of the default line.
  local j ver want_re
  want_re="${want//./\\.}"   # escape dots so the version is matched literally
  j="$(curl -fsSL --max-time 20 "https://www.python.org/api/v2/downloads/release/?ordering=-upload_date" 2>/dev/null)" || return 1
  ver="$(printf '%s' "$j" | tr '}' '\n' \
         | grep -E "\"name\":\"Python ${want_re}\.[0-9]+\"" \
         | grep -oE "\"name\":\"Python ${want_re}\.[0-9]+\"|\"release_date\":\"[^\"]+\"" \
         | paste - - | sort -t'"' -k5 | tail -1 \
         | sed -n 's/.*"name":"Python \([^"]*\)".*/\1/p')"
  [[ -n "$ver" ]] || return 1
  printf 'CPython %s\n' "$ver"
}

# --- Portable version comparison (BSD sort on macOS lacks -V) -------------
# ver_lt A B  ->  returns 0 if A < B, 1 otherwise.
#   * dot-separated numeric segments compared numerically (10.0.2 < 10.0.10)
#   * missing segments count as 0 (1.2 == 1.2.0)
#   * if all numeric segments are equal, fall back to a lexicographic
#     comparison of the full strings so build-metadata suffixes still order
#     correctly (10.0.0+1 < 10.0.0+2).
ver_lt() {
  local a="$1" b="$2"
  [[ -z "$a" || -z "$b" || "$a" == "$b" ]] && return 1
  local IFS=.
  local -a pa=() pb=()
  read -ra pa <<< "$a"
  read -ra pb <<< "$b"
  local i na nb
  for ((i = 0; i < ${#pa[@]} || i < ${#pb[@]}; i++)); do
    na="${pa[i]:-0}"; nb="${pb[i]:-0}"
    na="${na%%[!0-9]*}"; nb="${nb%%[!0-9]*}"   # strip non-numeric suffixes
    na="${na:-0}"; nb="${nb:-0}"
    if (( 10#$na < 10#$nb )); then return 0; fi
    if (( 10#$na > 10#$nb )); then return 1; fi
  done
  # Numeric parts equal — compare full strings (handles +build metadata).
  [[ "$a" < "$b" ]]
}

# --- Compare one tool; sets globals C_INSTALLED / C_UPSTREAM / C_STATUS ---
# C_STATUS: "ok" | "behind" | "unknown" | "absent"
compare_tool() {
  local t="$1" inst="" up=""
  C_STATUS="unknown"
  case "$t" in
    dotnet)
      [[ -x "$TOOLS_DIR/dotnet/dotnet" ]] && inst="$("$TOOLS_DIR/dotnet/dotnet" --version 2>/dev/null)"
      up="$(upstream_dotnet 2>/dev/null)" || up=""
      ;;
    jdk)
      [[ -x "$TOOLS_DIR/jdk/current/bin/java" ]] && inst="$("$TOOLS_DIR/jdk/current/bin/java" -version 2>&1 | head -1)"
      up="$(upstream_jdk 2>/dev/null)" || up=""
      ;;
    node)
      [[ -x "$TOOLS_DIR/node/current/bin/node" ]] && inst="$("$TOOLS_DIR/node/current/bin/node" --version 2>/dev/null)"
      up="$(upstream_node 2>/dev/null)" || up=""
      ;;
    python)
      [[ -x "$TOOLS_DIR/python/current/bin/python" ]] && inst="$("$TOOLS_DIR/python/current/bin/python" --version 2>&1)"
      up="$(upstream_python 2>/dev/null)" || up=""
      ;;
  esac
  [[ -z "$inst" ]] && { C_STATUS="absent"; C_INSTALLED="(not installed)"; C_UPSTREAM="$up"; return 0; }
  [[ -z "$up"   ]] && { C_STATUS="unknown"; C_INSTALLED="$inst"; C_UPSTREAM="(upstream query failed)"; return 0; }
  C_INSTALLED="$inst"; C_UPSTREAM="$up"
  case "$t" in
    dotnet)
      # installed vs latest runtime (channel minor): compare X.Y.Z numerically
      local cur upminor
      upminor="$(printf '%s' "$up" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
      if [[ -n "$upminor" ]]; then
        cur="${inst% *}"
        # behind  ⇔  installed < upstream
        if ver_lt "$cur" "$upminor"; then C_STATUS="behind"; else C_STATUS="ok"; fi
      fi ;;
    jdk)
      local cv uvv
      cv="$(printf '%s' "$inst" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
      uvv="$(printf '%s' "$up"   | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
      if [[ -n "$cv" && -n "$uvv" ]]; then
        if ver_lt "$cv" "$uvv"; then C_STATUS="behind"; else C_STATUS="ok"; fi
      fi ;;
    node)
      local cv uvv
      cv="$(printf '%s' "$inst" | sed 's/^v//' | tr -d ' ')"
      uvv="$(printf '%s' "$up"   | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
      if [[ -n "$cv" && -n "$uvv" ]]; then
        if ver_lt "$cv" "$uvv"; then C_STATUS="behind"; else C_STATUS="ok"; fi
      fi ;;
    python)
      local cv uvv
      cv="$(printf '%s' "$inst" | grep -oE '3\.[0-9]+\.[0-9]+' | head -1)"
      uvv="$(printf '%s' "$up"   | grep -oE '3\.[0-9]+\.[0-9]+' | head -1)"
      if [[ -n "$cv" && -n "$uvv" ]]; then
        if ver_lt "$cv" "$uvv"; then C_STATUS="behind"; else C_STATUS="ok"; fi
      fi ;;
  esac
}

# --- Report all selected tools; returns 1 if any is behind/absent ---
check_updates() {
  echo
  printf '\033[1m Upstream version check  (%s)\033[0m\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  local t lag=()
  for t in "${SELECTED_TOOLS[@]}"; do
    compare_tool "$t"
    case "$C_STATUS" in
      ok)      printf '  \033[1;32m✔\033[0m %-8s installed: %s\n          latest:    %s\n' "$t" "$C_INSTALLED" "$C_UPSTREAM" ;;
      behind)  printf '  \033[1;31m✘\033[0m %-8s installed: %s\n          latest:    %s   <- BEHIND UPSTREAM\n' "$t" "$C_INSTALLED" "$C_UPSTREAM"; lag+=("$t") ;;
      unknown) printf '  \033[1;33m?\033[0m %-8s installed: %s\n          latest:    %s   <- could not verify upstream\n' "$t" "$C_INSTALLED" "$C_UPSTREAM" ;;
      absent)  printf '  \033[1;33m?\033[0m %-8s installed: %s\n          latest:    %s   <- not installed here\n' "$t" "$C_INSTALLED" "$C_UPSTREAM"; lag+=("$t") ;;
    esac
  done
  if [[ ${#lag[@]} -eq 0 ]]; then
    echo
    OK "All selected tools are up to date with upstream."
    return 0
  fi
  echo
  LOG "${#lag[@]} tool(s) lagging upstream: ${lag[*]}"
  if [[ "${UPGRADE:-0}" == "1" ]]; then
    LOG "--upgrade: force-reinstalling ${lag[*]}..."
    FORCE=1 run_installs_for "${lag[@]}"
    # Re-verify after the upgrade so the outcome is visible.
    check_updates_quiet
    return $?
  fi
  LOG "To fix, run:  FORCE=1 bash toolchain/setup.sh ${lag[*]}"
  return 1
}

# Silent re-check after --upgrade: prints the table once more, returns 1 if
# any selected tool is still behind (covers offline installs, pinned versions).
check_updates_quiet() {
  local t still=0
  for t in "${SELECTED_TOOLS[@]}"; do
    compare_tool "$t"
    if [[ "$C_STATUS" == "behind" || "$C_STATUS" == "absent" ]]; then
      printf '  \033[1;31m✘\033[0m %-8s still %s: %s (latest: %s)\n' "$t" "$C_STATUS" "$C_INSTALLED" "$C_UPSTREAM"
      still=1
    fi
  done
  [[ "$still" -eq 1 ]] && return 1 || return 0
}

# Helper: run only the install functions for the given tool list
run_installs_for() {
  local t
  for t in "$@"; do
    case "$t" in
      dotnet) install_dotnet ;;
      jdk)    install_jdk ;;
      node)   install_node ;;
      python) install_python ;;
    esac
  done
}

# ---------------------------------------------------------------------------
# 7. Run selected tools (unless OFFLINE), then rewrite the manifest
# ---------------------------------------------------------------------------
if [[ "${OFFLINE:-0}" == "1" ]]; then
  WARN "OFFLINE=1 — skipping downloads. Only validating existing installs."
fi

# --- --check-updates / --upgrade: report (and optionally upgrade), then exit ---
if [[ "${CHECK_UPDATES:-0}" == "1" || "${UPGRADE:-0}" == "1" ]]; then
  if [[ "${OFFLINE:-0}" == "1" ]]; then
    ERR "--check-updates/--upgrade need network access; OFFLINE=1 is set."
    exit 2
  fi
  check_updates
  exit $?
fi

if [[ "${OFFLINE:-0}" != "1" ]]; then
  tool_selected dotnet && install_dotnet
  tool_selected jdk    && install_jdk
  tool_selected node   && install_node
  tool_selected python && install_python
fi

# Rewrite the manifest from scratch based on what's actually on disk.
# This keeps the file accurate even for partial installs (e.g. `setup.sh jdk`
# when dotnet was installed in a previous run — its entry is preserved).
{
  printf '# Portable toolchain manifest — generated by setup.sh\n'
  printf '# workspace: %s\n' "$ROOT_DIR"
  printf '# arch: %s   date: %s   selected: %s\n\n' "$ARCH" \
         "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${SELECTED_TOOLS[*]}"
  [[ -x "$TOOLS_DIR/dotnet/dotnet" ]]              && printf 'dotnet=%s\n'  "$("$TOOLS_DIR/dotnet/dotnet" --version 2>/dev/null || echo 'unknown')"
  [[ -x "$TOOLS_DIR/jdk/current/bin/java" ]]       && printf 'jdk=%s\n'     "$("$TOOLS_DIR/jdk/current/bin/java" -version 2>&1 | head -1 | tr -d '\n')"
  [[ -x "$TOOLS_DIR/node/current/bin/node" ]]      && printf 'node=%s\n'    "$("$TOOLS_DIR/node/current/bin/node" --version 2>/dev/null || echo 'unknown')"
  [[ -x "$TOOLS_DIR/python/current/bin/python" ]]  && printf 'python=%s\n' "$("$TOOLS_DIR/python/current/bin/python" --version 2>/dev/null || echo 'unknown')"
  [[ -x "$TOOLS_DIR/uv/bin/uv" ]]                  && printf 'uv=%s\n'      "$("$TOOLS_DIR/uv/bin/uv" --version 2>/dev/null || echo 'unknown')"
} > "$VERSIONS_FILE"

echo
OK "Toolchain ready under: $TOOLS_DIR  (this run: ${SELECTED_TOOLS[*]})"
LOG "Activate with:  source toolchain/activate.sh"
LOG "Verify with:    bash toolchain/verify.sh ${SELECTED_TOOLS[*]}"

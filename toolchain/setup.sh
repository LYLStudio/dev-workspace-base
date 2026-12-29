#!/usr/bin/env bash
#
# setup.sh — Portable dev-toolchain bootstrap (WSL / any Linux)
#
# Installs a SELF-CONTAINED toolchain into <workspace>/tools (one level up
# from this script), so the whole workspace can be copied to any other WSL
# or Linux machine and rebuilt with:   bash toolchain/setup.sh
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
#                           interpreter into ./tools/python so the workspace
#                           is fully self-contained and supports venv switching)
#
# Design goals:
#   * Idempotent        — safe to re-run; skips already-installed tools (use FORCE=1 to rebuild)
#   * Architecture-aware— auto-detects x64 / arm64
#   * No system writes  — never edits ~/.bashrc; environment is provided by activate.sh
#   * Reproducible      — resolved versions are recorded in tools/versions.txt
#
# Env overrides (optional):
#   FORCE=1            Force a clean reinstall of selected tools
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
# 2b. Help / usage  (defined early so --help can exit before heavy work)
# ---------------------------------------------------------------------------
usage() {
  cat <<'EOF'
Usage: bash toolchain/setup.sh [tool ...]

Install a self-contained dev toolchain into <workspace>/tools.

  tool (one or more, order-independent):
    dotnet    .NET SDK          (aliases: net)
    jdk       JDK (Temurin)     (alias: java)
    node      Node.js + npm     (aliases: nodejs, npm)
    python    Python + uv venv  (aliases: py, uv)
    all       everything        (alias: *)

  No arguments            install ALL tools (default)
  --help, -h, help        show this message

Examples:
  bash toolchain/setup.sh                 # install everything
  bash toolchain/setup.sh jdk node        # only JDK and Node.js
  bash toolchain/setup.sh python          # only the Python/uv toolchain
  FORCE=1 bash toolchain/setup.sh jdk     # force-clean reinstall of JDK

Env overrides (optional):
  FORCE=1            Force a clean reinstall of the selected tools
  TOOLS="jdk,node"   Tool list as a comma-separated env var (CLI args win)
  OFFLINE=1          Skip downloads; only validate what is already present
  DOTNET_CHANNEL=    .NET channel (default 10.0)
  JDK_VERSION=       Temurin major line (default 25)
  NODE_VERSION=      Exact Node version, e.g. 26.12.0 (default: latest)
  PYTHON_VERSION=    Exact Python version, e.g. 3.13 (default: 3.13)
EOF
}

# Early --help: print usage before doing any heavy work
for _arg in "$@"; do
  case "$(printf '%s' "$_arg" | tr '[:upper:]' '[:lower:]')" in
    -h|--help|help) usage; exit 0 ;;
  esac
done

# ---------------------------------------------------------------------------
# 2. Dependency checks
# ---------------------------------------------------------------------------
need() { command -v "$1" >/dev/null 2>&1 || { ERR "required tool missing: $1 (install it and retry)"; exit 1; }; }
if [[ "${OFFLINE:-0}" != "1" ]]; then
  need curl; need tar; need gunzip
fi
mkdir -p "$TOOLS_DIR"
VERSIONS_FILE="$TOOLS_DIR/versions.txt"

# ---------------------------------------------------------------------------
# 2c. Tool selection — which of {dotnet, jdk, node, python} to install
#     Source: CLI args (bash toolchain/setup.sh jdk node), else $TOOLS env,
#     else everything.
# ---------------------------------------------------------------------------
ALL_TOOLS=(dotnet jdk node python)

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
}

# ---------------------------------------------------------------------------
# 6. Python  (managed by `uv` — self-contained interpreter + default venv)
#    * uv is installed into ./tools/uv  (single static binary, no system writes)
#    * uv manages Python interpreters in ./tools/python (UV_PYTHON_INSTALL_DIR)
#    * a default virtualenv is created at ./tools/python/.venv and exposed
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
    curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR="$uv_dir" sh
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
  local want_minor="${want#3.}"        # "3.13" -> "13"; "3.13.5" -> "13.5"; "" -> ""
  if [[ -z "$want" ]]; then
    want="3.13"                        # default: a recent stable line
  fi
  LOG "Ensuring uv-managed Python $want is available..."
  "$uvbin" python install "$want" >/dev/null
  local pyver
  pyver="$("$uvbin" python find "$want" 2>/dev/null || true)"
  [[ -n "$pyver" ]] || { ERR "Could not provision a Python interpreter via uv (wanted: $want)"; return 1; }
  OK "Python interpreter: $( "$pyver" --version 2>&1 )  ->  $pyver"

  # 6c. Default virtualenv  (tools/python/.venv  <-  tools/python/current)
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
# 7. Run selected tools (unless OFFLINE), then rewrite the manifest
# ---------------------------------------------------------------------------
if [[ "${OFFLINE:-0}" == "1" ]]; then
  WARN "OFFLINE=1 — skipping downloads. Only validating existing installs."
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

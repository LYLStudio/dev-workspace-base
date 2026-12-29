# activate.sh — Load the portable toolchain into the CURRENT shell.
#
# Usage:   source toolchain/activate.sh     (from the workspace root)
#
# This prepends the workspace-local toolchain to PATH and sets JAVA_HOME /
# DOTNET_ROOT / NVM-style Node env / Python (uv) env. It never modifies
# ~/.bashrc, so the whole workspace stays portable: copy the folder anywhere,
# then `source toolchain/activate.sh`.
#
# Python virtualenv helpers (after activating):
#   venvnew <name> [python]   Create a new venv under tools/python/ and switch to it
#   venvlist                  List all venvs and mark the active one
#   venvswitch <name>         Switch the active venv (re-points tools/python/current)
#
# To leave the environment: `deactivate`
#
set -o pipefail 2>/dev/null || true

# This script lives in <workspace>/toolchain/; the workspace root is one level up.
if [[ -n "${BASH_SOURCE:-}" ]]; then
  _PC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
elif [[ -n "${ZSH_VERSION:-}" ]]; then
  _PC_DIR="$(cd "$(dirname "${(%):-%N}")" && pwd)"
else
  _PC_DIR="$(pwd)"
fi
_PC_ROOT="$(cd "$_PC_DIR/.." && pwd)"
_PC_TOOLS="$_PC_ROOT/tools"

# --- Deactivate a previously activated toolchain --------------------------
deactivate() {
  # Unset the PATH entries we added (they are exactly these prefixes).
  PATH="${PATH//$_PC_TOOLS\/dotnet\///}"
  PATH="${PATH//$_PC_TOOLS\/jdk\/current\/bin\///}"
  PATH="${PATH//$_PC_TOOLS\/node\/current\/bin\///}"
  PATH="${PATH//$_PC_TOOLS\/uv\/bin\///}"
  PATH="${PATH//$_PC_TOOLS\/python\/current\/bin\///}"
  unset JAVA_HOME DOTNET_ROOT VIRTUAL_ENV UV_PYTHON_INSTALL_DIR _PC_DIR _PC_ROOT _PC_TOOLS
  # Remove any "path (via portable-toolchain)" markers if present.
  export PATH
  unset -f deactivate venvnew venvlist venvswitch 2>/dev/null || true
  echo "Portable toolchain deactivated."
}

# --- Build PATH (prepend workspace tools ahead of any system versions) -----
_PC_NEWPATH=""
[[ -d "$_PC_TOOLS/dotnet" ]]            && _PC_NEWPATH="$_PC_TOOLS/dotnet:$_PC_NEWPATH"
[[ -d "$_PC_TOOLS/jdk/current/bin" ]]   && _PC_NEWPATH="$_PC_TOOLS/jdk/current/bin:$_PC_NEWPATH"
[[ -d "$_PC_TOOLS/node/current/bin" ]]  && _PC_NEWPATH="$_PC_TOOLS/node/current/bin:$_PC_NEWPATH"
[[ -d "$_PC_TOOLS/uv/bin" ]]            && _PC_NEWPATH="$_PC_TOOLS/uv/bin:$_PC_NEWPATH"
[[ -d "$_PC_TOOLS/python/current/bin" ]] && _PC_NEWPATH="$_PC_TOOLS/python/current/bin:$_PC_NEWPATH"
if [[ -n "$_PC_NEWPATH" ]]; then
  export PATH="$_PC_NEWPATH:$PATH"
fi

# --- JAVA_HOME (required by many Java build tools) ------------------------
if [[ -d "$_PC_TOOLS/jdk/current" ]]; then
  export JAVA_HOME="$_PC_TOOLS/jdk/current"
  export PATH="$JAVA_HOME/bin:$PATH"
fi

# --- .NET: point runtime resolution at our local install ------------------
if [[ -d "$_PC_TOOLS/dotnet" ]]; then
  export DOTNET_ROOT="$_PC_TOOLS/dotnet"
  # Keep first-run experience quiet inside CI/automation.
  export DOTNET_CLI_TELEMETRY_OPTOUT="${DOTNET_CLI_TELEMETRY_OPTOUT:-1}"
fi

# --- Node.js: mark npm to use the local prefix ---------------------------
if [[ -d "$_PC_TOOLS/node/current" ]]; then
  export NPM_CONFIG_PREFIX="$_PC_TOOLS/node/current"
fi

# --- Python (uv-managed): activate the current venv ----------------------
# The active venv is whatever `tools/python/current` points to (default: .venv).
# `venvswitch <name>` re-points it — see the helpers defined below.
if [[ -d "$_PC_TOOLS/uv/bin" ]]; then
  export UV_PYTHON_INSTALL_DIR="$_PC_TOOLS/python"
  export PATH="$_PC_TOOLS/uv/bin:$PATH"
fi
if [[ -d "$_PC_TOOLS/python/current" ]]; then
  export VIRTUAL_ENV="$_PC_TOOLS/python/current"
  export PATH="$_PC_TOOLS/python/current/bin:$PATH"
fi

# --- Python virtualenv helpers -------------------------------------------
# All venvs live under tools/python/<name>. `current` is a symlink to the
# active one. Switching is instant: it just re-points the symlink and fixes
# VIRTUAL_ENV / PATH in the current shell (no re-download, no re-install).

venvnew() {  # venvnew <name> [python-spec]
  local name="${1:?Usage: venvnew <name> [python-spec e.g. 3.13]}"
  local pyspec="${2:-}"
  local venv="$_PC_TOOLS/python/$name"
  local uvbin="$_PC_TOOLS/uv/bin/uv"
  [[ -x "$uvbin" ]] || { echo "[venv] uv not found — run: bash toolchain/setup.sh"; return 1; }
  if [[ -d "$venv" ]]; then
    echo "[venv] '$name' already exists — switching to it."
    venvswitch "$name"; return 0
  fi
  local args=(venv "$venv")
  [[ -n "$pyspec" ]] && args+=(--python "$pyspec")
  UV_PYTHON_INSTALL_DIR="$_PC_TOOLS/python" "$uvbin" "${args[@]}" \
    || { echo "[venv] failed to create venv '$name'"; return 1; }
  venvswitch "$name"
  echo "[venv] created and activated: $name"
}

venvswitch() {  # venvswitch <name>
  local name="${1:?Usage: venvswitch <name>  (see: venvlist)}"
  local venv="$_PC_TOOLS/python/$name"
  [[ -d "$venv" && -x "$venv/bin/python" ]] || {
    echo "[venv] venv '$name' not found (see: venvlist)"; return 1; }
  ln -sfn "$name" "$_PC_TOOLS/python/current"
  export VIRTUAL_ENV="$venv"
  # Put this venv's bin first (drop any stale venv bins we added).
  PATH="${PATH//$_PC_TOOLS\/python\/current\/bin\///}"
  export PATH="$_PC_TOOLS/python/current/bin:$PATH"
  echo "[venv] switched to: $name  ($( "$venv/bin/python" --version 2>&1 ))"
}

venvlist() {
  local active
  active="$(basename "$(readlink "$_PC_TOOLS/python/current" 2>/dev/null || echo .venv)")"
  echo "Python venvs under tools/python/  (active: $active)"
  local entry name mark
  for entry in "$_PC_TOOLS/python"/* "$_PC_TOOLS/python"/.[!.]* "$_PC_TOOLS/python"/..?*; do
    [[ -e "$entry" ]] || continue
    name="${entry##*/}"
    [[ -x "$entry/bin/python" && -f "$entry/pyvenv.cfg" ]] || continue
    mark=" "
    [[ "$name" == "$active" ]] && mark="*"
    printf '  %s %s\n' "$mark" "$name"
  done
  echo "  (run 'venvnew <name> [python]' to create, 'venvswitch <name>' to switch)"
}

echo "Portable toolchain activated from: $_PC_ROOT"
echo "  dotnet : ${DOTNET_ROOT:-<not installed>}"
echo "  JAVA   : ${JAVA_HOME:-<not installed>}"
echo "  node   : $(command -v node 2>/dev/null || echo '<not installed>')"
echo "  python : $(command -v python 2>/dev/null || echo '<not installed>')  ($(command -v python >/dev/null 2>&1 && python --version 2>&1 || echo '')) [venv: $(basename "$(readlink "$_PC_TOOLS/python/current" 2>/dev/null || echo 'none')")]"

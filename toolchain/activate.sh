# activate.sh — Load the portable toolchain into the CURRENT shell.
#
# Usage:   source toolchain/activate.sh
#
# This prepends the SHARED user-level toolchain (~/.devtoolchain; override
# with DEVTOOLCHAIN_HOME=/custom/path) to PATH and sets JAVA_HOME /
# DOTNET_ROOT / NPM-style Node env / Python (uv) env. It never modifies
# ~/.bashrc; every project on this machine shares the same toolchain.
# One-time install for a new machine:  bash toolchain/setup.sh
#
# Python virtualenv helpers (after activating):
#   venvnew <name> [python]   Create a new venv under the toolchain's python/ dir
#   venvlist                  List all venvs and mark the active one
#   venvswitch <name>         Switch the active venv (re-points python/current)
#
# To leave the environment: `deactivate`
#
set -o pipefail 2>/dev/null || true

# Toolchain location: shared user-level dir (default: ~/.devtoolchain).
# Override with:  DEVTOOLCHAIN_HOME=/custom/path source toolchain/activate.sh
if [[ ! -d "${DEVTOOLCHAIN_HOME:-$HOME/.devtoolchain}" ]]; then
  echo "[toolchain] ${DEVTOOLCHAIN_HOME:-$HOME/.devtoolchain} not found — install first:"
  echo "[toolchain]   bash toolchain/setup.sh"
fi
_PC_TOOLS="${DEVTOOLCHAIN_HOME:-$HOME/.devtoolchain}"

# --- Deactivate a previously activated toolchain --------------------------
deactivate() {
  # Restore the PATH captured at activation time (safer than pattern-stripping:
  # a user's original PATH may legitimately contain these same directories).
  if [[ -n "${_PC_ORIG_PATH:-}" ]]; then
    PATH="$_PC_ORIG_PATH"
  else
    # Fallback (e.g. activate.sh was partially sourced): strip our prefixes.
    PATH="${PATH//$_PC_TOOLS\/dotnet\///}"
    PATH="${PATH//$_PC_TOOLS\/jdk\/current\/bin\///}"
    PATH="${PATH//$_PC_TOOLS\/node\/current\/bin\///}"
    PATH="${PATH//$_PC_TOOLS\/uv\/bin\///}"
    PATH="${PATH//$_PC_TOOLS\/python\/current\/bin\///}"
  fi
  # Restore the prompt captured at activation time (venv prefix).
  if [[ -n "${_PC_ORIG_PS1:-}" ]]; then
    PS1="$_PC_ORIG_PS1"
  fi
  unset JAVA_HOME DOTNET_ROOT VIRTUAL_ENV UV_PYTHON_INSTALL_DIR _PC_TOOLS _PC_ORIG_PATH _PC_ORIG_PS1
  export PATH
  unset -f deactivate venvnew venvlist venvswitch _pc_venv_name 2>/dev/null || true
  echo "Portable toolchain deactivated."
}

# --- Build PATH (prepend toolchain ahead of any system versions) ----------
# Remember the original PATH so `deactivate` can restore it exactly.
_PC_ORIG_PATH="$PATH"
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
# The active venv is whatever `python/current` (under the toolchain dir) points
# `venvswitch <name>` re-points it — see the helpers defined below.
if [[ -d "$_PC_TOOLS/uv/bin" ]]; then
  export UV_PYTHON_INSTALL_DIR="$_PC_TOOLS/python"
  export PATH="$_PC_TOOLS/uv/bin:$PATH"
fi
if [[ -d "$_PC_TOOLS/python/current" ]]; then
  export VIRTUAL_ENV="$_PC_TOOLS/python/current"
  export PATH="$_PC_TOOLS/python/current/bin:$PATH"
fi

# --- Python venv prompt prefix (cosmetic; restored on deactivate) --------
# Prepend "(<venvname>) " to PS1 so the active venv is visible at a glance.
# Only touches PS1 if it is already set (leaves PROMPT_COMMAND-based prompts
# and non-interactive shells alone); deactivate() restores it exactly.
_pc_venv_name() {
  local link="$_PC_TOOLS/python/current"
  if [[ -L "$link" ]]; then
    basename "$(readlink "$link" 2>/dev/null || echo .venv)"
  else
    echo ".venv"
  fi
}
if [[ -d "$_PC_TOOLS/python/current" && -n "${PS1:-}" ]]; then
  _PC_ORIG_PS1="$PS1"
  PS1="($(_pc_venv_name)) $PS1"
fi

# --- Python virtualenv helpers -------------------------------------------
# All venvs live under ~/.devtoolchain/python/<name>. `current` is a symlink
# to the active one. Switching is instant: it just re-points the symlink and
# fixes VIRTUAL_ENV / PATH in the current shell (no re-download, no re-install).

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
  # Refresh the prompt prefix to the new venv name (rebuild from the saved
  # original so repeated switches never stack prefixes).
  if [[ -n "${PS1:-}" ]]; then
    if [[ -n "${_PC_ORIG_PS1:-}" ]]; then
      PS1="($name) $_PC_ORIG_PS1"
    else
      _PC_ORIG_PS1="$PS1"
      PS1="($name) $PS1"
    fi
  fi
  echo "[venv] switched to: $name  ($( "$venv/bin/python" --version 2>&1 ))"
}

venvlist() {
  local active
  active="$(basename "$(readlink "$_PC_TOOLS/python/current" 2>/dev/null || echo .venv)")"
  echo "Python venvs under $_PC_TOOLS/python/  (active: $active)"
  local entry name mark
  # zsh (macOS default shell) aborts on unmatched globs (NOMATCH); enable
  # null_glob locally so the loop simply skips when a pattern has no match.
  if [[ -n "${ZSH_VERSION:-}" ]]; then setopt local_options null_glob; fi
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

echo "Portable toolchain activated from: $_PC_TOOLS"
echo "  dotnet : ${DOTNET_ROOT:-<not installed>}"
echo "  JAVA   : ${JAVA_HOME:-<not installed>}"
echo "  node   : $(command -v node 2>/dev/null || echo '<not installed>')"
echo "  python : $(command -v python 2>/dev/null || echo '<not installed>')  ($(command -v python >/dev/null 2>&1 && python --version 2>&1 || echo '')) [venv: $(basename "$(readlink "$_PC_TOOLS/python/current" 2>/dev/null || echo 'none')")]"

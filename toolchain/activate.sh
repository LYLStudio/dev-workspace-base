# activate.sh — Load the portable toolchain into the CURRENT shell.
#
# Usage:   source toolchain/activate.sh     (from the workspace root)
#
# This prepends the workspace-local toolchain to PATH and sets JAVA_HOME /
# DOTNET_ROOT / NVM-style Node env. It never modifies ~/.bashrc, so the whole
# workspace stays portable: copy the folder anywhere, then `source toolchain/activate.sh`.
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
  # Unset the PATH entries we added (they are exactly these three prefixes).
  PATH="${PATH//$_PC_TOOLS\/dotnet\///}"
  PATH="${PATH//$_PC_TOOLS\/jdk\/current\/bin\///}"
  PATH="${PATH//$_PC_TOOLS\/node\/current\/bin\///}"
  unset JAVA_HOME DOTNET_ROOT _PC_DIR _PC_ROOT _PC_TOOLS
  # Remove any "path (via portable-toolchain)" markers if present.
  export PATH
  unset -f deactivate 2>/dev/null || true
  echo "Portable toolchain deactivated."
}

# --- Build PATH (prepend workspace tools ahead of any system versions) -----
_PC_NEWPATH=""
[[ -d "$_PC_TOOLS/dotnet" ]]            && _PC_NEWPATH="$_PC_TOOLS/dotnet:$_PC_NEWPATH"
[[ -d "$_PC_TOOLS/jdk/current/bin" ]]   && _PC_NEWPATH="$_PC_TOOLS/jdk/current/bin:$_PC_NEWPATH"
[[ -d "$_PC_TOOLS/node/current/bin" ]]  && _PC_NEWPATH="$_PC_TOOLS/node/current/bin:$_PC_NEWPATH"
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

echo "Portable toolchain activated from: $_PC_ROOT"
echo "  dotnet : ${DOTNET_ROOT:-<not installed>}"
echo "  JAVA   : ${JAVA_HOME:-<not installed>}"
echo "  node   : $(command -v node 2>/dev/null || echo '<not installed>')"

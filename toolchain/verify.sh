#!/usr/bin/env bash
# verify.sh — Report the installed toolchain versions (existence + versions).
# Usage:    bash toolchain/verify.sh [tool ...] [--check-updates]
#          tool is one of: dotnet|jdk|node|python  (aliases: java, py, net)
#          e.g.  bash toolchain/verify.sh jdk python
#          No arguments → verify everything.
#          --check-updates  Also compare installed versions against upstream
#                           releases (network required; exit 1 if behind).
#          --help, -h       Show this usage.
#          TOOLS="jdk,node" Env form of the tool list (CLI args win).
set -uo pipefail

# Toolchain lives in the shared user-level dir (default: ~/.devtoolchain).
# (Named TOOLS_DIR to avoid shadowing the TOOLS env var used for tool selection.)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS_DIR="${DEVTOOLCHAIN_HOME:-$HOME/.devtoolchain}"

pass=0; fail=0
report() { # $1=name $2=ok(0/1) $3=version
  if [[ "$2" == "0" ]]; then
    printf '  \033[1;32m✔\033[0m %s\n' "$1"; pass=$((pass+1))
  else
    printf '  \033[1;31m✘\033[0m %s\n' "$1"; fail=$((fail+1))
  fi
  [[ -n "$3" ]] && printf '      %s\n' "$3"
}

# --- Tool selection (same aliases as setup.sh) -----------------------------
ALL_TOOLS=(dotnet jdk node python)
normalize_tool() {
  case "$1" in
    dotnet|.net|net)     echo "dotnet" ;;
    jdk|java)            echo "jdk" ;;
    node|nodejs|js|npm)  echo "node" ;;
    python|py|python3|uv) echo "python" ;;
    all|"*")             echo "all" ;;
    "")                  echo "" ;;
    *) echo "unknown" ;;
  esac
}
usage() {
  cat <<'EOF'
Usage: bash toolchain/verify.sh [tool ...] [--check-updates]

Report the installed toolchain versions (existence + versions).

  tool (one or more, order-independent):
    dotnet    .NET SDK          (aliases: net)
    jdk       JDK (Temurin)     (alias: java)
    node      Node.js + npm     (aliases: nodejs, npm)
    python    Python + uv venv  (aliases: py, uv)
    all       everything        (alias: *)

  No arguments            verify ALL tools (default)
  --check-updates, -u     Also compare installed versions against upstream
                          releases (network required; exit 1 if behind)
  --help, -h, help        show this message

Env overrides (optional):
  DEVTOOLCHAIN_HOME=  Toolchain location (default: $HOME/.devtoolchain)
  TOOLS="jdk,node"    Tool list as a comma-separated env var (CLI args win)
EOF
}

CHECK_UPDATES=0
SELECTED=()
if [[ $# -gt 0 ]]; then
  for arg in "$@"; do
    case "$(printf '%s' "$arg" | tr '[:upper:]' '[:lower:]')" in
      -u|--check-updates) CHECK_UPDATES=1; continue ;;
      -h|--help|help)     usage; exit 0 ;;
    esac
    t="$(normalize_tool "$(printf '%s' "$arg" | tr '[:upper:]' '[:lower:]')")"
    case "$t" in
      all) SELECTED=("${ALL_TOOLS[@]}"); break ;;
      "")  continue ;;
      unknown) echo "Unknown tool: '$arg' (valid: ${ALL_TOOLS[*]}, aliases: java, py, net, all)" >&2; exit 2 ;;
      *)   SELECTED+=("$t") ;;
    esac
  done
elif [[ -n "${TOOLS:-}" ]]; then
  IFS=',' read -ra _tool_list <<< "${TOOLS//[[:space:]]/}"
  for arg in "${_tool_list[@]}"; do
    t="$(normalize_tool "$arg")"
    [[ "$t" == "unknown" ]] && { echo "Unknown tool in TOOLS: '$arg' (valid: ${ALL_TOOLS[*]})" >&2; exit 2; }
    [[ -z "$t" || "$t" == "all" ]] && continue
    SELECTED+=("$t")
  done
fi
[[ ${#SELECTED[@]} -eq 0 ]] && SELECTED=("${ALL_TOOLS[@]}")
_seen=" "; _dedup=()
for t in "${ALL_TOOLS[@]}"; do
  for s in "${SELECTED[@]}"; do
    if [[ "$s" == "$t" && "$_seen" != *" $t "* ]]; then _dedup+=("$t"); _seen="${_seen}$t "; break; fi
  done
done
SELECTED=("${_dedup[@]}")

echo "===================================================================="
echo " Portable toolchain verification  (checking: ${SELECTED[*]})"
echo "===================================================================="

if [[ " ${SELECTED[*]} " == *" dotnet "* ]]; then
  # --- .NET ---
  if [[ -x "$TOOLS_DIR/dotnet/dotnet" ]]; then
    out="$("$TOOLS_DIR/dotnet/dotnet" --version 2>&1)"
    sdk=$("$TOOLS_DIR/dotnet/dotnet" --list-sdks 2>/dev/null | tail -1)
    report ".NET SDK" 0 "$out (SDKs: $sdk)"
  else
    report ".NET SDK" 1 "not installed (run: bash toolchain/setup.sh dotnet)"
  fi
fi

if [[ " ${SELECTED[*]} " == *" jdk "* ]]; then
  # --- JDK ---
  if [[ -x "$TOOLS_DIR/jdk/current/bin/java" ]]; then
    out="$("$TOOLS_DIR/jdk/current/bin/java" -version 2>&1 | head -1)"
    javac="$("$TOOLS_DIR/jdk/current/bin/javac" -version 2>&1)"
    report "JDK (Temurin)" 0 "$out | $javac"
  else
    report "JDK (Temurin)" 1 "not installed (run: bash toolchain/setup.sh jdk)"
  fi
fi

if [[ " ${SELECTED[*]} " == *" node "* ]]; then
  # --- Node.js ---
  if [[ -x "$TOOLS_DIR/node/current/bin/node" ]]; then
    out="$("$TOOLS_DIR/node/current/bin/node" --version 2>&1)"
    # npm is a `#!/usr/bin/env node` script — needs the bin dir on PATH.
    npmv="$( PATH="$TOOLS_DIR/node/current/bin:$PATH" "$TOOLS_DIR/node/current/bin/npm" --version 2>&1 )"
    report "Node.js" 0 "$out (npm $npmv)"
  else
    report "Node.js" 1 "not installed (run: bash toolchain/setup.sh node)"
  fi
fi

if [[ " ${SELECTED[*]} " == *" python "* ]]; then
  # --- Python (uv-managed) ---
  if [[ -x "$TOOLS_DIR/python/current/bin/python" ]]; then
    out="$("$TOOLS_DIR/python/current/bin/python" --version 2>&1)"
    active="$(basename "$(readlink "$TOOLS_DIR/python/current" 2>/dev/null || echo .venv)")"
    report "Python (venv)" 0 "$out  [active venv: $active]"
  else
    report "Python (venv)" 1 "not installed (run: bash toolchain/setup.sh python)"
  fi

  if [[ -x "$TOOLS_DIR/uv/bin/uv" ]]; then
    report "uv (Python manager)" 0 "$("$TOOLS_DIR/uv/bin/uv" --version 2>&1)"
  else
    report "uv (Python manager)" 1 "not installed (run: bash toolchain/setup.sh python)"
  fi
fi

# --- Optional: upstream comparison (delegates to setup.sh) ---------------
if [[ "${CHECK_UPDATES}" == "1" ]]; then
  # Pass the same tool list so the comparison is scoped identically.
  if bash "${SCRIPT_DIR}/setup.sh" --check-updates "${SELECTED[@]}"; then
    :
  else
    echo
    printf '\033[1;31m Upstream check: at least one tool is behind.\033[0m'
    echo " Suggested: bash toolchain/setup.sh --upgrade ${SELECTED[*]}"
    exit 1
  fi
fi

echo "--------------------------------------------------------------------"
if [[ "$fail" -eq 0 ]]; then
  printf '\033[1;32m All %d tools OK.\033[0m\n' "$pass"
  echo " Try a sample project:  cd sample && see sample/README.md"
  exit 0
else
  printf '\033[1;33m %d tool(s) missing or failed.\033[0m\n' "$fail"
  exit 1
fi

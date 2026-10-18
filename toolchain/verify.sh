#!/usr/bin/env bash
# verify.sh — Report the installed toolchain versions (existence + versions).
# Usage:    bash toolchain/verify.sh   (works with or without activate.sh;
#          it checks absolute paths under <workspace>/tools)
set -uo pipefail

# This script lives in <workspace>/toolchain/; the workspace root is one level up.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TOOLS="$ROOT_DIR/tools"

pass=0; fail=0
report() { # $1=name $2=ok(0/1) $3=version
  if [[ "$2" == "0" ]]; then
    printf '  \033[1;32m✔\033[0m %s\n' "$1"; pass=$((pass+1))
  else
    printf '  \033[1;31m✘\033[0m %s\n' "$1"; fail=$((fail+1))
  fi
  [[ -n "$3" ]] && printf '      %s\n' "$3"
}

echo "===================================================================="
echo " Portable toolchain verification"
echo "===================================================================="

# --- .NET ---
if [[ -x "$TOOLS/dotnet/dotnet" ]]; then
  out="$("$TOOLS/dotnet/dotnet" --version 2>&1)"
  sdk=$("$TOOLS/dotnet/dotnet" --list-sdks 2>/dev/null | tail -1)
  report ".NET SDK" 0 "$out (SDKs: $sdk)"
else
  report ".NET SDK" 1 "not installed (run: bash toolchain/setup.sh)"
fi

# --- JDK ---
if [[ -x "$TOOLS/jdk/current/bin/java" ]]; then
  out="$("$TOOLS/jdk/current/bin/java" -version 2>&1 | head -1)"
  javac="$("$TOOLS/jdk/current/bin/javac" -version 2>&1)"
  report "JDK (Temurin)" 0 "$out | $javac"
else
  report "JDK (Temurin)" 1 "not installed (run: bash toolchain/setup.sh)"
fi

# --- Node.js ---
if [[ -x "$TOOLS/node/current/bin/node" ]]; then
  out="$("$TOOLS/node/current/bin/node" --version 2>&1)"
  npmv="$("$TOOLS/node/current/bin/npm" --version 2>&1)"
  report "Node.js" 0 "$out (npm $npmv)"
else
  report "Node.js" 1 "not installed (run: bash toolchain/setup.sh)"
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

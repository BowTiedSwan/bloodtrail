#!/bin/bash
# Build the independent console target against the same system readers as the app.
set -euo pipefail
cd "$(dirname "$0")/.."
case "$(uname)" in
  Darwin) os=macos; exe=bt-agent ;;
  MINGW*|MSYS*|CYGWIN*) os=windows; exe=bt-agent.exe ;;
  *) echo "Use macOS or Git Bash on Windows" >&2; exit 1 ;;
esac
src=out/agent/src
mkdir -p "$src"
cp shared/{addr,model}.blood "$os"/{sys,rules}.blood agent/*.blood agent/"$os"/* "$src/"
if [[ $os == macos ]]; then cp macos/mac.m "$src/"; fi
(
  cd "$src"
  blood check
  if [[ ${1:-} == test ]]; then blood test; fi
  blood build bloodtrail.agent.main --release -o "../$exe"
)
if [[ $os == macos ]]; then codesign -fs - "out/agent/$exe"; fi
if [[ ${1:-} == test ]]; then
  if [[ $os == windows ]]; then python agent/test.py; else python3 agent/test.py; fi
fi

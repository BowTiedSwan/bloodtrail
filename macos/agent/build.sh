#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export MACOSX_DEPLOYMENT_TARGET=15.0
out=../../out/agent
mkdir -p "$out"
clang -O2 -fobjc-arc -c ../mac.m -o "$out/mac.o"
clang -O2 -Wall -Wextra -Werror -c local.c -o "$out/local.o"
swiftc -O -target "$(uname -m)-apple-macosx15.0" -import-objc-header Bridge.h \
    -Xlinker -dead_strip -framework AppKit -framework CoreAudio "$out/mac.o" "$out/local.o" \
    Metrics.swift Collector.swift Queries.swift MCP.swift main.swift -o "$out/bt-agent"
codesign -fs - "$out/bt-agent"
if [[ ${1:-} == test ]]; then
    python3 test.py
fi

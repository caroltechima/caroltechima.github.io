#!/bin/bash
# Build every tool into bin/ (macOS with Xcode command-line tools; no other dependencies).
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p bin
for f in *.swift; do
  n="${f%.swift}"
  if [ ! -x "bin/$n" ] || [ "$f" -nt "bin/$n" ]; then swiftc -O "$f" -o "bin/$n" 2>&1 | grep -E 'error' -A3 || true; fi
done
( cd ../leak-guard && mkdir -p bin && { [ -x bin/scan ] && [ ! scan.swift -nt bin/scan ] || swiftc -O scan.swift -o bin/scan; } )
ls bin

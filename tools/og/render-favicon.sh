#!/bin/bash
# Render the CT favicon set from tools/og/favicon.html with headless Chrome.
set -euo pipefail
ROOT="$(git rev-parse --show-toplevel)"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
PROFILE="$(mktemp -d)"; TMP="$(mktemp -d)"; trap 'rm -rf "$PROFILE" "$TMP"' EXIT
shot() { "$CHROME" --headless=new --disable-gpu --hide-scrollbars --user-data-dir="$PROFILE" --default-background-color=00000000 \
  --window-size=512,512 --virtual-time-budget=6000 --screenshot="$2" "file://$ROOT/tools/og/favicon.html$1" >/dev/null 2>&1; }
shot "" "$TMP/icon.png"
shot "?bg=1" "$TMP/touch.png"
sips -z 32 32 "$TMP/icon.png" --out "$ROOT/favicon-32.png" >/dev/null
sips -z 192 192 "$TMP/icon.png" --out "$ROOT/favicon-192.png" >/dev/null
sips -z 180 180 "$TMP/touch.png" --out "$ROOT/apple-touch-icon.png" >/dev/null
sips -s format ico -z 32 32 "$TMP/icon.png" --out "$ROOT/favicon.ico" >/dev/null 2>&1 || cp "$ROOT/favicon-32.png" "$ROOT/favicon.ico"
ls -la "$ROOT"/favicon* "$ROOT"/apple-touch-icon.png | awk '{print $5, $9}'

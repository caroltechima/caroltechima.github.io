#!/bin/bash
# Render the social preview cards in images/og/ from tools/og/card.html with headless Chrome.
# usage: tools/og/render.sh        (needs Google Chrome; fonts load from the CDN)
set -euo pipefail
ROOT="$(git rev-parse --show-toplevel)"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
PROFILE="$(mktemp -d)"; trap 'rm -rf "$PROFILE"' EXIT
mkdir -p "$ROOT/images/og"
shot() {  # name, query
  "$CHROME" --headless=new --disable-gpu --hide-scrollbars --user-data-dir="$PROFILE" --allow-file-access-from-files \
    --window-size=1200,630 --virtual-time-budget=6000 --screenshot="$ROOT/images/og/$1.png" \
    "file://$ROOT/tools/og/card.html?$2" >/dev/null 2>&1
  echo "images/og/$1.png"
}
enc() { python3 -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$1"; }
SUB=$(enc "Carolina Techima · Design engineer")
shot home "t=$(enc 'Carolina Techima')&s=$(enc 'UX/UI designer and design engineer. I teach AI agents to design with a real design system.')"
shot ai-ready-design-system "k=$(enc 'Case study · Part 1')&t=$(enc 'Making our design system AI-ready')&s=$SUB&img=../../images/posters/recolor-icons.jpg"
shot design-system-plugin "k=$(enc 'Case study · Part 2')&t=$(enc 'Teaching Claude our design system')&s=$SUB&img=../../images/og/part2-shot.png"
shot contribution-model "k=$(enc 'Case study · Part 3')&t=$(enc 'A contribution model for prototyping')&s=$SUB&img=../../images/posters/contribution-model.jpg"

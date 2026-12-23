#!/bin/bash
# leak-guard: block real names from shipping. Reads the text in images and videos (Apple Vision,
# on-device) and greps text files, against a private pattern list that never enters git.
#
#   tools/leak-guard/leak-guard.sh --all          every tracked file
#   tools/leak-guard/leak-guard.sh <file>...      just these files
#   (the pre-push hook in .githooks/ calls it with the files a push adds or changes)
#
# Patterns: .private/leak-patterns.txt (or $LEAK_PATTERNS), one regex per line.
# Exit 0 = clean, 1 = a blocked name was found, 2 = setup problem.
set -uo pipefail
ROOT="$(git rev-parse --show-toplevel)"
PATTERNS="${LEAK_PATTERNS:-$ROOT/.private/leak-patterns.txt}"
HERE="$ROOT/tools/leak-guard"
BIN="$HERE/bin/scan"
STEP="${LEAK_STEP:-0.25}"

if [ ! -f "$PATTERNS" ]; then
  echo "leak-guard: no pattern list at $PATTERNS. Create it (one regex per line) or set LEAK_PATTERNS." >&2
  exit 2
fi
if [ ! -x "$BIN" ] || [ "$HERE/scan.swift" -nt "$BIN" ]; then
  mkdir -p "$HERE/bin" && swiftc -O "$HERE/scan.swift" -o "$BIN" 2>/dev/null || { echo "leak-guard: couldn't build the scanner (needs macOS + Xcode tools)" >&2; exit 2; }
fi

if [ "${1:-}" = "--all" ]; then
  files=(); while IFS= read -r f; do files+=("$ROOT/$f"); done < <(git -C "$ROOT" ls-files)
else
  files=("$@")
fi
[ ${#files[@]} -eq 0 ] && exit 0

media=(); text=()
for f in "${files[@]}"; do
  [ -f "$f" ] || continue
  case "$(echo "${f##*.}" | tr 'A-Z' 'a-z')" in
    png|jpg|jpeg|webp|gif|heic|tiff|mp4|mov|m4v) media+=("$f") ;;
    html|htm|css|js|mjs|ts|json|md|txt|svg|xml|yml|yaml|swift|py|sh) text+=("$f") ;;
  esac
done

status=0
if [ ${#text[@]} -gt 0 ]; then
  python3 -I - "$PATTERNS" "${text[@]}" <<'PY' || status=1
import re, sys
pats = [re.compile(l.strip(), re.I) for l in open(sys.argv[1]) if l.strip() and not l.lstrip().startswith('#')]
bad = 0
for path in sys.argv[2:]:
    try: lines = open(path, encoding='utf-8', errors='ignore').read().splitlines()
    except OSError: continue
    for n, line in enumerate(lines, 1):
        for p in pats:
            if p.search(line):
                bad += 1; print(f"{path}:{n}\t/{p.pattern}/\t{line.strip()[:120]}")
sys.exit(1 if bad else 0)
PY
fi
if [ ${#media[@]} -gt 0 ]; then
  "$BIN" --patterns "$PATTERNS" --step "$STEP" "${media[@]}"; rc=$?
  if [ $rc -eq 2 ]; then echo "leak-guard: the scanner couldn't read some files, so nothing is trusted. Run it again." >&2; exit 2; fi
  [ $rc -ne 0 ] && status=1
fi

if [ $status -ne 0 ]; then
  echo "leak-guard: blocked names found (above). Fix them, or re-render the video, before pushing." >&2
else
  echo "leak-guard: clean (${#media[@]} media, ${#text[@]} text files)"
fi
exit $status

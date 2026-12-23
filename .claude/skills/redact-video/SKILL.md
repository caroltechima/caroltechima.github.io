---
name: redact-video
description: Turn a raw screen recording of confidential work into a clean, shareable demo video for this portfolio. Real product, company and people names are swapped for made-up ones (no blurs), then the video is cut with captions, speed badges, camera moves and highlights, and it only ships if a frame-by-frame scan finds no real name. Use when the user gives a new recording, asks to make or fix a demo video, says names are leaking, shifting or flickering in a video, or wants a video slower, faster or recut.
---

# redact-video

Recording in, clean video out, with a leak gate that has to pass. The engine is in `tools/redact-video/` (see its README); the gate is `tools/leak-guard/bin/scan`.

## Privacy first

- The real rules and edit lists name what's being hidden. They live in `.private/` (git-ignored) and **never** go in a commit, a page, a chat message to anyone else, or a URL.
- The real-name list for the gate is `.private/leak-patterns.txt`. If a new recording shows a name that isn't on it yet, add it there before scanning.
- Made-up names stay consistent across videos: read `.private/redact-video/rules.json` and reuse its replacements.

## Steps

1. **Build** (fast after the first time): `tools/redact-video/build.sh`.
2. **Survey the recording.** `tools/redact-video/bin/ocrscan "<recording>" 0.5 > .private/redact-video/<name>/survey.tsv`. Then grep the survey with `.private/leak-patterns.txt` to list every real name, where and when it appears. Contact sheet for the flow: `bin/sheet "<recording>" sheet.jpg 0 <dur> 2 4 480`, and read it.
3. **Rules.** Add any new name to `.private/redact-video/rules.json` (regex → replacement). Add loose variants for words recognition splits or misreads (see the existing ones), `logo: true` for a wordmark, `measureAs` when the replacement is shaped differently.
4. **Edit list.** Write `.private/redact-video/<name>/edl.json` (format: `tools/redact-video/edl.example.json`). Pace for reading: speed 1–1.5× where there's text to read, faster only for waiting (with a badge). Captions are one short line from the viewer's side, numbered in order. Camera `rect` and highlight `rect` are in source pixels; take them from the survey's boxes so a highlight covers the whole row, label included.
5. **Check stills first.** `FULL=1 bin/render edl.json out.mp4 --stills t1,t2,…` (FULL runs pass 1 so stills match the final render). Read them: names sized and placed like their neighbours, no leftover letters, no fill patches.
6. **Render** in the background (minutes): `bin/render edl.json raw.mp4 && bin/faststart raw.mp4 final.mp4`.
7. **Gate (must pass).** `tools/leak-guard/bin/scan --patterns .private/leak-patterns.txt --every-frame final.mp4`. Any output is a leak; also grep a full-frame OCR for broken spellings (e.g. a stray prefix before a replacement). Fix the cause in the rules or renderer, re-render, and re-run the gate. Never hide a leak with `dupFrames` unless the cause can't be fixed, and say so.
8. **Look.** Contact sheet of the whole video, plus crops of hover and cursor moments. For jitter: `bin/inkjit final.mp4 <from> <to> name:x,y,w,h …` and compare a swapped name's count with an untouched neighbour's.
9. **Ship.** Copy into `videos/`, update the page's text if the flow changed, preview the page, then ask the user before committing or publishing.

## What goes wrong, and the fix

| Symptom | Cause | Fix |
|---|---|---|
| Name changes size or shifts per frame | per-frame measurement noise | handled by pass 1 groups; check the name is still on screen (groups pin only still words) |
| Leftover letters before a replacement | recognition matched only part of the name | add a looser rule; partial matches inside a known word cover the whole word |
| Real name shows under the cursor | recognition lost the word for a few frames | handled by gap fill for still words; for moving ones, loosen the rule |
| White or off-colour patch | fill box too tall or wrong background | check the row's hover background in stills |
| Video won't play in Safari | index at the end of the file | always run `faststart` |

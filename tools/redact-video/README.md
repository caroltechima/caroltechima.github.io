# redact-video

Turns raw screen recordings of confidential work into a shareable demo video, **without blurs**: every real product, company and person name is swapped for a made-up one, drawn in a matching font, size, weight and colour, so the video reads as a normal product.

It's what made the three videos on this site. macOS only, no dependencies beyond the Xcode command-line tools: AVFoundation decodes and encodes, Apple's Vision framework reads the text on-device (nothing is uploaded), CoreGraphics draws.

## How it works

1. **Find.** Each source frame is read with Vision. Rules (regex → replacement) mark the words to swap. A word recognition misses for a frame is held if its pixels haven't changed, and followed if it moved (scrolling, menus).
2. **Measure.** The original word's ink is measured from the pixels: x-height band, left and right edges, stroke thickness, ink and background colour. Size and weight are fitted against Inter.
3. **Settle (pass 1).** The whole video is read once first. Each name *in one place on screen* gets one position, size and weight: the medians over every frame it appears in. That's what stops a swapped name from shifting or flickering frame to frame, even when a hover state or the cursor changes the pixels around it.
4. **Draw (pass 2).** The word is covered with its background, the rest of the line is shifted to close or open the gap, the replacement is drawn, and a cursor passing over it is put back on top.
5. **Edit.** An edit list (JSON) adds speed changes with "N× faster" badges, camera moves, highlights, caption pills, side-by-side compare scenes and text panels, rendered at 1920×1080.
6. **Gate.** `../leak-guard/bin/scan --every-frame` reads every frame of the result against a private list of the real names. Any hit fails the render.

## Use

```bash
tools/redact-video/build.sh
tools/redact-video/bin/ocrscan "recording.mov" 0.5 > survey.tsv          # every text line, with time and box
tools/redact-video/bin/render edl.json out-raw.mp4 --stills 3.0,8.5       # check a few frames first
tools/redact-video/bin/render edl.json out-raw.mp4                        # full render (two passes)
tools/redact-video/bin/faststart out-raw.mp4 out.mp4                      # index first, so Safari streams it
tools/leak-guard/bin/scan --patterns .private/leak-patterns.txt --every-frame out.mp4   # must print nothing
```

See `edl.example.json` and `rules.example.json`. **Keep the real rules and edit lists out of git**: they list the very names being hidden. This repo keeps them in `.private/`, which is ignored.

Helpers: `sheet` (contact sheet of a video), `crop` (one frame, one region), `stack` (stack images), `inkjit` (measures how many frames a region's ink edges move, to check for jitter).

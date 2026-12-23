# Carolina Techima · portfolio

![Carolina Techima: UX/UI designer and design engineer](images/og/home.png)

**Live: [caroltechima.github.io](https://caroltechima.github.io)**

I'm a UX/UI designer and design engineer. This site shows the work I did in 2026 making a design system usable by AI agents as well as people, in three parts:

1. **[Making our design system AI-ready](https://caroltechima.github.io/work/ai-ready-design-system.html).** The icons and illustrations area of the design system's home, where people and agents find, recolor, export and add icons.
2. **[Teaching Claude our design system](https://caroltechima.github.io/work/design-system-plugin.html).** The automated checks in our Claude plugin, which check every screen it builds against the design system while it's being made.
3. **[A contribution model for prototyping](https://caroltechima.github.io/work/contribution-model.html).** When a prototype needs something the system doesn't have, Claude helps the designer turn the gap into a triaged proposal for the team.

## Ask me anything

The **[About page](https://caroltechima.github.io/about/)** has a chat that answers questions about me: my work, experience, education and life outside work. It answers only from what I've written ([`about/knowledge/about-me.md`](about/knowledge/about-me.md)) and from the text of my case studies, and says it doesn't know rather than guessing.

- **[`tools/about-chat`](tools/about-chat/)** is a small Cloudflare Worker running an open model (Gemma 4) on Workers AI's free tier. It accepts requests only from this site, limits each visitor to 8 questions a minute, and streams the answer back.
- **[A test set of 38 questions](tools/about-chat/evals/questions.json)** checks it before every change: facts it should get right, things it should say it doesn't know, things it must keep private, prompt-injection attempts and tone. The first run scored 23/35; after fixes, every question passes.
- `python3 about/build-knowledge.py` regenerates the case-study text after a page changes.

## How it's built

- **No build step.** Plain HTML, CSS and JavaScript, served by GitHub Pages from `main`. Each page carries its own styles, so a page can change without touching the others.
- **Type and look.** Bricolage Grotesque at a condensed width for headings, neo-brutalist pills with an ink border and a hard shadow, and a dotted canvas.
- **The homepage pieces** fall and stack with [Matter.js](https://brm.io/matter-js/) physics. With reduced motion, they're placed without animation.
- **The interactive illustrations** in the case studies (the clickable mini UIs, the timeline, the triage card) are small vanilla JavaScript components written for each page.

## Showing confidential work, safely

The videos are real screen recordings of internal tools, so they show real product, company and people names. Blurring them looked broken, so the videos swap every name for a made-up one, drawn in a matching font, size, weight and colour, so they read as a normal product.

- **[`tools/redact-video`](tools/redact-video/README.md)** is the renderer. It reads the text in every frame on-device with Apple's Vision framework and fits the replacement to the original's ink. It also settles each name's position and style over the whole video, so nothing shifts or flickers, and cuts the edit: captions, speed badges, camera moves and highlights.
- **[`tools/leak-guard`](tools/leak-guard/leak-guard.sh)** reads the text in every image and video, and greps text files, against a private list of the real names. A finished video only ships if every frame passes, and the [pre-push hook](.githooks/pre-push) runs the guard on everything a push adds or changes.
- The real names and the edit lists live in `.private/`, which never enters git. The repo holds only the engine and examples with made-up names.

## Working with Claude

The repo carries two pieces of Claude Code tooling:

- **[`redact-video`](.claude/skills/redact-video/SKILL.md)** (a skill) runs the video workflow above with me in the loop: survey the recording, write the rules, check stills, render, pass the frame-by-frame gate, ship.
- **[`case-study-writer`](.claude/agents/case-study-writer.md)** (an agent) turns my notes into a new case-study page in the site's structure and voice, then hands any recording to the skill.

## Run it locally

```bash
python3 -m http.server 8000
```

Then open http://localhost:8000.

To work on the media (macOS with the Xcode command-line tools):

```bash
git config core.hooksPath .githooks   # turn on the leak guard before every push
tools/redact-video/build.sh           # build the video and scanning tools
tools/og/render.sh                    # re-render the social preview cards (needs Google Chrome)
```

## Repo map

| Path | What's there |
|---|---|
| `index.html` | Homepage |
| `about/` | About page with the chat, and what the chat knows (`knowledge/`) |
| `work/` | The three case studies |
| `videos/`, `images/` | Case-study media, video posters (`images/posters/`) and social preview cards (`images/og/`) |
| `tools/redact-video/` | Video renderer and helpers |
| `tools/leak-guard/` | Scanner and the guard script |
| `tools/og/` | Social preview card template and renderer |
| `tools/about-chat/` | The chat's Cloudflare Worker and its test set |
| `.claude/` | The `redact-video` skill and the `case-study-writer` agent |
| `.githooks/` | The pre-push leak check |

Writing, videos and images © 2026 Carolina Techima.

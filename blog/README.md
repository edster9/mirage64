# How I Used Claude to Build a Retro 64K Computer

What if Commodore's 8-bit line had kept going after the Commodore 64, the 128 and the cancelled 65? The Mirage 64
is our answer: a 6502 computer with BASIC at power-on and a SID-compatible sound chip, grown the way that line was
heading (a faster CPU, 128 KB of video memory of its own, 256 colors from 4,096, a blitter). This is the true story of
building it with Claude, day by day: what we set out to do, what worked, what broke, with pictures. Its big sibling,
the [Mirage 2000](../../mirage-2000/blog/README.md), asks the same question of the Amiga.
It's written to be published as a blog (not yet: see below), and it never ends: every working day adds to it.

| # | Post | Day |
|---|---|---|
| 0 | [What if the Commodore 64 had kept going?](00-prologue.md) | the history, and before the first line of code |
| 1 | [From nothing to color bars](01-day-1-color-bars.md) | Tue 1 Dec 2026, evening |
| 2 | [A 6502 wakes up (and a debugger to watch it)](02-day-2-a-cpu-wakes-up.md) | Wed 2 Dec, morning |
| 3 | [READY. — BASIC, a screen, a keyboard](03-day-2-ready.md) | Wed 2 Dec, afternoon/evening |
| 4 | [Seeing inside — a live schematic](04-day-2-seeing-inside.md) | Wed 2 Dec, night |
| 5 | [Into the browser, faster, and a disk drive](05-day-3-browser-disk-cable.md) | Thu 3 Dec, morning |
| 6 | [Making noise, then making things move](06-day-3-sound-and-sprites.md) | Thu 3 Dec, afternoon/evening |
| 7 | [Gamepads, our first game, and a speed pass](07-day-4-a-game.md) | Fri 4 Dec, morning |
| 8 | [West of House — Zork runs](08-day-4-west-of-house.md) | Fri 4 Dec, afternoon |
| 9 | [Will it fit?](09-day-4-will-it-fit.md) | Fri 4 Dec, evening |
| 10 | [First light](10-day-5-first-light.md) | Sat 5 Dec, morning |
| 11 | [It fits](11-day-5-it-fits.md) | Sat 5 Dec, late morning |
| 12 | [Two megabytes, OK](12-day-5-two-megabytes.md) | Sat 5 Dec, evening |
| 13 | [A card, a pad, a picture, a keyboard, and no PC](13-day-6-three-modules.md) | Mon 7 Dec, afternoon |
| 14 | [Teaching the video chip to wait](14-day-7-waiting-for-memory.md) | Tue 8 Dec, morning |
| 15 | [Where we stand](15-day-7-where-we-stand.md) | Tue 8 Dec, later |
| 16 | [Spin](16-day-7-spin.md) | Tue 8 Dec, afternoon |
| 17 | [Sound, a license, and a maze](17-day-7-sound-license-maze.md) | Tue 8 Dec, late afternoon |
| 18 | [A math unit, a graphics BASIC, and Gowin's own tools](18-day-7-evening.md) | Tue 8 Dec, evening |
| 19 | [Choosing the tools for good](19-day-8-gowin.md) | Wed 9 Dec, morning |
| 20 | [The blitter](20-day-8-blitter.md) | Wed 9 Dec, late morning to early afternoon |
| 21 | [Music from the past](21-day-8-music.md) | Wed 9 Dec, late afternoon |
| 22 | [Ghostbusters talks](22-day-9-ghostbusters.md) | Thu 10 Dec, morning |
| 23 | [Our programs talk, and a spark runs a maze](23-day-9-chase.md) | Thu 10 Dec, afternoon |
| 24 | [Games in BASIC, a flagship, and two sticks](24-day-9-basic-games.md) | Thu 10 Dec, evening |
| 25 | [What if, and STARLANE flies](25-day-10-starlane-flies.md) | Fri 11 Dec, morning to afternoon |
| 26 | [A place to land](26-day-10-a-place-to-land.md) | Fri 11 Dec, evening |

How the posts are written (voice, facts, format, pictures): [STYLE.md](STYLE.md). The deep technical version of
each step is in the lessons, [docs/lessons/](../docs/lessons/); the posts tell the story and link there.

## Where to publish it (researched 2026-12-04; not decided yet)

The project has three kinds of audience: people who read build stories, people who might **join** (make games,
write code), and people who just want to **try it** in the browser. No single site does all three, so the plan is
one home and a few places that point to it:

| Where | What for | Why |
|---|---|---|
| **GitHub Pages** (from this repo, when it goes public) | **The home of the blog** | Free; the posts are already Markdown in the repo, so publishing = pushing. A static site generator (Jekyll is built in; Hugo or Astro also work) turns `blog/` into a site. We own everything, no platform risk. The **browser version of the Mirage 64 can live on the same site**, so a reader can go from a post straight to typing `RUN "ZORK"`. (GitHub Pages can't send the headers the multi-threaded build needs, so the page would use the single-threaded build, or a small service-worker shim that adds them.) |
| **Hackaday.io** project page | The build log for the hardware/retro community; **recruiting** | The natural home of homebrew-computer and FPGA projects: a project page with "project logs" (short entries linking to the full posts), and people can follow it or ask to join the team. |
| **itch.io** | **Play it** + devlogs | The Mirage 64 in the browser as a "game" page (HTML5 builds run in the page), with devlog posts. Where people who make small retro games hang out: the best place to find game makers for it. |
| dev.to (optional) | Reach among programmers | Cross-post selected chapters (it supports a canonical link back to the original). |
| Reddit, YouTube (later) | Telling people | r/beneater, r/6502, r/FPGA, r/retrocomputing for milestones; YouTube once there's real hardware to film. |

Not recommended as the home: Substack (built for newsletters, weak for code and pictures), Medium (paywall, and
the posts belong to the platform's look and feed).

**Before anything goes public:** the license is chosen (2026-12-08: MIT for the project, CC BY 4.0 for this blog:
`LICENSE.md`) and the third-party terms are checked (README, "License"); still to do: read every post once more for
personal details.

Sources: [GitHub Pages / dev.to / Hashnode / Substack comparisons](https://dev.to/rb_36f3afb77d0780/best-platforms-for-technical-blogging-in-2026-19k1),
[draft.dev on technical blog platforms](https://draft.dev/learn/technical-blog-platforms),
[itch.io HTML5 support](https://itch.io/updates/itchio-now-supports-html5-games),
[itch.io devlogs](https://itch.io/games/new-and-popular/html5/tag-devlog), [Hackaday.io](https://hackaday.io).

## Keeping it going

From now on, the story is written as we go, not reconstructed afterwards:

- **At each milestone** (when we commit a phase), add a few lines to the day's post, or start a new one: what we set
  out to do that day, what happened, what surprised us, one or two pictures. A post per working day; a long day can
  have two.
- **Pictures as we go:** the lab bench can save the whole window (`SDL_VIDEODRIVER=offscreen mirage64 --ui-shot
  file.ppm ...`, see `sim/native/main.cpp`), and tests can save the Mirage 64's screen (`ZORK_SHOT`, `GAME_SHOT`).
  Keep good ones in `blog/images/`.
- **The moments:** first light on a real monitor, the first game played on real gamepads. Photos and videos of
  the hardware go in when it arrives.

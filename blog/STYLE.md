# How I Used Claude to Build a Retro 64K Computer — how the posts are written

**The series title: "How I Used Claude to Build a Retro 64K Computer".** It's a **true story**: how one hobbyist,
Ed Sahakian, working with Claude (Anthropic's AI, used through Claude Code), designed and built the Mirage 64, a
6502 computer in Verilog, in a few days, day by day: "this is what we set out to do", then what happened. It's
published at <https://edster9.github.io/mirage64/> (GitHub Pages, rebuilt on every push; see README.md). Every post
is plain Markdown that reads well on GitHub as it is, and on the site.

## The story it tells (decided 2026-12-11)

**What if the Commodore 64 had kept going?** The C64 (1982) became the C128 (1985); the C65 (1990-91, 256 colors
from 4,096, a blitter, 3.54 MHz) was cancelled as a prototype, and Commodore went bankrupt in April 1994. The
Mirage 64 is the machine that line could have become: the same soul (a 6502, BASIC at power-on, the SID, the chips at
`$D000`), a few steps further (a faster CPU, 128 KB of video memory of its own, a blitter, banked memory), and still
a machine of its time, not a modern PC ("the only thing we're really cheating here is that we took it to 25
megahertz"). The prologue opens with that history; later chapters may point back to it where a decision fits it (the
video memory, the C64 features we borrowed), but **the day-by-day story stays true**: this framing was written down
on 11 December, after day 9, so a chapter never claims we said it earlier than we did. The sibling series, the
Mirage 2000, tells the same story for the Amiga (after AAA and Hombre). Historical facts need a source like any other
fact: the prologue's come from Wikipedia's Commodore 64, 128 and 65 articles and the C65's 1991 system specification.

## The reader

Curious hobbyists: people who like retro computers, the Commodore 64, Ben Eater's 6502 videos, FPGAs, homebrew games.
Some know Verilog or 6502 assembly; many don't. They should be able to follow the story without the details, and find
the details if they want them (the lessons in `docs/lessons/` go deep; the blog links to them instead of repeating them).

## The voice

- **First person, the project's owner** ("I"), telling how they built it WITH Claude. Working with Claude is the
  heart of the story, not a footnote: show the collaboration as it really happened. I bring the dream, the
  decisions and the taste ("I want to see the whole hardware", "a side-scrolling shooter", "turn off chips we don't
  need"); Claude researches, proposes options with a recommendation, writes the Verilog, C++ and 6502 code and the
  tests, explains each step (it's a teaching project), and reports honestly what failed; we debug together; I try
  things on my machine and find bugs. Show real moments of that: a question I asked and what came back, a choice
  Claude laid out and what I picked, a bug I found by playing, something Claude got wrong and fixed.
- **True**: no invented dialogue. When quoting me, use my real words (cleaned of dictation typos). When describing
  what Claude did, it must be visible in the sources (commits, lessons, the messages file). Don't exaggerate either
  way: Claude didn't do it alone, and neither did I.
- Warm, curious, a bit amazed, honest about what went wrong. Short paragraphs. Plain words. Explain a technical term
  the first time in a few words ("a **raster interrupt**: the video chip taps the CPU on the shoulder when the beam
  reaches a given line").
- No hype words ("revolutionary", "game-changer", "blazing"). No emoji in the text.
- **The author is named** (decided 2026-12-12): Ed Sahakian ([edster9](https://github.com/edster9),
  ed.sahakian@gmail.com) may appear in a byline, an "about" and the site's footer. The posts themselves stay in the
  first person ("I"). **Nobody else's personal details**: no other people's names (unless they are public authors of
  projects we use), emails or home details. Hardware brands and public projects are fine.

## The facts

- **Only true things.** Every number, date, feature and anecdote must come from the sources: the git history
  (`git log`), the lessons (`docs/lessons/*.md`), ROADMAP.md, README.md, the code, and the owner's own messages
  (from the session transcripts, timestamps in UTC; local time = UTC-8: the project started on **Tuesday 1 December 2026 at about 8:20 pm**). If you're not sure, leave it out.
- The owner's messages were dictated (speech to text): quote the IDEA in clean words, don't quote the typos. Short
  real quotes are welcome when they carry the moment (`"ok I am in front of computer finally and want to test the sound"`).
- Times: from commit timestamps (local time) — "by 9:33 pm the color bars were on screen".

## The shape of a post

```markdown
---
title: "Day 1: From nothing to color bars"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-01
chapter: 1
phases: "0, 1"
summary: "One evening: a workbench, a heartbeat LED, and a virtual VGA monitor showing color bars."
cover: images/01-color-bars.png
---

# Day 1: From nothing to color bars

*One-paragraph teaser in italics.*

(The story, 1,200-2,000 words, in 3-6 sections with `##` headings.)

## Try it yourself     (optional: the commands, from a fresh clone: see docs/GETTING_STARTED.md)

## Next time           (one or two sentences pointing at the next chapter)
```

- **Pictures:** 2-6 per post, each with a one-line caption in italics under it: `![alt](images/NN-name.png)` then
  `*Caption.*` Copy them into `blog/images/` named `NN-short-name.png` (NN = the chapter number). Sources:
  `docs/lessons/img/` (copy, don't move). Prefer pictures that show the computer DOING something.
- **Code:** 0-3 short snippets per post (at most ~15 lines each), copied from the real files (Verilog, 6502, BASIC,
  C++), with the file name above them. Choose ones a newcomer can understand with the sentence around them.
- **Numbers that tell the story:** simulated MHz, lines of code, how long a test took, how many bytes free.
- End every post with a link to the matching lesson(s): `Deep dive: [Lesson 4: BASIC](../docs/lessons/phase-04-basic.md)`.

## The chapters (so far)

| # | File | Day | Phases / commits | Working title |
|---|---|---|---|---|
| 0 | `00-prologue.md` | before | the C64/C128/C65 history and the what-if, the idea, the plan (ROADMAP) | What if the Commodore 64 had kept going? |
| 1 | `01-day-1-color-bars.md` | Tue 1 Dec, evening | 0, 1, speed, start of 2 | From nothing to color bars |
| 2 | `02-day-2-a-cpu-wakes-up.md` | Wed 2 Dec, morning | 2 (part 2), 2b, 3 | A 6502 wakes up (and a debugger to watch it) |
| 3 | `03-day-2-ready.md` | Wed 2 Dec, afternoon/evening | 4, 5, 6 (+ the hardware decisions) | READY. — BASIC, a screen, a keyboard |
| 4 | `04-day-2-seeing-inside.md` | Wed 2 Dec, night | 6b, README | Seeing inside — a live schematic |
| 5 | `05-day-3-browser-disk-cable.md` | Thu 3 Dec, morning | 7, performance pass, Windows build, 8, 8b | Into the browser, faster, and a disk drive |
| 6 | `06-day-3-sound-and-sprites.md` | Thu 3 Dec, afternoon/evening | 9, 10a, 10b, 10c | Making noise, then making things move |
| 7 | `07-day-4-a-game.md` | Fri 4 Dec, morning | 10d, speed pass 1 | Gamepads, our first game, and a speed pass |
| 8 | `08-day-4-west-of-house.md` | Fri 4 Dec, afternoon | 11, lab bench polish, what's next | West of House — Zork runs |
| 9 | `09-day-4-will-it-fit.md` | Fri 4 Dec, evening | review, the blog, 11.5 (start) | Will it fit? |
| 10 | `10-day-5-first-light.md` | Sat 5 Dec, morning | 11.5: first light on the real board | First light |
| 11 | `11-day-5-it-fits.md` | Sat 5 Dec, late morning | 11.5: the whole machine fits | It fits |
| 12 | `12-day-5-two-megabytes.md` | Sat 5 Dec, evening | 11.5: banked RAM on the SDRAM module | Two megabytes, OK |
| 13 | `13-day-6-three-modules.md` | Mon 7 Dec, afternoon | 11.5: SD card, gamepad, HDMI, USB keyboard, flash boot | A card, a pad, a picture, a keyboard, and no PC |
| 14 | `14-day-7-waiting-for-memory.md` | Tue 8 Dec, morning | 11.5: the video memory in the SDRAM | Teaching the video chip to wait |
| 15 | `15-day-7-where-we-stand.md` | Tue 8 Dec, later | 11.5: comparison with the C64 and the X16, a benchmark | Where we stand |
| 16 | `16-day-7-spin.md` | Tue 8 Dec, afternoon | 11.5: SPIN3D, a 3D benchmark, on the board | Spin |
| 17 | `17-day-7-sound-license-maze.md` | Tue 8 Dec, late afternoon | 13-15: HDMI sound (simulated), license, MAZE3D | Sound, a license, and a maze |
| 18 | `18-day-7-evening.md` | Tue 8 Dec, evening | 16, 16a, 16b: math unit, graphics BASIC, first Gowin build | A math unit, a graphics BASIC, and Gowin's own tools |
| 19 | `19-day-8-gowin.md` | Wed 9 Dec, morning | 16c: in-spec clock, block RAMs, Gowin for good; the blitter plan | Choosing the tools for good |
| 20 | `20-day-8-blitter.md` | Wed 9 Dec, late morning | 17 stages 1-3: MAZE3DB, SPIN3DB, ARENA; tests 37 -> 3 min | The blitter |
| 21 | `21-day-8-music.md` | Wed 9 Dec, late afternoon | SIDPLAY menu, C64 tunes, 4:3, frame rate, the C64 question | Music from the past |
| 22 | `22-day-9-ghostbusters.md` | Thu 10 Dec, morning | 17b: timer 2 + NMI, the 6510 port, RESTORE; Ghostbusters' bugs | Ghostbusters talks |
| 23 | `23-day-9-chase.md` | Thu 10 Dec, afternoon | samples for our programs (TALK), CIRCUIT CHASE, porting games | Our programs talk, and a spark runs a maze |
| 24 | `24-day-9-basic-games.md` | Thu 10 Dec, evening | resolutions, the plan, graphics BASIC v2 + ROCK RAIN, STARLANE, analog sticks | Games in BASIC, a flagship, and two sticks |
| 25 | `25-day-10-starlane-flies.md` | Fri 11 Dec, morning to afternoon | the 'what if' story, make loads the tools, STARLANE milestone 1, the board feedback | What if, and STARLANE flies |
| 26 | `26-day-10-a-place-to-land.md` | Fri 11 Dec, evening | STARLANE milestone 2: docking, the station, the market, the docking computer and the turning bug | A place to land |

From now on, each working day adds a post (or more) to this list.

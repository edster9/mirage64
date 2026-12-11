---
title: "Day 7, later: Where we stand"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-08
chapter: 15
phases: "11.5: closing the video memory milestone: a comparison and a benchmark"
summary: "With the graphics running on the real board, I asked how the Mirage 64 compares with a Commodore 64 and a Commander X16, and whether its graphics are worth more work. A benchmark on the board, published numbers for the other two, and an honest answer."
cover: images/15-patrol-title-on-the-board.jpg
---

# Day 7, later: Where we stand

*By mid-morning MIRAGE PATROL was playing on the monitor, the Mirage 64 started on its own from the board's flash
with all of it (the build with all 16 SDRAM data pins booted on the first power cycle), and I wanted to close the milestone with a
measure. How does it compare with the Commodore 64, and with the Commander X16, the modern 8-bit
computer whose video chip inspired ours? Is it fast enough for the kind of 3D that Elite and Flight Simulator II
squeezed out of a C64? And should we keep improving the graphics, or call them good enough and build games?*

![MIRAGE PATROL's title screen on the monitor, with the Tang Primer 25K, the gamepad and the keyboard below](images/15-patrol-title-on-the-board.jpg)

*MIRAGE PATROL on the real board, video memory in the SDRAM. A short video of it in play:
[15-patrol-on-the-board.mp4](images/15-patrol-on-the-board.mp4) (12 seconds, no sound: the Mirage 64 doesn't make
any on the board yet).*

## Three machines

Claude sent a research agent for the other two machines' numbers, with a source for each, and filled in ours from
the code:

| | Commodore 64 (1982) | Commander X16 (2020s) | Mirage 64 (this project) |
|---|---|---|---|
| CPU | 6510, 0.985 MHz (PAL); about 0.94 MHz left when the screen is on | 65C02, 8 MHz | 6502, 3.15 to 25.2 MHz (software sets it) |
| Colors | 16, fixed | 256 at once, from 4,096 | 256 at once, from 4,096 |
| Graphics modes | text 40x25; bitmaps 320x200 (2 colors per 8x8 cell) and 160x200 (4 per cell) | two layers, each text, tiles or bitmap at 1 to 8 bits per pixel; 320x240 or 640x480 | the same idea (we followed VERA): two layers, text, tiles or bitmap at 1 to 8 bits per pixel; 320x240 or 640x480; text 80x30 |
| Sprites | 8, 24x21 (multicolor 12x21) | 128, up to 64x64, 16 or 256 colors | 64, up to 64x64, 16 or 256 colors |
| Video memory | shares the 64 KB; the video chip sees 16 KB at a time | 128 KB inside VERA, through two data ports | 128 KB in the SDRAM, through two data ports |
| More memory | | 512 KB to 2 MB banked | 2 MB banked |
| Video helpers | none | VERA FX: line and polygon helpers, 32-bit writes, a multiplier | none (yet) |

The Mirage 64 and the X16 are cousins: same kind of video chip, same 4,096-color palette, the same two layers. The X16
has twice the sprites and a set of drawing helpers. We have a CPU three times as fast.

*(Looking back, a fourth machine belongs in this table: Commodore's own cancelled C65 of 1991, the C64's successor
that never shipped. Its video chip had the same 256 colors from 4,096 that we and the X16 have, and it had a blitter,
which the Mirage 64 got on day 8. The [prologue](00-prologue.md) tells that story.)*

## A benchmark on the real board

Numbers on paper are one thing; Claude wrote a benchmark program, **BENCH**, and ran it on the board. Each test is
timed with the video chip's frame counter:

| Test | On the board | What it means |
|---|---|---|
| CPU | 25.3 MHz | the 6502 really runs at full speed |
| Writing video memory | **6.0 MB per second** | 4.2 cycles a byte: the CPU's own limit; the SDRAM never makes it wait |
| Reading video memory | 2.3 MB per second | every read waits for the SDRAM |
| Plotting single pixels (4-bit, 320x240) | 143,000 per second | 176 cycles a pixel |
| Drawing lines | 128,000 pixels per second (1,097 lines) | 197 cycles a pixel |

Then the same program ran in the simulator, where video memory answers at once. The surprise was how little that
changed: only the pure reading test was faster (2.7 times); plotting and line drawing changed by **2 percent**. So the
SDRAM isn't what limits drawing. The plain routine is: for every pixel it works out an address, points the port at
it, reads the byte back (two 4-bit pixels share one) and writes it again.

![Two bar charts, logarithmic: CPU speed (C64 0.94 MHz, X16 8, Mirage 64 25.3) and writing video memory (C64 about 0.19 MB/s, X16 about 2, X16 with VERA FX about 5.3, Mirage 64 6.0)](images/15-three-machines.png)

*Mirage 64: measured. C64 and X16: worked out from instruction timings, and for VERA FX from a published screen
clear. Logarithmic scales: each step is ten times.*

## What that means for 3D

From the measured costs, Claude worked out what 3D drawing would do, labelling each number for where it comes from:

| Workload | Commodore 64 | Mirage 64, today's plain routine | Mirage 64, a tuned routine |
|---|---|---|---|
| A rotating wireframe cube (about 1,000 pixels drawn and erased per frame) | about 5 fps for a straightforward routine; 50 fps for a heavily optimized demo in a 128x128 window (published) | about 2,000 x 197 cycles: around 60 fps, the screen's limit (worked out from the measurement) | under a tenth of the CPU (estimate) |
| An Elite-style ship (taking about 4,000 pixels drawn and erased per frame) | Elite: below 12.5 updates a second (inferred from published sources) | around 16 fps (worked out) | the full 60 (estimate) |
| Flight Simulator II | about 1 frame a second (published) | | around 25 fps, if the same program ran 27 times faster (estimate: 25.2 / 0.94 MHz) |

For comparison, the X16 with VERA FX renders a 162-point wireframe spaceship at about 20 frames a second in a
180 x 240 window (published, from the OtterVex 3D library).

The "tuned routine" is a guess with a reason behind it: with 8-bit pixels there is nothing to read back, and the
port's automatic step can walk along a line, so a pixel should cost around 20 cycles instead of 197. Proving that
means writing it, which is a nice next demo: a rotating cube, measured.

## Is it worth improving the graphics engine?

Claude's recommendation: **not now.** The measurements say the video chip and the SDRAM already keep up
with everything the CPU can throw at them; the gains left are in software (a fast drawing library, which a graphics
BASIC would want anyway) and, later, maybe a few helpers in the spirit of VERA FX: a multiplier for 3D math (the 6502
has none), a line stepper, a port that can step backwards. Those are cheap in the FPGA, whose logic is still more than
half free. The graphics are good enough to build on, so the next milestones could be about using them: games, the graphics
BASIC, the tools. That decision is mine to make, and the measurements are here to make it with.

## Next time

Sound over HDMI, and the first steps toward the graphics BASIC. (As it turned out, the next thing I asked for was a
real 3D test, chapter 16; the sound came in chapter 17.)

Deep dive: the benchmark at [`sw/examples/bench.s`](../sw/examples/bench.s), and the roadmap's
[Phase 11.5](../ROADMAP.md).

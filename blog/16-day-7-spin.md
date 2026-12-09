---
title: "Day 7, afternoon: Spin"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-08
chapter: 16
phases: "11.5: SPIN3D, a 3D benchmark, on the real board"
summary: "Estimates are one thing. I asked for spinning cubes, ships and solid shapes, measured as they spin, to see whether an Elite-style game would be good on the Mirage 64. Nine tests, a new profiler, and the numbers from the board."
cover: images/16-four-ships-dashboard.png
---

# Day 7, afternoon: Spin

*Chapter 15 gave estimates for 3D: worked out from BENCH's measured line speed, but nobody had drawn a cube
yet. Around the same time a friend asked whether the Mirage 64 had "a blitter or do you get a pointer to the frame
buffer, similar to something like vga 256?" (Neither: its video memory sits behind the video chip's data ports, like
the Commander X16's.) So I asked Claude for the real thing: "a few tests to see how fast we can spin a bunch of
wireframe cubes or more complex shapes... or more solid filled objects... I will be able to tell really quickly
if we're in good shape compared to a C64 and if we can make an Elite game that will be good."*

![SPIN3D's fifth test on the screen: four wireframe spaceships, and the blue dashboard below them reading 60 frames per second, could do 75](images/16-four-ships-dashboard.png)

*Four spaceships, the kind of scene Elite draws, with the dashboard measuring it as it goes. (A screenshot from the
simulator; the same program then ran on the board.)*

## SPIN3D

Claude wrote one program with nine tests, eight seconds each, round and round: one cube, eight, sixteen; one
spaceship, four; then solid, shaded versions: a cube, five different solids on a carousel, one ship, four ships.
The ship is an original design: an arrowhead fighter with a raised canopy and swept wings, 17 corners, 44 edges and
29 faces.

Everything is done by the 6502 at 25 MHz, in software. A few of the ideas:

- **Two pictures, not one.** The program draws into a hidden picture while the other is on the screen, and swaps
  them in the blank between two frames: no flicker. The two 320 x 176 pictures, at 256 colors, just fit in the video
  memory; the bottom of the screen is a C64-blue dashboard on the text layer, in front.
- **The port walks the line.** That is the answer to my friend's question in practice: there is no pointer to the
  screen, but the data port steps by itself after every byte, by 1 along a flat line or by 320 (one row) down a
  steep one. A pixel costs 14 CPU cycles; only a step sideways needs the address changed. In chapter 15 a plain
  routine needed 197.
- **Solid faces** are drawn one row at a time: point the port at the row's left end and jump into a long run of
  `STA` instructions at the right place, 4 cycles a pixel.
- **The 3D math**: each object's turn is a 3 x 3 table of sines and cosines, and every corner is multiplied by it.
  The 6502 has no multiply instruction, so it uses a table of squares: a x b = ((a+b)² - (a-b)²) / 4, two look-ups
  and a subtraction. Then the corner is divided by its distance for perspective (another table), and a face is
  drawn only if its corners go clockwise on the screen: faces turned away vanish, and their edges with them.
- A small Python script works out the shapes beforehand (each is the convex hull of a list of points, so every
  face, edge and normal is right) and checks every scene: no object may ever leave the picture.

The dashboard shows, every second, the frames per second really shown (the screen shows 60 at most), how many it
**could** draw without that limit, and how the time of one picture splits: wiping the old one, the 3D math,
drawing the new one.

![All nine tests: one, eight and sixteen wireframe cubes; one and four wireframe ships; a solid cube; five solids; one and four solid ships](images/16-nine-tests.png)

*The nine tests, left to right and top to bottom: one, eight and sixteen wireframe cubes; one and four ships; a solid
cube; five solids; one and four solid ships. (Screenshots from the simulator.)*

## Where did the time go?

The first runs, in the simulator, worked, but the solid shapes were slower than they should be. To find out why,
Claude added a new tool to the simulator: a **6502 profiler**. It runs a program and, clock by clock, notes which
routine the CPU is in. It showed that the solid shapes spent only 7% of the time actually writing pixels; most went
on bookkeeping: working out where each row starts and ends, and where to jump into the run of `STA`s. Three changes
(a table instead of arithmetic, the row's setup done in place instead of in a subroutine, and no division for the
steep edges, which don't need one) and the four solid ships went from 33 possible frames a second (in the
simulator) to 46.

## On the board

The program went onto the board over the serial line, typed into the monitor as before, and this time the board
also **saved it to its own SD card**: a few bytes, typed in after it, call the kernel's save routine. So now
`RUN "DEMOS/SPIN3D"` works on the board with no PC attached. Then it ran, and printed its averages:

| Test | Frames per second | Could do | Erase / math / draw (% of a 60th) |
|---|---|---|---|
| One cube, wireframe | 60 | 584 | 3 / 4 / 3 |
| Eight cubes, wireframe | 60 | 88 | 16 / 33 / 19 |
| Sixteen cubes, wireframe | 30 | 45 | 30 / 65 / 36 |
| One ship, wireframe | 60 | 264 | 6 / 9 / 7 |
| Four ships, wireframe | 60 | 76 | 18 / 38 / 22 |
| One cube, solid | 60 | 202 | 10 / 5 / 15 |
| Five solids | 30 | 48 | 24 / 33 / 66 |
| One ship, solid | 60 | 131 | 6 / 11 / 28 |
| Four ships, solid | 30 | 46 | 12 / 44 / 74 |

The simulator, where video memory answers at once, gives the same numbers, within one frame: the SDRAM costs
nothing here, as BENCH had suggested.

![Bar chart: for each of the nine tests, erase, 3D math and draw as a share of a 60th of a second, with lines at 60 and 30 frames per second](images/16-where-the-time-goes.png)

*Where the time of one picture goes, as a share of a 60th of a second. Past the dashed line a picture takes two
60ths: 30 frames a second.*

## What it means

**An Elite-style scene runs at the full 60 frames a second**: four ships, 176 edges, hidden lines removed, with
time to spare (it could do 76). For comparison (chapter 15's research): the Commodore 64's Elite updates its
screen fewer than 12.5 times a second (inferred from published sources), and a straightforward rotating cube on a
C64 manages about 5 (published). Four solid, shaded ships run here at 30.

The chart also says where a helper in the video chip would help most. Drawing is already fast; in the busy scenes
the biggest slice is the **3D math**, because every multiplication is a small program. A hardware multiplier
(VERA FX on the X16 has one) is the first candidate if we ever want more. That is for later: today, the graphics
are good enough for an Elite-style game.

On the monitor, the nine tests went round while I watched. My verdict: "it's running and looks great". (My only
question was how to stop it: SELECT on the pad, or Q or Esc on the keyboard.)

## Next time

Deciding the next milestone.

Deep dive: the program at [`sw/demos/spin3d.s`](../sw/demos/spin3d.s), the shapes and scenes at
[`sw/tools/make_spin3d_data.py`](../sw/tools/make_spin3d_data.py), the profiler at
[`sim/test/prof6502.cpp`](../sim/test/prof6502.cpp), and the roadmap's [Phase 11.5](../ROADMAP.md).

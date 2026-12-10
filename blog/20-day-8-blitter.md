---
title: "Day 8: The blitter"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-09
chapter: 20
phases: "17: the blitter, stages 1-3 (MAZE3DB, SPIN3DB, ARENA); the tests, from 37.5 minutes to 3.1"
summary: "One morning, three stages of a blitter, each one proven by a small demo on the real board: the maze at 60 frames a second, every 3D test at 60, and a top-down mini game with a hundred objects on screen. Along the way, the test suite went from 37.5 minutes to 3.1."
cover: images/20-arena.png
---

# Day 8: The blitter

*By eight in the morning the plan was agreed (chapter 19). I told Claude: "we want all of it, but obviously we have
to do this in stages. And with each stage, we probably want a very mini game to prove the concept." First MAZE3D,
then SPIN3D's spaceships, then a top-down game "so we can test stretching of blocks and things like that." By a
quarter past one all three stages were built, and all three demos ran at 60 frames a second on the real board.*

![ARENA in the simulator: a brick-walled arena of blue stone tiles, red one-eyed creatures, yellow gems, the blue player, and one gem drawn larger, mid-stretch](images/20-arena.png)

*ARENA, the proof of stage 3, in the simulator. Everything here is drawn by the blitter. The big gem near the top is
caught in the middle of a stretch.*

## A second engine for drawing

A **blitter** is a second engine that draws into video memory while the CPU goes on with its work. The CPU describes
a job (where, how big, what to do) and writes GO; the blitter does the rest, up to a byte a clock. The name comes
from "bit block transfer"; the Amiga's blitter made it famous.

Until now, every pixel on the Mirage 64's screen went through the 6502: MAZE3D's walls cost 23 CPU cycles a pixel,
and MAZE3D, like the busiest SPIN3D scenes, managed about 30 frames a second.

Claude's design for stage 1 rests on a few choices:

- **Its own chip at `$D800`**, next to the video chip, as the Amiga's sat next to its display chip. It asks for
  video memory **last**, after the CPU, the layers and the sprites, so the picture never waits for it.
- **It reads its source from main RAM through the block RAMs' second port.** Every block RAM in the FPGA has two
  ports and the CPU only used one. So the CPU never waits for the blitter's reads, graphics stay in ordinary memory,
  and no extra block RAM is spent (we were at 51 of 56).
- **One general engine**, not a box of special ones. A fill, a copy, a mirror image and a texture column stretched to
  a wall's height are all the same loop with different numbers:

`rtl/video/blitter.v`
```verilog
// RECT (stage 1): a rectangle of WIDTH x HEIGHT bytes:
//     for each of HEIGHT rows:
//         for each of WIDTH bytes:
//             video memory[d] = (FILL: VALUE, COPY: the source byte at s >> 8)
//             d += DSTEP          s += SSTEP        (along the row)
//         next row: d = row start + DROW,  s = row start + SROW
```

The source address has an 8-bit fraction ("16.8 fixed point"), so its step can be 1, or 0.37, or 2.5: the same job
shrinks or stretches what it copies. If the CPU writes GO while a job is still running, it simply waits its turn.

## Stage 1: MAZE3DB

MAZE3DB is MAZE3D with the drawing handed over. The ceiling and the floor are one fill job each. Each wall column is
one copy job, a column of the wall's texture stretched to the wall's height, handed to the blitter right after the
6502 casts that column's ray. So column x is drawn while ray x+1 is being cast. Here is the ceiling job, from
`fill_bg`:

`sw/demos/maze3d.s`
```
        lda bufhi
        sta BLT_DST+1
        lda #1
        sta BLT_DSTEP
        lda #COLS
        sta BLT_DROW
        sta BLT_WIDTH
        lda #VIEW_H / 2
        sta BLT_HEIGHT
        lda #CEILB
        sta BLT_VALUE
        lda #BM_FILL
        sta BLT_MODE
        sta BLT_GO
```

Before anything ran on the board, Claude wrote a **C++ model of the blitter** and a test that gives the Verilog and
the model 900 random jobs and checks that video memory comes out the same, byte for byte: once with video memory that
answers at once, once with slow, busy memory like the board's SDRAM. Then it checks that MAZE3DB's first picture is
identical to MAZE3D's: the CPU took 27.1 ms to draw it, the blitter 12.0. That is under a 60th of a second, so 60
frames a second became possible. Stage 1 was committed at 8:56.

![MAZE3DB in the simulator: a brick corridor on the left, blue stone on the right, the blue dashboard below saying MIRAGE 64 MAZE3DB and TOUR](images/20-maze3db.png)

*MAZE3DB in the simulator, a few seconds into its tour (the dashboard hasn't measured its first second yet). The
picture is byte for byte the one MAZE3D draws.*

## Thirty-seven minutes of tests

That commit had to wait for the full test suite, and the suite took a long time. At 8:48 I asked: "Are the tests
still running? It's been a while." A minute later: "Is there any reason why each group needs to recompile the whole
Verilator? Is that the bottleneck?"

It was. Claude explained that 27 test rules each built the whole machine from scratch: Verilator turns our Verilog
into about a megabyte of C++, compiled with full optimization every time, 30 to 60 seconds each, almost always for
the identical machine. I asked for more than a fix of that: "even Zork does not need to run 2
minutes. To prove the concept of Zork, you can just play the first couple of chapters... I want to cut the testing
down to about 3 minutes, or even 2 minutes if possible."

The run that was going when I asked took **37.5 minutes**. Then, in two commits:

- **One shared machine model**, built once (about 10 seconds) and rebuilt only when the Verilog changes.
- **Tests side by side**, the long ones split into independent parts.
- **Quick versions by default**: Zork plays its openings, the game test stops at the first hit, the SD test uses a
  smaller file. `make test-full` still runs everything.
- **Two hidden waits.** The keyboard test had been waiting 5 seconds on every line for a READY. it had already thrown
  away, and the SD test 20 seconds for a READY. that never comes.

By 10:41 it was 6.5 minutes, by 11:14 **3.1 minutes**, all passing; the full version, Zork's long walk included, 5.7.
(Somewhere in there my laptop fell asleep, and I came back with "ok my laptop fell asleep, so now it's powered... and
the board is plugged in, FYI.")

One thing didn't add up. With a quicker boot in the blitter test, a machine came up after a reset answering a `SYS`
with ?SYNTAX ERROR. Claude's first guess was a quirk in our kernel; it worked around it in the test and wrote it down
as an open issue rather than let it slide. The answer turned up during stage 2, and it wasn't the kernel. The
simulator's stand-in for the slow video memory dropped the reads it still owed when a test switched it back to fast
mode, so every later answer went to the wrong reader, and the line editor read garbage off the screen. A bug in the
simulation only; the real machine never had it.

## Way faster

Meanwhile Claude had put the new build on the board (in its working memory, not yet flashed), and MAZE3DB had been
running on my monitor all along. At 11:00 I asked whether I should stop it. Claude suggested quitting and running the
old MAZE3D for comparison. My report, a few minutes later: "well, the MAZE3DB is way faster than regular MAZE3D..."

The board said a steady **60 frames a second, and it could do 86 to 88**, against about 30 for the CPU alone. The
blitter cost about 700 more logic cells (64% of the chip used) and no block RAM. At 11:24 I said "let's flash it just
to make sure... and then we continue," and it went into the flash.

## Stage 2: lines and spans

Stage 2 taught the blitter SPIN3D's two kinds of drawing. **Lines**, the way SPIN3D's 6502 draws them, with
Bresenham's method: step along the line one pixel at a time and keep a running error that says when to step sideways
too, with nothing but additions and subtractions. And **spans**, for the solid faces: the CPU still works out where
each row of a face starts and ends (cheap) into tables in main RAM, and the blitter reads them and fills the rows (the
expensive part). With two sets of tables used in turn, the blitter fills one face while the CPU works out the next.

The comparison test caught a bug the random test had missed. SPIN3DB's pictures came out different from SPIN3DM's
(the CPU-drawn version that uses the math unit added the evening before): the span engine stepped through its tables
by the source step for every byte. The random jobs had always set that step to 0, so they never saw it. Fixed, and now
the random test varies it too. A second bug was Claude's own: SPIN3DB's table pointers sat on bytes the dashboard
used.

By 12:08, on the board, **every SPIN3D test ran at 60 frames a second**:

| On the board | SPIN3D, the CPU alone | SPIN3DB, with the blitter |
|---|---|---|
| Sixteen wireframe cubes | 30 (could do 45) | **60 (could do 77)** |
| Four wireframe ships | 60 (could do 76) | 60 (could do 118) |
| Four solid ships | 30 (could do 46) | **60 (could do 75)** |

![SPIN3DB's last test: four solid, shaded spaceships, and the dashboard reading 60 frames per second, could do 75](images/20-spin3db.png)

*SPIN3DB's hardest test, four solid ships, in the simulator: 60 frames a second, could do 75, the same as on the
board.*

The drawing has stopped being the bottleneck; the 3D math is the bigger share now. My answer: "sounds great...
continue"

## Stage 3: ARENA

The last stage is about game objects. The Amiga called them **BOBs**, blitter objects: images drawn into the picture
by the blitter instead of shown by sprite hardware, as many as there is time for. For that the blitter learned to
copy **from video memory itself** (tiles, images and a clean copy of the background live there), to treat one color
of a 4-bit image as **see-through** (two pixels share a byte, so it reads the byte underneath and changes only the
pixel that shows), and to **mirror** 4-bit images by swapping the two pixels of each byte.

Stretching gave the honest moment of the day. Claude's first version stretched sideways fine, but a gem stretched
taller came out as stripes. A source address with a fraction can step a fraction of a *byte*, not a fraction of a
*row*: a fraction of a row lands in the middle of the next one. The fix is two new registers, SRFRAC and SRSTRIDE: the
blitter adds up the row fractions and, each time they pass a whole row, jumps one more row of the image.

![The image sheet: two stone floor tiles, a brick wall block, the blue player, two red creatures and a yellow gem, the last four on a bright pink background](images/20-sheet.png)

*ARENA's image sheet, kept in video memory. The pink marks the see-through color (color 0): it never reaches the
screen.*

**ARENA** is a top-down mini game where the blitter draws everything: the arena is built from 16 x 16 tiles; every
frame, each object's old spot is put back from the clean background and every object is drawn see-through, mirrored
when it faces left. The gems stretch as you take them and as they come back. SPACE adds 8 creatures, B takes 8 away.

On the board: **23 objects at 60 frames a second, using 7% of each frame; 103 objects still at 60, using 40%.** That
works out to about 250 objects at 60 frames a second, four times the machine's 64 hardware sprites. The FPGA's logic
is now 69% used, still 51 of 56 block RAMs, and the timing tools say it would run at 34.0 MHz (it runs at 25).

At 13:33 I gave my verdict: "Yes, I looked at it and it looks absolutely great. Good frame rate, looks like a Zelda
game almost, which we will make at some point."

## Next time

The afternoon: SIDPLAY gets a menu and real C64 tunes, and we talk about my monitor's shape and frame rates.

Deep dive: the design and the stages in [`docs/proposals/phase-17-blitter.md`](../docs/proposals/phase-17-blitter.md),
the chip in [`rtl/video/blitter.v`](../rtl/video/blitter.v), its test in
[`sim/test/blit_test.cpp`](../sim/test/blit_test.cpp), the game in [`sw/demos/arena.s`](../sw/demos/arena.s), and the
roadmap's [Phase 17](../ROADMAP.md).

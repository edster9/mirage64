# Phase 17: the blitter

*Agreed with the user 2026-12-09 (Day 8): "we want all of it, but in stages, each proven with a mini game." Stage 1 is
built; this page is its design and the plan for the rest.*

## The goal

A blitter is a second engine that draws into video memory while the CPU goes on with its work. The CPU describes a job
(where, how big, which operation) and writes GO; the blitter does the rest at up to a byte a clock. Before it, everything
on the screen went through the CPU: at most about 6 MB/s of writes, lines at ~197 cycles a pixel, MAZE3D's wall columns
at 23 cycles a pixel.

## The stages, each with its proof

| Stage | Features | Like | Proven by |
|---|---|---|---|
| **1 (built)** | rectangles: fill, copy from main RAM, transparent copy; any destination step (across, down a column, backwards); the source stepping in 16.8 fixed point (stretch, shrink, mirror) | Amiga blitter, Atari Lynx scaling | **MAZE3DB**: MAZE3D's walls, ceiling and floor drawn by the blitter |
| 2 | lines (Bresenham in hardware), horizontal spans / flat triangles | Amiga line mode, early 3D chips | SPIN3D's ships: wireframe and solid (an Elite-style view) |
| 3 | copies inside video memory, stretched blocks and sprites from video memory, 4-bit transparency | Lynx sprites, arcade blitters | a top-down game |
| later | affine textured spans (floors, rotate-and-zoom), a command list in memory | SNES Mode 7, PlayStation GPU | to be decided |

## Stage 1: the decisions

- **Its own chip at `$D800`**, beside the video chip (as the Amiga's blitter sat beside its display chip). It asks the
  video chip for video memory **last**: after the CPU's data ports, the layers and the sprites. The picture never waits
  for it; it gets the clocks nobody else wants (`video.v`).
- **The source is main RAM**, read through the block RAMs' **second port** (`ram.v`, `b_*`): every block RAM has two
  ports and the CPU used one. So graphics stay in ordinary RAM (also under the ROMs), nothing is copied into the video
  chip first, no extra block RAM is spent, and the CPU never waits for the blitter's reads.
- **One general engine**, not many special ones: a rectangle of WIDTH x HEIGHT bytes; the destination moves by DSTEP
  after each byte and by DROW from the row's start; the source by SSTEP and SROW, in 16.8 fixed point. Fill, copy, flip,
  a texture column stretched to a wall's height and a zoomed rectangle are all the same loop with other numbers.
- **Bytes, not pixels.** A byte is one pixel at 8 bits per pixel, or two at 4: the program decides. MAZE3D's 4-bit picture
  already stores its texels as doubled bytes (a 2-pixel column is one byte a row), so it needed nothing new.
- **Registers keep their values**: a program changes only what differs between jobs (MAZE3DB writes 8 registers a
  column). The job takes a copy of them when it starts, so the CPU sets up the next job while this one runs. **A GO while
  busy holds the CPU** until the running job has been handed out, so nothing is ever lost (no FIFO needed).
- A queue of 4 bytes between the engine and video memory; the engine fetches a byte from RAM only when there is room.

## Registers (`$D800`, names in `sw/include/mirage64.inc`)

| Reg | Name | |
|---|---|---|
| 0-2 | `BLT_DST` | destination: video address (17 bits) |
| 3-4 | `BLT_DSTEP` | signed: added after each byte (1 across, 160/320 down a column) |
| 5-6 | `BLT_DROW` | signed: added to the row's start for the next row |
| 7-9 | `BLT_SRC` | source x 256: fraction, then the RAM address |
| 10-12 | `BLT_SSTEP` | signed 16.8: added after each byte (`$000100` = 1, `$000080` = 1/2) |
| 13-15 | `BLT_SROW` | signed 16.8: added to the row's start for the next row |
| 16-17 | `BLT_WIDTH` | bytes a row (0 = no job) |
| 18-19 | `BLT_HEIGHT` | rows (0 = no job) |
| 20 | `BLT_VALUE` | FILL: the byte; COPY + TRANS: the byte not copied |
| 21 | `BLT_MODE` | bit 0 COPY (else FILL), bit 1 TRANS |
| 22 | `BLT_GO` / `BLT_STATUS` | W: start; R: bit 7 busy, bit 6 a GO is waiting |

## Stage 1: results

- `make test-blit`: 900 random jobs (fills, copies, transparent copies; steps forwards, backwards, down columns,
  fractional), about 420,000 bytes, video memory identical to a C++ model's, with instant and with slow, busy video
  memory (STRESS, as the SDRAM on the board); the registers read back.
- **MAZE3DB**: its first picture is identical to MAZE3D's, byte for byte; it takes **12.0 ms instead of 27.1 ms (2.2x)**.
  The drawing overlaps the ray casting (column x is drawn while ray x+1 is cast): what is left is the rays, on the CPU.
  Under 16.7 ms: 60 pictures a second become possible.

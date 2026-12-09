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
| **2 (built)** | lines (Bresenham in hardware), spans: a filled shape's rows from edge tables in RAM | Amiga line mode, early 3D chips | **SPIN3DB**: SPIN3D's ships, wireframe and solid (an Elite-style view) |
| **3 (built)** | copies inside video memory, stretched blocks and BOBs from video memory, 4-bit transparency, mirroring | Amiga BOBs, Lynx sprites, arcade blitters | **ARENA**: a top-down mini game |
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

## Stage 2: lines and spans (built)

- MODE bits 3-2 choose the job: **RECT** (stage 1), **LINE**, **SPANS**.
- **LINE**: WIDTH pixels of VALUE from DST, Bresenham's way as SPIN3D's 6502 lines do it: each pixel, the error loses
  EMIN; below 0 it gets EMAJ back and the line steps DROW sideways; DSTEP is the step along. New registers `BLT_ERR`,
  `BLT_EMIN`, `BLT_EMAJ` ($D817-$D81C). The CPU sets the direction; any length.
- **SPANS**: a filled shape: HEIGHT rows, DROW apart from DST; each row's left and right ends come from four tables in
  main RAM, one page apart (left low/high, right low/high), one entry a row from SRC's address. That is exactly how
  SPIN3D's face filler keeps them, so the CPU goes on computing edges (cheap) and the blitter does the pixels.
- **SPIN3DB** keeps two sets of edge tables and uses them in turn: the blitter reads one face's while the CPU makes the
  next face's. A GO returns only once the previous job has been handed out completely, so the set two faces back is
  free again.
- Results: first pictures identical to SPIN3DM's (wireframe and solid); on the board every test at 60 fps: four solid
  ships could do 75 (the CPU alone: 46), sixteen wireframe cubes 77 (45). The 3D math is now the biggest share.

## Stage 3: from video memory, 4-bit BOBs, stretched blocks (built)

- **SRCV** (MODE bit 4): the source is video memory (17 bits: `BLT_SRCB` holds bit 16). Images, tiles and a clean
  background live there; restoring a box behind a moving object is one copy.
- **TRANS4** (bit 5): with two pixels a byte, a byte can't simply be skipped: a source pixel equal to VALUE's low 4
  bits is see-through, so the blitter reads the destination byte and writes it back with only the other pixel
  changed (read-modify-write). **SWAP4** (bit 6) swaps the two pixels of each source byte: with a negative SSTEP a
  4-bit image comes out mirrored.
- **SRFRAC / SRSTRIDE**: stretching onto a different height needs the source to step a fraction of a ROW per
  destination row. A 16.8 address can't (a fraction of a row lands in the middle of the next one), so the blitter
  adds SRFRAC up and, each time it passes a whole row, moves SRSTRIDE bytes more; SROW carries the whole rows.
- **The pipeline**: per destination byte an entry notes where it goes and waits for its source byte (main RAM: the
  next clock; video memory: whenever it answers) and, with TRANS4, the destination byte. Video memory answers in the
  order asked, so a small queue of "answer targets" sends each answer to its entry. Finished bytes go to the write
  queue; writes go before reads, so nothing can wait for itself. A job that reads video memory starts only after
  every earlier write: it sees what the jobs before it drew.
- **ARENA** draws everything this way: 23 objects use 7% of a frame on the board, 103 objects 40%, at 60 fps.


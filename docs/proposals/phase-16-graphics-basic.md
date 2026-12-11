# Proposal: Phase 16, a graphics BASIC ("cartridge")

*For review: three decisions to make before building. Written 2026-12-08.*

## The goal

Games in plain BASIC: draw, move sprites, scroll, read the pads, play sounds, with commands instead of `POKE`s.
At 25 MHz BASIC runs about 25 times as fast as a C64's; with hardware sprites and scrolling doing the heavy work, simple
arcade games written in BASIC become realistic. Model: Simons' BASIC (a C64 cartridge, 114 new commands), plus what is
special about the Mirage 64.

## What limits the design

- **BASIC's 8 KB ROM is full** (176 bytes free), and the FPGA's block RAM is full too (55 of 56), so the new code can't
  go into ROM. It must live in **RAM** (fast) or in the **SDRAM** (2 MB banked RAM: plenty of room, but every byte the CPU
  reads from there waits for the memory chip: code running there is several times slower; to be measured).
- BASIC knows its commands from a table inside the ROM. To add commands from outside, BASIC needs **hooks** (as the C64 has
  at `$0300`): "this word isn't mine: ask the extension" when a line is typed in (tokenizing), listed, run, and when a
  function like `PAD(1)` appears in an expression. The 176 free bytes are enough for those hooks.

## Decision 1: where the extension's code lives

| Option | Fast? | Cost | Grows? |
|---|---|---|---|
| **A. In RAM** at `$8000-$9AFF` (BASIC's top lowered) | yes | BASIC programs get ~31.5 KB instead of 38.6 KB (the C64 has 38.9 KB) | up to ~6.7 KB |
| B. In SDRAM banks, through a new 4 KB "cartridge window" at `$C000` (new hardware) | slower (to measure) | the `$C000` RAM is hidden while a bank is in | without limit |
| C. A: the hot code (drawing loops) in RAM, the rest (rare commands, tables) in SDRAM banks | yes where it matters | ~3-4 KB of BASIC memory | without limit |

**Recommendation: start with A**, and design the hooks so that the code's location doesn't matter: once the extension
outgrows 6.7 KB, move the rarely used parts into banks (C). Measure the speed of code running from the SDRAM first.

**Decided 2026-12-08: A.** (Assembly programs are not affected: they take over the machine as today. BASIC keeps
~31.7 KB while the extension is loaded, all 38.6 KB without it.) Also decided with the long-term plan (ROADMAP,
"Later", item 4): the drawing, sprite, scroll and sound routines are written as an **engine library with a jump
table**, so assembly programs (and later compiled languages and a game VM) can call them too; the BASIC commands are
its first users.

## Decision 2: the first commands

Graphics (a bitmap on layer 0: 320 x 240, 16 or 256 colors):
`SCREEN mode`, `CLS`, `COLOR fg[,bg]`, `PALETTE n,r,g,b`, `PLOT x,y`, `LINE x1,y1,x2,y2`, `BOX x1,y1,x2,y2[,fill]`,
`CIRCLE x,y,r`, `PAINT x,y`, `TEXT x,y,"string"`

Sprites and layers: `SPRITE n,x,y[,image,flags]`, `SPRDEF n,size,data...` / `SPRLOAD n,"file"`, `COLLIDE(n)` (function),
`LAYER n,mode`, `SCROLL n,x,y`, `TILE x,y,t`, `VLOAD "file",address`

Input and time: `PAD(n)` and `KEY(code)` (functions), `WAIT VSYNC`, `TIMER` (function)

Sound: `SOUND voice,note,wave,duration`, `VOLUME v`, later `PLAY "music string"`

About 30 keywords; BASIC has room for them (its tokens go up to 255; it uses about 80).

**Recommendation:** these, in that order (graphics first: they can be tested pixel by pixel against a reference, like
the video chip), then a small BASIC game as the milestone (and its blog chapter).

## Decision 3: how it arrives

| Option | |
|---|---|
| **A. Like a cartridge**: if `/SYSTEM/GBASIC.PRG` is on the card at power-on, the kernel loads it before BASIC starts; the start-up banner says "GRAPHICS BASIC" | always there, nothing to type |
| B. A program you start: `RUN "GBASIC"` | plain BASIC unless asked |

**Recommendation: A**, with a way to skip it (hold a key at power-on), as a C64 cartridge could be disabled.

**Built so far:** version 1 (2026-12-08) GRAPHICS, CLS, COLOR, PLOT, LINE, BOX, FILL, CIRCLE, PAD(); Day 9: SAMPLE,
then version 2: SPRITE, SPRDEF, HIT(), JOY(), KEY(), VSYNC, SOUND, VOLUME, LOCATE, PALETTE (see ROADMAP). Still to do from
this list: TEXT, PAINT, LAYER/SCROLL/TILE, VLOAD, PLAY, and Decision 3 (loading it at power-on, like a cartridge).

## What it costs

About two sessions: the hooks and 5 commands with their tests first (the proof), then the rest, then a small game.

## The hooks, designed (2026-12-08, after reading BASIC's tokenizer, LIST and dispatcher)

BASIC keeps its keywords in one ROM table and stores each as a one-byte token ($80 + its place in the table). New
keywords from outside get **two bytes**: an escape token, then their number (1..57: never 0, the end of a line, nor
58, the `:` that separates statements). The escape is one more ROM keyword whose name is the character $7F, which
can't be typed (the line editor turns Delete into a backspace), so the tokenizer never produces it by itself.

| Where | ROM change (in `sw/basic/mirage.patch`) | Calls, through a RAM vector | Contract |
|---|---|---|---|
| Typing a line in | when the keyword table is exhausted for a word | `XTOKEN` | X = the word's first character; return C = 1, A = number, X = its last character (the ROM stores escape + number) or C = 0 (an ordinary character) |
| LIST | a token equal to the escape | `XLIST` | A = number; print the name except its last character (through BASIC's output routine, so LIST to a file works) and return that last character in A |
| Running a statement | the escape's handler | `XSTMT` | A = number (BASIC's CHRGET points at it); parse the arguments with BASIC's routines, do it, return |
| A function in an expression | `FRM_ELEMENT` sees the escape | `XFUNC` | parse "(...)", leave the result in BASIC's floating-point accumulator |

- The four RAM vectors live at `$02D3-$02DA` (free between the kernel's variables and `ZP_SAVE`); at power-on they
  point at ROM defaults that mean "no extension" (no match / SYNTAX ERROR).
- An **ABI table** of BASIC's own routines at a fixed ROM address gives the extension what it needs without knowing
  the ROM's internals: CHRGET, CHRGOT, evaluate a number, get a byte / a 16-bit value, check for a comma / brackets,
  return an integer as a result, print a character, raise SYNTAX / ILLEGAL QUANTITY.
- Room: about 120 bytes of ROM, of the 176 free in BASIC's ROM (+107 in the kernel's).
- Test: a BASIC program typed over serial, LISTed back character for character, RUN, its pictures compared pixel by
  pixel with the engine model of `make test-engine`.

## Added 2026-12-08: character graphics, C64-style (agreed with the user)

The font is already code page 437 (boxes in single and double lines, blocks, shades, card suits, arrows), and it
is redefinable (video $1E000 + 16 x code). Missing is the comfort of typing them, as the C64's keycaps allowed:

- **A graphics key** (Alt + a key -> a box, block or suit character), in the graphics BASIC's keyboard hook
  (the kernel ROM is nearly full)
- **Quote mode in LIST**: characters above 127 inside quotes list as themselves, not as keywords (Microsoft's
  CONFIG_DATAFLG option; a few bytes of BASIC ROM)
- **`FONT "name"`**: loads alternate glyphs from the SD card into the font, e.g. our own PETSCII-style pack
  (diagonals, rounded corners, quarter blocks) in place of rarely used ones (Greek, math). Our own designs.
- Not planned: a second 256-character set (4 KB more font memory: two block RAMs, one is free).

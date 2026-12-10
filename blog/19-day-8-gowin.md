---
title: "Day 8, morning: Choosing the tools for good"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-09
chapter: 19
phases: "16c: an in-spec clock, a build marker, block RAMs back, Gowin for the board; 17: the blitter plan"
summary: "A morning without the board: the clock brought into spec, four block RAMs won back, an honest count of the chip showing the open-source tools filling 85% of it where Gowin's fill 59%, a decision to build the board with Gowin's tools for good, and a plan for a blitter, in stages, each proven by a mini game."
cover: images/19-build-and-clock.png
---

# Day 8, morning: Choosing the tools for good

*The night before, we had decided to stay with the open-source FPGA tools and win block RAMs back by hand. At 5:43
the next morning I sat down and wrote: "Good morning... Let's continue based on the plan... The board is not plugged
in right now." By eight o'clock the plan had changed. A careful count showed how much room each toolchain really
left on the chip, and the board has been built with Gowin's tools ever since. Then we talked about the next chip:
a blitter.*

![The simulator's BASIC screen: PRINT "BUILD";PEEK(54790);"  CLOCK";PEEK(54791) answers BUILD 0 CLOCK 252](images/19-build-and-clock.png)

*Two new registers: what built this machine (0 = the simulator) and its clock in units of 100 kHz.*

## A clock inside the rules

The first item on the plan came from Gowin's own tools the evening before. They had checked our clock setup, and it
was out of spec. The board has a 50 MHz crystal. A **PLL** (a circuit that multiplies a clock up and then divides it
down) made the 25.2 MHz the Mirage 64 runs on, plus 126 MHz for the HDMI serializer, 12 MHz for the USB keyboard and
50.4 MHz for the SDRAM. To get there it first divided the crystal by 5. That gave its internal comparison stage
10 MHz to work with, and the GW5A chip needs at least 19. It worked, but as the new comment in the file says,
"worked" isn't "within spec".

With the comparison frequency at 50 or 25 MHz, no setting gives exactly 25.2 MHz with the other three clocks
beside it. Claude chose **25.0 MHz**, which is in spec. The picture now refreshes at 59.5 times a second instead
of 60, and monitors accept that.

`boards/primer25k/clock.v`:

```verilog
//   f_VCO = 50 MHz / IDIV x MDIV = 50 / 1 x 25 = 1,250 MHz
//   CLKOUT0 = VCO / 50  = 25.0 MHz   the Mirage 64 (and the pixel clock)
//   CLKOUT1 = VCO / 10  = 125 MHz    = 5 x 25.0, the HDMI serializer (hdmi.v): from
//                                      the same PLL, so the two clocks stay in step
//   CLKOUT2 = VCO / 104 = 12.02 MHz  the USB keyboard (usb_keyboard.v; low speed
//                                      USB allows 1.5%, this is 0.16% off)
//   CLKOUT3 = VCO / 25  = 50.0 MHz   = 2 x 25.0, the SDRAM controller (sdram16.v)
```

A slower clock affects everything that counts time, so one parameter, `CLK_HZ`, now feeds all of it. That covers
the serial port's bit timing, the Commodore 64 clock that the sound chip and the timers run on (still exact:
985,248 ticks a second at 25.0 MHz, the same as at the simulator's 25.175), the keyboard's auto-repeat, and the
number HDMI sends so a TV can rebuild the sound's sample clock. If a monitor ever refuses 59.5 Hz, one switch
brings back the old 25.2.

Two builds can now run at different speeds, so Claude also gave the machine a way to say which one it is: two
read-only registers in the system controller. `BUILD` at $D606 says what built it (0 the simulator, 1 the board with
open-source tools, 2 the board with Gowin's), and `CLOCK` at $D607 gives the master clock in units of 100 kHz.
`PRINT PEEK(54790);PEEK(54791)` answers `0 252` in the simulator and `2 250` on the board, and the serial test
checks both.

## Four block RAMs back

The GW5A-25A has 56 **block RAMs**, little 18-kilobit memories spread across the chip. The open-source build was
using 55. A blitter would want a few, and the night before we had learned that this chip has no small "shadow"
memories to fall back on. So the next job was to stop wasting block RAMs on tiny things.

- **The sprite attributes**: 64 sprites x 8 bytes is only 4 kilobits, but they sat in two memories read side by side
  (four under Gowin's tools). Now they are in one. The sprite engine reads the half that says whether a sprite is on
  this line first, and fetches the other half only for sprites that are. That costs one more clock per sprite drawn.
- **The keyboard's event queue** (16 entries) and **the serial port's send buffer**, cut to 16 bytes, became
  flip-flops. A whole 18-kilobit block RAM for a few hundred bits was a waste. The receive buffer stays at 256 bytes, so a pasted program
  still fits.

`rtl/io/keyboard.v`:

```verilog
    // (288 bits: flip-flops, not a block RAM of 18 Kbit: "registers" for both Yosys
    // and Gowin's tools. Day 8, winning block RAMs back.)
    (* syn_ramstyle = "registers" *) reg [17:0] fifo [0:15];
```

The result was **55 down to 51** block RAMs, with every test suite passing. Along the way Claude found that the math
unit's four hardware multipliers were being built even when switched off, unused but kept, and the open-source
placer can't place them. Now they exist only when asked for.

## "The final verdict"

At 6:17 I asked the question the whole morning was about: "Ok so give me the final verdict on how much block RAM
and LUTs are now officially free... And will we have enough for our enhanced blitter?"

Claude estimated a blitter at roughly 1,500 to 2,500 logic cells and 1 to 3 block RAMs. Block RAMs were fine now.
Logic was the problem. The open-source tools' report said the chip was 70% full, but that number counted only the
**LUTs**, the small lookup tables that do the logic. On this chip the **ALU** cells (the adders and counters) sit in
the same slots, so the real fill was 85%. About 3,600 slots were left. A blitter would push that to 92-96%, and
placement would most likely fail.

Five minutes later I asked for more: "Since the Gowin IDE is much better at placement of resources on the chip, I
want to run some comparisons between the two on how they place." My hope was that better placement could make up
for the shadow memory we didn't have, and give us a faster blitter and better hardware overall.

Claude built the same design both ways, with the same settings. Gowin also got proper clock definitions this
time; one run stopped on the names of the PLL's outputs in them, and Claude fixed those and ran it again. It also
tried feeding the open-source synthesis result into Gowin's placer, so it could compare the two placers alone. Gowin's netlist reader rejected
it, so only the two complete flows could be compared:

| The same design | Open source (Yosys + nextpnr) | Gowin's tools |
|---|---|---|
| Logic slots (LUTs + ALUs) | 19,475 (85%) | 13,514 (59%) |
| Block RAMs | 51 of 56 | 52 of 56 |
| Fastest the main clock could run | 34.6 MHz | 36.9 MHz |
| Room left for a blitter | ~3,600 slots | ~9,000 slots |

The gap had two causes. The open-source placer adds about 3,200 extra LUTs that only pass a signal straight through
to a flip-flop. And Gowin's synthesis came out about 2,200 LUTs smaller to begin with, partly because it moved the
sound chip's multiply into the chip's DSP multiplier blocks by itself. The night before, the gap had looked like
"about 10% fewer LUTs", not worth a Windows tool. Counted properly, it was 85% against 59%.

## Switching for good

Claude laid out the options and recommended Gowin for the board. At 6:45 I agreed and went one step further:

"I think it's just important because we are starting to reach final design implementation of our last chip. And as
we move to further squeeze every processing power out of our design, Gowin placement technology will outshine the
open source."

The night before, the argument against Gowin had been that anyone should be able to build this project. My answer to
that was the license. Gowin gives an education license straight away ("it was just in my spam folder, so I didn't
see it"), so nobody is locked out. I also didn't want to keep two board builds alive: "at some point it will become a
burden for us to maintain compatibility". And I didn't think the open-source flow would keep up with where we were
going: "The open source community tools are just not up to par of what we need. Perhaps they will be improved
later, as they always do, but not today. So I think we switch and make it permanent." The simulator, the tests and
the browser version stay open source.

By 7:24 it was done. `make board` now runs Gowin's tools, headless from WSL, and the old open-source board build is
gone, along with its pin files and the blinking-LED test from the day of first light. The workarounds the build script used to patch
into its copies of the sources moved into the sources themselves. Because Gowin can place the hardware multipliers,
they were switched on, and the math unit now multiplies in 2 clocks instead of 17. The commit deleted 444 lines and
added 136. The full board build came out at **61% of the logic, 51 of 56 block RAMs, 7 DSP blocks, and a 36.8 MHz
ceiling** for a design that needs 25.0. Every test suite passed. The board was still unplugged, so trying the new
build on it waited until later in the day.

## A blitter, in stages

At the end of that 6:45 message I had asked for a talk before any building: "let's actually talk about it, on what
we are setting out to do and what is it really going to do for us, because blitters can be a wide subject on all
the different features that it can do."

A **blitter** is a second engine that draws into video memory while the CPU gets on with other work. The CPU writes
down a job (where, how big, fill or copy, which way to step) and says GO, and the blitter does the rest at up to a
byte per clock. Until now every pixel went through the 6502. It could write at most about 6 MB a second, a line
cost around 197 cycles per pixel, and MAZE3D's walls 23 cycles per pixel. The Amiga had a famous blitter,
and the Atari Lynx could stretch its sprites. Later machines went much further.

Claude laid out what a blitter could learn, step by step, from simple rectangle fills up to textured, rotating
floors like the Super Nintendo's Mode 7, and asked how much of it we wanted. At 7:59 I answered: "We want all of it, but obviously we
have to do this in stages. And with each stage, we probably want a very mini game to prove the concept." Claude's
order was good, and each stage got its proof:

| Stage | What the blitter learns | Proven by |
|---|---|---|
| 1 | rectangles: fill, copy, copy with a see-through color; stepping in any direction, also down a column; the source stretched, shrunk or mirrored | MAZE3D, with its walls drawn by the blitter |
| 2 | lines, and filled shapes row by row | SPIN3D's ships: "that would prove the Elite-style game or a flight simulator" |
| 3 | copies inside video memory, moving objects with transparency, stretched blocks | a top-down game, "so we can test stretching of blocks and things like that" |
| later | textured floors, rotate and zoom, a list of jobs in memory | to be decided |

I left the rest to Claude: "I'll leave it up to you to implement the plan and do it one at a time." The whole plan,
and how each stage turned out, is in the [Phase 17 proposal](../docs/proposals/phase-17-blitter.md).

## Try it yourself

In the simulator (`make run`), ask the machine what built it:

```basic
PRINT PEEK(54790);PEEK(54791)
```

It answers `0 252`. On a board built with `make board` (Gowin EDA, Education edition: see
[Getting started, section 6](../docs/GETTING_STARTED.md)) it answers `2 250`.

## Next time

Stage 1 gets built. MAZE3D grows a blitter and becomes MAZE3DB, and a test suite that had grown slow gets some
attention of its own.

Deep dive: the roadmap's [Phase 16c](../ROADMAP.md) (the clock, the block RAMs, the comparison, the decision), the
clock at [`boards/primer25k/clock.v`](../boards/primer25k/clock.v), the board build at
[`boards/primer25k/gowin/build.sh`](../boards/primer25k/gowin/build.sh), and the blitter plan in
[`docs/proposals/phase-17-blitter.md`](../docs/proposals/phase-17-blitter.md).

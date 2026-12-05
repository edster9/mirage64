---
title: "Day 4, evening: Will it fit?"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-04
chapter: 9
phases: "a review, this blog, 11.5 (start)"
summary: "The original plan is done, so we look back, start writing this story, and then ask the real FPGA a hard question: does our computer fit? The sound chip turns out to be eating half of it."
cover: images/09-luts-per-chip.png
---

# Day 4, evening: Will it fit?

*With Zork running, everything on the original list was done. So that evening I asked for a review, decided to
start this blog, and then pointed the real chip's tools at our computer for the first time. They found something
the simulator never could: the sound chip alone was using half the FPGA.*

## "Is there anything else we set out to do?"

At 6:22 pm I asked Claude for a review: the original plan was BASIC, our own programs, then Zork, and we had all
three. Was anything left?

The answer came back as a table of the eleven phases, all checked off, and then a list of what was still open. Most
of it was one theme: **the board**. The simulation takes shortcuts a real FPGA won't allow. Its video memory and
banked RAM answer instantly, where the real ones will live in an SDRAM chip with delays and refresh cycles; there's
no HDMI encoder yet; and we had never asked the real chip's tools the most basic question of all: *does the design
even fit, and is it fast enough?* Claude's recommendation was a "Phase 11.5" of board-readiness work, starting with
that question, because it's quick and it could change everything else.

## Telling the story

Then I said something I should have said on day one. This is a learning project, and I want to share it: as a blog,
day by day, so other people can follow along, maybe even join in and make games for it. Four minutes later I gave it
its title: *How I Used Claude to Build a Retro 64K Computer*, a true story.

The history was all there. Every commit has a timestamp, every phase has a lesson, and the whole conversation is
saved. Claude set up a style guide and split the writing between helpers working in parallel, one per few chapters.
One of them did something I loved: there were no screenshots of Day 1, so it checked out Tuesday evening's commits,
rebuilt them, and took real pictures of the computer as it was that night (that's where the
[heartbeat LED and the first color bars](01-day-1-color-bars.md) come from). Then two fresh reviewers checked every
time, number, quote and code snippet against the sources. They caught "five hours later" that was really four, a
quote I'd never said word for word, and a few feelings the writers had invented for me. Those are gone. What's left
is what happened.

At 6:44 pm we made it a rule: from now on the story is written as we go, highlights only. This chapter is the first
one written that way.

## Asking the real chip

At 6:52 pm I said "Start."

**Place and route** is what turns a design into something a real FPGA can run. The synthesis tool (Yosys) has already
turned our Verilog into the chip's building blocks: little lookup tables (**LUTs**), flip-flops, blocks of RAM.
The place-and-route tool (nextpnr) now has to put every one of them somewhere on the chip and connect them with the
chip's real wires. Then it measures every path a signal can take between two flip-flops, and says how fast the clock
can be. Our clock is 25.2 MHz: every path must settle in 39.7 nanoseconds.

Claude wrote a thin "board wrapper" for the Tang Primer 25K, the board I have: a PLL turning the board's 50 MHz
crystal into our 25.2 MHz, a power-on reset, and pin assignments. Our computer itself (`system_top.v`) didn't change
at all; that's the pin rule from the [prologue](00-prologue.md) paying off. My old FPGA experiments told us the chip's
exact part number and which pin the crystal is on.

The first answer was blunt: **it doesn't fit.**

| | We need | The chip has |
|---|---|---|
| Logic (LUTs) | 23,224 | 23,040 |
| Block RAMs | 57 | 56 |

## The sound chip ate half the FPGA

Claude broke the logic down chip by chip. The 6502 CPU: about 1,500 LUTs. The keyboard controller, each graphics
layer, the video chip: one or two thousand each. And the sound chip: **12,332**. More than half of what the FPGA
has, for three voices and a filter.

![LUTs per chip, before and after the SID rewrite](images/09-luts-per-chip.png)

*Where the logic goes, chip by chip, as synthesized for the Primer 25K's FPGA (23,040 LUTs in all). Only the sound
chip changed.*

The reason was multiplication. Our SID does about a dozen of them for every one of its ticks: each voice's volume,
the filter, the C64's output stage, averaging down to 48,000 samples a second. Most FPGAs have hardware multipliers
built in (**DSP blocks**), and this chip has 56 of them. But the open-source synthesis tool doesn't use them on this
particular chip family yet, so every multiplication was built out of plain logic, each one as wide as the numbers
were *written*, not as wide as they needed to be.

The way out was hiding in the timing. The SID only does its work once per tick, about a million times a second,
while the whole computer runs at 25 million clocks a second. So there are 25 clocks between ticks with nothing to do.
Claude rewrote the SID around **one** multiplier, shared: on the first clock after a tick it does the filter's cutoff,
on the next three the voices, then the filter's three steps, the volume, the output stage, the average, each product
feeding the next, done in 18 clocks:

```verilog
// rtl/audio/sid.v (part of the schedule)
//   st  multiplies (-> p)                 uses p (the previous clock's product)
//    8  hp x w0
//    9                                      bp -= w0 hp
//   10  bp x w0
//   11                                      lp -= w0 bp
//   12  (filter outputs + bypass) x volume
//   13                                      mixed
```

The rule for this change was that the sound must not change. Not "sounds the same": *is* the same. Claude checked
that every product still keeps exactly the bits it kept before, then proved it: the old SID and the new one, side by
side in one test, fed four seconds of random register writes (filters, resonance, waveforms, volume). Out of 192,000
samples, **192,000 were identical**. The whole sound test suite passes too.

It was honest about one thing that is not identical. In a real tune recorded before and after, 838 of 1.2 million
samples differ, by 1.4 on average out of 32,768. The new schedule reads a few registers at a different clock after
each tick, so when a music player writes one at exactly that moment, the change lands one tick (a millionth of a
second) earlier or later. Nobody can hear that.

The result: **4,300 fewer LUTs** for the whole computer, and synthesis got three times faster too. The sound chip
is still the biggest one on the chart, at 7,640, so it isn't finished; but it was no longer the whole problem.

## Two walls, and one good number

Fitting the rest hit two more walls, both in the tools rather than our design. The open-source place-and-route tool
can't yet place this chip's small "LUT RAMs" (tiny memories built from logic). Claude proved it with a test containing
a single 16-entry memory: it fails. So every small memory has to become a real block RAM or plain flip-flops, which
costs space. With that switched on, the whole machine needs 93% of the logic and 60 of the 56 block RAMs, and the
placer gives up.

But it gave us the answer to the question I cared about most. With the sprites and the second graphics layer left out,
just for the experiment, everything else fits. After routing, it runs at up to **46.3 MHz**. The Mirage 64 needs
25.2. On the real chip, our computer's logic is almost twice as fast as it has to be.

So speed is not the problem. Space is.

## Next time

Making all of it fit: the sprite attributes into a block RAM, the two palette memories merged into one, the video
memory and banked RAM moving out to the SDRAM module where they belong on the real board, and then the SDRAM
controller itself, tested against a simulated copy of the exact chip that's on its way.

(As it turned out, the next morning started somewhere else: on the real board.)

Deep dive: [the roadmap, Phase 11.5](../ROADMAP.md) and the shared multiplier's schedule at the top of
[`rtl/audio/sid.v`](../rtl/audio/sid.v).

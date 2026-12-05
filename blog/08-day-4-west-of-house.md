---
title: "Day 4: West of House — Zork runs"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-04
chapter: 8
phases: "11, lab bench polish, what's next"
summary: "Banked RAM, a Z-machine interpreter we wrote in 6502 assembly, Zork I, II and III, two things I found by playing, and the end of the original plan. What comes next: real hardware, and maybe you."
cover: images/08-zork.png
---

# Day 4: West of House — Zork runs

*The plan, from the very first evening, was BASIC, then our own programs, then Zork. On Friday late morning the
Mirage 64 printed "West of House", on an interpreter we had written ourselves, checked character by character
against a second one. In the afternoon I played, found two things that needed fixing, and then we looked back at
the list and saw that everything on it was done.*

## A computer inside the computer

At 10:25 am I said "let's move to the Zork phase". Before bringing me a plan, Claude checked one fact first: where
the game files could legally come from. In November 2025 Microsoft released the source of Zork I, II and III under
the MIT license, and those repositories include the compiled **story files**. They're in the project now, unchanged,
with their licenses.

A story file isn't a program for any real computer. In 1979 the people who wrote Zork wanted to sell it for a dozen
different home computers, so they invented a computer that doesn't exist, the **Z-machine**, and compiled the game
once, for it. For each real machine they wrote a small **interpreter**: a program that pretends to be a Z-machine.
That's exactly what our lab bench does with the Mirage 64. So this phase would be a simulated computer, running a
6502 program, that simulates another computer.

At 10:26 am Claude put two questions to me, each with its options and a recommendation. The original plan had said
"port Ozmoo (or write our own Z-machine)".

**Who writes the Z-machine interpreter?**

- **Write our own** (Claude's recommendation): a version-3 Z-machine in 6502 assembly, written for the Mirage 64,
  about 6-8 KB. The biggest teaching piece yet, no license entanglement. Takes longer.
- **Port Ozmoo:** the mature open-source interpreter (C64, X16, MEGA65...), with versions 3 to 8, but GPL-2.0 and
  built around other machines' I/O. We'd adapt it rather than understand every part.

**Where does the story file live while Zork runs?** It's about 90 KB, bigger than the whole 64K memory.

- **Banked RAM** (Claude's recommendation): new hardware, extra memory seen through an 8 KB window. Fast, because the
  CPU reads story bytes directly, and useful for every big program later.
- **Video memory:** no new hardware, it works today, but every story byte costs several trips through the video
  chip's port: slower.
- **Paged from the SD card:** like Zork on a real C64 with its floppy disk, keeping the most used parts in RAM.
  Authentic, the most complex, the slowest.

I took both recommendations: **our own Z-machine**, in **banked RAM**.

## More memory than a 6502 can see

A 6502 has 16 address wires, so it can see 65,536 addresses and no more. Zork I's 87 KB doesn't fit. The classic answer is
**banked memory**: a range of addresses becomes a window, and a register says what the window shows. The Commodore
128 and the Commander X16 work this way.

Ours is an 8 KB window at `$A000-$BFFF`, under the BASIC ROM (Zork doesn't need BASIC), and a register at `$D605`
that picks one of 255 banks: nearly 2 MB. In the hardware it's a handful of gates in the address decoder:

`rtl/glue/addr_decoder.v`
```verilog
    wire in_window  = (addr[15:13] == 3'b101);                 // $A000-$BFFF
    wire bank_sel   = (ram_bank != 8'd0);
    wire sel_basic  = in_window & ~basic_off;
    wire sel_banked = in_window & basic_off & bank_sel;       // reads: the banked RAM
    ...
    assign ram_we    = bus_write & ~sel_io & ~(in_window & bank_sel);
    assign banked_we = bus_write & in_window & bank_sel;
```

On the real board this memory will live in the SDRAM module, next to the video memory.

## Two interpreters must agree

The interpreter is about 3,000 lines of 6502 assembly, 5.9 KB of code. It loads the story into banks 1 to 16 and
keeps a pristine copy of the game's changing memory for RESTART. It unpacks Infocom's text (three letters squeezed
into every two bytes), walks the tree of objects (rooms, the lamp, you), wraps words at the screen edge, draws the
status line on the top row, and saves and restores games on the SD card.

How do you test something like that? Zork runs thousands of instructions for every command you type, and a wrong flag
in one of them might only show up forty moves later. Claude's answer was **differential testing**: write the same
thing twice, in very different ways, and compare. Alongside the 6502 version it wrote a reference Z-machine in about
550 lines of plain C++. `make test-zork` types the same commands into both (mailbox, leaflet, window, lamp, trap
door, SAVE, RESTORE and more), with the same random seed, and compares the two transcripts character by character.

At 10:56 am a progress note: banked RAM done, the interpreter written and assembling, the reference playing Zork I
correctly on its own, the first full comparison running.

At 11:07 am Phase 11 was committed. All three games passed: 4,451 + 1,597 + 2,868 characters, identical.

![Zork I on the Mirage 64](images/08-zork.png)

*Zork I on the Mirage 64: the status line on top, and `$verify` checking the story file against its checksum.
`xyzzy` gets the answer it always got.*

One line in Claude's report: the 6502 version matched the reference on its very first run.
That wasn't luck. Before running anything, it had read through the code and fixed six bugs: an operand read into the
wrong slot, an instruction at the wrong place in a jump table, a text character taking the wrong bits, mixed-up shifts
in the random number generator, a word wrap that could call itself forever, and a checksum that summed the wrong copy
of memory. The lesson says it plainly: having to explain every line to a reference is what made the read-through
careful. The only failure in that first run was in the test itself: this release of Zork I spells the command
`$verify`, not `verify`.

It was just as clear about what the test didn't cover. The test types over the serial port with the [MORE] pause
switched off, so playing with the keyboard in the lab bench window, and the pause itself, still needed a try by
hand. That was my job.

## Things I found by playing

At 12:35 pm I asked for a push, and reported a bug: double-click a folder like ZORK in the SD card panel, and the
screen flashed wildly. It looked like an endless loop.

It was one. Each frame, the user interface hands its requests to the simulator. Every other one-shot request (typed
text, pokes, steps) was cleared after being handed over, but the SD panel's never were, so every SD request was sent
again, about 60 times a second. My double-click went into `/ZORK`, then tried `/ZORK/ZORK`, which doesn't exist, fell
back to `/`, went into `/ZORK` again, and so on. Claude pointed out it was worse than it looked: "Add from PC" would
have rewritten its file over and over, and "New card" would have kept erasing the card. It checked the fix with
screenshots of the real app running offscreen, and said plainly that it hadn't rebuilt the old code to watch it
flash: the loop came from reading the code. At 12:41 pm: "Works now."

Then I ran BALLS and couldn't stop it. The cursor was still active and I could type, but the balls kept dancing.
(Answer: run it again; it's an on/off switch, living on interrupts beside BASIC.) And `RUN "GAMES"` gave an error,
because GAMES is a folder: `RUN "GAMES/PATROL"` is the way.

The bigger one came at 12:49 pm. In the Computer view, with just the screen in front of me and no gamepads plugged
in, I wanted to play MIRAGE PATROL and had no idea which key did what. There needed to be some kind of guide. Claude
came back with five ideas, from simplest to smartest, and noted that I had been stuck at exactly the point a
newcomer would be. At 3:33 pm I picked three of them, and the commit landed at 3:40 pm:

- a **Keys: typing / gamepad 1 (F9)** button in the Computer view's top bar, so you always know what your keys do;
- **pad 1 drawn beside the picture**, each button labelled with its key, lighting up as the chip reads it;
- **it switches by itself**: when a program starts reading the gamepad chip, the keyboard becomes pad 1, and when
  you're back in BASIC, it types again.

![The Computer view with pad 1 beside MIRAGE PATROL](images/08-computer-view-pad.png)

*The Computer view: MIRAGE PATROL's title screen, and pad 1 on the left with each button's key.*

Claude found one more bug while building it: if the mode switched while a key was held, its release went to the
wrong place. With the automatic switch that would have happened every time: you press Enter on
`RUN "GAMES/PATROL"`, and the game starts before you let go. Now a key always goes up where it went down.

## The end of the original plan

At 6:22 pm I asked for a review: we seemed almost feature complete for what we originally set out to do. Was
anything left? Claude's answer started: "Short answer: everything on the original list is done." Color bars, a 6502,
BASIC, a screen and keyboard, a live schematic, a browser version, a disk, sound, graphics, sprites, gamepads, a game,
and Zork I, II and III on our own Z-machine. Thirteen test suites, a lesson for every phase. All of it between a
Tuesday evening and a Friday afternoon.

I want to be clear about how that happened, because it's the point of this blog. Claude wrote the Verilog, the C++ and the 6502
assembly, and the tests, and explained every step as we went. I brought
the dream and the decisions: what to build, how it should feel, which option to take, the questions about speed and
sound, and the bugs I found by using it. Neither of us would have got here alone in four days.

## What's next: the real thing

The Mirage 64 was always meant to leave the screen. The target is a **Tang Primer 25K** FPGA board, and the parts
were ordered on Wednesday evening: an SDRAM module for the video memory and the banked RAM, a PMOD kit with an HDMI
socket and a TF card slot, and a gamepad module with two wired controllers. As of Friday morning the board itself is
here; the SD card and HDMI modules haven't arrived yet. The roadmap's goal for Phase 12 is simple to say: a real
monitor and a real keyboard first, then the same computer running Zork on them.

A lot can be done before they arrive. From Claude's review, the "board readiness" work:

- **Place and route, with timing.** So far we only check that the design fits the FPGA. This tells us whether it
  really runs at 25 MHz on that chip.
- **An SDRAM controller.** In the simulation, video memory answers instantly. Real SDRAM has delays and refresh
  cycles, and the video chip must never miss a line. Claude called it the riskiest piece of the hardware phase. It can
  be written now, against a simulated copy of the exact memory chip on the module, with the existing video test
  showing whether the picture is still pixel-perfect.
- **The HDMI encoder,** checked in simulation by decoding its output back into a picture.
- **A hardware debug module,** so the same debugger panels from the lab bench can talk to the real board.

And one more thing. This started as a learning project, and I want to put it online for everyone to see. It will
be open source. Maybe people will join and make games for it. The machine has a disk with a documented DOS, the
standard `.PRG` format that the free cc65 assembler produces, sound, layers, 64 sprites and two gamepads, and
MIRAGE PATROL's source is there as an example. If you'd like to write a game for a computer that, for now, exists
only as a mirage on the screen, you're welcome.

## Try it yourself

```sh
make run
```

`RUN "ZORK"`, then 1, 2 or 3. Try `open mailbox`, `read leaflet`, `north`... and don't go into the dark without the
lamp. `quit`, then `y`, goes back to BASIC.

## Next time

That same evening: a look back, the start of this blog, and the first time we ask the real chip's tools whether our
computer even fits.

Deep dive: [Lesson 11: Zork](../docs/lessons/phase-11-zork.md) ·
[Lesson 10d: gamepads (the Computer view's pad)](../docs/lessons/phase-10d-gamepads-game.md) ·
[ROADMAP: Phase 12](../ROADMAP.md)

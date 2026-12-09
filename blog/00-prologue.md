---
title: "Prologue: What we set out to build"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-01
chapter: 0
phases: "the idea and the plan"
summary: "A hobbyist with a folder of unfinished FPGA experiments decides to build a 6502 computer in software, with Claude as the partner. The first conversation, the one rule, and the plan."
cover: images/00-zork.png
---

# How I Used Claude to Build a Retro 64K Computer

## Prologue: What we set out to build

*On a Tuesday evening in December 2026, at 8:24 pm, I typed one line into Claude Code: "virtual computer is what we
are going to build." Less than forty minutes later we had a name, a step-by-step plan and one rule we would never
break. This series is the true story of what came next: the Mirage 64, a 6502 computer I designed together with
Claude, written in the same language real chips are written in, and running, for now, only inside my PC.*

![Zork I running on the Mirage 64](images/00-zork.png)

*Where this is going: Zork I, played on the Mirage 64's own screen. The picture is from day 4; this post is about the
forty minutes before the first line of code.*

## The computer I never finished

I'd tried this before, with real hardware: inexpensive FPGA boards from Sipeed, a Tang Nano 9K, a Nano 20K and a
Tang Primer 25K. An **FPGA** is a chip full of uncommitted logic that becomes whatever circuit you load into it;
people have built whole Commodore 64s on these little boards.

My version got this far: a 6502 core running a few lines of assembly, and a VGA output I breadboarded myself, with a
home-made resistor network turning digital color values into voltages. I saw color bars on a real monitor. The next
steps were clear in my head. Give it the memory space of a 64K computer. Put BASIC in ROM and see the prompt on that
monitor. Then map out a whole 6502 computer of my own, and in the end get the Zork interpreter running on it and play
Zork. "That was the final destination." It stayed a folder of unfinished experiments.

## Not an emulator, not an operating system

This time I wanted to do it all in software, without opening up my lab. But not as an x86 emulator with an operating
system written for it: that's a fine hobby, but the hardware is somebody else's. What I told Claude was: "I want to
actually build the hardware itself", in software, so that the same design could one day go onto an FPGA board. Is
there a 6502 we could put on a schematic, run code on, hook up to a simulated monitor, and *see something*? Has anyone
tried?

## The first conversation

Claude's first answer wasn't code. It asked what "virtual computer" meant to me: a CPU simulated from logic gates up,
an emulator for an invented instruction set, a model of real electronics? After I explained, it came back with a
survey that began "Yes, people have done this, and the tools exist", and sorted every option by one question: "how
low-level the 'hardware' should be. Each lower level makes the design more real and the simulation slower."

Level 1 was the transistor-by-transistor simulations of the real 6502 chip (Visual 6502 and its relatives):
wonderful for learning, far too slow to drive a video signal. Level 2 was drawing schematics in tools like Digital or
Logisim-evolution. And so on up.

I answered that we were "somewhere in the neighborhood of level 3". We didn't need transistors: there are 6502 cores
written in Verilog that run 6502 code just fine. **Verilog** is a language for describing circuits. You write what
the wires and flip-flops do, and a tool either turns it into a configuration for a real chip or simulates it. What I
wanted was my own 64K computer, with my own memory map, video memory and sound chip. Not a Commodore 64. BASIC first,
then our own programs, then Zork I, II and III. "Pretty ambitious, but I think we can get there."

Three minutes later Claude had written the plan into a file, `ROADMAP.md`, and told me something I hadn't known: every
piece I needed was now freely licensed. Microsoft had released its 6502 BASIC under the MIT license in September 2025,
and the Zork I, II and III source code in November 2025.

Then I added what mattered most to me. **This had to be a teaching project**: explain every phase in detail "so I can
learn from it", rather than dump code and move on. The video didn't have to be VGA, as long as we could see a picture.
The sound had to come from a real sound chip design. And the machine needed a name: "you come up with a name".

Claude's answer on video was to generate real VGA timing carrying a retro-resolution picture: separate wires for "new
line", "new frame" and the red, green and blue levels, which a simulated monitor can decode in a few dozen lines of
C++. Composite video, what the C64 actually produced, hides the color in a 3.58 MHz wave riding on the signal;
showing that in software takes real signal processing, so it became an optional "later". For sound, the roadmap's
leading idea was a chip compatible with the C64's famous SID, sitting at the same address. And the name became
**Mirage 64**: "a 64K machine that, for now, exists only as a mirage on the screen, until we put it on an FPGA one
day."

At 9:02 pm I wrote back: "Yes, this is the perfect plan."

## How we work together

That evening set the pattern for everything in this series. I bring the dream, the decisions and the taste: what the
machine should be, how it should feel, which way to go at each fork. Claude researches, lays out the options with a
recommendation, writes most of the Verilog, the C++ and the 6502 code, writes the tests, and explains each step. I run
everything on my own machine (Windows, with Linux inside WSL), poke at it, and come back with questions and bugs. We
debug together.

Every finished phase gets a git commit and a lesson in [`docs/lessons/`](../docs/lessons/), written for me first. If
you want the deep technical version of any chapter, it's there.

## The one rule: only through the pins

The heart of the plan is a rule Claude put at the top of the roadmap: the computer is real, synthesizable Verilog,
and the simulator around it, which we call **the lab bench**, may talk to it **only through its pins**, the way real
lab equipment would.

```text
┌────────── the computer: synthesizable Verilog (one day, an FPGA) ──────────┐
│                                                                            │
│  6502 CPU       64K RAM      BASIC ROM     kernel ROM                      │
│      │             │             │              │     address + data bus   │
│ ═════╪═════════════╪═════════════╪══════════════╪═════════════╤══════════  │
│      │             │             │              │             │            │
│    video        serial       keyboard         sound        SD card         │
│    chip          port       controller        chip          (SPI)          │
│                                                                            │
└────────────────────────────────────────────────────────────────────────────┘
          ▲▼  only through the pins: VGA (red/green/blue + syncs), serial,
              keyboard, audio, SPI, LEDs, clock, reset
┌───────── the lab bench: C++, in a desktop window or a browser tab ─────────┐
│                                                                            │
│  virtual VGA     serial       your PC's      virtual       virtual SD card │
│  monitor         terminal     keyboard       speaker       (an image file) │
│                                                                            │
│  + debugger panels that may look at any wire inside (read-only)            │
│                                                                            │
└────────────────────────────────────────────────────────────────────────────┘
```

The virtual monitor never peeks into video memory: it watches the sync and color pins, exactly as a real monitor
would. The virtual SD card speaks the SD protocol bit by bit. The debugger is the one exception, and only for
*looking*, like clipping a probe onto a board.

Why so strict? Because then every part of the computer is real. A tool called **Verilator** turns the Verilog into a
C++ program that computes the whole circuit one clock tick at a time; the lab bench wraps it in a window (or, through
WebAssembly, a browser tab). To move to a real board, we add a thin wrapper (a clock generator, a pin list) and
nothing else changes.

## The plan

The draft hardware: Arlet Ottens' open-source 6502 core, 64K of RAM with the BASIC and kernel ROMs laid over it as
on the C64, and one master clock of 25.175 MHz (the standard VGA pixel clock). The phases, as Claude laid them out
that night:

| Phase | Goal | You'll see |
|---|---|---|
| 0 | Tools, folders, a Makefile | An empty window |
| 1 | A virtual VGA monitor, using my old VGA Verilog | Color bars, in a window and a browser tab |
| 2 | The 6502 + 64K of memory + ROM, a debugger panel | The standard 6502 test suite passes |
| 3 | A serial port + a small machine-code monitor | The 6502 answers over serial |
| 4 | **Microsoft BASIC** | `PRINT "HELLO"` works |
| 5 | Color text video | `READY.` on the virtual screen |
| 6 | Keyboard + screen editor | Type programs straight into the computer |
| 7 | The full browser version | It boots to BASIC in a browser |
| 8 | SD card, `LOAD`/`SAVE` | Programs survive a reset |
| 9 | Our own sound chip | It plays a tune |
| 10 | Timers, interrupts, graphics | A small game or demo |
| 11 | **Zork I, II, III** | "West of House…" |
| 12 | Onto the real FPGA | The same computer on a real monitor |

The milestones I cared about were the ones from my old plan: **color bars**, then **BASIC**, then **our own programs**,
then **Zork**. And one big risk:
speed. A real VGA signal means simulating about 25 million clock ticks for every second of the computer's life, and
nobody knew yet whether a PC could keep up. That was the first thing to measure.

## An open-ended story

The plan grew as we went: a debugger phase nobody had planned, a live schematic, a serial link to the PC, Phase 10
split into four parts, speed passes. Decisions changed as we learned: a USB keyboard instead of PS/2, a video chip with its own 128 KB of memory, and in the end a Z-machine (the
program that runs Zork's story files) written from scratch instead of a port of an existing one. I'll tell those turns
as they come.

Real hardware is still ahead: the board is chosen, the parts are ordered, and Phase 12 is waiting for them. Until
then, the Mirage 64 lives on the screen. This series follows it day by day, and it has no last chapter yet.

*(Written on day 4. The board came to life on day 5: chapter 10.)*

## Next time

Day 1, that same Tuesday night: an empty window, a blinking virtual LED, and the first color bars on a monitor that
exists only in software.

Deep dive: [the roadmap](../ROADMAP.md) (the plan and every design decision since) and
[Lesson 0: the workbench](../docs/lessons/phase-00-workbench.md).

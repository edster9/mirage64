---
title: "Prologue: What if the Commodore 64 had kept going?"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-01
chapter: 0
phases: "the history, the idea and the plan"
summary: "Commodore's 8-bit line ended with a cancelled prototype in 1991 and a bankruptcy in 1994. What if it had kept going? A hobbyist and Claude set out to build their own 6502 computer, and it became an answer: the Mirage 64. The history, the first conversation, the one rule, and the plan."
cover: images/00-zork.png
---

# How I Used Claude to Build a Retro 64K Computer

## Prologue: What if the Commodore 64 had kept going?

*Let me take you back in time first. In 1982 Commodore put a 6502-family CPU, 64 KB of memory, a video chip with
sprites and a sound chip that could almost sing into one keyboard-shaped box, and by most counts sold more of it than
of any other single computer model ever made. Then, a few years later, its line stopped growing, and in 1994 it
stopped altogether. This series is the true story of how I built, together with Claude, the machine that could have
come next: the Mirage 64.*

![Zork I running on the Mirage 64](images/00-zork.png)

*Where this is going: Zork I, played on the Mirage 64's own screen. The picture is from day 4.*

## Back to 1982

In January 1982 Commodore showed a new computer at the Consumer Electronics Show in Las Vegas, and in August it went
on sale for $595: the **Commodore 64**. Inside were a 6510 CPU (a 6502 with a small built-in port for switching
memory around) running at about 1 MHz, 64 KB of RAM, the **VIC-II** video chip (320 x 200 pixels, 16 fixed colors,
eight sprites, and a raster interrupt), and the **SID**, a three-voice synthesizer on a chip that musicians still
write for today. It switched on straight into BASIC: `READY.` and a blinking cursor. Independent estimates put the
number sold between 12.5 and 17 million, and it was made until April 1994.

The video chip shared the computer's 64 KB and could see only 16 KB of it at a time. Every trick a C64 game pulled,
from smooth scrolling to splitting the screen with raster interrupts, was squeezed out of those limits, by
programmers who knew every cycle of the machine.

## What came after, and what never did

**1985: the Commodore 128.** Shown at CES in January 1985, for about $300. Twice the memory, an 8502 CPU that could
run at 2 MHz, a Z80 for CP/M, and a complete C64 inside. It shows both where the 8-bit line was going and where it
hurt: the VIC-II could only work at 1 MHz, so in the faster mode the 40-column screen turned to garbage. Commodore's
answer was a second video chip, the VDC, with **16 KB of video memory of its own**, for an 80-column screen. About
2.5 million were sold before it was discontinued in 1989.

**The Amiga.** By then Commodore's spotlight had moved to the Amiga, its 16/32-bit machine from 1985, and the 8-bit
line got less of the company's attention every year.

**1990-1991: the Commodore 65.** One more 8-bit machine got as far as working prototypes: the **C65**, also called the
C64DX, meant as the C64's successor. A 4510 CPU (a descendant of the 6502) at 3.54 MHz, 128 KB of RAM, a built-in
3.5-inch floppy drive, two SIDs for stereo, BASIC 10, and the **VIC-III** video chip: up to 1280 x 400 pixels, and
**256 colors at once from a palette of 4,096**. It even had a DMA chip, the DMAgic, that could copy, fill and mix
blocks of memory without the CPU: a **blitter**. Commodore's chairman, Irving Gould, cancelled it in 1991. When
Commodore went bankrupt in April 1994 and everything was sold off, somewhere between 50 and 2,000 prototypes ended
up on the open market. Today a working one sells for tens of thousands of dollars.

That's where the history ends. As far as we could find, nothing after the C65 ever got past ideas. The Amiga's own
line ended the same way: its next chipset, AAA, was shelved, and the 3D one planned after it, Hombre, died on paper
with the company.

## What if it had kept going?

Picture Commodore's 8-bit line carrying on past 1991. It would have kept its soul: a 6502 at heart, BASIC the moment
you switch it on, the SID, joysticks, the chips' registers at `$D000`. And it would have kept growing the way the C128
and the C65 had begun to: a faster CPU, a video chip with memory of its own, more colors, a chip that draws while the
CPU thinks, more memory reached through banks.

That machine is the Mirage 64:

| | Commodore 64 (1982) | Commodore 128 (1985) | Commodore 65 (1991, cancelled) | Mirage 64 |
|---|---|---|---|---|
| CPU | 6510, about 1 MHz | 8502, 1 or 2 MHz (+ a Z80) | 4510, 3.54 MHz | 6502, 3.15 MHz at power-on, up to 25 MHz |
| Memory | 64 KB | 128 KB | 128 KB | 64 KB + 2 MB in banks |
| Video memory | shared with the CPU; sees 16 KB at a time | shared for the 40-column screen; 16 KB of the VDC's own for 80 columns | shared with the CPU | **128 KB of its own** |
| Colors | 16, fixed | 16 | 256 from 4,096 | 256 from 4,096 |
| Drawing help | none | the VDC copies and fills blocks | the DMAgic blitter | a blitter (lines, shapes, scaled copies) and a math unit |
| Sound | SID | SID | two SIDs | a SID-compatible chip, plus sampled sound and speech |
| What became of it | 12.5 to 17 million sold | about 2.5 million sold | a few prototypes | runs on a real FPGA board |

The Mirage 64 isn't a C64 copy, and it doesn't try to run C64 programs as they are. It's what a later chapter of the
same family could have looked like: the same kind of machine, a few steps further on.

I didn't put it in those words on the first evening. I only knew I wanted my own 64K computer, and the decisions came
one at a time. But they kept pointing the same way. On day 9, when I could have given the video chip megabytes of
memory, I said no: "A computer in the 80s might have had a 128 kilobyte video buffer somehow added to it, but it's
not like they would have had megabytes." And I knew where we bend history: "The only thing we're really cheating here
is that we took it to 25 megahertz." On 11 December, after day 9, I asked for the whole story to be told the way this
prologue tells it, at the same time as its big sibling got its own: the **Mirage 2000**, a 32-bit machine in the spirit of the Amiga
that would have come after AAA and Hombre.

## Back to December 2026

On a Tuesday evening in December 2026, at 8:24 pm, I typed one line into Claude Code: "virtual computer is what we
are going to build." Less than forty minutes later we had a name, a step-by-step plan and one rule we would never
break. What came next was the Mirage 64: a 6502 computer I designed together with Claude, written in the same
language real chips are written in, and running, at first, only inside my PC.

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

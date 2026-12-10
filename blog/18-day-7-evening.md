---
title: "Day 7, evening: A math unit, a graphics BASIC, and Gowin's own tools"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-08
chapter: 18
phases: "16: the core engine and the graphics BASIC, version 1; 16a: the math unit; 16b: the graphics BASIC on the board, and Gowin's own tools"
summary: "One evening, first away from home and then at the desk: a plan for how games will be made, a math chip at $D300, nine new BASIC commands tested on the board, and a first try of the FPGA maker's own tools, chasing a kind of memory our chip turned out not to have."
cover: images/18-graphics-basic.png
---

# Day 7, evening: A math unit, a graphics BASIC, and Gowin's own tools

*I was still out when the afternoon's work was done, so I asked: "OK, anything else we can work on until I get
home later today?" By the end of the night the Mirage 64 had a new chip, BASIC had learned nine new words, and I
had found a license key in my spam folder that sent us on a short trip away from the open-source tools. We came
back from it the same night. Or so we thought.*

![The graphics BASIC in the simulator: a short BASIC program listed on the blue text screen, and behind it a fan of colored lines, a set of rings and a filled rectangle drawn by it](images/18-graphics-basic.png)

*Eight lines of BASIC with the new commands, typed and RUN in the simulator: the text layer sits on top of the
picture they draw.*

## How will games be made?

Claude used the wait for one more HDMI sound test (MIRAGE PATROL's music, 144,000 samples through our encoder and
back, all unchanged) and a proposal for the next phase: a graphics BASIC, with commands like `LINE` and `CIRCLE`,
in the spirit of the C64's Simons' BASIC cartridge.

The proposal raised a question I had to ask. BASIC's own ROM is full, so the new commands have to live in RAM, and
that takes about 7 KB away from BASIC programs. What does that do to us? Claude's answer: assembly programs aren't
affected at all, because they take over the whole machine as they do today. BASIC keeps about 31.7 KB while the
extension is loaded, and all 38.6 KB without it. Fine with me.

Then I said what had been on my mind for a while. BASIC goes a long way, but it's not the final answer, and
assembly is where the power is. I want "to make game development easy for people to harness pure assembly power,
but yet be able to code in a visual way", big enough one day for something the size of Ultima IV. I asked for
honest feedback before we went on.

Claude pointed out that the 1980s had already solved "too little room for code": a small, fast engine in
assembly, and the game as data and scripts, several times denser than 6502 code. Infocom's Z-machine, which we
run for Zork, is exactly that. It listed projects to build on (Prog8, llvm-mos, NESmaker), and warned that kits
for one kind of game had worked, while "one visual language for every game" mostly hadn't.

I checked I had understood it with an analogy: "Kind of similar to Python, which does not run extremely fast, but
its base libraries are all written in highly optimized C++ code." Yes, that was the idea. So the graphics BASIC
became the first user of a **core engine**: hand-tuned 6502 routines behind one fixed table of entry points at
`$8000`, which assembly programs, and later compilers and script languages, can call too. By 5:14 pm the first
version was in: `INIT`, `CLS`, `PLOT`, `LINE`, `BOX`, `FILL`, `CIRCLE`, 4.3 KB. Its test draws hundreds of random
shapes, on, across and far off the screen, and compares all 76,800 pixels with a model written in C++.

## A math unit

On the way home I asked something I'd been wondering about: how much room is really left on the FPGA for more
chips, a blitter or a math processor that could work alongside the 6502? The numbers weren't generous. Logic was
about two thirds used, and 55 of the 56 block RAMs (the FPGA's little built-in memories) were taken. And I answered half
of it myself: "Let's be realistic about the hardware we are building right now. This is supposed to be a 64K 6502
retro gaming engine. We are not aiming to be Amiga level or PS1 console level performance. We are on the wrong
hardware if we are aiming for these things." A bigger machine can come later, on a bigger board. But a math unit
was small, and SPIN3D had shown that in busy scenes the 3D math was the biggest share of its time. Build it first.

The **math unit** sits at `$D300`. The 6502 writes two numbers, then a mode: multiply, divide, signed or not, or
*multiply-accumulate*, which adds each product to a running total, the core of turning a 3D point. It works one
bit per clock, 17 clocks for an answer, in about 440 logic cells. Read the result too early and the CPU is simply
held until it's ready. The FPGA's own hardware multipliers would answer in 2 clocks, but the open-source placer
couldn't place them ("unable to find legal placement"). Off, for now.

I got home, the board was flashed with the new build, and both 3D demos ran. Then the measurement, which
Claude reported straight: with the math unit, SPIN3DM (SPIN3D rewritten to use it) is **5 to 11% faster**. Sixteen
cubes went from 45 to 50 frames per second, and the math's share of the time from 65% to 53%. Why not more? The
rotation got twice as fast, but it was only a third of the math, and the 6502 still has to feed the unit eight
writes for every product. A real jump would need a chip that takes a point and gives back the turned point, a
geometry engine like the PlayStation's: a job for the bigger machine. What stays useful here are the divides,
from about 300 cycles to about 40.

## Nine new words

At 7:05 pm the graphics BASIC, version 1, was done. The hard part was teaching Microsoft's 1977 BASIC to accept
words it has never heard of. Its keywords live in one table in ROM, each stored as one byte. Claude added an
*escape* keyword whose name can't be typed, so a new command is stored as the escape plus its number, and four
**hooks** in RAM, which BASIC calls when a line is typed in, listed, run, or when a function like `PAD(1)` shows
up in an expression. It all cost 94 bytes of BASIC's ROM, which leaves 83. From the top of the new file:

`sw/engine/gbasic.s`
```
;     RUN "GBASIC"           installs it (BASIC keeps ~31,500 bytes for programs)
;
;     GRAPHICS 1             the 320 x 240 picture on (256 colors), behind the text
;     GRAPHICS 0             off again
;     CLS [c]                the whole picture in color c (0: see-through)
;     COLOR c                the color for what follows
;     PLOT x,y[,c]           a point
;     LINE x1,y1,x2,y2[,c]   a line
;     BOX x1,y1,x2,y2[,c]    a rectangle
;     FILL x1,y1,x2,y2[,c]   a filled rectangle
;     CIRCLE x,y,r[,c]       a circle (radius up to 255)
;     PAD(n)                 pad n's buttons (1 = pressed; see PAD1 in mirage64.inc)
```

The test types 43 lines into BASIC, checks that `LIST` gives back every character exactly, runs 40 random drawing
statements and compares the picture pixel by pixel with the engine's model. Plain BASIC still passed all its old
tests.

While that ran I asked about something I'd loved on the C64: the graphics characters printed on its keys, the
boxes, borders and half circles that made text-only games look like pictures. Did that cost a lot? Not much, as it
turned out: our font already is the IBM PC's character set, with single and double line boxes, blocks and shades.
What's missing is a comfortable way to type them. It went into the plan: a graphics key, a fix so `LIST` shows
those characters inside quotes, and a `FONT` command to load our own designs.

![The Mirage 64's text screen: a four-line BASIC program that prints a double-line box around the words MIRAGE 64 BASIC, then a row of the font's block, shade and line-drawing characters](images/18-box-characters.png)

*The box characters are already in the font; only the keys to type them are missing.*

At about 8 pm I was at the board, with Claude typing on it over the serial link. I typed `PRINT PAD(1)` while
holding buttons: always 0. So I tried `PAD(2)`, since my pad is plugged into the second port: 8192 for Circle, 4096
for Triangle. The test drawing came up on the monitor, and `GRAPHICS 0` cleared it. One bug: installing GBASIC
from the machine-code monitor looped, because it called BASIC's `CLR`, which also resets the CPU's stack. Gone.

I also ran SPIN3DM again and noticed something: "the solid shapes are showing the defect...
especially the single cube." Claude added a P key to freeze the spin so I could look closely, and found its own
mistake: the divide routine read the remainder *after* writing the mode register, and writing the mode clears the
result. The fix reads it first:

`sw/demos/spin3d.s`
```
        lda MATH_R2             ; the remainder: read it BEFORE writing MODE (that clears RESULT)
        pha
        lda #0                  ; (multiplies again, A's high byte 0)
        sta MATH_MODE
        sta MATH_A_HI
        pla
        rts
```

## A license key in the spam folder

Back at 7:24 pm I had asked where all 55 block RAMs went, and then about the chip's other kinds of memory: I
remembered from research long ago that not everything had to be a block RAM. Claude's inventory listed **shadow
SRAM**: small memories built out of the logic cells themselves (Gowin's name for distributed RAM). Moving our small
memories there would free block RAMs for a blitter.

That conversation sent me to my mailbox. The day before, I had applied to Gowin, the FPGA's maker, for an
education license for their own design tools, and heard nothing. "It looks like on that same day, Gowin did send us
a license key for the educational license, but it went into my spam folder." The good hobby projects I've seen tend
to use the manufacturer's own tools. Leaving open source would be a real trade, but first I wanted to know if Claude
could drive Gowin's tools without me clicking through the IDE.

It could. The tools run on Windows but have a command-line shell, and Claude ran it from Linux (WSL) on a copy of
our sources. The first result was striking: the same design in **54% of the logic, where the open-source tools
needed 69%**.

On the board it wasn't perfect at first. "The background color used to be a nice bright blue, and now it's a light
green, and the font color changed." And the keyboard was dead. Two causes, both found: Gowin's tools had laid out
our palette's odd 13-bit memory in a way that scrambled the color bits between writing and reading (its copy now
uses 16 bits), and the USB keyboard controller's little ROM image hadn't been copied, so Gowin's tools warned, then
swept the empty ROM away. At 8:55 pm: "Okay, right now the color is good. Maze 3D runs, Spin 3D, and 3DM both run."
Final numbers: 61% of the logic and 54 of 56 block RAMs. Gowin's checks had found one more thing, about our clock,
that I'll come back to tomorrow.

## No shadow RAM on this chip

Then the real test: move one small memory into shadow SRAM. Gowin's answer was short: "Not support distributed RAM
in current device." Claude's earlier inventory had been wrong, and it said so. A memory marked that way became
plain flip-flops instead: the sprite tables freed 4 block RAMs but cost 2,900 logic cells and filled the chip to
98%. Rejected.

The twist is in the chip's name. Gowin knows two versions of the GW5A-25. Built for the **25B**, the very same design
mapped those memories to shadow SRAM without a warning. But Sipeed says the Primer 25K carries a **25A**, and both
report the same chip ID. On ours, no.

So I asked: "The primary reason to move to the Gowin IDE was to get our shadow RAM into the picture. But if there
isn't any, is there any other reason to use their toolchain?" Claude's view: about 10% less logic and the hardware
multipliers didn't outweigh a licensed Windows tool, for a project anyone should be able to build. Block RAMs could
come back another way, by laying out a few memories better: the sprite tables, the palette's two copies, the serial
buffers.

At 9:25 pm: "I agree. Let's go back to open source and we will keep Gowin as a backup and we will work on reworking
our block RAM. But we're done for tonight." The Gowin build had only been loaded, never flashed, so I unplugged the
board and plugged it back in, and up came the open-source build from flash. `make board-gowin` stayed in the
Makefile, as a second opinion.

## Next time

That decision lasted until the next morning. Day 8 starts with the clock Gowin had questioned, block RAMs won back,
and the same toolchain question once more, this time with a different answer.

Deep dive: the roadmap's [Phase 16a, the math unit](../ROADMAP.md) and Phase 16b, the graphics BASIC on the board and
Gowin's tools; the [graphics BASIC proposal](../docs/proposals/phase-16-graphics-basic.md); the math unit
[`rtl/io/mathu.v`](../rtl/io/mathu.v); the engine [`sw/engine/engine.s`](../sw/engine/engine.s) and the BASIC side
[`sw/engine/gbasic.s`](../sw/engine/gbasic.s); the Gowin build script
[`boards/primer25k/gowin/build.sh`](../boards/primer25k/gowin/build.sh).

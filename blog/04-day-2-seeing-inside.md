---
title: "Day 2: Seeing inside — a live schematic"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-02
chapter: 4
phases: "6b"
summary: "The last hour of Day 2: a schematic of the Mirage 64 drawn from its own Verilog, alive while the machine runs, and a test that keeps it honest."
cover: images/04-schematic.png
---

# Day 2: Seeing inside — a live schematic

*By 9 pm on Wednesday the Mirage 64 had BASIC, a screen and a keyboard. It looked like a computer from the outside.
What I wanted next was to see it from the inside: every chip, every bus, lit up while it runs. Forty minutes after I
asked, it was there, and it can't lie, because it's drawn from the hardware itself.*

## "See what it is that we are actually building"

The wish was older than that evening. At 1:28 pm, while we were talking about the debugger, I told Claude I wanted
all of it: breakpoints, a logic analyzer, and "maybe even one day we can see our schematic", with all the states of
everything. Claude's answer then: a quick first version now (Yosys, our synthesis tool, can draw any single module as a
circuit), and a fuller interactive one later.

At 8:58 pm I asked for the fuller one. The lab bench already had a panel with two tabs, *Mirage 64 board* and *6502
CPU*. I wanted a third: a schematic of the computer. Not of the FPGA. The FPGA is just where it lives. The schematic
should show the circuit we're building: the 6502, the memory, the video chip, the keyboard controller, and everything
still to come. My reason: it would be "the best visual for anyone who is going to run this to see what it is that we
are actually building."

Claude came back with a proposal and an ASCII sketch. Draw it the way schematics of real 8-bit computers look: chips as
boxes with their real signal names, the address and data buses running across the board, connectors at the edges,
future chips as dashed boxes, and the FPGA mentioned only in the title block in the corner, the way a real schematic
notes what it's built on. And make it **live**.

At 9:03 pm I said: "Perfect. Yes, let's do phase 6B now. And we will enhance the schematic as the computer builds
further." The commit landed at 9:39 pm.

![The Mirage 64 schematic, running](images/04-schematic.png)
*The whole machine, running BASIC. CPU on the left, the gold address and data buses across the board, memory below,
I/O above, the planned chips dashed on the right.*

## Reading it

If you've watched Ben Eater's breadboard 6502, this will look familiar. The **address bus** (`A0-A15`, the
CPU saying *which* memory location) and the **data bus** (`D0-D7`, the byte travelling to or from it) run in gold from
the CPU across the whole board. Each chip hangs off them with a short stub labelled with the lines it uses: `A0-A12`
for an 8 KB ROM, just `A0` for the serial port, which has only two registers.

Running, it comes alive:

- a **bright green** wire is a 1 right now, a **dark green** one is a 0, and **blue** wires carry several bits;
- the buses show their current values at their right end;
- chips **glow amber** by how often the CPU uses them. The kernel ROM and RAM blaze. The keyboard controller glows
  faintly even when nobody types, because the kernel keeps asking it "any key?"

Paused, it becomes the best way I know to *watch* a computer think. Stop at a breakpoint, press **Cycle** (one CPU
cycle) again and again, and a gold outline jumps from chip to chip as the address decoder picks who answers: the
kernel ROM while the CPU fetches an instruction, then RAM as it writes, with the write strobe `ram_we` lighting up.

![Paused: RAM is selected and ram_we is lit](images/04-schematic-paused.png)
*Paused on a single bus cycle: the CPU writes `$00` to `$00E1`. RAM has the gold outline and its write strobe is lit.*

## Drawn from the Verilog, checked by a test

This is the part that matters most for learning, I think. A hand-drawn diagram is true on the day it's drawn, and then
it drifts away from the real thing. When you're learning from a picture, you need to trust it. This one can't drift.

At every build, Yosys reads the Verilog and lists every chip on the motherboard, every pin and every wire. The only
hand-written part is a layout file, `rtl/schematic.toml`, that says where each chip sits and what to call it:

`rtl/schematic.toml`
```toml
[chip.keyboard]
title    = "KEYBOARD CTRL"
subtitle = "keyboard · $D200"
range    = "$D200-$D2FF"
pitch    = 8
at = [112, 24]
w = 22
bottom = ["addr", "din", "dout"]
top    = ["key_valid", "key_code", "key_down"]
left   = ["clk", "reset", "en", "we"]
```

A Python script that Claude wrote combines the two. If a chip in the Verilog has no place in the layout, or the layout
names a pin the chip doesn't have, **the build stops** and says what to fix. So what you see on the screen *is* the
hardware, wire for wire.

The address ranges were the one thing a person typed by hand, so the new test, `make test-schematic`, checks those too:
it runs BASIC for 1.5 million CPU cycles and confirms that on *every* cycle, the chip the real address decoder picks is
the chip whose box on the drawing holds that address.

(One tidy-up came first: the clock divider, address decoder and data selector had been loose logic on the motherboard.
A schematic can only draw chips, so each became a small module of its own.)

![The Schematic tab in the lab bench](images/04-schematic-tab.png)
*Its home: the third tab next to Mirage 64 board and 6502 CPU, here as a small overview. Drag it out to read the pins.*

## A surprise between the clocks

The first version of the test found something surprising. Paused right after a CPU step, the address bus sometimes
showed `$D1D1` when the CPU was really reading `$D101`.

At power-on speed the 6502 moves on only one master clock in eight. On the seven in between, its address output is
still *forming*. The hardware never minds, because every chip acts only on the clock where the address is final. But
the paused picture was showing a half-made value. Now, when you pause, the lab bench runs on to the clock where the bus
cycle completes, so every wire shows its final value. Real 6502s have the same idea: the address is only guaranteed
valid at a certain point in each cycle. I learned that from a drawing.

## The rule: every new chip gets its place

My "we will enhance the schematic as the computer builds further" became a rule in the roadmap: **every phase that
adds a chip adds it to the schematic.** The build enforces it. On the first night the board had 12 chips and 5 dashed
boxes (SD card, sound, timers, gamepads, banked RAM). In the days that followed, the dashed boxes turned solid one by
one:

![The SD card's SPI chip on the schematic](images/04-schematic-sd-card.png)
*Day 3: the dashed SD CARD box became a real chip, wired to its socket.*

![The sound chip and the timer](images/04-schematic-sound.png)
*Day 3: the sound chip and the timer arrive, and the timer gets an interrupt line.*

![The IRQ line](images/04-schematic-irq.png)
*Day 3 evening: an IRQ line gathers the interrupts and finally connects the CPU's IRQ pin.*

By Day 4 the board had 19 chips and no dashed boxes left.

## A front page, and lights out

At 9:42 pm I asked Claude to put the project on GitHub, private for now: it will be open source when it's further
along. Claude first wrote a proper README (committed at 9:45 pm): what's inside, a tour of the lab bench, setup from a
fresh clone, and credits for every outside part, from Arlet Ottens' 6502 core to Microsoft BASIC. Then it pushed.
At 9:47 pm I wrote: "OK, we are done for tonight. We will pick up in the morning."

## What a day

Looking back at the git log for Wednesday, 2 December:

| Time | What happened |
|---|---|
| 8:56 am | the 6502 passes Klaus Dormann's functional test |
| 1:43 pm | a full debugger: breakpoints, history, a logic analyzer, waveforms |
| 3:51 pm | a serial console and a machine-language monitor |
| 4:36 pm | Microsoft BASIC boots: `READY.` |
| 6:50 pm | our own video chip puts `READY.` on the screen |
| 7:47 pm | a keyboard and a C64-style screen editor |
| 8:03 pm | the parts for the real board are ordered |
| 9:39 pm | a live schematic, drawn from the Verilog |

In the morning there was a CPU. By a quarter to ten at night there was a computer: one that boots into BASIC on its
own screen, takes my typing, and shows me its insides while it does. I made the calls and asked the questions; Claude
wrote the code, the tests and the lessons, and told me plainly each time something broke. It took both of us.

## Try it yourself

`make run`, then click the **Schematic** tab and drag it out into a big window. Click the monitor and type
`FOR I=1 TO 500:PRINT I:NEXT` and watch the video chip light up. Then, in Tools > Breakpoints, add one at the label
`kbd_getc` (where the kernel checks the keyboard), and when it stops, press **Cycle** a few times and follow the gold
outline. `make test-schematic` runs the checks.

## Next time

Day 3 starts early: the Mirage 64 moves into the browser, gets faster, and gets a disk drive.

Deep dive: [Lesson 6b: the Schematic tab](../docs/lessons/phase-06b-schematic.md)

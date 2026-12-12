---
title: "Day 1: From nothing to color bars"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-01
chapter: 1
phases: "0, 1, a speed fix, 2 (part 1)"
summary: "One evening: a lab bench, a heartbeat LED, a virtual VGA monitor showing color bars, and by 10:26 pm a 6502 running its first program."
cover: images/01-color-bars.png
---

# Day 1: From nothing to color bars

*At 9:02 pm on a Tuesday I told Claude the plan was perfect. Eighty-four minutes later the Mirage 64 had a blinking
LED, a VGA output that a virtual monitor could lock onto, a speed fix, and a real 6502 CPU running a program that says
hello. This is that evening, one commit at a time, and the questions I kept asking in between.*

## A lab bench in a window

"Remember that we're in WSL, so it all has to run there." That was the last thing I said before any code existed.
Three minutes later Claude reported that Phase 0 was built and tested, and gave me three commands to type:

```sh
cd ~/projects/electronics/virtual_computer
source ~/projects/electronics/env.sh
make run
```

What opened was the **lab bench**: our name for everything that is *not* the computer. The clock generator, the
reset button, the LED you look at, later the monitor, keyboard, SD card and speaker. On a real desk that would be lab
equipment clipped onto a circuit board; here it's an ordinary C++ program with a window (SDL2 and Dear ImGui).

The computer itself lives in `rtl/`, written in Verilog. Between the two runs the rule from the prologue, the **pin
boundary**: the lab bench may only touch the computer through its pins, the way a scope probe or a monitor cable would.
It never reaches into memory to draw the screen. So if a picture shows up on the virtual monitor, the Verilog really
made a video signal, and the same Verilog can go onto an FPGA later with only a thin board wrapper around it.

On that first evening the "computer" was the FPGA world's hello world, a blinking LED:

`rtl/system_top.v` (Phase 0)
```verilog
reg [23:0] counter;

always @(posedge clk) begin
    if (reset)
        counter <= 24'd0;
    else
        counter <= counter + 24'd1;
end

assign led = counter[23];
```

A 24-bit counter adds one on every clock tick, and its top bit drives the LED. At the real clock speed of 25.175 MHz,
bit 23 flips about every third of a second, so the LED blinks about 1.5 times a second. A tool called **Verilator**
turns this into a C++ class; the lab bench sets `clk` to 0, then 1, and asks the class to work out what the circuit
does, 25 million times a second if it can. Claude also had Yosys build it for a real Gowin FPGA, to prove it could:
24 flip-flops, 24 adder cells and three pin buffers.

![The Phase 0 lab bench: a heartbeat LED, a clock you can pause or single-step, and a speed meter](images/01-heartbeat.png)

*The whole Phase 0 lab bench, rebuilt from commit `355e93b`. The "?" in the title bar is an em dash that ImGui's
built-in font can't draw.*

## "What is real hardware?"

I ran it at about 9:16 pm and came back with a pile of questions. The speed meter was "dancing around 20 megahertz" and
said 73% of real hardware. Real hardware compared to what? The C64 was a 1 MHz machine, so was this our CPU speed? Why
did the Throttle checkbox do nothing? And should we turn on the GPU?

Each answer came back as a short lesson (Claude later added them to the Phase 0 lesson file as a Q&A). "Real
hardware" is the Mirage 64 built on an FPGA, where a crystal really ticks 25,175,000 times a second, and 20 MHz is not
the CPU speed but the **master clock**. Every part of the machine runs off that one clock and acts only on the ticks it
needs: video on every tick, one pixel each; the CPU on every Nth tick. The C64 did the same with its one crystal. The
key fact for us: simulation cost depends on the master clock, not the CPU speed, so a 4 MHz CPU would cost almost
the same to simulate as a 1 MHz one. Throttle did nothing because it's a speed limit and we were below it. And the GPU
can't help: Verilator's model is single-threaded C++ on one processor core.

At 9:21 pm I said "go ahead and commit and start phase 1". That became the first commit of the project.

## Color bars, the second time around

Color bars are where my old hardware attempt had stopped: a breadboarded VGA output, a homemade resistor
digital-to-analog converter, and bars on a real monitor. The roadmap's Phase 1 was literally called "redo the color
bars". This time there would be no breadboard, and the monitor would be software too.

The interesting part is *how* that software monitor works. A VGA cable has no pixel addresses on it. It carries three
color levels and two pulses: HSYNC means "start a new line", VSYNC means "start a new frame". A monitor knows where a
color belongs only by timing: so many clock ticks after the last line pulse is a certain column.

So Claude built the virtual monitor to see only the cable, sampled once per pixel clock, and to do what a real
monitor's electronics do:

- it measures how long each sync wire stays high and low (the shorter one is the pulse, so it *detects* the polarity
  instead of assuming it),
- it counts the clocks between line pulses (800) and the lines between frame pulses (525), and looks that up in a table
  of known video modes: "640×480 @ 60 Hz". Unknown timing gets **OUT OF RANGE**, no pulses at all gets **NO SIGNAL**,
- it places pixels by counting clocks from the end of each sync pulse, and turns each 4-bit color level into a
  brightness.

It never peeks at the hardware's beam counter. That's the point: like a real monitor, it needs about four frames after
power-on to lock on (the first test screenshots came out black because they only ran three).

On the hardware side, Claude replaced the chain of modules from my old design with the approach real video chips use:
**one beam counter** that everything reads, and a test pattern that answers "what color is pixel (x, y)?". The color
bars hide a lovely trick. Number the eight bars 0 to 7 in binary, and the classic TV order (white, yellow, cyan, green,
magenta, red, blue, black) falls out of three NOT gates:

`rtl/video/test_pattern.v` (Phase 1)
```verilog
wire [17:0] bar_mul  = {8'd0, x} * 18'd205;
wire [2:0]  bar      = bar_mul[16:14];   // 0..7

wire bar_r = ~bar[1];
wire bar_g = ~bar[2];
wire bar_b = ~bar[0];
```

The first two lines are the other trick. Dividing by 80 is expensive in hardware, so it multiplies by 205 and then
divides by 16,384 (205/16,384 is almost exactly 1/80). Dividing by a power of two costs nothing: you just keep the top
bits, which means picking different wires.

![The Phase 1 lab bench: color bars on the virtual VGA monitor, locked at 640x480 at 60 Hz](images/01-color-bars.png)

*Phase 1 (commit `5b46430`): the color bars on the virtual monitor. Under the picture, what the monitor measured on
the cable: 640×480 @ 60 Hz, 31.47 kHz, 59.94 Hz, both sync pulses negative.*

The three board switches picked one of eight test patterns.

![All eight Phase 1 test patterns](images/01-test-patterns.png)

*All eight patterns, saved by the Phase 1 build's own headless screenshot mode: bars, 16-step gradients,
checkerboard, border and cross, the animated pattern, and solid red, green and blue.*

The same evening, the same Verilog and the same panels were compiled to WebAssembly and ran in a browser tab. Claude
also moved the simulation onto its own thread, so drawing the window no longer stole time from the hardware. Phase 1
was committed at 9:33 pm: 20.7 MHz natively (82% of real hardware), 14.4 MHz in WebAssembly (57%). The whole video
system had cost only about 11%.

![Phase 1 in a browser tab: the same color bars and board panel, compiled to WebAssembly](images/01-color-bars-browser.png)

*Phase 1 in a browser tab (commit `5b46430`): the same Verilog, the same virtual monitor and the same board panel,
compiled to WebAssembly.*

## "An SDL app written in C++"

At 9:39 pm I wrote: "I see the color bars running both in web mode and in normal SDL mode." Then I asked how it really
worked. On the FPGA I knew the path: the Verilog drives the pins, the pins go to the VGA connector I'd wired. But where
was the "FPGA engine" in the software?

The answer started with "there's no FPGA engine in the software at all". Verilator compiles the circuit's behavior
into C++ that computes the same results, one step at a time. The pins become plain C++ variables, and the one line
that hands them to the monitor *is* the cable.

I summed it up in my own words: an SDL app in C++, with the Verilog compiled inside it, and a loop that reads its
outputs and simulates a VGA display. Claude said yes, with two corrections. The loop also *drives* the hardware: it's
the crystal and the person flipping switches. And the video signal is made entirely in the Verilog; the C++ only plays
the TV at the other end of the cable.
"If the C++ generated the video, a working picture would prove nothing about your hardware."

## Where does the time go?

Next I wanted to know why my pretty fast computer couldn't reach 25 MHz. Was it WSL?

It wasn't. Claude measured where each simulated tick went (about 42 nanoseconds): mostly Verilator's fixed
bookkeeping, paid twice per tick even when nothing changes; only about 5 ns was our actual circuit. WSL costs almost
nothing, because the hot loop never asks the operating system for anything. Laptop heat matters more: while a big
compile ran in the background, the simulator dropped to 7-11 MHz.

The digging also turned up a real bug in our build. Verilator's own Makefile added `-Os` (optimize for size) *after* our
`-O3`, and with GCC the last flag wins, so the hottest loop in the program was being built for size. Fixing that,
plus link-time optimization, took native speed from 21.5 to about 23 MHz (91%). Claude also tried the things that
didn't help and wrote them down: profile-guided optimization, a different compiler, and Verilator's multithreading,
which made it twice as slow. Committed at 10:09 pm.

## A 6502 joins the board

At 10:11 pm I said: "let's decide on the CPU speed. Maybe we go with 4 megahertz or experiment with different ones.
I'll leave it up to you to find the best optimal CPU speed."

Claude came back with a table of the factors and one argument I hadn't thought of: video alignment. A line is 800
clocks. If the CPU runs at the master clock divided by a power of two, every scanline holds an exact number of CPU
cycles. At 4 MHz (divide by 6) it would be 133.33 per line, and that fraction spoils raster tricks, where code changes
the picture at an exact spot on a line, the kind C64 games and demos rely on. The decision: a **SPEED register** the
6502 can change itself, like the Commodore 128's 2 MHz mode. It powers on at 3.15 MHz, "the closest well-aligned speed
to your 4 MHz", with 6.29, 12.6 and 25.2 MHz one write away.

Then the CPU went in: Arlet Ottens' open-source 6502 core, byte-for-byte unmodified, with 64 KB of RAM, an 8 KB ROM,
and a few registers at `$D600` for 8 green LEDs, the speed and the switches. The first program, built with the cc65
assembler, copies a greeting into RAM and then counts on the LEDs forever:

`sw/rom/main.s` (Phase 2, part 1)
```asm
loop:   lda SWITCHES
        and #%00000011          ; keep SW1..SW0
        sta SPEED               ; 0..3 -> 3.15 / 6.29 / 12.6 / 25.2 MHz
        inc LEDS                ; read LEDS, add 1, write back (read-modify-write)
        jsr delay
        jmp loop
```

It didn't boot the first time. The CPU read its start address as `E0 FF` instead of `00 E0` and jumped to the wrong
place. The bus trace (`mirage64 --trace`, one line per CPU cycle) showed why in seconds: every byte arrived one CPU
cycle early. The memory looked up a new address on every master clock, while the CPU only moved on every 8th. The fix
is a rule worth remembering: a clock enable must apply to everything in that clock domain, memory included. At full
speed the bug was invisible, which is exactly why you test every speed.

At 10:26 pm, Phase 2 part 1 was committed. The 6502 booted from ROM, put "HELLO FROM THE MIRAGE 64!" at `$0200`, and
counted in binary on the LEDs. Flipping SW1 and SW0 made the counting speed up 2, 4 and 8 times, live. The simulator
now ran at about 15-16 MHz (60%), which still gave the CPU about 1.9 MHz of real-time speed, faster than a C64. And the
synthesis check said it would fit a Tang Nano 20K, with 36 of its 46 block RAMs used.

![The Phase 2 lab bench: the board with 8 LEDs, the 6502 CPU registers, and the memory at $0200 holding the greeting](images/01-first-cpu.png)

*Phase 2, part 1 (commit `17ce1dd`): the board panel with the heartbeat and the 8 LEDs counting (`$12` here), the
6502's registers, and the greeting the CPU copied to `$0200`. The color bars are still on the monitor: the video
hardware didn't know about the CPU yet.*

A note on these pictures: nobody took screenshots that evening. While writing this post, Claude rebuilt the three
commits exactly as they were and added only a few lines to each to save the window as an image. The speed numbers in
them are from that rebuild, a few days later.

## Try it yourself

Every commit is still in the history. From a clone with the toolchains installed (see
[Getting started](../docs/GETTING_STARTED.md)), you can step back to that evening:

```sh
source tools/env.sh                           # first: load the toolchains (that old commit has no tools/ folder)
git checkout 5b46430                          # Phase 1: the color bars
git submodule update --init third_party/imgui
make run
```

Use `355e93b` for the heartbeat LED or `17ce1dd` for the first 6502 program. Then `git checkout main` (and
`git submodule update`) to come back.

## Next time

The evening ended with a CPU running one short program. The next morning we put it through the standard 6502 torture
test, 30 million instructions of it, and gave the debugger a disassembler and breakpoints so we could watch it think.

Deep dive: [Lesson 0: The workbench](../docs/lessons/phase-00-workbench.md) ·
[Lesson 1: The virtual monitor](../docs/lessons/phase-01-virtual-monitor.md) ·
[Notes: where does simulation time go?](../docs/lessons/notes-simulation-speed.md) ·
[Lesson 2: The 6502 joins the board](../docs/lessons/phase-02-cpu.md)

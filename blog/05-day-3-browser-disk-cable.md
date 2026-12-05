---
title: "Day 3: Into the browser, faster, and a disk drive"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-03
chapter: 5
phases: "7, performance pass, 8, 8b"
summary: "A Computer view and a browser build, a simulator that got 50% faster from one question, an experiment that lost, and an SD card the PC can reach through the serial cable."
cover: images/05-dir.png
---

# Day 3: Into the browser, faster, and a disk drive

*Thursday started before five in the morning. By lunchtime the Mirage 64 ran in a web browser, the simulator was
half again as fast, a native Windows build had been tried and had lost, and the machine had a FAT32 SD card that
my PC could fill over the serial cable without ever taking the card out. Most of the turns that day started with a
question I asked, and an honest measurement that came back.*

## 4:38 am: "continue to next phase"

Wednesday had ended at 9:47 pm with a live schematic and a "done for tonight". Claude had saved its notes on where
we were, so Thursday began with three words from me at 4:38 am: *continue to next phase*.

Phase 7 was about making the Mirage 64 pleasant to **use**, not just to debug. Until then, everything happened
inside the lab bench: a window full of panels (CPU, logic analyzer, schematic), with the computer's screen as one
of them. Now there would be a **Computer view**: just the Mirage 64's screen, as big as fits, with my keyboard
always going to the Mirage. A thin bar on top: Reset, Paste, Open, Examples, Save program, Full screen.

Getting programs in and out came with it. Drop a `.bas` file on the window and it gets typed in for you. Drop a
`.prg` (the Commodore format: two bytes of load address, then machine code) and it goes straight into memory.
*Save program* catches a `LIST` and saves it as a file. The example `hello_mc.prg`, assembled from 6502 assembly
with `make examples`, was the first small step towards writing our own apps.

![hello_mc.prg loaded into memory and started with SYS 49152](images/05-hello-mc.png)

*Machine code from the PC: the status line says where the file went and how to start it.*

The browser version got the same engine as the native one, and its own thread. A browser **Web Worker** is a
thread, but threads that share memory are only allowed when the web server sends two security headers. So there
are two builds, and the page picks one. Measured: **5.2-5.5 MHz threaded, 3.9 MHz single-threaded**. (The real
machine's master clock is 25 MHz, so the simulation runs at a fraction of real speed. That number will come back
all day.) `make dist` packs the whole thing into a 1.4 MB zip. The night before, I had decided to keep it local
for now: no public site yet.

At 5:15 am Phase 7 was committed.

![The browser version, from the automated test in headless Chromium](images/05-browser.png)

*The Mirage 64 in a browser. This screenshot comes from `make test-web`, which types, drops files and pastes in a
real headless Chromium.*

## A question about idle clocks

At 5:26 am I asked something that had been on my mind: the CPU only advances on certain clock cycles (at power-on,
one master clock in eight), so what does it cost on all the others?

Claude didn't guess, it measured. On the FPGA, the answer is "nothing": the idle 6502 is wires waiting for their
next turn. In the simulator, Verilator (the tool that turns our Verilog into C++) recomputes the **whole** design on
every master clock, the frozen CPU included. An extended `--bench` showed it:

| CPU advances on... | Cost per master clock |
| --- | --- |
| 1 clock in 8 (3.15 MHz, power-on) | 137 ns |
| every clock (25 MHz) | 142.5 ns (+4%) |

A profile shared out the hardware logic itself: video chip about 42%, CPU about 25%, keyboard and serial port most
of the rest. Skipping the CPU's idle clocks could save at most about 10%. The bigger cost was elsewhere, in
Verilator's own machinery: working out what changed and running each clock edge.

I said yes, and Claude went to work with a rule it set out first: measure, change one thing, measure again, and
keep only what helps without changing the hardware's behaviour. The test suites were the referee. A finer benchmark
showed about 92% of each clock going into Verilator's two `eval()` calls, one per clock edge, and only about 8% into
our own lab bench code. Two changes survived:

- **Profile-guided optimization (PGO):** build the simulator once with recording on, run a short benchmark, then
  rebuild with the compiler using what it learned about which code is hot. About 18% less time per clock, and now
  automatic in `make sim`.
- **Skipping the falling-edge evaluation:** nothing in our design uses the falling edge of the clock. Verilator only
  evaluated it to notice the next rising edge, so the simulator now tells it "the clock was low" directly. About 17%
  less.

What Claude chose **not** to do mattered to me too. Skipping the frozen CPU would have meant giving it its own clock
in the simulation only. Its report said that then the simulator would no longer run the exact Verilog that goes onto
the FPGA, "and that's the point of the project", for about 10%. Not worth it.

At 6:29 am: headless **7.3 to 11.0 MHz**, the lab bench window about 4 to 6.6 MHz.

Then I had an idea of my own. All those tools (the logic analyzer, the schematic, the CPU panel) must cost
something. Were they on their own thread? Could we do an A/B test with all of them off, to make sure they don't
slow the simulation? Claude added two developer switches for exactly that test. The answer pointed somewhere else:

| Configuration | Master clock |
| --- | --- |
| simulator alone, analyzer off | 10.7 MHz |
| simulator alone, analyzer on | 10.2 MHz |
| Computer view drawn | 8.2 MHz |
| lab bench, all panels | 6.8 MHz |

The tools' own work cost about 5%. **Drawing the window** was the problem: under WSL (Linux inside Windows) the
window was being painted in software, on the same processor cores. My laptop has an NVIDIA RTX 4050, and WSL can
draw through it, but it wasn't choosing that by default. Now the lab bench asks for the GPU itself: **6.2 to 10.1
MHz** with all panels open. I also installed clang, and clang with PGO raced gcc with PGO: 5-7% faster. By 7:03 am
the lab bench window had gone from about 4 MHz that morning to **about 10.8 MHz**.

## An experiment that lost

At 7:22 am I pushed for one more. In an earlier project, a racing game, moving from WSL to a native Windows build
(using MSYS2's MinGW64 shell) had made it ten times faster. I had MSYS2 on this machine. Worth a try?

Claude set the expectation before trying: that game was limited by the graphics card, and our simulator was now
limited by the processor, since the window cost almost nothing anymore. So probably no tenfold jump, but only
measuring would tell. It found MSYS2 from the WSL side, built a real Windows `.exe`, and raced the two at 7:39 am:

| | WSL (clang + PGO) | Native Windows (gcc 15 + PGO) |
| --- | --- | --- |
| lab bench window | **10.5 MHz** | 8.6 MHz |
| Computer view | **10.9 MHz** | 8.6 MHz |

**Native Windows was about 25% slower.** WSL 2 runs Linux programs directly on the processor, so pure computation
loses almost nothing, and the Windows compiler added a slow function call on every clock. Claude's recommendation:
keep developing in WSL.

I took something from it anyway: it meant there was a path for someone on Windows, and I asked for full setup
instructions for every path, for the day this goes open source. Claude started with a correction: today's Windows
build still needs WSL for one step (Verilator and the 6502 assembler run there). Then it wrote
[docs/GETTING_STARTED.md](../docs/GETTING_STARTED.md), committed at 7:58 am.

## A hard drive, and a bigger picture

Next came storage. Claude laid out the choices with a recommendation for each: which filesystem goes on the card,
what `SAVE` writes, which commands. Before I answered, I wanted it to see where I was going.

The SD card would be the machine's old-style hard drive: every program and every game lives there. One day I want
developer tools for it, like the cartridges people plugged into a C64 (the Final Cartridge) to make writing games
less painful. Games built on the PC, maybe in a VS Code extension, then loaded on the Mirage 64. Our own Pac-Man,
Space Invaders or Asteroids clones. And files moving between the PC and the board without pulling the card out,
because swapping cards back and forth is "very messy". I left the design to Claude, but asked to see it before
anything was built.

Claude's answer began: "That picture helps. It changes the plan from 'add a disk' to 'build the foundation of a
development ecosystem'." Four layers, each one compatible with PCs and standard tools: **FAT32** on the card (what
every PC, Mac and Linux machine reads), a **DOS** in the kernel with a fixed jump table of routines any program can
call (like the C64's KERNAL), the standard `.PRG` format that the cc65 assembler already produces, and PC-side
tools. At 8:44 am I wrote back: "looks great... let's do it".

The hardware part is an **SPI** controller: four wires, one bit each way per clock pulse, the way almost every
homebrew computer talks to an SD card. The simulator's virtual SD card answers on those same pins, so the driver
should work unchanged on the real card module. On top, about 4 KB of 6502 code does all of FAT32.

At 10:08 am Phase 8 was in. `SAVE "HI"`, reset, `LOAD "HI"`, `RUN`. Plus `DIR`, `CD`, `MKDIR`, `DEL`, `REN`, and a
`BOOT.PRG` that starts by itself at power-on, like a cartridge. The DOS's buffers took 1,280 bytes, so BASIC now
greets you with 38655 BYTES FREE (it was 39935).

![DIR on the Mirage 64](images/05-dir.png)

*The Mirage 64 lists its card. Every PC can read the same card.*

Claude's write-up listed the bugs too. One routine shared a scratch variable with its callers, so `DEL` wandered
off into the card. And the first SPI chip slowed the whole simulation by about 15%, because it counted on every
clock, even when idle; making it rest cut that to about 7%. `make test-sd` runs everything on two kinds of card,
then checks each card like a PC's disk checker would.

![The SD card panel in the lab bench](images/05-sd-panel.png)

*Tools > SD card: the card seen from the PC side. Add, save, run, delete.*

## Never take the card out

The conversation had grown so long by late morning that it was compacted (summarized to free up room). Claude
picked up from its notes, and I said "let's go to next phase": the cable.

The kernel ROM had about 500 bytes left, too little for a file server. So the Mirage 64 learned just three
commands: **read memory, write memory, call a routine**. About 300 bytes. The PC does everything else by calling the
kernel's own DOS routines, the same jump table a 6502 program uses. Debuggers have worked like this for decades. For
speed, the PC first uploads a small 6502 program into RAM that streams 200 bytes per call. The flashing tool for
ESP32 chips uses the same trick. About 8.5 KB/s.

The best bug of the day was here. A BASIC program waiting for a key stopped with `BREAK` whenever a file was copied.
The serial chip treats every `$03` byte as Ctrl+C (since Day 2), and files are full of `$03` bytes. The fix is
**byte stuffing**, the way old network protocols do it: the PC never sends a raw `$03`, it sends an escape byte plus
a coded version.

And a reset that always works, even on a crashed machine: a **BREAK**, the serial line held at 0 for longer than any
byte could last. Claude chose that over a separate reset wire on its own, and said so in its report. A few lines of
new hardware hold every chip in reset while it lasts:

`rtl/glue/reset_ctl.v`
```verilog
always @(posedge clk) begin
    if (rx_sync[1])             low <= 0;
    else if (!low[BREAK_BITS])  low <= low + 1'b1;
end

wire in_break = low[BREAK_BITS];

assign reset = button | in_break;
```

At 12:23 pm Phase 8b was committed as **Mirage Link**: `m64 put`, `m64 run`, `m64 reset` from a second terminal,
talking to the running lab bench. The same tool will talk to the real board through a USB-serial adapter.

That's the shape of how we work. I bring the picture and the decisions; Claude researches, proposes, writes the
Verilog, C++ and 6502 code and the tests, and explains each step. When something fails, it says so plainly, like the
Windows build that lost. Then we decide together what to keep.

## Try it yourself

From a fresh clone (see [docs/GETTING_STARTED.md](../docs/GETTING_STARTED.md)):

```sh
make run                       # the lab bench; View > Computer view
make web && make serve         # the browser version at http://localhost:8064
make m64                       # then, in a second terminal:
build/tools/m64 put sw/examples/guess.bas
build/tools/m64 run GUESS.BAS
```

## Next time

After lunch I asked how Claude planned to make a sound chip, and whether a slow simulation would make all music
sound like a slow tape. It wouldn't.

Deep dive: [Lesson 7: the browser](../docs/lessons/phase-07-web.md) ·
[Simulation speed notes, section 8](../docs/lessons/notes-simulation-speed.md) ·
[Lesson 8: storage](../docs/lessons/phase-08-storage.md) ·
[Lesson 8b: Mirage Link](../docs/lessons/phase-08b-link.md)

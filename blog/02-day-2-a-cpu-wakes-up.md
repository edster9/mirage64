---
title: "Day 2: A 6502 wakes up (and a debugger to watch it)"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-02
chapter: 2
phases: "2 (part 2), 2b, 3"
summary: "A real board chosen for the future, a 6502 proven correct by a torture test, a debugger that freezes the whole computer, and the first conversation with the machine over a serial cable."
cover: images/02-logic-analyzer.png
---

# Day 2: A 6502 wakes up (and a debugger to watch it)

*The night before, a 6502 had started counting on eight virtual LEDs. On Wednesday we had to find out whether it was
a real 6502 or just something that looked like one. By the end of the afternoon it had passed the standard 6502
torture test, I could freeze the entire computer on any clock tick and look at every wire, and the machine answered when I typed
to it.*

![The logic analyzer, stopped at a breakpoint](images/02-logic-analyzer.png)

*The lab bench stopped at a breakpoint on `INC LEDS`. Bottom: our own logic analyzer, showing the CPU's bus and the
video beam crossing the color bars, on the same timeline.*

## Morning: choosing the real board

Before any code, I had a hardware question. If this computer is going onto an FPGA one day, which one? My choice was
the Tang Primer 25K, because its dock has three **PMOD** ports: standard little 12-pin sockets that plug-in modules
fit into. On my old breadboard I'd wired VGA straight to the pins through a home-made resistor DAC, then through a
VGA-to-HDMI adapter. It worked, but it was messy. I wanted a VGA module and a PS/2 keyboard module that just plug in,
"so it will feel like an actual real computer."

Claude said it would "check the facts rather than go from memory", starting with the pin file from my old Primer 25K
project. What came back: the design was already compatible. The Primer 25K has 56 blocks of on-chip memory to the Nano
20K's 46, so it's the better fit. Sipeed doesn't make a VGA PMOD but Digilent does, and in Phase 1 Claude had chosen 4
bits per color plus two sync wires precisely because that is that module's interface. The catch: it takes *two* PMOD
ports. Then it pointed me to Sipeed's PMOD_DVI, an HDMI socket on a single PMOD.

I didn't know that existed. "Even better." The roadmap got both commits before 9 am (8:40 and 8:51): Tang Primer 25K,
HDMI through PMOD_DVI as the main video output, VGA as an option, and the first hardware version's priority set to a
real monitor and a real keyboard. We might well build everything in software first.

## Is it really a 6502?

The CPU is Arlet Ottens' open-source 6502 core, the same one I'd used in my FPGA experiments, unmodified. But a CPU
core running an LED counter isn't proof of much. The proof is **Klaus Dormann's 6502 functional test**, the
standard torture test for anything that claims to be a 6502. It runs every documented instruction in every addressing
mode, checks every flag, does decimal arithmetic, exercises the stack and the `BRK`/`RTI` instructions. If anything is wrong, it stops in
a tight loop *at the test that failed*. If everything is right, it ends up looping at one known address, `$3469`.

Claude built a test version of the same hardware: RAM preloaded with the test, CPU at its fastest setting. The
result, from `make test-cpu`:

```text
Trapped at $3469 after 30646180 instructions, 96241379 CPU cycles
  = 3.82 s on a real Mirage 64 at 25.2 MHz, 30.58 s at 3.15 MHz;  simulated in 7.00 s
PASS
```

Thirty million instructions, and not one wrong.

The same commit (8:56 am) gave the debugger eyes. A **disassembler** turns the bytes in memory back into readable
instructions: all 151 documented opcodes, 13 addressing modes, and our own label names, so the screen says `JSR delay`
instead of `JSR $E023`. It also shows an honest limitation: after the program's last instruction it happily
"disassembles" the text `HELLO…` as nonsense, because bytes don't know whether they're code or data.

And **breakpoints**. With one on the `delay` routine, consecutive stops came exactly **329,248 CPU cycles** apart.
The lesson counts that number by hand from the 6502's official cycle table, and it matches. The CPU isn't just
correct, it's correct to the cycle.

## "I want all of it"

At 1:23 pm I came back with a question. Breakpoints: did that mean the *whole hardware* stops, and I could look
through all the memory? Is that the true level of debugging we were getting?

Claude's answer: "Yes, and it's actually stronger than what you'd get on real hardware." When a breakpoint fires, the
simulator simply stops calling `Tick()`, the function that advances the circuit by one clock. Nothing moves: not the
6502, not the video beam, not one flip-flop. A real 6502 can be paused through its RDY pin, but the video chip and
everything else keep running. Here, you freeze the whole board on one exact clock, look at anything, step a single
clock, and continue.

Then came a list headed "What's missing, honestly", and its first item was a confession: recording waveforms of every
signal had been in the roadmap for Phase 2, "and I didn't do it." After that: watchpoints, step over and step out,
execution history, memory editing, live I/O registers.

My reply at 1:28 pm was the easiest decision of the project: "These are all awesome things to have, and I want all of
it." I added a wish list: our own logic analyzer, maybe one day a schematic showing the state of everything, and one
day the same debugging panels talking to the real FPGA. Claude noted that last one fits already: the panels only ever
see two small messages, "here are the controls" and "here is a snapshot", which is the shape of a debug protocol.
Both wishes went into the roadmap as "later ideas".

At 1:43 pm the debugger commit landed. Here is the heart of it, the loop that runs the machine until something
should stop it:

`sim/common/machine.cpp` (as committed that day)

```cpp
for (uint64_t i = 0; i < max_clocks; ++i) {
    const uint64_t i0 = instructions_, b0 = bus_serial_;
    Tick();
    if (instructions_ != i0) {
        for (uint16_t bp : sc.breakpoints) {
            if (bp == instr_pc_) {
                ev.kind = StopEvent::Breakpoint;
                ev.pc = instr_pc_;
                return ev;
            }
        }
    }
    if (bus_serial_ != b0 && !sc.watches.empty() && CheckWatches(sc, ev)) return ev;
}
```

One clock at a time: if a new instruction just started at a breakpoint address, stop *before* it runs; if a bus
cycle just completed, check the watchpoints ("who writes to `$D600`?").

![Execution history at the breakpoint](images/02-history.png)

*Tools → History: the last 64 of the 256 recorded instructions, with the registers as each one started. Here, the end of the loop that
copies the greeting into memory, then `INC LEDS`.*

The toolbox now had many breakpoints, watchpoints, step by cycle, instruction, over (run a whole subroutine in one
click) and out (run until the current one returns), the history, a memory editor, and the half-drawn video frame with
a crosshair where the beam stopped. The **logic analyzer** in the picture at the top records the key signals on every
single clock, 1,048,576 samples, about 42 ms of hardware time, so after a stop you can scroll *back* in time. It costs
almost nothing, so it's on by default.

Building it turned up a real bug. Arlet's core writes an instruction's result into a register during the *next*
instruction's first cycle, so stopping there showed stale values: after `LDX #$FF`, X still looked old. Claude moved
the instruction boundary one cycle later and reran the CPU test: the same 30,646,180 instructions, PASS.

Two more tools came from outside the app. `make wave` records *every* signal in the design, 297 of them, for the
GTKWave viewer. Tracing support slows the simulation by about 13% even when it isn't recording, so it lives in a
separate program; that works because the simulation is deterministic, and the recorder can replay to exactly the
moment you saw in the app. At first the files were plain text; I installed one library (liblz4-dev), and by 3:17 pm
the recorder wrote compressed FST files instead: 2.8 MB became 111 KB. And `make schematic` asks Yosys to draw any small
module as a circuit:

![The system-registers chip drawn by Yosys](images/02-schematic-sysctl.png)

*`make schematic MODULE=sysctl`: the chip holding the LEDs and the SPEED register, drawn from its Verilog. The `8'01100100`
bubble is `$64`, the machine's ID byte.*

## Talking to it: a serial port and a monitor

Before going on, I asked Claude to save its notes and I compacted the conversation. (Long sessions fill up Claude's
working memory; it keeps the project's status, decisions and open questions in notes files and picks up from them.) At
3:25 pm I said "continue". At 3:51 pm Phase 3 was committed.

Phase 3 gave the Mirage 64 a way to talk to a person: a **UART**, the oldest and simplest kind of serial port. It sends a
byte down one wire, one bit at a time, with no clock wire: both ends agree on the speed in advance (115,200 bits per
second here) and the receiver re-synchronizes on every byte's start bit.

![The letter A on the uart_rx wire](images/02-serial-frame-A.png)

*The logic analyzer catching the letter A arriving on `uart_rx`: the line rests high, drops for the start bit, sends
the 8 data bits lowest first, then returns high. The rows above show the CPU and the video beam carrying on meanwhile.*

The transmitter and receiver are Russell Merrick's nandland modules, the same ones from my earlier board projects,
again wrapped and not edited. The wrapper adds what a computer needs: 256-byte queues in both directions so pasted text
isn't lost, a two-flip-flop synchronizer on the input pin (every outside signal needs one on a real FPGA), and two
registers. Claude put the "byte waiting" flag in bit 7 and "room to send" in bit 6 on purpose: the 6502's `BIT`
instruction copies exactly those two bits into flags without touching the A register. So the console driver's two main
routines are this small:

`sw/rom/serial.s`

```asm
chrin:  bit UART_STATUS         ; N = bit 7 = RX_READY
        bpl chrin               ; N = 0: nothing yet, ask again
        lda UART_DATA           ; take the byte (this removes it from the FIFO)
        rts

chrout: bit UART_STATUS         ; V = bit 6 = TX_READY
        bvc chrout              ; V = 0: FIFO full, wait for the wire to catch up
        sta UART_DATA           ; queue it
        rts
```

On the lab bench side, a virtual USB-serial adapter clips onto the two pins and works bit by bit, with its own,
slightly different baud clock, just like a real one. The test sweeps that clock to prove the theory: off by 5% it
still works, off by 8% you get garbage.

The other half is software: a **machine-language monitor**, the tool many early computers shipped with. You type hex
addresses to look at memory, hex bytes to change it, and an address followed by `R` to run code there. Its command
language follows Steve Wozniak's famous 256-byte Wozmon from the Apple-1; the code is our own, with backspace,
lowercase and a help screen added. This is how people programmed in 1976:

```text
*0300: A2 00 BD 0E 03 F0 06 20 E3 FF E8 D0 F5 60
*:48 45 4C 4C 4F 2C 20 57 4F 52 4C 44 21 00
*0300R

HELLO, WORLD!
```

![The serial terminal with the monitor](images/02-terminal.png)

*The Serial terminal tab: the monitor's help, Hello World typed in as hex, and `D600: A5` lighting a pattern on the
LEDs, because on a 6502 the LEDs are just a memory address.*

Two lessons from this phase stuck with me. First, **reading can change things**: reading the UART's data register
removes a byte from the queue. So the read has to happen exactly once per CPU cycle, and the debugger's memory view
must not read it through the bus, or it would steal my keystrokes. The tests check it. Second, the classic 6502
wall: the first build failed with `Range error (157 not in [-128..127])`, because a branch instruction can only jump
about 127 bytes.

At 4:04 pm I wrote back: "I checked out the serial communication. It works great."

## Who did what today

I picked the board and the connectors, asked for the debugger I wanted (all of it), installed a library, and tried
it all on my own machine. Claude checked the hardware facts, wrote the Verilog, C++ and 6502
code and the tests, wrote the lessons, and told me plainly what it had skipped.

## Try it yourself

From a fresh clone (see [docs/GETTING_STARTED.md](../docs/GETTING_STARTED.md)):

```sh
make test-cpu                         # Klaus Dormann's test: PASS
make test-serial                      # the monitor, the queues, baud tolerance
./build/native/mirage64 --term        # the console right in your terminal (today it boots into BASIC: SYS 65522 = monitor)
```

## Next time

The serial port worked, so the next question was mine: when does it start to feel like an Apple II or a C64, with a
prompt on the screen? Claude's answer: two more phases. But first, that same afternoon, Microsoft BASIC booted.

Deep dive: [Lesson 2: the CPU](../docs/lessons/phase-02-cpu.md),
[Lesson 2b: the debugger](../docs/lessons/phase-02b-debugger.md),
[Lesson 3: the serial console and monitor](../docs/lessons/phase-03-serial-monitor.md).

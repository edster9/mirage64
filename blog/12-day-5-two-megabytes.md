---
title: "Day 5, evening: Two megabytes, OK"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-05
chapter: 12
phases: "11.5: banked RAM on the SDRAM module"
summary: "The 2 MB of banked RAM moves out of the FPGA onto a real memory chip. The parts arrive in the evening, and the first test reads nothing but $FF."
---

# Day 5, evening: Two megabytes, OK

*The SDRAM module and the gamepads were due to arrive today. So the afternoon went into getting the Mirage 64 ready
for a memory chip it had never touched: a plug for an outside memory, a controller for the real chip, and a simulated
copy of that chip that refuses to be treated badly. In the evening the module arrived, went in backwards, came out,
went in again, and the board said `2 MB OK`.*

## Memory on a plug

Until today, the 2 MB of **banked RAM** (the extra memory Zork's story lives in, seen 8 KB at a time through a window
at `$A000`) was an idealized memory inside the simulated computer. It answered instantly, in the same clock, every
time. Real memory doesn't. The module on its way has a Winbond SDRAM chip, and **SDRAM** (synchronous dynamic RAM) is
fussy: you open a row before you can read it, you wait, you read, you close the row again, and the whole chip needs
a "refresh" every 7.8 microseconds or it forgets everything.

The way I'd put it to Claude in the morning, the parts were "arriving today", and I asked it to go ahead so we could
try the real module that night. Claude's plan had two halves:

- **The computer gets a plug.** A small new chip, `xmem.v`, catches a CPU access to the banked RAM and passes it out
  of the computer on a handful of pins: "read this address" or "write this byte", then wait for "done". While it
  waits, the CPU's next cycle simply doesn't start. That's the same trick the Commodore 64 uses when its video chip
  needs the memory: the 6502 is told to hold still.
- **The board answers the plug.** In the lab bench, a small C++ "memory module" answers after 3 clocks. On the real
  board, `sdram.v` answers: an SDRAM controller for the Winbond chip, kept as simple as it can be for a first try. It
  runs at the computer's own 25.2 MHz, and every access opens its row and closes it again.

All of Zork's story bytes now go through that plug, and the Zork test still plays all three games, character for
character, as before.

## A chip that checks the rules

Nobody can watch an SDRAM chip from inside the FPGA. So before any hardware arrived, Claude wrote a simulated copy of
the Winbond chip, with a rule from the datasheet behind every command: wait 200 microseconds after power-up, close
all rows, refresh twice, then set the mode; never read a row that isn't open; never wait too long between refreshes.
A controller that breaks a rule gets a count of errors and a message saying which one.

It caught a real bug on the first run. At power-up, the controller's command pins were all zeros, and to an SDRAM,
all zeros means "load the mode register". The real chip would have been told to configure itself while it wasn't
ready. The fix was one line: start the pins at "no operation". Then the test hammered the controller with 200,000
random reads and writes over 16 MB: every byte came back, and the simulated chip saw no broken rule.

Claude also wrote **MEMTEST**, a 6502 program that writes every byte of banks 1 to 255 with a value that depends on
where it is (the bank, mixed with the address), then reads them all back. If anything is wrong, it says exactly where:

```text
WRONG: BANK $01 AT $A000 READ $FF INSTEAD OF $A1
```

To get it onto the board without an SD card, Claude added `make board-run`, which types the program into the
machine-language monitor over the USB serial line, 16 bytes to a line, the way you could by hand. Run on the board
that afternoon, with no module plugged in yet, MEMTEST wrote 2 MB with the CPU waiting on the controller for every
single byte, then reported `$FF`. That's what an empty socket reads, so that was the right answer.

## The evening

The parts came. I plugged the SDRAM module into the dock's 40-pin header, swapped the button PMOD for the gamepad
module, plugged in a pad, and told Claude. Claude loaded the build and ran MEMTEST:

```text
MEMTEST: 2 MB OF BANKED RAM
WRITING...............
CHECKING
WRONG: BANK $01 AT $A000 READ $FF INSTEAD OF $A1
```

Still `$FF`. The very first byte, still the empty-socket value. Claude started on the obvious suspects. First, had the
tools really turned the 16 data pins into two-way pins? They had. Second, did our pin list match Sipeed's? It sent a
helper to read Sipeed's current LiteX files, the open-source board definitions the module is supported by.

While that was going on, I had a thought and typed it: "I might have it connected the wrong way". Claude's answer
started with **unplug the USB cable now**. On a 2x20 header, a module plugged in backwards puts power and ground on
the wrong pins. We looked for the pin-1 marks, and I had it reversed. I flipped it and asked for another try.

Still `$FF`.

But the LiteX files had turned up two things, and one of them was Claude's own mistake. When it wrote the
controller, it had assumed the module had no **byte masks**, the DQM pins an SDRAM uses to switch off one byte of its
16. Sipeed's definition shows the module has them, on header pins 29 and 30, and our design didn't drive them at all.
A pin nobody drives can float high, and a high DQM during a read tells the chip to switch its outputs off. Then the
only thing on the data lines is the FPGA's own pull-ups: `$FF`, every time.

The second thing was a comment in Sipeed's file, "SDRAM / J3", next to an option called `use_i2c_as_gpio`. A few of
the balls on that header double as the FPGA's I2C configuration port, and they stay in that job unless the bitstream
says otherwise. Our open-source tools have the same switch, and it has to be set twice, once for the router and once
for the bitstream packer, or the packer refuses.

So: two DQM pins, driven low, and the switch set in both places. The simulated chip also learned the new rule, so
a controller that leaves DQM high now fails the test before it ever gets near a board. Rebuilt, loaded, run:

```text
MEMTEST: 2 MB OF BANKED RAM
WRITING...............
CHECKING...............
2 MB OK
```

Every byte of 2 MB, written and read back through the CPU, the plug, the controller, the header and the Winbond
chip.

I asked Claude to finish all the SDRAM tests before we called it a night. It made MEMTEST tougher first: a second
round writes every value inverted, so each bit of each byte has to hold both a 0 and a 1. Then it ran the new version
three times in a row. Three times `2 MB OK`, about 17 seconds each. That also shows the refresh works: without it
the chip keeps its data for only about 64 milliseconds, and every byte here is read back seconds after it was
written.

## What I took from it

The simulated chip was the right idea, and it caught a bug that would have been very hard to find on the board. But
a model only checks the rules you give it. The one thing it couldn't know was a fact about the module itself, and
that took the real hardware and the real documentation. The fix was small once we knew; finding it took both of us,
one checking the connector and the other reading Sipeed's files.

## Next time

The gamepad module is plugged in and waiting for its first real button press. After that comes the big one: moving
the video memory into the SDRAM too, which means teaching the video chip to wait for its data.

Deep dive: the plug at [`rtl/mem/xmem.v`](../rtl/mem/xmem.v), the controller at
[`boards/primer25k/sdram.v`](../boards/primer25k/sdram.v), the simulated chip at
[`sim/test/sdram_model.v`](../sim/test/sdram_model.v), MEMTEST at
[`sw/examples/memtest.s`](../sw/examples/memtest.s), and the roadmap's [Phase 11.5](../ROADMAP.md).

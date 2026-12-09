---
title: "Day 5: First light"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-05
chapter: 10
phases: "11.5: first light on the real board"
summary: "No monitor, no SDRAM, no SD card: just the bare FPGA board and a USB cable. By 10:37 am the Mirage 64 was running BASIC on real silicon, counting on real LEDs."
cover: images/10-first-light-board.jpg
---

# Day 5: First light

*Saturday morning. The modules I ordered still hadn't arrived: no HDMI, no SD card, no SDRAM. All I had was the
bare FPGA board. I asked whether it was worth plugging in anyway. An hour and a half later, the Mirage 64 was
answering `PRINT 6*7` on real hardware and counting on a row of real LEDs.*

![The Mirage 64 on the Tang Primer 25K, counting on the LED module and the 2-digit display](images/10-first-light-board.jpg)

*First light: the Mirage 64 running a BASIC program on the Tang Primer 25K. The 8 LEDs (right) and the 2-digit
display (middle) show the same counter, in binary and in hex; the buttons-and-switches module is on the left. The
USB-C cable on the right is all it needs: power, programming, and the serial line BASIC talks over. Top left: the
POWER, READY and DONE lights, which I first took for a dead LED.*

## Is it worth plugging in?

At 9:11 am I asked for the plan, and mentioned that I only had the core Tang Primer 25K and its dock. I also asked
something that had been bothering me since last night: people run whole Commodore 64s on the smaller Tang Nano 20K,
and even the 9K. Why was *our* computer so tight on a bigger chip?

Claude's answer had two parts. The C64 projects I'd downloaded are built with Gowin's own IDE, which uses the chip's
hardware multipliers and small "LUT RAMs"; the open-source tools we use can't do either on this chip family yet.
And our video chip is a different class from the C64's VIC-II: 640x480 instead of 320x200, 256 colors from 4,096
instead of 16, two scrolling graphics layers, 64 sprites instead of 8. It's closer to the Commander X16's VERA.

But the more important point was this: the biggest unknown wasn't the size, it was the **toolchain**. Claude
couldn't find any confirmation that the open-source flow produces working bitstreams for this exact chip. If it
doesn't, we'd move to Gowin's IDE, and that would change how we optimize everything. Better to find out before
spending days squeezing the design. And the bare board was enough to find out, because the Mirage 64 was built
serial-first: BASIC ran over a serial console in Phase 4, before there was any video. The dock's USB-C port has a
USB-serial bridge on it. No monitor needed.

I said it all made sense, and that last time the board had worked with my VGA experiment. That helped too.

## A blink that wasn't

While I drove home, Claude prepared three bitstreams: a blinking LED straight from the board's crystal, the same
through our PLL (the circuit that turns 50 MHz into our 25.2 MHz: the
closest it can get to the 25.175 MHz of the VGA standard, which the simulator uses), and the Mirage 64 itself without a monitor:
CPU, 64K of RAM, both ROMs, the timer, the serial port. Before I'd plugged anything in, it had run the whole serial
test suite in the simulator in exactly that configuration, and it passed.

The first cable didn't work at all: Windows saw nothing. The second one did (charge-only cables are a classic). One
`usbipd attach --auto-attach` later, WSL could see the board, and the first bitstream went in without a complaint.

"No, nothing is blinking," I reported. "3 lights are on."

That turned out to be the wrong test, not a broken board. My old project from before this one had blinked its LEDs
through a plug-in LED module, not an onboard LED, and the three lights I saw were the board's own status lights,
printed right next to them on the board: POWER, READY, DONE. The right test was the one we wanted anyway: talk to it.

## READY.

That had its own snag. The serial bridge on the dock is an FTDI-style chip, and WSL's kernel has the driver for it
configured but not installed, so no serial port ever appeared. Claude went around the kernel entirely: a small Python
library, pyftdi, can talk to that chip's serial channel straight over USB, the same way the programming tool talks to
its other channel. Installed into a private Python environment inside the project, no system changes.

It loaded the Mirage 64, opened the channel, and found this already waiting. The computer had booted the moment the
bitstream landed:

```text
MIRAGE 64 BASIC V1.0
COPYRIGHT 1977 BY MICROSOFT CO.
 38655 BYTES FREE

READY.
PRINT 6*7
 42 

READY.
```

That one screen proved a lot at once. The open-source tools make working bitstreams for this chip. The PLL is right
(the serial port only works at 115,200 baud if the clock is exactly right). The BASIC and kernel ROMs were baked
correctly into the chip's memory, byte for byte. And everything meets its timing on real silicon.

## Two LEDs and a 42

Then I went and got my PMOD modules: a row of 8 LEDs, a 2-digit display and a board of buttons and switches. I
couldn't remember how they'd been plugged in, so I read Claude the labels next to the first six pins of each
connector. That was enough: from Sipeed's own example files, Claude worked out the other six pins of each, which way
round the LEDs light (on a 0, not a 1), and the display's scrambled segment order. It also turned out that Sipeed's
example for that display used my exact arrangement of all three modules.

It wired the modules into the board wrapper, without touching the computer itself: the LEDs show our LED register
at `$D600`, the display shows the same byte in hex, and the switches feed our switches register. Then it typed
`POKE 54784,66` over the serial line.

"ok I see two of the LEDs on," I wrote. And then: "and the number 42 on the display."

66 is binary `01000010` (two LEDs) and hexadecimal `42`. The Mirage 64 was lighting real lights.

Claude typed one more program into it, line by line over the cable:

```basic
10 REM THE MIRAGE 64 COUNTS ON REAL LEDS
20 FOR I=0 TO 255
30 POKE 54784,I
40 FOR D=1 TO 60:NEXT D
50 NEXT I
60 GOTO 20
```

and `RUN`. The LEDs counted in binary and the display counted along in hex.

## My turn at the keyboard

The last snag was mine to find. The terminal program Claude first set up for me didn't pass Ctrl+C through, and my
editor's terminal kept the quit key for itself, so I was stuck in a terminal that ignored me. (A leftover copy of it
was also still holding the serial channel.) Claude wrote our own small terminal instead: every key goes to the
Mirage 64, Ctrl+C included, and you quit by typing `~` and `.` at the start of a line, the way `ssh` does it.

"ok that worked better this time... I was able to quit with the ~ . combo and RUN worked."

From the dock's USB-C port, `make term`, and I'm typing into a computer I designed, running on real hardware.

## Next time

Back to the problem from last night: the full Mirage 64, with its video chip, sprites and sound, still doesn't fit
this chip. But now we know the tools work on real silicon, so it's the open-source flow all the way.

Deep dive: the board files in [`boards/primer25k/`](../boards/primer25k/) and the roadmap's
[Phase 11.5](../ROADMAP.md).

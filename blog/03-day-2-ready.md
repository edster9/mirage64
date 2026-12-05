---
title: "Day 2: READY. — BASIC, a screen, a keyboard"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-02
chapter: 3
phases: "4, 5, 6"
summary: "One afternoon and evening: Microsoft BASIC boots, the Mirage 64 gets its own video chip and a keyboard, and I order the parts for the real board."
cover: images/03-ready-on-screen.png
---

# Day 2: READY. — BASIC, a screen, a keyboard

*By the middle of Wednesday afternoon the Mirage 64 had a working 6502, a debugger and a serial console. What it didn't
have was a personality. Four hours later it powered on into Microsoft BASIC on its own screen, in its own font, and I
was typing on it with my own keyboard. In between, Claude and I had the biggest design conversation of the project so
far, about where a 64K computer keeps its pictures, and I ended up putting real hardware in a shopping cart.*

## "When do we get a prompt?"

At 4:04 pm I had just tried the serial console we'd finished at 3:51. The virtual VGA monitor was still showing the
color bars from Day 1, and I asked Claude the question every retro fan asks: at what point does this
behave like an Apple II or a C64, with a prompt *on the screen*?

The answer came back as a small table: Phase 4 puts BASIC on the serial console, Phase 5 moves the prompt onto the
screen, Phase 6 adds the keyboard. BASIC over serial is plain text in and out, easy to test, and the screen needed a
real design discussion first. Claude offered three orders and recommended keeping this one.

I agreed. "Keep the order. We have a big discussion coming up over how our video buffer works, and that's very
critical." That was 4:07 pm.

## Microsoft BASIC, over a wire

In 1976 Microsoft wrote a BASIC for the 6502 and licensed it to almost everyone: Commodore, Apple (as Applesoft), Ohio
Scientific. In 2025 Microsoft released that source under the MIT license. Claude suggested we build from a
reconstruction of it by Michael Steil (`mist64/msbasic`), which assembles with the same cc65 tools we already use and
can produce ten historical versions, byte for byte. We added an eleventh machine.

Our changes live in one patch file, about 50 lines, each one guarded by `.ifdef MIRAGE`. The original source stays
untouched, so the patch *is* the list of what we changed. My favourite line in it is the one that gives the machine its
voice. Microsoft's BASIC says `OK`; Commodore's says `READY.`. We chose Commodore:

`sw/basic/mirage.patch`
```diff
 QT_OK:
-  .ifdef CONFIG_CBM_ALL
+  .if .def(CONFIG_CBM_ALL) || .def(MIRAGE)
 		.byte   CR,LF,"READY.",CR,LF
   .else
```

BASIC didn't quite fit its new 8 KB ROM chip at `$A000`: it's 8.3 KB. Claude used the C64's own trick: the part that
runs only once at power-on (365 bytes of start-up code) moves into the kernel ROM.

At 4:36 pm, 29 minutes after I said go, the commit landed. I opened the serial terminal and the Mirage 64 said:

```text
MIRAGE 64 BASIC V1.0
COPYRIGHT 1977 BY MICROSOFT CO.
 39935 BYTES FREE

READY.
```

It wasn't on the screen yet, only in a terminal window. But it was *our* machine, running Microsoft's 1977 code on a
6502 that had passed its big test only that morning. My verdict at 4:44 pm: "Works great."

![BASIC over the serial console](images/03-basic-over-serial.png)
*4:36 pm: BASIC answers in the serial terminal. The VGA monitor, in the other tab, still shows color bars.*

Claude's report was honest about what had gone wrong on the way. `PRINT FRE(0)` hung the machine. With the CPU panel
and the new machine-language monitor, it found two of BASIC's variables sharing one byte, a mistake inherited from the community port it
had copied the memory layout from, and added build-time checks so it can't happen again.

And pasting: the first test pasted a 50-line program at full speed and **0 of 50 lines** survived. BASIC stores each
line more slowly as the program grows, and the serial buffer overflowed. The fix is one more wire, **RTS/CTS flow
control**: the computer tells the sender "pause". With it, all 50 lines arrive. There's a checkbox in the terminal to
switch it off and watch it fail.

Before the video talk I asked for one detour: a bigger picture. Claude proposed panels that dock and resize, whole-number
scales (at 2x every VGA pixel is exactly a 2x2 block, so text stays crisp) and a remembered layout. By 5:04 pm the
monitor sat at 2x next to the terminal. "The 1x, 2x, 3x are awesome."

## Where does the rest of the 64K go?

At 5:37 pm I started the big discussion with a question that had been bugging me. If this is a 64K computer, why does
BASIC say 39,935 bytes free? How did the Commodore 128 have 128K? Does the video memory have to sit inside the 6502's
64K, and if so, how can we ever have nice graphics?

Before answering, Claude checked one fact: does my FPGA board have external memory? Then it walked me through it. The 6502 *sees* only 65,536 addresses at once, and the ROMs and I/O registers hide
the RAM underneath them; BASIC needs one unbroken stretch. (A C64 says 38,911 for the same reason.) Then it laid out
the three tricks 1980s machines used: **bank switching** (C64, C128), a **video chip with its own private memory**
reached through a few registers, and video that **reads main RAM** (C64, Apple II).

Its first recommendation was a hybrid: the text screen mapped at `$C000`, font and palette behind registers, 25 rows.
That was the best fit for the FPGA's small internal memory.

Then I changed the question. The C64 isn't the goal. What I wanted was "a really good 64K computer with modern day
graphics", the way the Commander X16 does it. (I called it the "Commander 64". Claude politely corrected me: it's the
Commander X16, it has a real 65C02 chip, and its FPGA is only the video chip, VERA.) And I told Claude I had no
problem buying the plug-in SDRAM memory module for the board, so we could design for it from the start.

That changed everything. With SDRAM, a VERA-style chip with **128 KB of its own video memory** costs the 6502 no
address space at all, and BASIC keeps all 39,935 bytes. Claude also caught a conflict I hadn't seen: the SDRAM module
plugs into the 40-pin header I'd been saving for a sound board. Its way out: send the sound over HDMI, which carries
audio anyway.

The keyboard got decided in the same conversation. That morning the plan said PS/2. I told Claude I wasn't attached to
it, I'd only suggested it "for more of a retro feel". Claude recommended USB, through the USB-A port already on the
board, which frees a PMOD port. It was honest about the cost too: USB is a real protocol stack with its own exact 12 MHz
clock, so we'd wrap an existing open-source core rather than write one. At 6:14 pm the decisions went into the roadmap.

## READY., on the screen

Phase 5 started at 6:19 pm, with a freely licensed re-creation of the IBM VGA font: 256 characters, box drawing included.

The chip itself (`rtl/video/video.v`) makes one pixel per clock in four steps: look up the character, look up its shape
in the font, pick the color from the palette, send it to the pins. The part I like best is that it never reads its
slow memory in a hurry: during each scanline it quietly copies the *next* scanline's characters into a small buffer.
That's what will let the real SDRAM slot in later without changing the chip.

Scrolling costs almost nothing. The text map has 32 rows and the screen shows 30, so to scroll, the kernel clears the
hidden row below the screen and bumps one register. No characters are copied:

`sw/rom/screen.s`
```asm
@scroll:                        ; first clear the map row just below the screen
        lda scr_scroll          ; (hidden: the map has 32 rows, the screen shows 30) ...
        clc
        adc #SCREEN_ROWS
        and #31
        tax
        jsr clear_maprow
        lda scr_scroll          ; ... then show everything one row further down.
        clc
        adc #1
        and #31
        sta scr_scroll
        sta VID_SCROLL
        rts
```

At 6:50 pm Phase 5 was committed, and this is how the Mirage 64 powered on, light blue on blue, with a blinking cursor:

![READY. on the Mirage 64's own screen](images/03-ready-on-screen.png)
*6:50 pm: the banner and `READY.` drawn by our own video chip, from our own video memory, in 80 columns.*

This is the moment I'd been waiting for since Tuesday night. The color bars were a test pattern. This was a computer.
Every letter on that screen went through a chip we designed that evening, out of a font stored inside it, through a
palette chosen from 4,096 colors, onto a virtual VGA monitor.

The new test, `make test-video`, drives the chip from BASIC and then compares **every pixel** the monitor received with
a tiny reference program. It found three real bugs. The best one: `POKE` wrote one byte too far. The
original NMOS 6502 secretly *reads* the target address one cycle before some writes, and on a register where reading
moves the address on, that hidden read did damage. The bus log caught it in the act. Claude fixed it on the motherboard:
a read's side effect now waits one cycle and is cancelled if that cycle writes the same address.

![Colors and 40 columns](images/03-colors-40-columns.png)
*The 16 text colors, box-drawing characters, and the chunky 40-column mode, all from BASIC.*

![The lab bench with the monitor at 2x](images/03-lab-bench.png)
*The lab bench: the VGA monitor at 2x on the left, the serial terminal on the right, both showing the same session.*

## A keyboard, and a screen editor

At 7:06 pm I asked a question before the keyboard phase: the USB keyboard will plug into the real board, so do we
really need to simulate USB in software? If it's expensive, can't we skip it?

Claude's answer started with "No, we don't need it", and then drew the line in the right place. All a USB keyboard
delivers, in the end, is **key events**: key 4 went down, key 4 went up. So the computer gets three plain pins for key
events, and on the real board a USB host core will drive them. In the simulator, my PC keyboard drives them. And a
lucky detail: SDL, the library our lab bench uses, numbers its keys exactly like the USB standard, so the 6502 sees
the very codes a real USB keyboard would send.

The keyboard controller at `$D200` was designed with the video chip's dummy-read lesson in mind:

`rtl/io/keyboard.v`
```verilog
// Registers. Unlike the UART, READING never changes anything here — removing
// an event is a separate WRITE — so 6502 dummy reads are harmless by design.
//   $D200 STATUS  R: bit 7 EVENT (an event is waiting), bit 4 OVERRUN,
//                    bit 3 INTR (Ctrl+C was pressed)
//                 W: a 1 in bit 4 / bit 3 clears OVERRUN / INTR
//   $D201 CODE    R: the oldest event's key code
//   $D202 EVENT   R: bit 0 = 1 pressed / 0 released, bit 1 = made by typematic
//                 W: (any value) remove the oldest event: the next one shows
```

The tests caught a lovely bug: typing `*` (Shift+8) gave `8`, because by the time the 6502 got to "8 pressed" in the
queue, "Shift released" had already arrived. Now every event carries its own modifiers, as USB keyboards do.

The best feature of the phase is a **C64-style screen editor**. You cursor up into a `LIST`ing,
change a line in place, press Enter, and BASIC takes it, because Enter reads the line back *from the screen*.

Since 7:47 pm, a click on the monitor panel hands my PC keyboard to the Mirage 64 (the toolbar says so, in green):

![Typing on the Mirage 64](images/03-keyboard.png)
*Typing straight into the Mirage 64 from the keyboard. The serial terminal is now optional.*

## Parts in the cart

Less than two hours after telling Claude we didn't need to buy hardware any time soon, I went shopping. At 7:57 pm I sent Claude an SDRAM listing and asked if it was the right
module. The store blocked Claude's page fetch, so it sent a checklist instead, warning that MiSTer SDRAM boards look almost
the same and won't fit this dock. From my screenshot it confirmed: Sipeed's SDRAM V1.3, 64 MB, far more than the
128 KB the video chip needs.

Then I put together my cart: the SDRAM module, Sipeed's game module (a PMOD for two PlayStation 2-style gamepads, plus
two controllers), and Sipeed's PMOD kit, which includes the HDMI module and the microSD card module. Claude mapped every
connector on the board: SDRAM on the 40-pin header, HDMI (picture and sound) on PMOD 1, the SD card on PMOD 2, gamepads
on PMOD 3, keyboard on the USB-A port. The board is now fully spoken for, and it went into the roadmap at 8:03 pm.

Nothing needs those parts yet. Everything still runs in simulation. But it felt good to know the machine on my screen
has a real home waiting for it.

One honest note: every chip has a price in the simulator. At 8:07 pm I noticed the lab bench showing only about
4 MHz. Claude measured why, and even found that giving the simulator more threads made it *slower*. A speed pass was
already on the roadmap.

## Try it yourself

From a fresh clone (see [docs/GETTING_STARTED.md](../docs/GETTING_STARTED.md)), run `make run`, click the VGA monitor
panel, and type this. It redefines the `@` character as a smiley through the video chip's port:

```basic
10 POKE 53248,0:POKE 53249,228:POKE 53250,17
20 FOR I=0 TO 15:READ B:POKE 53251,B:NEXT:PRINT "@@@"
30 DATA 0,0,126,129,165,129,129,189,153,129,129,126,0,0,0,0
RUN
```

Watch closely: *every* `@` on the screen turns into a smiley at once, even the one inside line 20. The screen only
stores character codes; the font is looked up again on every frame. C64 games animated whole screens that way.

`make test-video` and `make test-keyboard` run the checks described above.

## Next time

There was one more thing I wanted that night: to *see* the hardware itself, chip by chip, while it runs. Chapter 4 is
the live schematic.

Deep dive: [Lesson 4: BASIC](../docs/lessons/phase-04-basic.md) ·
[Lesson 5: the video chip](../docs/lessons/phase-05-video.md) ·
[Lesson 6: keyboard and screen editor](../docs/lessons/phase-06-keyboard.md)

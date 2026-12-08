---
title: "Day 6: A card, a pad, a picture, a keyboard, and no PC"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-07
chapter: 13
phases: "11.5: the SD card, gamepad and HDMI modules, a USB keyboard, and booting from flash"
summary: "Three modules, a keyboard and a cold start in one afternoon. Two modules needed their pin labels read off the back, one needed a slower clock, the picture took five tries and two monitors saying No Signal, the keyboard explained an LED that never blinked, and starting from flash took seventeen power cycles."
cover: images/13-colours-on-the-board.jpg
---

# Day 6: A card, a pad, a picture, a keyboard, and no PC

*The HDMI and SD card modules arrived over the weekend. On Monday afternoon the board went back on the desk with
three modules plugged in: a card reader, a gamepad port and an HDMI output. By 4:19 pm all three worked, Zork I was
loading from a real SD card, and the Mirage 64 was on a real monitor. By 4:32 pm it had a real USB keyboard too, and
by 5:48 pm it started all by itself from the board's flash memory: power on, `READY.`, no PC.*

![The Mirage 64 on the real board: a monitor showing BASIC and the 16 colours, the Tang Primer 25K with its modules, a gamepad and a USB keyboard](images/13-colours-on-the-board.jpg)

*The next morning, for the record: `COLOURS.BAS` loaded from the SD card and run from the USB keyboard. Under the
HDMI cable, the Tang Primer 25K with its modules: HDMI, the SD card, the Game Module (the pad's plug), and the SDRAM
module underneath.*

## Before anything else: a card

I had only a 128 GB microSD card, and asked whether that was OK and whether to format it. The size was fine: our
SD code already handles big cards. The format wasn't. A card that size comes formatted as exFAT, our DOS reads FAT32,
and Windows won't make a FAT32 volume bigger than 32 GB. So I made a 32 GB FAT32 partition in Windows' Disk
Management, and Claude checked it from the Windows side, read-only, before anything went on it. Then it copied over
the same files the lab bench puts on its virtual card: the examples, the game, the music and the three Zorks.

## Read the labels

The first `DIR` on the board answered `?CARD ERROR`. Claude typed a tiny BASIC program into the board to send the
card its very first command by hand. The answer was eight bytes of `$FF`: nobody home.

No document Claude could find gave the card module's pin order, so it had used the order from Sipeed's own NES
project. It asked me for a photo of the module's back, and there it was in white print: Digilent's standard SD
layout, with chip select and clock on different pins from the ones it had guessed. Two lines changed in the pin
file, and:

```text
DIR
SYSTEM~1      <DIR>
MUSIC         <DIR>
EXAMPLES      <DIR>
GAMES         <DIR>
ZORK          <DIR>
...
33541152 KB FREE
```

`CD`, `LOAD` and `SAVE` worked too, and the card-detect switch said a card was in. Then Claude ran `RUN "ZORK"`. The
story file came off the SD card into the banked RAM on Saturday's SDRAM module, and over the serial line:

```text
West of House
You are standing in an open field west of a white house, with a boarded front
door.
There is a small mailbox here.

>open mailbox
Opening the small mailbox reveals a leaflet.
```

The same Zork that runs in the simulator, now on the real chips, from a real card. (That afternoon it played over
the serial line; the screen and keyboard came later in the day.)

![Zork I on the monitor, played from the USB keyboard, with the gamepad and the board in front](images/13-zork-on-the-board.jpg)

*The next morning, with the screen and the keyboard: Zork I from the SD card, the story in the SDRAM, the status
line ("Score: 0  Moves: 3") at the top.*

## A pad that was too slow to answer

The gamepad module said nothing either: no pad present. A photo of its back confirmed the pin order this time, so the
problem was somewhere else. Claude gave the gamepad chip a spare register showing the raw byte that came back, and the
pad's ID read `$01` instead of `$41`:

```text
expected  $41 = 0100 0001
received  $01 = 0000 0001
```

A PlayStation pad only ever pulls its data line *down*; something weak has to pull it back up. After five low bits
in a row, the line hadn't climbed back up in time for bit 6. The cure was to talk slower: the bit clock went from
246 kHz to 62 kHz, giving each bit four times as long. I told Claude a red LED had just come on, on the pad: its analog
mode, now that something was talking to it properly. It took me two tries to press buttons at the right moment
(the first time I wasn't watching), and then every button landed on exactly the bit the documentation gives it.

## Five tries and a picture

HDMI was the big one. Claude wrote the encoder that turns each pixel's color into the 10-bit codes HDMI sends, checked
it by decoding 200,000 random pixels in simulation, and added the 126 MHz clock the bits need: 252 million bits a
second on each wire pair. Each pair carries the signal and its mirror image.

The FPGA has a part made for exactly this, a 10-to-1 serializer, plus special output buffers for wire pairs. Our
open-source tools refused the buffers for these pins: their young database for this chip says the pins can't do it,
although Sipeed's own example, built with Gowin's tools, uses exactly these pins. Claude tried the other kind of
buffer, then patched the one check that stood in the way, for a test run. Each time the bitstream loaded fine and BASIC
answered, and the screen stayed dark. I tried my small portable monitor, then a desktop HP: "HDMI: No Signal".

Claude's next idea was to rule out the hardware with Sipeed's own example in Gowin's IDE, but that needed a license
I had to apply for. While I waited, it changed its approach. A wire pair driven like this is really just two ordinary
3.3 V pins carrying opposite signals. The serializer was the obstacle, because it takes up both pins of a pair. So
Claude dropped it: each pin got its own small output register that sends two bits per clock tick, and plain logic
running at 126 MHz shifts the 10 bits out, the second pin of each pair getting them inverted. No special parts, no
patched tools. The router said the fast logic was good to 243 MHz, well above the 126 it needs.

I typed back, "ahhh I see output on monitor". Then I switched to the small portable monitor that had shown nothing
earlier, and it worked there too. Claude loaded `COLOURS.BAS` from the SD card to put all 16 colors on the screen.

## And a keyboard

With a picture on the screen, I asked what was next: a real USB keyboard, the PC acting as a keyboard, or games on the
gamepad. Claude recommended the keyboard. When we chose the hardware, I'd said the first hardware version should
have a real keyboard and a real monitor, and with both, the Mirage 64 would be a computer on its own.

Its research turned up a small surprise. The dock's USB-A port goes straight to two FPGA pins, and one of them, L6,
was the pin we had been blinking as a "heartbeat LED" since the first day on the board. That LED had never visibly
blinked. It wasn't an LED at all: it was the USB data line.

For the USB side, Claude used an open-source USB host core written for Tang boards (nand2mario's `usb_hid_host`).
It reads a keyboard and reports "these keys are down now", up to four at a time plus Shift, Ctrl and the rest.
The Mirage 64's keyboard chip, designed on Day 2 for exactly this moment, wants single events instead: "key 4 went
down", "key 4 came up". So Claude wrote the small piece in between, which compares each report with the one before
and sends the differences. It tested that piece in simulation with made-up reports first, including pulling the
keyboard out while a key is held, so that no key stays stuck down.

The first two tries showed nothing, because I forgot to actually type. Then:
"its working... I can see it work on the monitor". An Amazon Basics keyboard, a monitor, a microSD card: the
Mirage 64 at `READY.`, with the PC only there to load it and power it (for another hour and a quarter).

## Starting by itself

Until then, the PC loaded the Mirage 64 into the FPGA every time, and it was gone at power-off. The board has a flash
chip for exactly this, and Claude added `make flash` to write it there. The write worked and read back perfectly, but
after a power cycle only the POWER light came on: READY and DONE stayed dark. The FPGA had refused to load it.

I reminded Claude that our older project on this board had flashed designs fine. It looked: same command, but a
different setting in the build. That gave it a way in: if a simpler bitstream boots, the problem is in ours. The
plain blink design booted. So it started building tiny test designs, each adding one ingredient of the Mirage 64,
and I power-cycled the board and reported the lights. Block RAM with contents: all lights on. The PLL: on. The
setting from the old project: on. One HDMI output register: on. The whole HDMI output on its own, with a test
pattern: on, and the gradient came back by itself after power-up. The whole computer without HDMI: on. The whole
computer without the SDRAM: on, and `READY.` on the monitor.

Two of the SDRAM's data pins turned out to be the FPGA's own configuration pins (I2C), freed by a special setting.
That setting together with HDMI's output registers was the only combination that wouldn't boot from flash. Our
controller only ever uses the low byte of each 16-bit memory word, so those two pins, and the six others of the
upper byte, simply came out of the design, setting and all. MEMTEST still said `2 MB OK`. One more power cycle,
and the Mirage 64 came up on the monitor by itself.

It took seventeen power cycles. Claude also had a few wrong turns: a theory about a checksum in the bitstream that
two tests disproved, and a build that silently never ran because it was started without its tools, which I noticed
because it was taking so long. But every test answered a yes-or-no question, and the answers added up.

## What I took from it

Three modules, three different kinds of problem. The card needed a fact (its pin order), and the fastest way to get
it was to turn the module over. The pad needed physics: a wire takes time to rise, and the simulator's pads had never
minded. The picture needed a change of approach once the tools wouldn't go along. Each time Claude found a way to see
what was actually happening (a BASIC program talking to the card by hand, a register showing the pad's raw answer, a
simulation decoding the encoder's output) and then fixed what it saw. And when nothing could be seen, as with the
flash, it fell back on the oldest method there is: change one thing, try again, and let me read the lights.

## Next time

The board has a picture and a keyboard now, but only the text screen: the video memory on the board is still a small
stand-in inside the FPGA. Moving it to the SDRAM will bring the graphics layers and the sprites, and with them MIRAGE PATROL, on a
real screen, played with a real pad.

Deep dive: the HDMI output at [`boards/primer25k/hdmi.v`](../boards/primer25k/hdmi.v), the gamepad at
[`rtl/io/gamepad.v`](../rtl/io/gamepad.v), the pins at [`boards/primer25k/serial.cst`](../boards/primer25k/serial.cst),
the keyboard bridge at [`boards/primer25k/usb_keyboard.v`](../boards/primer25k/usb_keyboard.v), and the roadmap's
[Phase 11.5](../ROADMAP.md).

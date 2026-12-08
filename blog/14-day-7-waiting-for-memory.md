---
title: "Day 7: Teaching the video chip to wait"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-08
chapter: 14
phases: "11.5: the video memory moves into the SDRAM"
summary: "The video chip had always been served the very next clock. Moving its memory into the SDRAM meant teaching it to ask early and wait, and finding out on the real board when the chip's answer actually arrives."
---

# Day 7: Teaching the video chip to wait

*An early start: by half past six the photos for Day 6 were in the blog, and we were on to the big job I had saved
for its own day. The video chip's 128 KB of memory had to move out of the FPGA and into the SDRAM module, so that the
graphics layers, the sprites and the games could come to the real screen. I chose the design, told Claude to "just
do all the steps and report at the end", and by 8:13 am it had committed the result: the video memory living in the
SDRAM on the real board.*

## The choice

Before any code, Claude laid the problem out the way it always does with big decisions. Until now the video chip's
memory answered **on the very next clock**, every time. SDRAM doesn't: the first byte takes several clocks (open a
row, wait, read), and after that a whole 16-bit word comes every clock, as long as you stay in the same row. The video
chip needs about one byte per pixel; the controller from Saturday managed about a fifth of that.

It offered three ways to get the speed: 16 data bits at 50.4 MHz, 8 bits at 100.8 MHz, or 8 bits at 50.4 MHz. The
catch with 16 bits was yesterday's flash problem: two of the upper data pins double as the FPGA's configuration
pins. I chose 16 bits at 50.4 MHz, with a short, time-boxed hunt for that flash problem first. Two more power cycles:
neither test bitstream reproduced it, which made it look like a quirk of one particular layout rather than of those
pins. Claude stopped there, as it had said it would, and moved on: the new design would produce a different
bitstream anyway, and we'd check it with a power cycle when we got there.

## Ask early, wait, keep count

The heart of the job was the video chip itself. Its layers fetched a group of 8 pixels' worth of bytes, one request
per clock, trusting each byte to arrive one clock later. Worse, a tile's pixel bytes can only be asked for once its
map entry has arrived. With a memory that takes ten clocks to answer, every group would wait twice, and a line would
take far longer than the 800 clocks it has.

So Claude split each layer's fetching in two: a **map fetcher** that runs several tiles ahead, and a **data
fetcher** that keeps up to four groups on their way at once. Every request now carries a little tag saying where its
byte belongs; the memory answers in the order it was asked, so the tag at the front of the queue says whose byte
just arrived. The sprites got a bigger queue; the video chip got a queue of *who asked*, to hand each answer to the
right reader; and when the CPU reads the video memory before its byte is there, the CPU now simply waits, the same
way it already waits for the banked RAM.

The first run showed a completely black screen. A debug print showed a layer with eight requests out and no answers
coming back: its bytes were going to someone else. The cause was a nice one. Right after power-up, the CPU's video
ports ask for a byte while the video chip is still in reset; the memory answered, but the queue of who asked had
been held empty by the reset, and from then on every answer went to the wrong reader. The fix: the queue is never
cleared by a reset; it notes how many answers are still due and throws exactly that many away.

To prove the new design doesn't depend on any particular timing, Claude gave the simulated video memory a **stress
mode**: it says "not now" at random, and answers every read 1 to 16 clocks late, still in order. The pixel-exact
video test ran both ways, ideal and stressed, through text, every tile and bitmap mode, two layers and 15 random
sprites. Every picture came out identical, down to the sprite budget ("64 sprites on one line: 7 drawn").

## The controller, and a board that said SYNTAX ERROR

The new SDRAM controller runs at 50.4 MHz, twice the computer's clock, and serves both the video memory and the
banked RAM. It keeps rows open, so the next byte in the same row costs one clock, and it remembers the last word
read in each bank, so a neighbouring byte needs no command at all. The two clocks talk through little queues built
so that a value can never be caught half-changed. Against the simulated Winbond chip its data was right from the first
run: 92,810 video reads, every byte correct and in order, alongside the banked RAM. (The chip did object to one
thing: a command sent before its power-up wait, a mistake the same as Saturday's, fixed the same way.)

Then the real board. BASIC came up, Claude typed `PRINT 1+1` over the serial line, and the board answered:

```text
?SYNTAX ERROR
```

Everything got a syntax error. The reason is a lovely detail of how the Mirage 64 works: when you press Enter, the
line editor reads your line back *from the screen*, and the screen lives in video memory, now in the SDRAM. So the
board was reading wrong bytes back from the chip. Claude's question was whether that was a mistake in the logic or
in the timing, so it simulated the whole board design at once: the computer, the new controller and the simulated
chip, booting BASIC and typing `PRINT 6*7` into its serial port. The simulation answered ` 42`. The logic was right;
the problem was *when* the FPGA looks at the data the chip sends back, a matter of nanoseconds that no simulation
here models.

So it measured instead. Four builds, each sampling the chip's answer at a different moment:

| Sample on clock | Chip clock as ours | Chip clock inverted |
|---|---|---|
| 3 | 42 | 42 |
| 4 | | SYNTAX ERROR |
| 5 | SYNTAX ERROR | |

The data arrives earlier than the datasheet arithmetic had suggested. Of the two that worked, Claude picked the
inverted clock, because there the chip reads each command half a clock after it changes; the other one only worked
because the chip's clock pin happens to be late enough to catch commands as they change, a race. On that build,
MEMTEST said `2 MB OK`, and a new test for the video memory said `VRAMTEST: 120 KB OK`.

## Every line on time

One last worry was speed: in 320 x 240 modes, like MIRAGE PATROL's, each picture line is shown twice, and the video
chip was fetching it twice. Now, when nothing changed in between, the second copy just shows the first one's buffer
again: half the memory traffic. And a new register, LATE, counts lines a layer didn't finish in time, so the board
can report on itself over the serial line. With the scrolling HILLS demo, BASIC, and 32 bouncing BALLS, it read `0`.

## On the monitor

The part no test could do was mine: looking at the screen. HILLS and BALLS looked right. MIRAGE PATROL first
answered `?FILE NOT FOUND` (it lives in the GAMES folder on the card), then started with START on the real pad. I
first tried the analog sticks, which the gamepad chip doesn't read; with the D-pad the ship flew, CROSS fired, and
SELECT went back to BASIC. My verdict: "overall, it works pretty good." Not perfect: here and there I saw ghost
images of other spaceships, standing still, and I sent Claude a photo.

It recognized them at once: PATROL's saucer enemies, drawn on every other line only. And the cause was the morning's
own speed-up. In 320 x 240 the sprite engine drew each sprite line twice, once per screen line. Since the layers now
rested on the second line of each pair, the sprites shared the SDRAM with them on the first line and had it to
themselves on the second, so the higher-numbered sprites (the enemies; the ship is sprite 0) ran out of time on one
line and not the other: stripes. The fix was the same idea once more: draw each pair once, with two lines of time
instead of one. The tests passed, the new build went onto the board, and I looked again: "It looks great now."

## Next time

A cold start from flash with this build, and then sound: HDMI audio, for the HDMI audio extractor I ordered.

Deep dive: the layer's fetchers at [`rtl/video/layer.v`](../rtl/video/layer.v), the queue of who asked at
[`rtl/video/video.v`](../rtl/video/video.v), the controller at [`boards/primer25k/sdram16.v`](../boards/primer25k/sdram16.v),
and the roadmap's [Phase 11.5](../ROADMAP.md).

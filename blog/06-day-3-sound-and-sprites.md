---
title: "Day 3: Making noise, then making things move"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-03
chapter: 6
phases: "9, 10a, 10b, 10c"
summary: "A SID-compatible sound chip, a window that wouldn't appear, and then interrupts, scrolling layers and 64 hardware sprites, all before bedtime."
cover: images/06-balls.png
---

# Day 3: Making noise, then making things move

*Thursday afternoon the Mirage 64 got a voice: our own sound chip, compatible with the Commodore 64's famous SID,
playing at the C64's exact pitch. I didn't get to hear it until the evening, and when I finally sat down to listen,
the window didn't even open. After that, the machine learned to move: raster bars, a scrolling landscape and 32
bouncing balls, one phase after another, until 9 pm.*

## "I'd like to hear your approach first"

Sound was one of the choices I wanted to talk through before anything was built. At 12:37 pm I asked Claude for
its plan, with two worries. The ultimate goal is to play the C64's SID music library, or come close. And the
simulator doesn't run at real speed: the video already suffers from that, and I could live with it, but wouldn't
the sound come out slowed down too?

The plan that came back: a chip in our own Verilog, at the same address as the C64's SID (`$D400`) with the same
registers, so C64 music players run on it unchanged. Three voices, each a 24-bit counter whose top bits **are** the
waveform (sawtooth as it is, triangle folded, pulse compared against a width). Envelopes with the real chip's timing
tables and its known quirks, because famous tunes depend on them. A digital version of the SID's analog filter.

Pitch needed a trick. A PAL C64 runs at 985,248 Hz, and our 25.175 MHz master clock doesn't divide into that
evenly: dividing by 25 would make every note about a third of a semitone sharp. So the clock generator counts
periods of 25 or 26 master clocks, choosing by adding up the fraction, and lands on exactly 985,248 ticks a second
on average.

For my speed worry, the answer was in the lab bench's speaker. Played as they arrive, samples from a simulation
running at a third of real speed would sound like a slow tape, more than an octave down. Instead the sound is cut
into short overlapping pieces, each played at its true speed: **the notes keep their pitch, the music plays
slower**. And a Record button gives you the exact sound at true speed, which is what the FPGA will send out.

At 1:00 pm I had a second question. On the real board the sound goes out over HDMI with the picture. Most people
connect a computer like this to a monitor, not a TV. How would they hear it? What about USB speakers? Claude's
answer: most monitors with HDMI have a headphone jack that passes the sound through; if not, a small HDMI audio
extractor box sits between the computer and the monitor. USB speakers were "possible in theory, not worth it": USB
audio in Verilog would be a bigger project than the sound chip itself.

At 1:05 pm: "This is all perfect. You answered all the questions and the plan is sound. So let's proceed."

## First Light

Phase 9 was committed at 2:33 pm, after the full test suite had run for about ten minutes. The test measures
everything at the chip's audio pins: an A comes out at 440.03 Hz, envelope times land within 0.1 ms of the real
chip's, and one bar of the demo tune lasts exactly 1915 ms, the same as on a PAL C64.

The demo tune is an original, "First Light", written to use everything the chip has: a pulse-wave lead with its
width sweeping, a sawtooth bass through the resonant filter, and drums on the third voice (the kick is a triangle
sliding down in pitch, the snare and hi-hat are noise). SIDPLAY loads `.sid` files from the SD card, the standard
format of the High Voltage SID Collection.

![SIDPLAY playing the demo tune](images/06-sidplay.png)

*SIDPLAY on the Mirage 64: the tune's title, author and load address come from the `.sid` file's header.*

Claude's report had the bug list, as always. The music lost two beats per bar: reading the timer's flag register
cleared it, and a beat that arrived just after the read was wiped out unseen. The real C64's timer chip has the
same flaw. Ours now clears only the flag it actually returned. And the first working version slowed the whole
simulation by 22%, because some arithmetic ran on all 25 million clocks a second instead of the one million the
chip uses. Rewritten, without changing the hardware: about 12%.

![The Sound chip panel](images/06-sound-panel.png)

*Tools > Sound chip: each voice's note, waveform and envelope, the filter, the timer and an oscilloscope of the
audio pins. Note the line on the left: "notes keep their pitch".*

You can play a note from BASIC, the C64 way:

```basic
POKE 54296,15:POKE 54277,9:POKE 54278,0
POKE 54272,69:POKE 54273,29:POKE 54276,33
```

Volume 15, a short decay, an A at 440 Hz on a sawtooth: a plucked note.

## The window that wouldn't open

It was evening before I could sit down and listen. At 5:27 pm I wrote: "ok I am in front of computer finally
and want to test the sound". Claude sent the steps. Five minutes later: "I run make run and I don't see app window".

Claude launched the lab bench itself: it ran for 8 seconds at 61 frames a second, drawing through the GPU. So the
program worked. It went through the usual suspects with me, and I pasted what my terminal showed: one line saying
the lab bench was drawing with the GPU driver, and no window.

Then it found a lead. The lab bench remembers where its window was last time, and my saved position was 1729 pixels
down, maximized, while WSL reported one screen starting at 1440 with something above it that it didn't list. Claude
was honest that it hadn't found the cause for certain. It backed up my settings file, removed only the saved window
position, and added a check so a saved position that's on no screen gets ignored (noting that this check alone
wouldn't have caught my case). I ran it again.

At 5:43 pm: "pretty cool, I hear the music..."

Everything I heard came from Verilog we had written that afternoon, running on a simulated board, coming out of my
PC at the right pitch and about a third of the tempo. Claude committed the window check a minute later.

## Tapping the CPU on the shoulder

"ok lets continue". Phase 10 was the big one, and Claude proposed splitting it into four parts, each ending in
something to see or hear: interrupts, graphics layers, sprites, then gamepads and a small game. It recommended
keeping the video chip in the style of VERA (the Commander X16's video chip, our model since Day 2) rather than
switching to the C64's. At 5:52 pm: "The order is good. Go with your recommended order."

**Interrupts** came first, because everything after uses them. Until now a program had to keep *asking* the chips
("has the timer run out yet?"). With an interrupt, the chip tells the CPU at exactly the right moment. A **raster
interrupt** is the video chip tapping the CPU on the shoulder when the beam reaches a given line. The hardware for
merging the requests is one line, because on the C64 it was just a shared wire:

`rtl/glue/irq_line.v`
```verilog
    assign irq = timer | video;
```

The registers sit at the C64's addresses, and the kernel jumps through a vector at `$0314`, the C64's too. So C64
tunes that play from their own interrupt handler now work in SIDPLAY.

The demo is classic: three colored bars swinging behind the text, drawn by changing the background color before
each of 256 scanlines, while BASIC carries on as if nothing were happening.

![RUN "BARS": raster bars behind BASIC](images/06-bars.png)

*RUN "BARS". The video chip knows nothing about bars: an interrupt changes one palette color before each line.*

Claude pointed out a nice detail in its report: at 12.6 MHz the bars' edges visibly shake. The CPU has to finish
the instruction it's in (2 to 7 cycles) before answering, so the color change lands a few pixels earlier or later
on every line. That's **interrupt latency**, made visible. C64 demo coders spent years on tricks for "stable
rasters". We can just run the CPU at 25 MHz. Committed at 6:45 pm. I replied "Yes go".

## Layers, then sprites

**Graphics layers** came next: two of them, like two sheets of glass, each one text, tiles or a bitmap, each
scrolling smoothly on its own. Color 0 is see-through. The text screen became layer 1, and the kernel and BASIC
didn't change at all.

The demo, HILLS, has no picture files. The program draws its own tiles from sine-wave outlines, and raster
interrupts change the scroll position at the top of each band, so clouds, mountains and hills drift at three
different speeds: **parallax**, the trick that made side-scrollers look deep.

![RUN "HILLS": a parallax landscape behind BASIC](images/06-hills.png)

*RUN "HILLS", then LIST. BASIC works in front of the landscape.*

The test compares every pixel of seven layer setups, filled with random data, against a separate reference renderer.
Claude reported a mistake of its own here: its first test lines were longer than BASIC's ~70-character input line,
so their ends were cut off, and some tests drew different modes than their names said. They still passed, because
the reference reads the registers as they are. "A test can pass for the wrong reason." Now every setting is
checked after it's made. Committed at 8:08 pm.

At 8:14 pm I asked for a push to GitHub and the next phase. **Sprites**: 64 small pictures the video chip draws
wherever the program says, in front of, between or behind the layers. To move one, a program changes its X and Y.
Nothing is erased, nothing redrawn. The demo puts 32 shaded balls on screen, half in front of the text and half
behind the letters, and when two touch, the board's LEDs count it.

![RUN "BALLS": 32 hardware sprites](images/06-balls.png)

*RUN "BALLS": 32 sprites sharing one 16x16 picture, in four color sets. Some pass in front of the text, some behind.*

![Tools > Video chip: the sprite table](images/06-sprite-table.png)

*The lab bench shows every visible sprite as the chip sees it: picture, position, size, colors, depth.*

The reference renderer caught two real bugs: the collision flag sat at the wrong bit position, so it could never
be cleared, and the collision interrupt reported the previous picture instead of the current one. Committed at
9:05 pm.

Claude's report also carried the bill. The video chip now had three engines doing work on every clock, and the
simulation had dropped from about 7.3 MHz before interrupts to about 5.5 MHz. Next on its list: a dedicated speed
pass.

At 9:07 pm I agreed, said we'd pick up the speed work next, and called it a night. I added one more thing: as soon
as my hardware arrives, we switch to the real FPGA.

## Try it yourself

```sh
make run
```

Then, on the Mirage 64: `RUN "SIDPLAY"` and `MUSIC/DEMO` (Q quits), then `RUN "BARS"`, `RUN "HILLS"` or
`RUN "BALLS"`. Each one is an on/off switch: run it again to turn it off. Open **Tools > Sound chip** or
**Tools > Video chip** while they run.

## Next time

The plan was the speed pass first. In the morning I changed my mind: game first.

Deep dive: [Lesson 9: sound](../docs/lessons/phase-09-sound.md) ·
[Lesson 10a: interrupts](../docs/lessons/phase-10a-interrupts.md) ·
[Lesson 10b: layers](../docs/lessons/phase-10b-layers.md) ·
[Lesson 10c: sprites](../docs/lessons/phase-10c-sprites.md)

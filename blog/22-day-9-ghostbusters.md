---
title: "Day 9, morning: Ghostbusters talks"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-10
chapter: 22
phases: "17b: a second timer chip on the NMI, the 6510 port, RESTORE, the kernel's C64 corner; INC $D019; the 3-second hiccup"
summary: "A second timer chip, a memory switch, and a key to escape with: the Mirage 64 learned the C64's speech trick. Then one bug that only a real 6502 hides, and one that only my ears could find."
cover: images/22-ghostbusters.png
---

# Day 9, morning: Ghostbusters talks

*In 1984 a Commodore 64 shouted "Ghostbusters!" out of a sound chip that was never meant to talk. On Day 8 that
tune was one of two in my collection that froze the Mirage 64. On Day 9 we borrowed the pieces of the C64 it needed,
and by lunchtime it was talking. Getting the music behind the voice right took two more bugs: one hidden by the way
a real 6502 writes to memory, and one I could only hear on the real board.*

## A bigger idea, parked

The day started with something else. I had been reading about bigger FPGA boards, Sipeed's Tang Mega 138K among
them, and had a dream of a second machine: 32 bits, custom chips in the spirit of the Amiga, maybe even some 3D. My
question to Claude was practical: should that live in this repo, or in its own? We agreed on its own, and later: "We're
not going to do this today." When the Mirage 64 is ready to publish, this session will seed a new repo with notes
and experience, and a new session will take it from there. That's all it gets here.

Then, at 10:52 am: "Let's get the voice synthesis set up so we can attempt to play the additional SID tunes that we
haven't been able to so far. I really want to get to the point where we can do the voice synthesis stuff that most
Commodore games did."

## How a C64 talks

The C64's sound chip, the SID, has three voices that play tones. It has no way to play a recording. Programmers
found one anyway. On the original 6581 chip, the volume control has a side effect: change the volume and the
output jumps a little, which the speaker hears as a click. Change it thousands of times a second, with the right
values, and the clicks become a sound wave. Sixteen volume levels make **4-bit samples**: crackly, but a voice.

To change the volume at that rate, the C64 uses its second timer chip, a CIA at `$DD00`. Its timer runs out
thousands of times a second and taps the CPU through the **NMI**, the "non-maskable interrupt": the one interrupt a
program can't switch off. Each tap writes the next sample into the volume register.

When Claude looked at our side, the first surprise was good news. Our SID already modelled the 6581's offset; the
volume clicks were audible all along. Speech didn't need a new sound chip. It needed what goes around it.

## Borrowing the C64's corners

The plan from Day 8 was to take C64 features that make our machine better, not to become a C64. So Claude built
the pieces one by one:

- **A second timer chip at `$DD00`.** Our timer at `$DC00` got its timer B (it can count clock ticks or timer A's
  run-outs), and a second copy of the whole chip went in at `$DD00`, wired to the CPU's NMI pin. The kernel passes
  each NMI on through a RAM vector at `$0318`, the same address as on the C64.
- **The 6510 port.** The C64's CPU has a little port at address `$0001` that switches its ROMs in and out of the
  memory map. Ghostbusters keeps its player in the RAM *under* the kernel ROM and flips `$01` between `$35` (kernel
  off) and `$37` (kernel on) while it runs. Without that switch, it crashed. Our machine already had banking
  registers, so the port is a mode: set bit 6 of our BANK register and writes to `$0001` switch our ROMs the way the
  C64's do. It's off by default, so BASIC's own use of addresses `$00` and `$01` stays safe.
- **The C64 corner of the kernel ROM.** C64 interrupt handlers finish by jumping into the C64's kernel, to
  `$EA31`, `$EA7E` or `$EA81`. So our interrupt code now sits at exactly those addresses, and a C64 handler lands on
  the real thing. (Our ROM was split in three to make room.)
- **RESTORE on Page Up.** On Day 8, a stuck tune needed the board's reset button. A C64 has a RESTORE key that fires
  an NMI. Ours is Page Up, as in VICE, the C64 emulator: it switches the ROMs back on and fires an NMI even if
  timer 2 has the line stuck, and you're back at `READY.` with your BASIC program kept.

`rtl/io/timer.v`
```verilog
// Two of these (Day 9), as on the C64: $DC00 on the interrupt line (IRQ),
// $DD00 on the CPU's NMI pin, the one interrupt that can't be switched off:
// C64 programs play SAMPLED SOUND with it (speech!), thousands of NMIs a
// second, each writing the next 4-bit sample to the sound chip's volume.
```

SIDPLAY was rebuilt around this. The menu now loads the tune into banked RAM and saves the DOS's memory and itself
there too. The player copies the tune into place and steps out of the way: the 6510 port on, our kernel off, the
tune in charge of a machine that looks like a C64 to it. Quitting copies everything back. Claude also wrote a small
test tune of our own, `MUSIC/DIGI`, which plays a 4-bit sine wave through the NMI; the sound test measures it at
the audio pins at 500 Hz.

The commit landed at 12:10 pm. In the simulator, all 14 test tunes played, and Ghostbusters said "Ghostbusters!"
before its music. The new chips cost a bit of room: the board's build came out at 70% of the logic, at 36.1 MHz.

![SIDPLAY in the simulator playing Ghostbusters by Russell Lieblich, 1984 Activision: song 1 of 5](images/22-ghostbusters.png)

*Ghostbusters in SIDPLAY, in the simulator. The tune is from the High Voltage SID Collection; it stays on my card
and out of the project.*

## The music came out garbled

At 12:11 pm I reported from the board: "I tried the Ghostbusters and then I had to reset the board ... I
heard the speech intro part of the Ghostbusters and it sounded fine, but the rest of the song was garbled."

The speech was right. So the new timer, the NMI and the volume clicks all worked. The music, played on the
video chip's beat, did not: it was running about 27 times too fast.

The cause is a quirk of the 6502 itself. Ghostbusters' handler says "I've seen this interrupt" with `INC $D019`:
increment the video chip's interrupt register. That's a **read-modify-write** instruction. A real 6502 reads the
value, writes the *old* value back once, then writes the new one. C64 programmers relied on that first write:
writing a 1 to the flag clears it. Our CPU core writes only once, with the new value. If the register held `$81`,
it wrote `$82`, the raster flag's bit was 0, and the flag stayed up. The moment the handler finished, the
interrupt fired again.

The fix went into the chips, not the CPU. The address decoder now notices a write that follows a read of the same
address, and the video chip treats such a write as clearing whatever was read:

`rtl/video/video.v`
```verilog
    // INC $D019 / ASL $D019 (C64 handlers acknowledge that way): the real 6502 first writes
    // back what it read, which clears every flag that was set; our CPU writes only the new
    // value (INC: $81 -> $82, bit 0 clear!), so a read-modify-write clears what was read too.
    always @(posedge clk) begin
        if (we && addr == 6'd25) isr <= isr & ~({din[3], din[2], 1'b0, din[0]} | (rmw ? isr : 4'd0));
```

The interrupt test now has a handler that acknowledges that way and checks it runs 60 times a second, not
continuously. SIDPLAY also sets the C64 kernel's PAL/NTSC flag at `$02A6` while a tune plays. That was committed at 12:32 pm.

## One chip or two?

Before the fix went onto the board, I asked a design question that had been on my mind. We started with a video chip, and on
Day 8 we added a blitter next to it. "Is that proper design now? Or if we had built a blitter from the beginning,
should they have been one chip together? Would that have been more efficient and saved us more space on the
fabric?"

Claude's answer was that two is fine, for three reasons. On an FPGA, a module boundary costs nothing: the tools
flatten the whole design into one sea of logic before they place it, so merging the two files would save no space.
The one thing the two chips really need to share, the memory, they already share, through the arbiter that decides
who gets the SDRAM next. And the machine the blitter idea came from, the Amiga, didn't put its blitter in the chip
that drew the picture either. It lived in Agnus, the chip that owned memory access.

"Go ahead and flash it," I wrote, "and when I get back home, I'm going to listen to it."

![The sound Ghostbusters made in the simulator: about four seconds of speech in bursts, then the music](images/22-speech-then-music.png)

*What came out of the simulator's audio pins: the speech in bursts, then the music, after the fix. The simulator
plays it right; the next bug only showed on the board.*

## Every three seconds

I got back to the board in the afternoon. At 3:40 pm: "On the Ghostbusters, it does the intro speech pretty good,
and it starts playing very nice. But I did notice a small glitch with it. Every about 3 seconds or so, there is a
slight pause. It almost feels like the music slows down a little bit in tempo, and then it speeds up again. It's
very subtle, but it's repeatable." Otherwise, "from my memory of the Commodore 64 days, the tune is very perfect."

"Every 3 seconds" was the clue. Something that goes wrong on a steady rhythm, slowly, sounds like two clocks
drifting past each other. Claude found the two:

- SIDPLAY calls the tune's handler on its own beat: an NTSC frame, **59.83** times a second.
- Ghostbusters' handler only plays a note when the video chip's raster flag is up, and our video chip raises it
  once per screen. The board's screen runs at **59.52** a second (its clock is 25.0 MHz).

The beat is faster than the screen by 0.31 a second. So once every 1 / 0.31 = **3.2 seconds**, a beat came before
the screen had raised the flag, the handler found it down, and a beat of music was skipped. My ear had counted
right.

The simulator could never have shown it. Its clock is the full 25.175 MHz, so its screen runs at 59.94 a second,
*faster* than the beat: the flag was always up in time. Only the real board, a hair slower, missed.

The fix gives the player the VIC-II's job. A new register, `$D02F`, which we called ISRSET (it's ours, not the
C64's), lets a program *set* interrupt flags. Before each beat of a tune that uses the raster interrupt, SIDPLAY
raises the raster flag itself:

`sw/apps/sidcore.s`
```asm
        lda VID_IEN             ; a tune on the raster interrupt: its handler looks for the
        lsr                     ; raster flag ($D019), which our screen sets at its own rate
        bcc @call               ; (59.5 a second on the board): we play the VIC-II's part and
        lda #1                  ; raise it on our beat, or a beat would be skipped now and then
        sta VID_ISRSET
```

The interrupt test checks the new register too. It was committed at 3:50 pm. At 3:57 pm: "OK, the Ghostbusters
sounds perfect now. No hiccups, no nothing. And from everything in my memory from the 80s, it sounds exactly like
the original song."

## What I take from the morning

Speech turned out to be mostly plumbing: a timer, an interrupt line, a memory switch, and a few addresses where C64
code expects to land. The sound chip was ready before we were. The two bugs were the interesting part. The first
hid in a detail of how the 6502 writes to memory that C64 programmers leaned on. The second hid in
the gap between 25.175 and 25.0 MHz, and it took a person listening to find it. Claude could do the arithmetic once
I said "every three seconds", but I had to hear it first.

## Next time

With the speech working, the obvious next question: can our own programs talk too? In the afternoon: samples for
BASIC, and our first arcade game.

Deep dive: [Lesson 9: Sound](../docs/lessons/phase-09-sound.md) and
[Lesson 10a: Interrupts](../docs/lessons/phase-10a-interrupts.md) explain the sound chip and interrupts; the timers
are [`rtl/io/timer.v`](../rtl/io/timer.v), the C64 corner is in [`sw/rom/main.s`](../sw/rom/main.s), the player
[`sw/apps/sidcore.s`](../sw/apps/sidcore.s), and Phase 17b is in the [roadmap](../ROADMAP.md).

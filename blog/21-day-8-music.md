---
title: "Day 8, late afternoon: Music from the past"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-09
chapter: 21
phases: "SIDPLAY: a menu and most C64 tunes; HDMI says 4:3; frame rate and wide monitors decided; Phase 17b planned"
summary: "My little monitor turned out to have speakers. Classic Commodore 64 tunes, a menu to choose them, circles that weren't round, and the question of whether the Mirage 64 could run C64 games."
cover: images/21-menu.png
---

# Day 8, late afternoon: Music from the past

*Some good news came by accident: the little LCD monitor on my desk has speakers, and the Mirage 64's sound was
already coming out of them. So the afternoon became about music: famous Commodore 64 tunes, a menu to pick them
from, and a player that learned to fake more and more of a real C64. Along the way I asked three questions: why
are my circles oval, what does 30 frames a second buy, and could this machine run C64 games?*

## The monitor had speakers

On Day 7 the plan was to wait for an HDMI audio extractor in the mail before hearing anything. It turned out I
didn't need it. At 1:33 pm I wrote: "I did not realize that the little LCD monitor that I am using actually has
sound capability. When I played the SID player program that you have, I heard the music." It went through the
whole chain we had built: our SID-compatible sound chip, the HDMI sound packets, the clock numbers from chapter 17.
"I couldn't tell anything wrong with the music itself. It sounded perfect, but I don't have the original to compare
it to."

So I asked for originals. "See if you can find the popular Ghostbusters SID or some of the popular C64 SID files."
And a menu: SIDPLAY made you type a file name, "which is hard to remember". I wanted to pick a tune with the arrow
keys.

Claude downloaded 14 tunes from the **High Voltage SID Collection**, the big archive of C64 music
([hvsc.c64.org](https://hvsc.c64.org)): Commando, Cybernoid, Delta, International Karate, Monty on the Run, Sanxion,
Thing on a Spring, Wizball, Comic Bakery, The Last Ninja, Rambo, Arkanoid, Ghostbusters and The Great Giana Sisters.
They're copyrighted, so they live on my card and in a folder git ignores. They are not part of the project; the
collection is free to download.

## A menu, and a bridge to the board

`RUN "SIDPLAY"` now opens a menu of the `MUSIC` folder. Each `.sid` file starts with a header: the tune's title,
its composer, where its code loads, and which routines start it (INIT) and play it (PLAY, 50 times a second). The
menu reads every header and lists title and composer. Up and down (or W/S, or the gamepad) choose, Enter plays, and
Q while a tune plays goes back to the menu with the same tune still highlighted.

That needed a trick: a C64 tune may use almost any memory, even the menu's. So the player is a separate little
program, copied down to `$0320-$07FF` (the C64's tape buffer and screen memory, which tunes leave alone), and when
you quit a tune, it loads the menu again from the card.

The menu also greys out tunes it can't play yet, using only the header and the file's size. Six were grey:

![The first SIDPLAY menu: 14 classic tunes and our two demo tunes, Commando highlighted, six of them in grey](images/21-menu-first.png)

*The first version of the menu, in the simulator: eight classics played, six were grey.*

Three of them (Comic Bakery, The Last Ninja, Rambo) load into `$9B00-$9FFF`, the memory our SD-card system, the
DOS, keeps for itself. The other three (Arkanoid, Ghostbusters, Giana Sisters) are **RSID** tunes. A PSID file is
the tune's code cut out of its game, with an INIT and a PLAY routine any player can call; an RSID tune expects a real C64 around it, with its timers and its video chip's interrupts.

Getting the tunes onto the board's card needed one more piece. Our PC tool, `m64`, copies files onto the
simulator's card through the lab bench. Under WSL the board's USB cable has no ordinary serial port, so Claude
wrote `make board-link`: a small Python bridge that passes bytes between a network port on the PC and the board's
USB chip.

The first try half worked: the board answered `m64 hello`, but listing its card got no answer at all. Claude put a
tiny logging relay between `m64` and the bridge to see every byte. `m64` talks to the lab bench "telnet style",
where the byte 255 is a special signal, so a real 255 is sent twice; the bridge passed both copies on. A hello
contains no 255, but listing a directory means calling the DOS's routine at `$FFC8`, and that address is in the
packet. The bridge now turns two 255s back into one. At 2:25 pm the menu was committed and on the board's card, with eight of the classics playable.

## Circles that aren't round

Next on my list was the screen. "Right now it is slightly wider than taller. So a circle drawn looks stretched."
Was it my monitor?

Claude's answer: very common, and nothing is wrong with our signal. The Mirage 64 sends 640 x 480, a **4:3** picture, the shape
of old monitors. Small LCDs are wide, and many cheap ones stretch whatever they get to fill the panel, so a circle
becomes an oval. It listed the fixes, cheapest first: look for an aspect setting in the monitor's menu; tell the
monitor the shape in the HDMI signal; use another monitor; or send a wide 1280 x 720 picture with our image
enlarged and black bars at the sides, which always works but is a big change.

The second one was a one-line change, so at 3:21 pm I said: "I think we should add 2 anyways, because it doesn't
change anything." Every HDMI frame carries a little description of the picture, the **AVI InfoFrame**. Ours said
"640 x 480" but left the shape field empty. Now it says 4:3:

`boards/primer25k/hdmi_encode.v`
```verilog
    // PB1 RGB; PB2 $18: the picture is 4:3 (M = 01), the active area all of it (R = 1000);
    // PB3 IT content; PB4 VIC 1 (640x480). (Wide monitors that respect the shape show
    // black bars at the sides instead of stretching it; many small ones ignore it.)
    localparam [55:0] AVI_B = 56'h00_00_00_01_80_18_00;
```

The HDMI test checks the new field, the build was flashed to the board, and it was committed at 3:24 pm.

The answer came at the end of the day, when I was back at the monitor. The flag made no difference: this little LCD
doesn't read it. "However, I did find a setting to switch from wide to 4:3 mode. And when I did, now we have black
bars on the monitor, and it looks like the correct aspect ratio." Option 1, the cheapest. The flag stays in, for
monitors that do read it. And the wide 720p mode isn't coming: the C64 and the Apple computers put out 4:3 pictures, and
so should we. "We could always make it wider ourselves ... but that would kind of be going the wrong direction, in
my opinion."

## Thirty pictures a second

My next question: "60 frames a second is great. Nothing ever in the retro days ran that fast." If a game slowed
down to 30, would the CPU and the blitter get more time to draw?

Yes, though neither chip gets faster. The screen still refreshes 60 times a second; at 30, each new picture is
shown twice, so it gets about 33 ms instead of 17. The trap, Claude explained, is dropping to 30 only when busy:
the uneven motion of so many old games. The clean way is a fixed target per game.

That matched what I had in mind: "especially flight simulators running at 30 frames a second will have more time
for their calculations." It went into the roadmap as a decision for the game engine.

## Could it run C64 games?

At 3:45 pm I asked the big one. "I'm just wondering if we have a shot at
taking a C64 ROM and actually being able to play it on top of our existing hardware. If that's not even remotely
possible, then forget about it."

Claude's answer was a table of what's missing. The C64's 6510 CPU has a memory-switching port every game uses, and
games count exact CPU cycles on every screen line. The big one is the video: the C64's VIC-II reads its picture
straight from main memory, and games rely on tricks timed to the cycle. It would take a real VIC-II, two CIA timer
chips, and the disk drive's fast loaders. In practice: a second bitstream, a C64 that shares our CPU,
sound chip, memory and HDMI. Possible (others have built one), but a different machine.

Then it went to work on the songs, which I had also asked for: "I would love to get the other SID songs working."

## Twelve out of fourteen

For the RSID tunes, the player now sets up the C64 the way its own system leaves it at start-up, calls the tune's
INIT, then looks at what INIT chose: an interrupt once per video frame, or a timer, and a handler at `$0314` (the
C64's interrupt vector) or at `$FFFE` (the 6502's own). On every beat it calls that.

For the three tunes that want the DOS's memory, Claude used the two megabytes of banked RAM from chapter 12. While
a tune loads, its bytes for `$9B00-$9FFF` are **parked** in a spare bank. Around every call to the tune they are
swapped in, and afterwards swapped back out, so between calls the DOS finds its memory exactly as it left it:

`sw/apps/sidcore.s`
```asm
call_tune:
        sta jmp_to+1
        stx jmp_to+2
        jsr swap_zp
        lda banks
        sta BANK
        jsr xchg                ; (the tune's bytes for $9B00-$9FFF in, the DOS's out)
        lda song
        ldx #0
        ldy #0
        jsr jmp_to
        sei                     ; (a tune may have switched interrupts on)
        cld                     ; (in case the tune left decimal mode on)
        jsr xchg                ; (and back)
```

That's 2.5 KB copied on every beat, so the CPU runs at its full 25 MHz while a tune is parked.

It didn't work the first time. Comic Bakery answered with `CARD ERROR`. The bug was Claude's: a branch right after
an `STY`. On a 6502, storing a value doesn't change the flags, so the branch went by an older result, and the code
wrote junk into the DOS's memory. Then a test failed, and that was Claude's too: the tempo test started counting
bars when the screen said "AT $", which the new menu printed before the tune had even loaded. It now waits for
the player's "SONG" line.

By 4:18 pm, twelve of the fourteen played in the simulator: Comic Bakery, The Last Ninja, Rambo and Giana Sisters
had joined the first eight. Nothing was grey any more.

![The SIDPLAY menu after the RSID and parking work: the same 16 tunes, none of them grey](images/21-menu.png)

*The menu at the end of the day: nothing is grey.*

Two still don't play. **Ghostbusters** waits forever for its speech to finish. The speech plays through the C64's second
CIA chip at `$DD00`: a timer fires NMI interrupts thousands of times a second, and each one writes a 4-bit sample
into the sound chip's volume register. We don't have that second chip. **Arkanoid**'s first songs never come back from
INIT: they run the game's own main loop. Both hang the machine. The board's reset button gets you out.

![Commando playing in SIDPLAY: title, composer, year, load address, song 1 of 11 at 50 Hz](images/21-commando.png)

*Commando by Rob Hubbard, in the simulator: song 1 of 11, 50 beats a second.*

## Not a C64, but its best tricks

At 4:35 pm I answered the C64 question. "For the C64 hardware, we are not gonna go all the way. I was just asking
if that's feasible, but if it requires a whole new bitstream, then our project will basically be creating a C64
FPGA variant, which is not what we set out to do." Borrowing features was different, "as long as that doesn't
really sacrifice anything else". And one of them I really want: "It would be nice to be able to do voice synthesis
stuff that they did in Ghostbusters."

So the roadmap got **Phase 17b, sampled sound and speech**: a second timer chip at `$DD00` on the CPU's NMI line;
a RESTORE-style key, the C64's escape from a program that hangs, so a stuck tune won't need the reset button; and
the original SID's volume click, the quirk that made 4-bit samples and speech audible on a C64. The test:
Ghostbusters shouting "Ghostbusters!".

I had one more bug: "When I exit out of SIDPLAY, the cursor stops blinking. In fact, it disappears, and the only way
to get it back is to reboot the machine." The menu switches the cursor off and nobody switched it back on. Now
both ways out turn it on again, and the sound test checks it. With an older copy, `POKE 53260,3` brings it back.

At about 4:40 pm the newest SIDPLAY went onto the board's card. To be honest about where this stands: the RSID
and parking player has only been tested in the simulator. I haven't listened to it on the real board yet, and the
four new tunes will get their first hearing on real hardware when I do.

## Next time

Two checks wait for me at the board: whether the monitor now draws round circles, and how the four new tunes
sound on real hardware. After that, on the roadmap: Phase 17b, a second chip at `$DD00` to make Ghostbusters talk.

Deep dive: [Lesson 9: Sound](../docs/lessons/phase-09-sound.md) and
[Lesson 10a: Interrupts](../docs/lessons/phase-10a-interrupts.md) explain the sound chip and how SIDPLAY plays a C64
tune; the menu is [`sw/apps/sidplay.s`](../sw/apps/sidplay.s), the player
[`sw/apps/sidcore.s`](../sw/apps/sidcore.s), the bridge [`sw/tools/board_link.py`](../sw/tools/board_link.py), and
the decisions are in the [roadmap](../ROADMAP.md).

---
title: "Day 10: What if, and STARLANE flies"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-11
chapter: 25
phases: "the 'what if' story; make loads the tools itself; STARLANE milestone 1: flight and combat; the pad in port 2, reverse thrust, engines that take their time, a title theme"
summary: "A morning meant only for polishing the blog gave the whole series its question: what if the Commodore 64 had kept going? In the afternoon our flagship space game took off: a cockpit, a scanner, pirates, and a universe that turns around you."
cover: images/25-wave1.png
---

# Day 10: What if, and STARLANE flies

*Friday was supposed to be a day off: no new hardware, no new code, just some polishing of this blog. By the evening
the series had a new opening chapter, the Mirage 64 had a story to tell, and the space game we designed the night
before was flying on the real board, pirates and all.*

![STARLANE in the simulator: a grey hexagonal station with its docking slot, a red pirate ship on the left, stars, a green crosshair, and below, the cockpit: speed and throttle bars, an elliptical scanner with red and green dots, shield and energy bars, KILLS 0000, WAVE 01](images/25-wave1.png)

*STARLANE, wave 1: the station, a pirate on the left, and the cockpit below with the scanner in the middle.*

## What if?

At 7:27 am I wrote: "I want to alter our blogs a little bit. This is not a work day today."

The night before, in the folder next to this one, the Mirage 2000 had started: a 32-bit machine. Its blog already
told it as the Amiga that never was. Commodore went bankrupt in 1994 while the Amiga's next chipset, AAA, was in
development, and the one planned after it, Hombre, never left paper. I wanted the Mirage 64 told the same way. "So
that's the story we need to paint: what if the Commodore 64 had kept going." The Commodore 128 had already doubled
the memory; a C64 successor, the C65, existed as a prototype and was never sold; and a line that kept going "would
have eventually built something with more video memory, which is what we did, 128 kilobytes of dedicated video
memory, and a much faster CPU."

Claude checked the history before writing a word of it, from the Commodore 64, 128 and 65 articles and the C65's own
system specification from 1991. Two facts made the story almost tell itself. The Commodore 128 already had a second
video chip, the VDC, with **16 KB of video memory of its own**, because its C64 video chip couldn't keep up at 2 MHz.
And the cancelled C65 had **256 colors from a palette of 4,096**, exactly what our video chip has, and a DMA chip
that could copy and fill memory by itself: a blitter, which the Mirage 64 got on Day 8. One thing I had half
remembered didn't hold up: Claude found no successor to the 128 on paper other than the C65, so the blog says just
that.

The prologue now opens with "Let me take you back in time first": 1982, the C64; 1985, the C128; 1991, the C65
cancelled; 1994, the end. Then a table of the four machines side by side, and the "what if": the same soul (a 6502,
BASIC the moment you switch it on, the SID), a few steps further on. It is honest about when we decided this: on
Day 10, not on the first evening. But on Day 9 I had already said it without the words, when I refused to give the
video chip megabytes: "A computer in the 80s might have had a 128 kilobyte video buffer."

At 7:37: "I think the what if header story is a very good concept." The Mirage 2000 will get the same opening, and
one day the two stories might have a website of their own.

At 10:20 one more small thing: "I always have a problem remembering how to set up the environment and do make run."
The toolchains need a script run in every new terminal, and I kept forgetting it. Now the Makefile loads them by
itself when it can't find Verilator, so a plain `make run` works in any terminal, and `make shell` opens one with
everything loaded.

## A universe that turns around you

At 1:07 pm: "Okay, the board is plugged back in, and we can continue the game development for the space game." So
much for the day off.

Claude asked three questions first. The name: the night before I had said "Starlight", which might have been
dictation for STARLANE; I chose **STARLANE**. The screen: a cockpit layout, the 3D view on top and a dashboard below
with a 3D scanner. And what pushing the stick forward should do: nose down, like a plane.

Then it explained how the flying would work, the way Elite did it on a 6502. You never move. You sit at the middle,
looking along one axis, and when you turn, the whole universe turns the other way around you; when you fly forward,
everything slides past you. Every ship keeps its position and three arrows that say which way its side, its roof and
its nose point, all as seen from the cockpit. A turn is two tiny steps for each pair of coordinates:

```text
p = p + q x angle
q = q - p x angle
```

No sines, no cosines, and it stays stable however long you turn. The multiplying is done by the math unit we added
on Day 7. One object's arrows are straightened every frame, because tiny errors add up.

The ships are our own designs: the **JACKAL**, a narrow pirate dart; the **MANTA**, a wider, heavier pirate that joins
from wave 3; and a station shaped like a hexagonal drum, with its docking slot painted on the front face. Each is
the exact convex hull of a list of points, worked out by a script, so every face has the right way out.

There was one thing SPIN3D, our 3D benchmark, never had to do: **clipping**. In a benchmark, an object that touches
the edge of the picture is simply not drawn. In a game, ships slide off the side of the screen all the time. Now
each edge of a face is walked only over the rows that are inside the picture, and each row's ends are held inside
it. A row that ends up entirely outside comes out empty, because the blitter skips a row whose right end is left of
its left end. That rule turned out to be all the clipping the chip needed.

The cockpit is the text screen with 61 characters of our own: bars for the gauges, and the scanner's ellipse cut
into character cells. The dots on the scanner, and the stalks that say whether a ship is above or below you, are
sprites, as is the crosshair. They cost the CPU nothing per frame.

The first build assembled to 14 KB. The test that plays it (starts it, turns, shoots, gets shot) passed all 14 of
its checks on the first run. Then Claude looked at the pictures, and there was no text anywhere: no title, no
cockpit. On this machine the text screen *is* layer 1 of the video chip, and the game's setup had switched layer 1
off. One line removed. With the station and two pirates on screen, it drew **60 pictures a second**.

![The STARLANE title in the simulator: S T A R L A N E in yellow, MILESTONE 1: FLIGHT AND COMBAT, a red pirate ship turning, PRESS FIRE OR ENTER, and the controls listed in the panel below](images/25-starlane-title.png)

*The title screen, with a pirate fighter showing itself off.*

## On the board

Shortly before 2:30 Claude copied the game onto the board's card through the serial link. At 2:31 I reported: "Okay, the
game is running, pretty good frame rate. The controller pad does not work at all. I don't know if it's been
programmed in yet. And there is no music yet. So, but overall, very good progress."

The pad had been programmed in, and in the simulator it flew the ship. Claude asked the board directly: it typed
`PRINT PEEK(55044);PEEK(55045);PEEK(55046)` into BASIC through the serial link, and the board answered `2 0 115`.
Pad 1 wasn't there; pad 2 was there, in analog mode (115 is $73). My controller was plugged into the second port,
and STARLANE only listened to the first. CIRCUIT CHASE had worked because it reads both. Now STARLANE takes
whichever pad answers, and the test plays one game with a pad in the second port only.

![A pirate exploding in front of the crosshair: two yellow laser beams from the bottom corners meet at the middle, orange embers fly apart, KILLS 0001](images/25-boom.png)

*The lasers meet at the crosshair, and a pirate goes up in embers.*

At 2:59, after flying it with the sticks: "It's flying pretty good right now." Two things about the throttle. "We
can't go backwards. Like there's no negative thrust. If I get too close to the station, I can't pull back and
readjust." And the speed followed the throttle almost at once. "When you reduce your throttle, it will take some time
for it to slow the spaceship down for you. Just like if you push the throttle all the way forward, it will take some
time to accelerate. So maybe some of that magic in there would be a little bit helpful and more uniqueness to our
design." About turning I noticed that it doesn't bank like a plane: you change your orientation, then pull back to
change direction. That's how Elite flew too, so it stays.

So the throttle goes into reverse now, down to a quarter of top speed backwards. And the engines have weight: the
throttle lever moves at once, but the speed follows it by an eighth of a unit per frame, about four seconds from a
standstill to full speed and as long to stop. Sideways drift after a turn also fades more slowly, so the ship slides
a little through its turns. In the other flight mode, Newtonian, nothing fades at all: point the nose somewhere else
and you keep drifting the old way until the engines push you otherwise.

![Flight assist off: the cockpit's mode reads NEWTON in yellow, the station is out of view and shows on the scanner behind and below on its stalk, WAVE CLEARED](images/25-newton.png)

*Newtonian flight: we pitched up hard and kept drifting; the scanner shows the station below and behind us.*

And there was music after all. Claude wrote a title theme for the game, our own: A minor, about 128 beats a minute, a
sawtooth bass walking under the chords, a thin pulse arpeggio, and a lead melody on top. It plays on the title
screen only. In flight all three of the sound chip's voices are busy with the laser, the explosions and the engine.
The test checks that the title really makes sound and that a game stops it.

Milestone 1 was committed at 3:13 pm.

## Next time

A place to land: docking at a spinning station, a market, cargo, and a docking computer that took four tries to fly
straight.

Deep dive: the game is [`sw/games/starlane.s`](../sw/games/starlane.s), its ships, characters and music are made by
[`sw/tools/make_starlane_data.py`](../sw/tools/make_starlane_data.py), the test is
[`sim/test/starlane_test.cpp`](../sim/test/starlane_test.cpp), and the design and every decision are in the
[roadmap](../ROADMAP.md) (STARLANE). The new prologue: [What if the Commodore 64 had kept going?](00-prologue.md)

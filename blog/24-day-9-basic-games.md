---
title: "Day 9, evening: Games in BASIC, a flagship, and two sticks"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-10
chapter: 24
phases: "Graphics BASIC v2 and ROCK RAIN; the road to publishing (A, C, B, E); STARLANE designed; the analog sticks on the board"
summary: "A question about resolutions turned into a talk about where to go next. By bedtime a whole arcade game ran in plain BASIC at 60 frames a second, we had designed our own space trading game, and the gamepads' analog sticks were sending numbers from the real board."
cover: images/24-rock-rain.png
---

# Day 9, evening: Games in BASIC, a flagship, and two sticks

*After CIRCUIT CHASE I stopped making games for a moment and asked a plain question about the hardware: what can
it actually show? The answer turned into a longer talk about what the Mirage 64 needs before anyone else sees it.
By the end of the evening a whole arcade game ran in ordinary BASIC at 60 frames a second, we had designed a space
game in the spirit of Elite, and the analog sticks on my gamepad, which the machine had never read, were sending
numbers from the real board.*

![ROCK RAIN in the simulator: a cyan ship at the bottom, grey rocks and a green gem falling through black space full of stars, SCORE 50 SHIPS 1 at the top](images/24-rock-rain.png)

*ROCK RAIN: an arcade game written in about 50 lines of plain BASIC, running in the simulator.*

## What the hardware can show

At 5:20 pm I asked: "Can you first tell me what resolutions our hardware offers, and the color depths at each
resolution?"

Claude's answer was short. The picture that leaves the machine is always the same: 640 x 480, 60 times a second.
Behind the text there are two **layers**, each either 640 x 480 or 320 x 240 (every pixel drawn twice in each
direction), and each with 1, 2, 4 or 8 bits a pixel: 2, 4, 16 or 256 colors, chosen from 4,096. Two limits decide
which combinations work. One is space: 128 KB of video memory, of which 120 KB is left for graphics. The other is
time: the video chip can only fetch about 7 bytes from video memory for every 8 pixels it sends out, for both
layers together. So 320 x 240 in 256 colors fits, and so does 640 x 480 in 4 colors, but 640 x 480 in 256 colors
would need 300 KB.

At 5:30 I wrote back. "Technically, we can bump this up very
easily by designing a new chip with more memory." But I didn't want to. "A computer in the 80s might have had a 128
kilobyte video buffer somehow added to it, but it's not like they would have had megabytes." Where we do bend history: "The only thing we're really cheating here is that we took it to 25 megahertz." And still: "Even a Commodore 64 didn't really do 320 by 240 at 256 colors. It was 16 colors max."

The 4-color mode at 640 x 480 made me think of something else. "I remember the Amiga Intuition was literally a
4-color display at that same resolution, and it looked pretty good." A mode for a desktop one day. So: "I don't think I want to shoot for more resolution." The video memory stays at 128 KB.

Looking back, that answer already held the Mirage 64's whole story: not a modern machine dressed up as an old one,
but what Commodore's 8-bit line could have grown into if it had kept going. The next day I asked for the blog to be
told that way, starting with the [prologue](00-prologue.md).

## Where do we go from here?

Then came the real question. "Do we make more games, or do we do more productive stuff and get into our game
engines... or build Visual Studio plugins for authoring games?" I wasn't sure more small games would help a launch, "unless we build a much more advanced game like a flight
simulator or something."

Claude went through the roadmap and put it this way: a launch needs three things, something to **try**,
something that makes you say **wow**, and a way to **make your own**. The gap was "make your
own". I agreed, and I picked the order, by the roadmap's letters:

- **(A)** Graphics BASIC v2: sprites, sound and input from plain BASIC, proven by a small arcade game.
- **(C)** The flagship: an Elite-style 3D space game of our own, built on the solid 3D of SPIN3DB.
- **(B)** The VS Code extension, version 1.
- **(E)** Launch prep: the browser version updated and hosted, the docs, this blog.

At 6:02 I warned Claude that the board wasn't plugged in. (A) didn't need it.

## ROCK RAIN

On Day 7 the graphics BASIC could draw: `PLOT`, `LINE`, `BOX`, `CIRCLE`. Version 2 makes it play. Ten new words:
`SPRITE` and `SPRDEF` to show and design **sprites** (small pictures the video chip draws over the background by
itself), `HIT` to ask whether two sprites overlap, `JOY` and `KEY` for the pad and the keyboard, `VSYNC` to wait
for the next picture, `SOUND` and `VOLUME` for the sound chip, `LOCATE` to choose where `PRINT` writes, and
`PALETTE` to change a color. Underneath, the core engine (the machine-code library at $8000 that the BASIC calls)
went to version 3, and its table of entry points is now full. To make room, the BASIC side of the extension moved
just below the engine, and BASIC programs still get about 29 KB.

At 6:07 pm Claude committed it with the proof: ROCK RAIN. A ship, rocks raining down, a shot, a gem worth 50
points, a score and three ships. Even the sprites are drawn in BASIC, row by row, from strings of color letters.
This is the heart of the game, the loop that runs once a picture:

`sw/examples/rockrain.bas`:

```basic
300 VSYNC:J=JOY(1)
310 IF J AND 4 THEN X=X-4
320 IF J AND 8 THEN X=X+4
330 IF X<0 THEN X=0
340 IF X>304 THEN X=304
350 SPRITE 0,X,218
```

`VSYNC` is the beat. It waits until the video chip starts a new picture, so if everything else in the loop fits
in a sixtieth of a second, the game runs at 60 frames a second. Does it? Claude measured: with "right" held, the
ship moves 4 pixels a loop and crossed 120 pixels in half a second. That's 30 loops in half a second, 60 a second,
in plain interpreted BASIC, with 9 sprites moving and 13 collision tests every frame. That 25 MHz "cheating" pays off here:
a beginner can write a smooth arcade game without touching assembly.

![An earlier ROCK RAIN screenshot: the same ship, rocks and gem, but on a blue background with the BASIC start-up text and the RUN commands still showing at the top left](images/24-rock-rain-first.png)

*An earlier screenshot: the game was playing, but on BASIC's blue screen, with the typed commands still there. The
version in the repo clears the screen first and makes space black (line 35).*

## Three bugs on the way

The first was in Claude's own machine code. The new keywords reach their code through a table: keyword 11 is entry
0, keyword 12 is entry 1, and so on. On the 6502, subtraction borrows through the **carry flag**, so you set it
with `SEC` first. Claude had left it out, and the `CMP` just before
leaves the carry clear when the number is smaller. So every subtraction took away one too many, and every new
statement ran its neighbour's code. The fix is one instruction and a comment:

`sw/engine/gbasic.s`:

```asm
x_stmt: cmp #11                 ; version 2's statements: 11..17
        bcc @v1
        cmp #18
        bcs @syn2
        sec                     ; (the CMP left C clear)
        sbc #11
```

The second was a variable named `GO`: Microsoft BASIC finds keywords even inside names, and `GO` starts `GOTO`.
The third: BASIC lines longer than about 70 characters are cut off.

## STARLANE, the flagship

Next on the list was (C). At 7:09 I asked for "a short design talk" first, about two things.

The first was files. In the floppy era, "the code had to periodically load whatever it needed, whether it was
execution code or graphical data, constantly". We have no floppies, so I guessed everything would live on the SD
card in the game's own directory. Claude confirmed it, and added: load it all into the 2 MB of
banked RAM at the start, so the game never waits for the card while you play. The galaxy is generated from a seed
number, and saved games go back to the card.

The second was the game itself. I described the Elite I remember: a ship with almost no equipment, star systems
where you "buy low and sell high", money for better lasers and hyperdrives. "What was very interesting about that
game was the docking procedure," until you could buy a docking computer. "What was really fun about it was the
space battles. Pirates would attack you, or you would attack others."

Claude answered with a full proposal and a list of questions. I was listening to the answer read aloud in the Claude
app on my phone, and at 7:19 I wrote back: "Sorry, I had to abort the questions because I wanted to listen to the
entire text." Then I answered anyway. I liked the name Claude suggested, STARLANE. To be honest, my dictation wrote
it down as "Starlight", so STARLANE is the working title until I confirm it. I liked "the concept of the hidden
station that has to be found. There has to be an end goal... that gives a purpose to play." I wanted textured
planets instead of wireframes, and "eventually, we might expand the game to actually land on the planet."

And the flying. The old Elite had a Newtonian mode, "incredibly hard to fly, as you had to point the orientation
of your spacecraft and then apply thrust to change course", and another that "felt more like flying an airplane in
space, which was more enjoyable." Back then all you had was a joystick. "What's important is that now our gamepads
have the analog sticks. We have not incorporated reading those yet at all."

The design in the roadmap: solid shaded 3D from SPIN3DB, a docking tube with a guide beam (and an
auto-dock computer to buy), stations and a ship computer that talk, using the speech samples from earlier in the day,
SID music, and a story thread: find the MIRAGE, a ghost station that moves between systems. Two flight modes,
assisted (like a plane, the default) and Newtonian (assist off: drift, turn, thrust). Six milestones, flight and combat
first. But before any of it, the sticks.

## Two sticks on the real board

Our gamepads are PlayStation 2 style pads that talk a simple serial protocol. A DualShock only sends its sticks
in **analog mode**, and a PlayStation game switches it there with a little sequence of its own: enter "config mode", set analog and lock it,
then leave config mode. Claude taught our gamepad chip to do the same by itself, to ask 9 bytes per exchange
instead of 5, and to put both pads' sticks at $D708-$D70F (0 to 255, 128 in the middle). The simulated pads learned
the same commands, and one bug turned up in the simulator: the first bit of each command byte
was wrong for some commands, so $43 went out as $42. That was committed at 7:30.

At 8:02 pm: "I have plugged in the board to test the controllers."

The real pad answered with ID $F3: it had gone into config mode and stayed there. Claude made an experimental build
that read the stick bytes anyway, and they did report, even from config mode. But the real cause was in the "leave
config mode" command. Its third byte must be $00, and ours went out as $5A. A real pad ignores a command like that.
Our simulated pad hadn't checked that byte, so the tests had passed. Claude fixed the command, made the simulated
pad ignore a wrong third byte the way a real one does, and had the chip repeat the exit for as long as a pad still
answers $F3.

At 8:09: "Looks like it's reading it now." A little BASIC program on the board printed the pad's registers over
and over. The ID read 115, which is $73: a DualShock in analog mode. The stick bytes rested at 123, and one ran up to
255 and back when I pushed a stick. At 8:14: "It looks like everything is showing a value,
including the sticks." The commit went in at 8:18: every button and both sticks, working on the board.

At 8:19 I wrote: "Let's call it a day... shutting down the board now." But the board was still plugged in, so before
I pulled the cable I asked Claude to write the stick build into the board's flash: from now on the Mirage 64 starts
up with analog sticks.

## Next time

STARLANE's first milestone: a ship that flies and fights, steered with the analog sticks.

Deep dive: [Lesson 10c: Sprites](../docs/lessons/phase-10c-sprites.md),
[Lesson 10d: Gamepads and a game](../docs/lessons/phase-10d-gamepads-game.md) and
[Lesson 10b: Layers](../docs/lessons/phase-10b-layers.md) (where the 7-bytes-per-8-pixels budget comes from). The
game is [`sw/examples/rockrain.bas`](../sw/examples/rockrain.bas), the new BASIC words are in
[`sw/engine/gbasic.s`](../sw/engine/gbasic.s), the sticks in [`rtl/io/gamepad.v`](../rtl/io/gamepad.v), and the
plan, including STARLANE, is in the [roadmap](../ROADMAP.md).

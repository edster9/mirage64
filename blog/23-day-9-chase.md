---
title: "Day 9: Our programs talk, and a spark runs a maze"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-10
chapter: 23
phases: "17b: samples for our own programs (wav2smp, BLOAD, SAMPLE, TALK); the first arcade game: CIRCUIT CHASE"
summary: "An afternoon away from the board: our own programs learn to talk the way C64 games did, and in under an hour after I asked for one more big thing, the Mirage 64 has its first arcade game, a maze chase on a circuit board."
cover: images/23-chase-play.png
---

# Day 9: Our programs talk, and a spark runs a maze

*By lunchtime the Mirage 64 could play Ghostbusters' famous shout (chapter 22). But that was a C64 tune doing the
talking. In the afternoon, while I was out, our own programs learned to talk. When I came home I wanted "one more
major item" to close the day, and by ten to five we had our first arcade game: a spark on a circuit board, chased
by four glitches.*

![CIRCUIT CHASE in the simulator: a green circuit board with copper traces as the maze, yellow dots along its corridors, a red, a pink, an orange and a cyan glitch hunting, and BLIP, a bright spark, near the bottom](images/23-chase-play.png)

*CIRCUIT CHASE in the simulator. BLIP, the spark, is near the bottom; CRASH (red), LAG (pink), STUCK (orange) and
LOOP (cyan) are out of their home and hunting. 22 dots eaten, 253 to go.*

## While I was away

At 12:55, still out, I asked Claude: "I will be home not so soon, so is there anything else on our
roadmap that we want to do right now?" Claude laid out what was left, and I picked the item called "Samples for our
games".

The idea comes straight from the morning. A C64 game talks by writing numbers to the sound chip's **volume
register**, thousands of times a second. That register has only 4 bits (0 to 15), but the original sound chip has a
small electrical offset, so changing the volume moves the speaker, even with no note playing. Write the volume fast
enough and you get a crude voice. The C64 used a timer for the beat: each time the timer runs out it raises an
**NMI**, a non-maskable interrupt, a tap on the CPU's shoulder that can't be ignored, and the handler writes the next
sample. Ghostbusters does exactly that, and in the morning we had built the second timer chip it needs.

What we didn't have was a way for *our* programs to do it. By 13:44 Claude had committed three pieces:

- **wav2smp**, a small tool on the PC that turns any WAV file into a `.SMP` file: resampled to 8,000 samples a
  second, its loudness evened out, 4 bits a sample, an end marker. It also glides from full volume into the sound
  and back out again over 25 milliseconds, so there's no click at either end.
- Two new routines in the **core engine** (the library our programs call): **BLOAD**, which loads a file from the
  SD card into banked RAM (the 2 MB on the memory module, seen through a window at `$A000`), and **SAMPLE**, which
  plays a sample from there through timer 2's NMI. The handler touches no zero page, the 6502's precious first 256
  bytes, so it can play while anything else runs, BASIC included.
- A **SAMPLE** command in the graphics BASIC, and a little example program, TALK:

`sw/examples/talk.bas`
```basic
60 SAMPLE "VOICE.SMP",20
70 PRINT "ANY KEY: AGAIN   Q: STOP"
80 SAMPLE 20
90 GET K$:IF K$="" THEN 90
100 IF K$<>"Q" AND K$<>CHR$(113) THEN 80
110 SAMPLE 0
```

Line 60 loads the sample into bank 20, line 80 plays it, and the program goes on while it plays. The test that
proves it, `make test-engine`, plays a 500 Hz test tone from BASIC and measures it at the audio pins of the
simulated machine while BASIC keeps working. Claude also tried it on the real board while I was away: it ran.

For the demo, Claude made a voice with Windows' own built-in text-to-speech. That voice is not in the repository:
we couldn't be sure of its licence. The tool is there for anyone's own recordings, and that was my plan too.

## "It says welcome to Mirage 64"

I got home and tried it at 15:40. "I did the gbasic and did the run talk, and it says welcome to Mirage 64. It
sounds pretty good. I mean, for a 4-bit sound conversion, I will have to test my own voice conversion to see how it
would sound like, but overall good."

And I found a bug by using it. The program says "Q: STOP", so I pressed Q, and it played again. Only Page Up (our
RESTORE key, from the morning) got me out. Claude found the reason: line 100 only compared what I typed with a
capital "Q", and the board's USB keyboard gives a lowercase "q", character 113. That's the `CHR$(113)` at the end of
line 100 now.

The same message had a report about Ghostbusters too: a small hiccup in the music about every three seconds. That
fix went in at 15:50, and by 15:57 I could write "the Ghostbuster sounds perfect now. No hiccups, no nothing."

## One more major item

Then I asked for the day's last big thing: "let's take a look at what's left on our roadmap... I want to wrap up
today by finishing one more major item to call it a good, successful day." Claude went through what was left, and I
picked a first arcade game in the maze-chase genre, the kind Pac-Man made famous.

The plan was that everything would be our own: the name, the theme, the maze, the characters, the
sounds. What came out is **CIRCUIT CHASE**. You are **BLIP**, a spark running the traces of a circuit board, eating
energy dots. Four **glitches** hunt you, and each hunts its own way:

- **CRASH** (red) goes straight at BLIP.
- **LAG** (pink) aims where BLIP will be: 4 cells ahead of it.
- **LOOP** (cyan) chases from afar, but up close it loses its nerve and runs to its corner.
- **STUCK** (orange) is confused: it chases BLIP's mirror image across the board.

That's how the genre has always worked: simple rules, lively chases. At each crossing a glitch takes the turn that
brings it nearest its target, and it never turns back. Only the target differs, and STUCK's is three subtractions:

`sw/games/chase.s`
```
t_stuck:                                ; BLIP's mirror image across the board
        jsr blip_cell
        lda #MAZE_W - 1
        sec
        sbc tx
        sta tx
        lda #MAZE_H - 1
        sec
        sbc ty
        sta ty
        ; fall into choose
```

Every so often all four "scatter" to their corners for a while. Four **debug chips** in the corners of the maze turn
them green and harmless for a few seconds. Catch one then (200 points, then 400, 800, 1600) and its eyes run home
to be fixed. Clear every dot and the next board comes, faster.

![The same board a moment after BLIP took the debug chip on the left: two glitches near the top are green, the cyan and the orange one are still waiting in their home box](images/23-chase-green.png)

*BLIP (on the left) has just taken a debug chip. The two glitches already out are green and harmless; the cyan and
the orange are still waiting in their home.*

The machine's parts all have a job. The board is layer 0, built from 8 x 8 tiles; an eaten dot is just its map entry
changed to the empty tile. The score is the text layer on top. BLIP and the glitches are 16 x 16 hardware sprites,
one image recolored through the sprite palettes (that's how a glitch turns green). The video chip's interrupt at
each new picture is the game's heartbeat, 60 times a second, and it also plays the sound effects and a short
original jingle on the sound chip. And because the afternoon gave us SAMPLE, BLIP can talk: if `CHASE/READY.SMP` and
`CHASE/OVER.SMP` are on the card, the game says them.

## Made by a script, checked by a script

None of the graphics were drawn in a paint program. A Python script, `make_chase_data.py`, makes the maze, the
tiles, the sprites and the palette. The maze is written as text, the left half and the middle column, and mirrored.
Each wall tile is drawn from its neighbours: a copper trace runs toward every neighbouring wall, with a pad where a
trace ends or branches, so the walls look like a real circuit board.

The script also checks the maze before the game is built: one start, and every one of the **275 dots** reachable from
it. The maze was designed with no dead ends and with a tunnel that wraps from one side to the other.

![The maze and the sprites as the script makes them: the full circuit-board maze on the left; on the right BLIP's three spark frames, a red and a pink glitch, the eyes, and the rings of BLIP's burst](images/23-chase-made-by-script.png)

*Everything the script makes, before the game runs: the maze from its tiles, and the sprites drawn by code (BLIP's
spark, a glitch, its eyes, and the burst when BLIP is caught).*

## What went wrong on the way

Not everything worked the first time, and Claude reported each problem as it found it:

- **The CPU ran into the maze.** The first build put the game's data in front of its code, and the 6502 ended up
  running the maze as if it were instructions. The data now comes after the code.
- **A variable on top of BLIP.** One zero-page variable sat on the same bytes as BLIP's X position. It moved.
- **Eyes that never got home.** At first the caught glitches' eyes used the same rule as the hunt: at each crossing,
  the turn nearest home. Near the home box that greedy rule sent them round and round underneath it, forever. The fix
  went into the script: a **breadth-first search** spreads out from the door of the home box one step at a time,
  so every corridor cell learns which way is shortest. That's a table, and the eyes just follow it.
- **Messages on a busy board.** In this mode the text layer has no solid background of its own, so a message
  would sit right on top of the copper traces. So a message punches a hole in the board: the game blanks the board
  cells under it while it shows, then puts them back as they are, eaten dots still eaten.

![READY! after BLIP was caught: BLIPS 2 at the bottom, the score 300, the glitches back in their home, and READY! in yellow on a black strip cut into the board](images/23-chase-ready.png)

*After BLIP was caught: one BLIP fewer, the glitches back home, and READY! on the black strip the game cuts into the
board while it shows.*

A test, `make test-chase`, plays the game the way I would, with the keyboard: Enter starts, the arrows steer, BLIP
eats dots, the glitches leave home. Some moments are set up by moving the actors in memory: a debug chip, a catch,
the eyes getting home, a death, a cleared board, and ESC back to BASIC. The game was committed at 16:50, 53 minutes
after I asked: 2,323 lines of 6502 assembly, 346 lines of Python for the data, and the test.

## "Are you just inventing?"

At 16:51 I asked something I'd been wondering about. "How are you doing these games? Are you
using open source projects and converting it to ours, or you're just inventing something on your own?" My favorites
are Galaga and Asteroids, and I knew their ROMs are around, running in emulators.

Claude's answer was straightforward. Everything in our games is our own. The mechanics of a genre, a maze with dots
and chasers or a ship shooting rocks, are free for anyone to use. The code, the art, the names and the levels of
the originals are not. The original ROMs are copyrighted, and they wouldn't run on our machine anyway: Asteroids
runs on a 6502, but on Atari's hardware with its vector display, and Galaga uses three Z80 CPUs. To run them we'd
have to build their hardware, not port a program. What Claude suggested instead was our own takes on the games I
love: a formation shooter, and a rock blaster drawn with the blitter's lines, the way the vector screen did it.

At 17:20 I'd played it: "That was pretty good and informative about what is available and what we can and cannot
do. I played the chase game and it's very nice. It looks perfect. Obviously, could use some improvements here and
there, but for a first try, it's absolutely perfect."

## Try it yourself

```sh
make test-chase        # the game, played by the test
```

Then in the lab bench or the browser: `RUN "GAMES/CHASE"`. Arrows, WASD or a gamepad steer; ENTER, SPACE or START
play and pause. For speech in your own programs: `python3 sw/tools/wav2smp.py me.wav VOICE.SMP`, copy it onto the
card, `RUN "GBASIC"`, then `RUN "TALK"`.

## Next time

The evening: what the hardware's screens can really do, where to go next, and a much bigger game takes shape.

Deep dive: the sound chip in [Lesson 9: Sound](../docs/lessons/phase-09-sound.md), interrupts in
[Lesson 10a](../docs/lessons/phase-10a-interrupts.md), layers and tiles in
[Lesson 10b](../docs/lessons/phase-10b-layers.md), sprites in [Lesson 10c](../docs/lessons/phase-10c-sprites.md).
The game is [`sw/games/chase.s`](../sw/games/chase.s), its data [`sw/tools/make_chase_data.py`](../sw/tools/make_chase_data.py),
its test [`sim/test/chase_test.cpp`](../sim/test/chase_test.cpp); the samples are
[`sw/tools/wav2smp.py`](../sw/tools/wav2smp.py) and [`sw/engine/engine.s`](../sw/engine/engine.s); the decisions are
in the [roadmap](../ROADMAP.md) (Phase 17b and "Games, the first").

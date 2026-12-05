---
title: "Day 4: Gamepads, our first game, and a speed pass"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-04
chapter: 7
phases: "10d, speed pass 1"
summary: "Two PlayStation gamepads in Verilog, MIRAGE PATROL (a side-scrolling shooter that tests itself), and a speed pass built around my idea of switching off the chips you don't need."
cover: images/07-patrol.png
---

# Day 4: Gamepads, our first game, and a speed pass

*Friday morning I skipped the plan and asked for the fun part first: gamepads and a game. Within an hour and a half
the Mirage 64 had a real gamepad controller in Verilog and an original side-scrolling shooter that plays itself in
its test. It ran in slow motion, though, so the rest of the morning went into speed, starting from an idea of mine:
a computer whose chips you can unplug.*

## Game first

The night before, we had agreed the speed pass came next. At 5:34 am I typed "ok ready for phase 10d" instead:
gamepads and a game first, speed after.

Two pieces had to be built. The first was the **gamepads**. On the real board they'll be two wired PlayStation-style
pads on a Sipeed module that plugs into one of the FPGA board's PMOD connectors (small 12-pin sockets). Back on
Wednesday I had said that, for the software version, keyboard mappings would do, as long as the real controller
logic was written in Verilog. That's what Claude built: a chip at `$D700` that speaks the PlayStation pad protocol
on four wires, a cousin of the SPI the SD card uses, with the bits the other way round. It polls both pads about 90
times a second and leaves the 16 buttons of each in two registers, 1 = pressed.

In the simulator, two virtual pads answer on the same wires, bit by bit, just like the virtual SD card. The lab
bench draws them on the board panel, the buttons light up as the chip reads them, and **F9** makes the keyboard play
pad 1: arrows for the D-pad, Z to fire, Enter for START.

![The board panel with two gamepads](images/07-pads.png)

*The board panel: the heartbeat LED, and the two simulated pads. You can hold a button down with the mouse.*

The second piece was the game, and a minute after I said go, Claude stopped to ask me: "Which kind of original game
should the 10d milestone be?" It would use the gamepads, sprites, tile layers, raster interrupts and the sound chip.
The options it laid out:

- **Side-scrolling shooter** (Claude's recommendation): a ship flying over a parallax landscape like HILLS, waves of
  enemies, bullets, explosions, SID music and sound effects. Uses everything we had built. Medium size.
- **Brick breaker:** paddle, ball, a wall of tile bricks. The smallest and quickest, but no scrolling or parallax.
- **Jump-and-run platformer:** the most game-like, and the biggest job: physics, tile collisions, level data.
- **Two-player duel:** one screen, both pads at once, for example two tanks in a maze.

I picked the recommendation: **a side-scrolling shooter**.

## MIRAGE PATROL

At 6:49 am I asked whether Claude was finished or still waiting. Six minutes later the report came in: Phase 10d
done, Phase 10 complete, all 13 test suites passing.

**MIRAGE PATROL** uses everything the day before had built:

- the landscape from HILLS on the back layer, three bands scrolling at three speeds through raster interrupts;
- 27 sprites: the ship with a flickering flame, 6 shots, 12 enemies, 8 enemy shots, explosions;
- the end-of-picture interrupt as the game's heartbeat: wait for it, do one picture's work, wait again;
- music on the sound chip (a bass line and an arpeggio) and effects on the third voice;
- the score line on the text layer, in 40 columns.

Three kinds of enemies come at you: green saucers in a sine-wave snake, fast darts that steer towards you, and slow
pods that take three hits and shoot back. Every 8 groups the game gets faster.

![MIRAGE PATROL](images/07-patrol.png)

*MIRAGE PATROL: green saucers, a pod, the ship's shots, and the HILLS landscape scrolling behind.*

A nice detail is how the art is made. Every sprite is drawn as text in the source, one character per pixel,
and an assembler macro turns each row into bytes:

`sw/games/patrol.s`
```asm
img_dart:
        PIX "................"
        PIX "............AA.."
        PIX "..........AABB.."
        PIX "........AABBB..."
        PIX "......AAABBB...."
        PIX "....AAAA99BB...."
        PIX "..AAAA99998BBBB."
        PIX "AAAA99881188BBBB"
        ...
```

Each letter or digit is a color number. You can see the dart's shape just by looking at the code.

The test, `make test-game`, plays the game itself through the simulated pads: it presses START, flies up, fires,
scores, gets hit three times, reaches GAME OVER and goes back to BASIC, checking the game's variables along the way.
It found three bugs before I ever played:

- **The ship was white stripes.** Part of its picture's address was worked out by the linker, which silently made it
  0, so the chip drew the text screen's memory instead.
- **Only pods ever came.** The simple random number formula repeated its low bits every 4 calls, in step with the
  spawn timer. A proper shift-register generator fixed it.
- **The first title screen showed a garbage score**, because it was never set before the first game.

Claude's report said it plainly: the simulation ran at about a fifth of real speed, so the game played in slow
motion in the lab bench. On the FPGA it will run at full speed. The speed pass we had put off came next.

## "Make our hardware a little modular"

At 7:02 am I sent a long message. Yes, a speed pass, and a thorough one. But I also had an idea. Some chips aren't
essential for every job. If I'm building a game and want faster video, I could switch off the sound chip. Sprites
are sometimes needed and sometimes not. Why not make the hardware modular, with flags to turn non-essential chips
off in the simulation? And maybe try more threads, running different parts of the circuit at the same time, if
that was even possible. I called it what it is: an ongoing job, "as we get better and better at it".

Claude's plan: **measure first**, so we'd know where the time goes instead of guessing. It admitted its own guesses
in Phase 10b had been wrong twice. Then optimize, biggest cost first, keeping a change only if it measurably helps.
Then my build profiles. Then another look at threads.

It took a while. At 8:08 am I asked if the benchmarks were still running. At 9:29 am I asked again, and got a
progress report: 11 of 12 test suites passing with the new setting, the game test still playing.

What the morning found:

- **A profiler of our own.** The usual tool, gprof, made the model about 100 times slower, which made it useless.
  So Claude built a small **sampling profiler**: a timer interrupts the simulator about 1,000 times a second, notes
  which line of the generated C++ was running, and a script names the chip and the signal on that line. It showed
  many small chips doing work on every one of the 25 million clocks a second, even when idle.
- **One setting, +13-17%.** Verilator splits each block of Verilog into pieces, roughly one per register, and each
  piece re-checks its own conditions on every clock. `-fno-split` keeps a block whole.
- **Idle chips skip their whole block.** With blocks whole, one check at the top can skip everything on clocks where
  nothing can change. The rule that keeps it the same hardware: skip only when no register would change anyway.
  That applied to the layers, the sprite engine and the serial port, which became our own: the same design clock for
  clock as the nandland UART we had used since Day 2, plus the guard. The originals stay in the repo, with credit.
- **Threads: measured and dropped.** 2 threads were about 20% slower, 4 about 30% slower. Each simulated clock is
  only about 40 ns of work, and making threads wait for each other on every clock costs more than splitting the work
  saves.

And my idea became **build profiles**. Each optional chip got a switch: `make run PROFILE=lean` leaves out the sound
chip, the sprites, the back layer and the gamepads, or `make run NO="sound pads"` picks them one by one. A left-out
chip's logic isn't even compiled into the simulator, but it keeps its pins and registers, so programs and the
debugger still work. The lab bench says what's missing in the title bar and on the board panel, and the schematic
draws those chips dashed, "not fitted in this build". The tests and the FPGA always get the whole machine.

The two commits went in at 9:32 and 10:18 am. The numbers, best of several runs (WSL is noisy: the same program
measured 4.30 and then 3.86 MHz a few minutes apart):

| Simulated master clock | Phase 10d | After speed pass 1 | |
|---|---|---|---|
| BASIC idle | 4.19 MHz | 5.07 MHz | +21% |
| BASIC printing | 3.87 MHz | 4.89 MHz | +26% |
| MIRAGE PATROL playing | 4.10 MHz | 5.26 MHz | +28% |
| BASIC printing, `PROFILE=lean` | | 6.22 MHz | another +27% |
| browser, multi-threaded | ~3.0 MHz | 4.2 MHz | |

(These are the model alone, built the same way each time, so changes can be compared fairly. The real machine's
master clock is 25 MHz.)

Not a tenfold jump. But the game gained the most, and the lean profile, my idea, gave the biggest single step on top.
That's how these days go: I bring the wishes and the "what if", Claude measures, builds and tells me straight which
ideas paid off and which didn't, like the threads.

At 10:25 am I wrote back: "It looks great. I love what I'm seeing." I already had the FPGA board itself, but not
the SD card and HDMI modules, so the real hardware would have to wait. "Let's move to the Zork phase."

## Try it yourself

```sh
make run
```

`RUN "GAMES/PATROL"`, then F9 (the keyboard becomes pad 1), Enter for START, arrows to fly, Z to fire. SELECT
(right Shift) on the title screen goes back to BASIC. For the speed numbers: `make speed`, and
`make run PROFILE=lean` for the lean machine.

## Next time

Zork, the reason this project exists. It needs more memory than a 6502 can see, and an interpreter: someone else's,
or our own?

Deep dive: [Lesson 10d: gamepads and a game](../docs/lessons/phase-10d-gamepads-game.md) ·
[Speed pass 1](../docs/lessons/speed-pass-1.md)

---
title: "Day 7, late afternoon: Sound, a license, and a maze"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-08
chapter: 17
phases: "13: HDMI sound (simulated); 14: first publication (the license); 15: MAZE3D, a first-person maze"
summary: "After SPIN3D I took stock: the plan rewritten around games, a license so everyone can use the Mirage 64, real HDMI with sound ready for the extractor in the mail, and a Wolfenstein-style maze to prove the next step is possible."
cover: images/17-maze3d.png
---

# Day 7, late afternoon: Sound, a license, and a maze

*SPIN3D had gone round on the monitor, and I said what I thought of it: "From what I saw, it was way more than
anything a Commodore 64 could even dream of offering in graphics capabilities. What I was seeing rivaled almost an
Amiga level demo experience with the frame rate and the capabilities of the 3D objects that you were rendering."
Then I asked the bigger question, where do we go from here, and left the house. The board was unplugged; the rest
of the afternoon happened in the simulator.*

![MAZE3D in the simulator: a brick corridor in perspective, grey ceiling, brown floor, and the blue dashboard reading 30 frames per second at that moment](images/17-maze3d.png)

*MAZE3D, walking down a corridor of its maze.*

## The plan, rewritten

The roadmap had been written for the first goal, BASIC and Zork, reached days ago. Its Phase 12, "onto the real FPGA",
had been reached too, along the way, in the board work of chapters 10 to 16. Claude rewrote the front of it
around where we are now: the machine runs on the real board, and SPIN3D showed what it can do, so the next goals
are about games. In order:

1. **Sound on the board**, because the HDMI audio extractor and a little speaker I ordered arrive any day, and
   MIRAGE PATROL with its music will be the "full game and sound" demo that ends this first journey.
2. **Publishing** that journey.
3. **A first-person maze**, to prove it can be done.
4. Then the graphics BASIC, the game tools, and the games: our own takes on the classic arcade ideas, and one day
   an Elite-style space game.

## A license

I left the choice to Claude, with one condition: "I am not doing this to make money. This is to be shared with
everybody." It chose the **MIT license** for everything we wrote (the hardware, the software, the tools: use it,
change it, sell it, just keep the notice) and **Creative Commons Attribution** for this blog. Before that, it
checked everything the Mirage 64 borrows: the 6502 core, Microsoft's BASIC, Zork, the USB core, the font, the
UART we started from. All of them allow this. One had no license line in its files, so a helper agent looked it
up at the source: MIT too, and its license file now sits next to it.

## Sound, the HDMI way

Our HDMI output only sent pictures. Strictly speaking it spoke DVI, the older picture-only subset that every HDMI
monitor accepts. Sound needs the real thing: **data islands**, short bursts of data in the gaps between picture
lines, each one announced by a preamble and fenced by "guard bands" the receiver locks on to. In them go small
packets, each with its own error correction: the sound samples, four at a time; a description of the picture and
one of the sound; and a pair of numbers, N and CTS, from which the receiver rebuilds the exact 48 kHz clock the
samples were made with.

That last one had a trap. Our sound chip counts its 48,000 samples a second on a 25.175 MHz clock, but the board
runs at 25.2 MHz, so on the board the true rate is 48,048 a second. The textbook numbers for 48 kHz would make the
receiver play 0.1% too slowly, and its buffer would overflow now and then, as clicks. Claude worked out that one
value, CTS = 25175, matches the chip on any clock.

The details of HDMI have to be exactly right or a TV simply ignores the sound, so Claude had them checked against
a well-known open-source HDMI core that works on real TVs. Then it wrote a test that decodes our output the way a
TV's receiver does: every pixel of the picture, every packet's error correction, the descriptions' checksums, and
every one of 3,212 sound samples, in order. All of it passed, and the whole machine, with the sound chip back in (the board build had left it out until now:
nothing could play its sound),
still fits the FPGA with a third of its logic to spare. What no test can do is the last step: hearing it. That waits for
the extractor.

## A maze

My request: "I'd like to make a minimalistic Wolfenstein clone game. It does not need to be a full-blown game. It
just has to show the very basics of going down a very, very simple maze, just to prove that it is
possible, it's feasible."

**MAZE3D** does it the way Wolfenstein 3D did on the PC in 1992: raycasting. The maze is a 16 x 16 grid. For each
of 160 columns of the screen, a ray goes out from the player and steps from grid line to grid line, with only
additions, until it enters a wall; its distance says how tall that wall is on the screen, and where it hit says
which column of the wall's picture to draw. Two tricks make it fit a 6502:

- **The picture has 16 colors, 4 bits a pixel**, so one byte is two pixels: a column of the view is one byte a row,
  and the video chip's port, stepping 160 bytes (one row) after every write, walks down it by itself. Each column
  is a run of ceiling, the wall's texture stretched to its height, and a run of floor.
- **The textures**, 64 x 64 pictures of brick and stone, are drawn by a Python script from simple rules, in a lit
  and a shaded version: walls facing east or west are darker, as in Wolfenstein, which makes corners easy to read.

It starts with a tour (the script finds the shortest paths between a few points of the maze); the pad or the arrow
keys take over. In the simulator it ran correctly the first time, and walks the maze at **26 to 29 frames a
second**: smooth. Most of the time goes into drawing the wall pixels, 23 CPU cycles each; there are known ways to
go faster if a real game needs it.

## Next time

The extractor and the speaker: the new build on the board, the picture checked again, and then, for the first
time, the Mirage 64's sound coming out of a speaker. And MAZE3D on the real monitor.

Deep dive: the HDMI encoder at [`boards/primer25k/hdmi_encode.v`](../boards/primer25k/hdmi_encode.v) and its test
at [`sim/test/hdmi_test.cpp`](../sim/test/hdmi_test.cpp), the maze at [`sw/demos/maze3d.s`](../sw/demos/maze3d.s),
the license at [`LICENSE`](../LICENSE), and the roadmap's [plan](../ROADMAP.md).

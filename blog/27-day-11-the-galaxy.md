---
title: "Day 11: Going public, and a galaxy"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-12
chapter: 27
phases: "14, STARLANE milestone 3"
summary: "The project goes public with its blog as a website; docking works on the real board; the turns get a little inertia; and STARLANE gets 64 star systems, a chart, hyperspace and planets."
cover: images/27-arrived.png
---

# Day 11: Going public, and a galaxy

*A Saturday. In the morning the Mirage 64 stopped being a private folder: the code went public on GitHub and this
blog became a website. Then the board came back on the desk, I docked a spaceship by hand for the first time, asked
for softer controls, and went out. While I was away, STARLANE got a galaxy.*

## Going public

At 7:06 am I handed Claude a long brief. It covered how to make the Mirage 64 public the same way the Mirage 2000
next door had been: a check of the whole history for anything personal or copyrighted, a licence, a README that
says who made it, and the blog published as a website. One rule in it mattered most to me: if anything
copyrighted was ever committed, stop and tell me first, because cleaning it out means rewriting history, and that
is my call.

Nothing like that turned up. The C64 tunes I play on the machine were never committed (they live in a folder git
ignores), every commit was made under GitHub's no-reply address, and the third-party code we use (the 6502 core,
Microsoft's BASIC, the Zork story files, the HDMI design we learned from) is all under licences that allow it,
listed now in the README. I decided to put my name on it: the README, the licence and this blog now say who I am
and how to reach me.

One thing held us up for a while: another Claude session, the one building the Mirage 2000, was changing how both
projects find their toolchains. Its fix arrived at 8:00 am as a commit in this repo, a `make doctor` that checks
your setup and tells you what's missing. "And now we can finish and publish this and make it all public," I said.

So, in this order: push, make the repository public, and only then switch on GitHub Pages. Claude then fetched the
live pages to check they loaded. As a last test it cloned the public repository into an empty folder, like a stranger
would, and ran `make doctor` and the CPU test there in a bare shell. Both passed. The story you're reading is at
<https://edster9.github.io/mirage64/>, rebuilt every time we push.

## Docking by hand, and a little inertia

At 10:52 the board was plugged in again. Yesterday's milestone 2 (docking, the station, the market) had been on its
card since the evening, untried. Eight minutes later:

"I'm able to dock. And I did some trading and stuff like that, and the menus and all that stuff. So all that stuff
is good."

Then the real feedback. The controls felt too direct: push the stick left and the ship starts rolling at once.
"This is supposed to be assisted flight and not like 100% direct feedback. Kind of like the tuning we did for the
accelerator, decelerator. We need to apply those to the controls also, but not too much."

Claude's fix was small, the same idea as the throttle's. The stick no longer sets how fast the ship turns. It sets
how fast you *want* to turn, and the rate the ship actually turns at moves towards that by a fixed step each frame:
3 steps a sixtieth of a second for roll and pitch (out of 64 at full stick), 2 for yaw. Full rate takes about a
third of a second to build up, and the same to die away when you let go. Small stick movements, the ones you aim
with, still arrive in a frame or two. The docking computer is left out of it: it sets its own turn rates and
needs them exactly.

The test now watches the ramp: pitch rate 6 after 50 milliseconds, the full 64 while held, still 58 just after
letting go, then 0. It was committed at 11:30 and copied to the board over the serial cable, untried by hand, because by then:

"I'm not in front of the computer right now, so I can't test, but I will later. So you might as well do the
milestone 3, and then I will do more flight testing."

## The galaxy

Milestone 3 was the galaxy: other star systems, a way to travel between them, a map, and prices that differ from
star to star, so trading finally pays. Usually the big choices are mine. This time I'd left them to Claude, and it
wrote them down in the roadmap so I can overrule any of them:

- **64 systems.** Not generated on the Mirage at run time, but when the game is built: a Python script places them
  on a 256 by 128 chart from a fixed seed, names them from syllables of our own (SELTIS, KARLIA, NOVELLIA,
  FALBIS...), and checks that every system can be reached from every other on a full tank. If a seed leaves one
  stranded, it tries the next. Every game has the same galaxy, and the game carries only the tables.
- **Eight economies of our own**: farming, mining, industrial, high tech, ocean world, capital, frontier and
  refinery. Each makes some goods cheaply and pays well for others. A farming world sells food cheap and wants
  machinery, an industrial one the other way round, and that difference is a trade route.
- **Five levels of security**, from LAWLESS to SECURE: how often pirates come and how many in a wave.
- **Fuel**: a tank holds 7.0 light years. Filling it is cheap (0.2 credits a tenth of a light year), and it's sold
  on the station's equipment page.
- **HAVEN**, where every game starts, is in the middle of the chart: industrial, unsettled.

The distance between two systems needs a square root, on a 6502. Claude's version uses our math unit to add the
two squares, then works the root out two bits at a time in twelve steps, the way you'd do it with pencil and
paper. The Python script uses the same formula, so the game and the galaxy check agree to the tenth.

![The station's chart: dots for 64 systems in their planets' colours, a green circle for the fuel's reach, a gold line from HAVEN to FALBIS, the crosshair on FALBIS, and below it: FALBIS 3.1 LY, FARMING, SECURE](images/27-chart.png)

*The new CHART page at the station. Each dot is a system, in the colour of its planet. The green circle is how far a
full tank reaches. UP and DOWN go through the systems nearest first; FIRE sets the course.*

To jump, you launch, fly clear and press L1 (or H on the keyboard). The drive refuses to start within 2048 units of
the station or a pirate, so a jump is no instant escape from a fight. Then there's a three-second countdown (L1
again cancels it), and the docking tube comes back, now in violet and cyan and twice as fast:

![Hyperspace: violet and cyan rectangles rushing towards the viewer, HYPERSPACE written above](images/27-hyperspace.png)

## A planet in every sky

Each system has a planet: a colour (six new colour ramps: ocean, jungle, desert, rust, ice and ash), plain or
banded, a size, and a place beyond the station. Drawing a lit ball on a 6502 sounds expensive. Claude's trick made it
cheap:

- A ball looks the same from every direction, so the planet is never turned like a ship. Only its middle and its
  radius are projected.
- The disc is drawn dark, then the lit part is drawn over it. The lit part is the same disc cut by a second disc,
  shifted towards the light. With the sun behind you the two discs coincide and the planet is full. With the sun
  behind the planet they barely overlap and you see a thin sliver.
- Each row's width comes from a small table made for that radius, walked down row by row with nothing but
  additions: no square roots at all.
- The blitter fills it as a couple of span jobs (one per band on a banded planet), the same way it fills the ships'
  faces.

![HAVEN's station with a large rust-coloured planet beyond it, lit from the upper left, its lower right in shadow](images/27-planet.png)

*HAVEN, at the start of every game: the station ahead, a rust world behind it.*

The first test said the planet had drawn 0 pixels. Claude added counters to the drawing routine and found it was
never being called at all. The cause turned out to be a bug from milestone 1. Before drawing, the objects are sorted
far to near, and when an object belonged at the very front of the list, the sort wrote it 255 bytes past the list
instead (on a 6502, an index of 255 means "255 further on", not "one back"). Before, that only happened when a pirate
was farther away than the station, and it vanished for one frame. The planet is always the farthest thing, so it
vanished every frame. A one-line fix, and there it was.

There was one more surprise: the program had grown from 19.8 KB to 25 KB, past the address where the face filler
keeps its tables. Those moved higher in memory, and the build now stops with an error if the program ever grows into
its own work space again.

## Somewhere else

The test now flies the whole loop: at HAVEN it opens the chart, picks the nearest system (FALBIS, 3.1 light years
away), launches, tries to jump too close to the station (refused), moves clear, jumps, and arrives:

![Arrived at FALBIS: a big blue ocean planet behind the station, ARRIVED: FALBIS, the cockpit showing FUEL 3.9](images/27-arrived.png)

*FALBIS, a farming world: an ocean planet, and 3.9 light years left in the tank.*

Then the docking computer takes it in, and the market is a different place. At HAVEN the test had paid 7.5 credits
for a ton of food. At FALBIS food costs 2.8:

![The market at FALBIS STATION: food 2.8, water 2.4, medicine 25.7, ore 7.3, alloys 10.6, machinery 37.9, circuits 65.7, luxuries 82.5, crystals 55.4, relics 127.8](images/27-market.png)

That's a trade route: food from FALBIS to HAVEN, machinery back. Every price is the economy's own, moved a little
up or down each time you dock, and so is the stock (plenty of what's made here, little of what's wanted). The test
fills the tank too: 3.1 light years of fuel cost 6.2 credits.

The STARLANE test has 54 checks now, still at 60 pictures a second with the planet in view. The new build went onto
the board's card, waiting for me to come home and fly it.

## Next time

Flying the galaxy on the real board, and tuning the eased controls by feel. After that the story: the MIRAGE, a ghost
station that moves between systems.

Deep dive: the galaxy, the chart, the jump and the planet are
[`sw/games/starlane/galaxy.s`](../sw/games/starlane/galaxy.s); the galaxy itself is made by
[`sw/tools/make_starlane_data.py`](../sw/tools/make_starlane_data.py); the 54 checks are in
[`sim/test/starlane_test.cpp`](../sim/test/starlane_test.cpp). Every decision is in the [roadmap](../ROADMAP.md).

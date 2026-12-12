---
title: "Day 10, evening: A place to land"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-11
chapter: 26
phases: "STARLANE milestone 2: docking, Haven Station, a market, cargo canisters, the docking computer; the turning bug it found"
summary: "STARLANE got a station you can fly into, a market to trade at and cargo to scoop. The docking computer refused to dock four times, and the fourth time it pointed at a bug that had been in the flying from the start."
cover: images/26-market.png
---

# Day 10, evening: A place to land

*With the ship flying the way I wanted, the next step in STARLANE was somewhere to go: a spinning station to dock
at, a market to trade in, and pirates worth more than their wreckage. Most of it worked on the first or second try.
The docking computer, an autopilot you can buy, took four, and the fourth showed us a small error that had been
creeping through every turn since the first flight.*

![Haven Station's market screen: tabs MARKET, EQUIPMENT, STATUS, LAUNCH; a table of ten goods (FOOD, WATER, MEDICINE, ORE, ALLOYS, MACHINERY, CIRCUITS, LUXURIES, CRYSTALS, RELICS) with prices, stock and hold; a blue ship turning on the right; CREDITS 100.0 in the panel below](images/26-market.png)

*Docked at Haven Station: the market, with my ship, the KESTREL, turning in the hangar.*

## Three choices

Claude sketched the milestone and asked three questions. How hard should docking be? I picked **skill, with help**:
you have to match the station's spin, slow down and line up, as in Elite, but a guide beam shows the way, the
tolerances are fair, and a docking computer can be bought to do it for you. Should destroyed pirates leave cargo?
**Yes**, canisters you scoop up with a fuel scoop, so there is something to sell before there are other systems to
trade with. And the station's screens: **text menus with live 3D**, my ship turning in the hangar while I shop.

## How the slot knows

The station spins slowly around its axis, and its slot is on the front face. Every frame near it, the game works out
where *you* are in the station's own frame: how far across the slot, how far up it, how far out along the axis.
The drawing code already computed exactly that (the "eye" it uses to decide which faces point at you), so docking
cost almost nothing new. Once you are inside the drum, there are only two ways it can have happened. Either you came
through the slot (within 64 units across and 24 up, the wings level with the slot within about 33 degrees, the nose
pointing into it, slower than 12), or you hit the hull: damage, and you're bounced back the way you came.

Out of the slot runs a **guide beam**: eight green markers along the axis, with a light running in towards the slot.
Get it right and you're in a tube of rectangles rushing past, then at the station.

![The station's front face filling the view, the dark slot right under the green crosshair; the cockpit below](images/26-approach.png)

*Lined up: the slot under the crosshair, the hexagonal face clipped at the edges of the view.*

![The docking tube: grey rectangles nested inside each other, rushing outwards, DOCKING written above them](images/26-tube.png)

*The tube: five rectangles, each drawn by the blitter as four lines, growing every frame.*

## Haven Station

The station has four pages: **MARKET**, **EQUIPMENT**, **STATUS** and **LAUNCH**. The market has ten goods of our
own, from food and water to crystals and relics, with prices that change a little every time you dock. Money is kept
the way a 6502 likes it for counting money: in BCD, two decimal digits a byte, which the 6502's decimal mode adds and
subtracts digit by digit, so 100.0 credits is never 99.99999. You start with 100.0. A pirate pays a bounty, 25.0 or
50.0 for the heavier ones, and half of them leave a tumbling canister. With a fuel scoop (200.0) you fly into it
slowly and a ton of something lands in your hold.

The first market screen froze halfway through drawing: FOOD, then MEDICINE, then nothing. The routine that prints a
price used a scratch byte to remember whether it had printed a digit yet, and the market loop kept its row number in
the same byte. After each price, the row number became 1 again, so the loop drew MEDICINE for ever. The printer got a
byte of its own.

![The equipment page: FUEL SCOOP FITTED, DOCKING COMPUTER 500.0, and CREDITS 800.0 in the panel](images/26-equipment.png)

*The fuel scoop bought. (The test gave itself 1000 credits first: 800 left.)*

## The docking computer that wouldn't dock

The docking computer is a pilot in software: switch it on near the station and it flies you in. The test starts it
off to the side of the station, turned away, and waits for it to dock. It didn't, four times.

**First**, it flew like a plane straight for a point out in front of the slot, at full speed. At that speed its
turning circle was about 1,500 units across, and it had to pass within 250 of the point. It went round and round it
for 40 seconds.

**Second**, it aimed at a point on the axis that slid towards the slot as it came closer, so it would curve onto the
axis. It hit the hull above the slot. In assist mode your velocity trails behind your nose through a turn (that's
the slide I had asked for in the afternoon), so its path overshot. A human feels that; the computer didn't. Now,
while the computer flies, the velocity follows the nose exactly.

**Third**, Claude made it fly like a careful pilot, in three steps: to a point 1,200 units out on the axis, slowing as
it gets there; stop and turn to face the slot, rolling to match the station's spin; then straight in, slowly. It
reached the point, stopped, started turning... and while it stood perfectly still, the station crept closer, half a
unit every frame.

That was impossible: standing still and turning shouldn't move anything nearer or farther. Claude ran an experiment
in the test: no autopilot, just yaw hard for five seconds and watch the distance. Standing still, nothing changed;
yawing, the station came 28 units closer. Then the same rotation step in Python, once with exact numbers and once
exactly as the 6502 does it. Exact: the distance stays within 0.2%. The 6502's way: the radius shrank by 29 units in
300 steps.

The reason was in the turning step from the afternoon. Each step multiplies a coordinate by a small angle and keeps
only the whole units. When you turn slowly, a point moves only one or two units a frame, and the part of a unit that
was thrown away each time added up. It had been there since the first flight; in a dogfight nobody notices a pirate
being a unit off, but a computer that has to stop dead in front of a 56-unit slot does. Rounding helped a little.
The real fix was to stop throwing the fraction away. Every position now has an extra byte, 1/256 of a unit, below
its whole units, and the turning steps carry it. Afterwards, five seconds of yawing moved the station by about one
unit.

**Fourth**, it still wouldn't leave its "turn to face the slot" step. It waited for the roll control to go quiet,
but to keep up with a spinning station the roll never goes quiet. It's always turning a little, on purpose. Claude
changed the test to the thing that matters: is the station's side level within about 4.5 degrees. And from beside
the waypoint the slot is to the side, not ahead; the first version treated "not ahead" as "something went wrong,
start again", and flipped between two steps for ever without turning. Now it turns towards the slot from wherever
it is.

```text
    (5 s: on 1, phase 0, ...)    to the point out on the axis
    (10 s: on 1, phase 1, ...)   stopped, turning to face the slot
    (15 s: on 1, phase 2, ...)   straight in
  ok    ... and docks us
```

![Just launched: the view ahead with stars and dust, the cockpit below, LAUNCHED. GOOD HUNTING; the scanner shows the station behind us](images/26-launched.png)

*Out of the tube again, the station behind us.*

The whole STARLANE test now has 40 checks: flying, fighting, a bump on the hull, a clean docking, buying and selling,
the fuel scoop, launching, scooping a canister of ore, and the docking computer flying in from off to the side. The
whole machine's test suite passed in 517 seconds, and milestone 2 was committed at 6:24 pm.

## Tomorrow

At 6:34 I closed the day: "I will test this later, or perhaps tomorrow." I haven't docked by hand on the real board
yet; that's the first thing next time. And then: "I think one more day of development for STARLANE, and it will be
complete": more star systems and hyperspace jumps, so the market finally pays, and the hunt for the MIRAGE.

## Next time

Docking on the real board, then the galaxy: other systems, jumps, a map, and prices that differ from star to star.

Deep dive: the docking, the station and the docking computer are
[`sw/games/starlane/station.s`](../sw/games/starlane/station.s); the turning step with its fraction byte is `rot24`
in [`sw/games/starlane.s`](../sw/games/starlane.s); the goods and ships come from
[`sw/tools/make_starlane_data.py`](../sw/tools/make_starlane_data.py); the 40 checks are in
[`sim/test/starlane_test.cpp`](../sim/test/starlane_test.cpp). Every decision is in the [roadmap](../ROADMAP.md).

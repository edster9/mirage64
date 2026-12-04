# Lesson 10d — Gamepads, and a game

**Goal of this phase:** two PlayStation gamepads, read by a real PS2-protocol controller in Verilog, and a game that
uses everything Phase 10 built: layers, sprites, raster and VSYNC interrupts, the sound chip, the pads.

✅ **Milestone:** `RUN "GAMES/PATROL"`: MIRAGE PATROL, an original side-scrolling shooter. `make test-game` plays it
with the simulated pads (START, fly, fire), scores, loses three ships and goes back to BASIC; `make test-pad` checks the
controller on the wires.

![MIRAGE PATROL](img/phase-10d-patrol.png)

---

## 1. How a PS2 pad talks

A PlayStation pad has 9 wires; 4 of them carry the conversation (`rtl/io/gamepad.v`):

| Wire | Direction | |
|---|---|---|
| ATT | chip → pad | "attention": low while the chip talks to this pad (one wire per pad) |
| CLK | chip → pad | the clock, idle high |
| CMD | chip → pad | the chip's bits |
| DAT | pad → chip | the pad's bits (the pad only pulls it low: "open drain"; a resistor pulls it high) |

It's SPI (lesson 8) with the bits the other way round, **least significant first**. Both sides put a bit on their wire
while CLK is low and read the other's as CLK rises. To read the buttons the chip sends 5 bytes and gets 5 back at the
same time:

```text
chip:   $01   $42           $00       $00          $00
pad:    --    $41 (digital) $5A       buttons 0-7  buttons 8-15     (0 = pressed)
              $73 (analog)  "here they come"
```

The controller does this on its own, for both pads, **~90 times a second**. The bit clock is 246 kHz, counted in ticks of the ~1 MHz C64 clock (pads accept up
to ~500), with a pause of 20 µs before each byte (pads need time to think). The CPU only reads the results, turned
around to 1 = pressed:

| Register | |
|---|---|
| `$D700` PAD1 | bit 0 SELECT, 1 L3, 2 R3, 3 START, 4 UP, 5 RIGHT, 6 DOWN, 7 LEFT |
| `$D701` PAD1H | bit 0 L2, 1 R2, 2 L1, 3 R1, 4 △, 5 ○, 6 ✕, 7 □ |
| `$D702/$D703` | pad 2, the same |
| `$D704` STATUS | bit 0 pad 1 answers, bit 1 pad 2 |
| `$D705/$D706` | what kind of pad: `$41` digital, `$73` analog |

**Is a pad plugged in?** If nobody pulls DAT low, every byte reads `$FF`. The third byte must be `$5A`; if it isn't, the
pad's STATUS bit goes to 0 and its buttons read 0. From BASIC: `PRINT PEEK(55040)`.

On the board: the Sipeed Game Module on PMOD 3. (To check when it arrives: one ATT wire per pad, shared CLK, CMD, DAT,
as this design assumes. If it differs, only the board's pin file changes.)

## 2. The pads in the lab bench

Like the SD card, the simulated pads (`sim/common/gamepads.h`) only see the wires: they wait for ATT, read CMD on every
rising CLK edge, answer on DAT on every falling one, and check that the commands are a proper poll.

![The board panel: two pads](img/phase-10d-pads.png)

- **Board panel > Gamepads:** both pads, their buttons lit as the chip read them (`$D700`...). Hold a button down with
  the mouse.
- **F9** (or the checkbox): **the keyboard plays pad 1**: arrows = D-pad, Z ✕, X ○, A □, S △, Enter START, right Shift
  SELECT, Q/W L1/R1, 1/2 L2/R2. Those keys then go to the pad, not to the Mirage 64's keyboard. F9 again: typing.
- **It switches by itself** (added after Phase 11, at the user's request): when the running program starts reading
  the gamepads (the lab bench sees the CPU touching `$D7xx` in the chip activity counters), the keyboard plays pad 1;
  half a second after it stops (back to BASIC), the keyboard types again. A key goes up where it went down, so the
  Enter of `RUN "GAMES/PATROL"` isn't left "held" on the Mirage 64's keyboard.
- **The Computer view** shows what your keys do: a **Keys: typing / gamepad 1 (F9)** button in the top bar, and pad 1
  beside the picture with each button's key written next to it, lighting up as the chip reads it (the picture gets
  up to 20% smaller to make room; in a narrow window, the keys are listed under the picture instead).

![The Computer view: pad 1 beside MIRAGE PATROL](img/phase-10d-computer-view-pad.png)

## 3. MIRAGE PATROL (`sw/games/patrol.s`)

```text
RUN "GAMES/PATROL"
START: play / pause     D-pad: fly     CROSS or SQUARE: fire     SELECT (title): back to BASIC
```

It takes over the whole machine. It loads at `$1000`, in BASIC's program area, so it can be big (now 6 KB, room for
35), and leaves through BASIC's cold start, like SIDPLAY.

What it uses:

| | |
|---|---|
| **Layer 0** | HILLS's landscape: tiles made by the program, three bands scrolling at three speeds (raster splits) |
| **Layer 1** | the text in 40 columns, transparent: the score line, the title, PAUSED, GAME OVER |
| **27 sprites** | the ship (32x16, a flickering flame: two pictures), 6 shots, 12 enemies, 8 enemy shots, explosions |
| **VSYNC** | the game's heartbeat: the main loop waits for it, does one picture's work, waits again |
| **Sound chip** | in the VSYNC interrupt: a bass line (voice 1, sawtooth) and an arpeggio (voice 2, pulse) on Am F C G, and effects on voice 3 (a falling pulse for shots, noise for explosions) |
| **Gamepads** | pad 1 OR pad 2: either plays |

**The enemies:** wisps (green saucers, a sine-wave snake of 5), darts (fast, steer towards you), pods (slow, 3 hits,
they shoot at you). Every 8 groups the game gets faster.

**One picture's work** (the main loop): read the pads, move the ship (and fire), the shots, new enemies, the enemies,
their shots; check hits; write all 27 sprites' attributes to the chip in one go (216 bytes through port 0); the score
line if it changed.

**The art is in the source.** Every sprite is drawn as text, one character per pixel:

```asm
img_dart:
        PIX "............AA.."
        PIX "..........AABB.."
        ...
        PIX "AAAA99881188BBBB"
```

A ca65 macro turns each row into bytes at assembly time (`.strat` picks the characters one by one). The explosions are
made by a script: rings of noise, white to dark red, then smoke.

**Hits** are checked by the program: boxes, with X halved so everything fits in a byte. The chip's collision detector
(10c) can't tell *which* sprites met, and enemies overlapping each other would set it too, so a game like this one
checks boxes itself, as most C64 games did. The detector is good for "did anything touch the player" games where only
the player shares a mask bit.

**A hit flashes white:** the enemy's sprite gets palette offset 5 for 6 pictures, where all 16 colors are white. One
byte changes, and nothing is redrawn.

### Bugs found by the test

`make test-game` plays the game through the pads and reads the game's variables. It found three bugs:

1. **The ship was white stripes.** Its picture was read from video address `$00000`, the text map. The image's high
   address bits came from `.hibyte(($12000 + label - label) >> 5) & 15`, an expression the *linker* has to work out,
   and it came out 0. Now that part is a constant (all images sit in one 8 KB window, which an `.assert` checks).
2. **Only pods ever came.** The random numbers (`x × 5 + 17`) repeat their low two bits every 4 calls, and the spawn
   timer called it in step with that. A 16-bit LFSR (a shift register with feedback, the 6502 classic) fixed it.
3. **Score and ships showed garbage on the first title screen:** never set before the first game.

## 4. Testing

```text
The wires (PMOD 3)                                       (make test-pad)
  ok    each pad asked ~90 times a second: 91 exchanges (pad 2: the same)
  ok    5 bytes x 8 clocks per exchange (3640 clocks for 91)
  ok    never both pads selected at once
The buttons ($D700-$D703: 1 = pressed)
  ok    both pads answered: STATUS 3, IDs $41 (digital pads)
  ok    each of the 32 buttons alone shows as its own bit, on its own pad
  ok    BASIC: PEEK(55040..55043) = 249 0 0 64
Unplugging
  ok    pad 2 unplugged: STATUS 1, its buttons read 0 (DAT stays high: every byte $FF)

MIRAGE PATROL: the title                                 (make test-game)
  ok    the title: sprites on (320x240), layer 0 tiles, state 0
  ok    the ship's picture is in video memory at $12000
Playing (the pads)
  ok    START: playing, 3 ships
  ok    UP: the ship climbs (Y 112 -> 78)
  ok    CROSS: shots fly (229 seen)
  ok    enemies arrive (119 seen)
  ok    shots hit enemies: score 1800
  ok    hit three times: no ships left
  ok    game over, back to the title; high score 1900
SELECT: back to BASIC
  ok    READY.; sprites, layer 0, interrupts and sound off; the vector as it was
```

## 5. Playing it in the lab bench

The simulation runs at about a fifth of real speed, so the game does too: playable, but in slow motion. (On the FPGA
it runs at full speed.) This is the strongest argument yet for the planned speed pass.

```text
make run
RUN "GAMES/PATROL"   (the keyboard becomes pad 1 by itself)
Enter              (START)
arrows + Z         (fly, fire)
```

**Next:** the speed pass (the simulation), then Phase 11: Zork. Or the real hardware, as soon as it arrives.

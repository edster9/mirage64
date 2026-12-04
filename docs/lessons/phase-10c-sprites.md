# Lesson 10c — Sprites: pictures that move for free

**Goal of this phase:** 64 hardware sprites, small pictures the video chip draws wherever the program says, in front
of, between or behind the layers, with a collision detector.

✅ **Milestone:** `RUN "BALLS"`: 32 shaded balls bounce around, half of them in front of the text, half *behind* the
letters; when two touch, the board's LEDs count it. `make test-video` checks sprites pixel by pixel against the
reference renderer: random sizes, depths, flips and colors, positions over the edges, the doubled mode, overlaps,
collisions and the per-line budget.

![RUN "BALLS"](img/phase-10c-balls.png)

---

## 1. What a sprite is

A **sprite** is a small picture, 8 to 64 pixels wide and tall, that the video chip draws at a position given by two
numbers. To move it, a program changes those two numbers: nothing is erased, nothing is redrawn, no pixels move in
memory. The chip draws it at its new place in the next picture. Pac-Man, Mario and the ships of every shooter were sprites.

Without sprites, moving a 16x16 ball on a bitmap means: put back what was behind it, save what will be behind it at the
new place, draw it there. That's hundreds of bytes of work per ball, per picture. With sprites, 32 balls cost the CPU
writing 128 bytes per picture.

## 2. The attributes

64 sprites × 8 bytes, at video address **`$1F800`** (inside the chip, like the palette; the CPU reaches them through
its ports). The layout is VERA's:

| Byte | |
|---|---|
| +0 | image address bits 12-5 (images are 32-byte aligned) |
| +1 | bits 3-0: image address bits 16-13; bit 7: 8 bits per pixel (else 4) |
| +2/+3 | X (0..1023; 1016 = 8 pixels off the left edge) |
| +4/+5 | Y (the same) |
| +6 | bits 7-4 collision mask; bits 3-2 **Z**: 0 off, 1 behind layer 0, 2 between the layers, 3 in front; bit 1 flip upside down; bit 0 sideways |
| +7 | bits 7-6 height, 5-4 width: 8, 16, 32, 64; bits 3-0 palette offset (4-bit pixels: color = offset × 16 + pixel) |

The image is rows of pixels in video memory, anywhere below `$1E000`. All 32 balls of BALLS show the *same* 128-byte
image, and the palette offset picks one of four sets of 16 colors for each.

| Register | |
|---|---|
| `$D021` SPRITES | bit 0 on; bit 1: coordinates 320x240, every pixel doubled |
| `$D01E` COLLIDE | (read) the collision masks that met in the last picture |
| `$D019`/`$D01A` bit 2 | SPRCOL: two sprites touched in the picture that just ended (the C64's VIC-II uses the same bit) |

**Depth, front to back:**

```text
sprites with Z 3  >  layer 1  >  sprites with Z 2  >  layer 0  >  sprites with Z 1  >  BACKDROP
```

Color 0 is transparent everywhere, so a Z-2 ball between the layers shows *through the holes* of layer 1: around and
inside the letters of the text, whose background BALLS makes transparent.

## 3. How the chip draws them: one line ahead, again

The sprite engine (`rtl/video/sprites.v`) works like a layer (lesson 10b): while the beam shows line *y*, it draws line
*y+1* into a line buffer, and the picture reads it. For each line:

1. **Go through the 64 sprites** (2 clocks each): is it on, and does it cover this line?
2. **Draw the sprite's row:** fetch its bytes from video memory (sideways-flipped: from the end), and write each
   pixel into the line buffer, one per clock. A pixel there is {Z, collision mask, color}.
3. **Before writing, look:** if a pixel is already there (an earlier sprite), it stays, and if the two masks share a
   bit, those bits are collected as a collision. So **sprite 0 is on top of sprite 1**, whatever their Z. (VERA works the
   same way.)

The line buffer must be empty before the next line is drawn into it. Clearing 640 pixels would cost 640 clocks, so the
picture side clears each pixel **just after showing it**: no time lost.

**At the end of the picture** the collected collision bits go to `COLLIDE`, and SPRCOL is raised if there were any.
Collisions are counted over a whole picture: a program reads them as the picture ends (BALLS lights an LED).

### The budget

Like the layers, the engine has one line, 800 clocks, and shares video memory with the CPU and the layers (the three
take turns). Going through the 64 sprites costs 128 clocks; each drawn sprite costs about one clock per pixel, plus one
memory read per 2 pixels (16 colors) or per pixel (256 colors). Sprites that haven't had their turn when the next line
starts are not drawn on that line. That's why **sprite 0 matters most and 63 least**: a game puts its player in a low
number.

Measured (`make test-video`): 64 sprites, each 64 pixels wide with 256 colors, all on the same line, next to the text
and a bitmap layer: **7** get drawn. With 16 colors and 16-pixel balls, all 32 of BALLS can share a line easily.
This is the same "too many sprites on a line" limit as the C64 (8 per line) and the NES (8), only larger.

## 4. BALLS (`sw/examples/balls.s`)

```text
RUN "BALLS"        on
RUN "BALLS"        off
```

- **One image, 32 sprites:** a 16x16 shaded ball (128 bytes at `$12000`), drawn offline into a table. Pixel values 1-6
  run from the highlight to the dark side; four palette ramps (entries 48-111, offsets 3-6) make red, green, blue and
  yellow balls.
- **Every picture (VSYNC):** every ball moves by its speed and bounces off the edges, and its new X and Y go into its
  attributes: 32 × 4 bytes through port 0.
- **Depth:** even balls Z 3 (in front of the text), odd balls Z 2 (behind the letters). The text's background is made
  transparent and the backdrop blue, so the screen looks as usual.
- **Collisions:** all balls have mask 1. The handler adds one to the LEDs at each SPRCOL. Watch the board panel.

## 5. In the lab bench

**Tools > Video chip** lists the sprites that are on: each sprite's image as the chip sees it, its position, size, colors,
depth, flips, image address and mask, and the collision mask of the last picture.

![Tools > Video chip: the sprites](img/phase-10c-sprite-table.png)

## 6. Testing

`make test-video`: the reference renderer learned sprites (the first sprite with a pixel at a place wins; Z orders it
against the layers):

```text
Sprites ($D021 on, attributes at $1F800):
  ok    15 sprites: random sizes, depths, flips, 4/8 bits, over the edges, over the layers — picture = reference
  ok    the same, coordinates 320x240 (pixels doubled) — picture = reference
  ok    two sprites overlap: SPRCOL ($D019 bit 2), COLLIDE ($D01E) = their common mask %0010
  ok    overlapping sprites: the lower number on top — picture = reference
  ok    apart: no collision (COLLIDE 0, ISR 9)
  ok    64 sprites 64 wide on one line: 7 drawn, the rest don't get their turn
  ok    sprites off — picture = reference
```

Two bugs the tests caught:

- The collision bit sat at the wrong position in the acknowledge mask (`{din[3], 1'b0, din[2], din[0]}`: bit 1, not 2),
  so writing 4 to `$D019` never cleared it.
- SPRCOL was raised from `COLLIDE`, which is updated on the same clock: the interrupt reported the picture *before*.
  Now it looks at the collisions as they are.

`make test-irq` runs BALLS: the balls move, their attributes follow, collisions reach the LEDs, BASIC works, and switching
off restores everything.

## 7. Costs

- **FPGA:** the sprite line buffers are two block RAMs (2 × 1024 × 14 bits); the attributes (512 bytes) small logic
  memory.
- **Simulation speed:** the video chip has grown three engines that work on every clock. Since Phase 10a the
  simulation went from ~7.3 to ~5.5 MHz (about 25% slower). Some of that is real work; much is Verilator keeping shadow
  copies of registers that feed the shared memory arbiter. A dedicated speed pass is next on the list.

**Next:** 10d: gamepads, and a small game that uses all of it.

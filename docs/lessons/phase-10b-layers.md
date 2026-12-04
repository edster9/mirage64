# Lesson 10b — Layers: tiles, bitmaps and smooth scrolling

**Goal of this phase:** turn the text-only video chip into a graphics chip: two **layers**, each of which can be text,
**tiles** or a **bitmap**, drawn on top of each other, each scrolling smoothly on its own. The design follows VERA, the
Commander X16's video chip, which our chip has been modeled on since Phase 5.

✅ **Milestone:** `RUN "HILLS"`: a landscape scrolls behind the text, with clouds, mountains and hills each at its own
speed, and BASIC goes on in front of it. `make test-video` checks every pixel of seven different layer setups against a
reference renderer.

![RUN "HILLS"](img/phase-10b-hills.png)

---

## 1. What a layer is

The picture is made of two layers, like two sheets of glass:

```text
   layer 1 (front)    the text screen at power-on
   layer 0 (back)     off at power-on
   BACKDROP           a color, behind everything
```

Each pixel shows layer 1, unless layer 1's pixel there is **color 0, which is transparent**; then layer 0; if that is 0
too, the BACKDROP color (`$D020`). The text screen's cells have a background color: make it 0
(`POKE 255,14:PRINT CHR$(12)`) and whatever is on layer 0 shows through behind the letters.

Each layer is one of:

| Mode | What video memory holds | Good for |
|---|---|---|
| **text** | a map of (character, colors) cells, 8x16, drawn with the chip's font | the BASIC screen |
| **tiles** | a map of tile numbers + small square pictures ("tiles", 8 or 16 pixels square) | game worlds, landscapes |
| **bitmap** | every pixel, row after row | drawings, photos, plots |

Pixels have 1, 2, 4 or 8 bits (2, 4, 16 or 256 colors), and a layer can double its pixels sideways (320 across) and/or
downwards (240 lines): a "low resolution" layer, half the memory and a quarter of the work.

**Why tiles?** A 320x240 picture with 16 colors is 38,400 bytes. The same screen made of 8x8 tiles is a map of 40x30
two-byte entries (2,400 bytes) plus the tiles it uses: a landscape needs a few hundred. And scrolling a tile map is just
changing one register, instead of moving 38,400 bytes. The NES, the Master System and the C64's character modes all
worked this way.

## 2. The registers

| Address | Register | |
|---|---|---|
| `$D020` | BACKDROP | the palette entry where no layer draws |
| `$D030-$D037` | layer 0 | 8 registers, below |
| `$D038-$D03F` | layer 1 | the same |

| +offset | Name | |
|---|---|---|
| +0 | CONFIG | bits 1-0 mode (0 off, 1 text, 2 tiles, 3 bitmap); bits 3-2 bits per pixel (0: 1 ... 3: 8); bit 4 HSCALE (320 across); bit 5 VSCALE (240 lines); bit 6 tiles 16 wide; bit 7 16 tall |
| +1 | MAPSIZE | bits 1-0 map width, bits 3-2 height: 32, 64, 128 or 256 tiles |
| +2 | MAPBASE | the map at video address MAPBASE × 512 |
| +3 | TILEBASE | the tiles, or the bitmap, at TILEBASE × 512 |
| +4/+5 | HSCROLL | the map pixel at the left edge (0..1023); a bitmap: +5 bits 7-4 = its palette offset |
| +6/+7 | VSCROLL | the map pixel at the top |

**A tile map entry** is two bytes (the same as VERA's): byte 0 = tile number bits 7-0; byte 1: bits 1-0 = tile
number bits 9-8 (so 1,024 tiles), bit 2 = flip sideways, bit 3 = flip upside down, bits 7-4 = **palette offset**: a
pixel of value *v* (not 0) gets color *offset* × 16 + *v*. So one set of 16-color tiles can be drawn in 16 color schemes.

The old text-screen registers still work: `MODE` (`$D008` bit 0 = layer 1's HSCALE, the 40-column mode), `SCROLL`
(`$D009` = layer 1's VSCROLL ÷ 16) and `MAPBASE` (`$D00D` = layer 1's MAPBASE ÷ 16) are now just other names for parts of
layer 1's registers. The kernel and BASIC didn't change at all. A consequence: layer 1 *is* the text screen. If a
program uses it for graphics while BASIC prints, the kernel's scrolling moves layer 1 too. Graphics on layer 0 are safe.

## 3. How a layer draws: one line ahead

```text
 while the monitor's beam draws line y:            when the beam draws line y+1:
   layer 0: video memory -> line y+1 -> buffer       both buffers -> front layer's pixel,
   layer 1: video memory -> line y+1 -> buffer         unless 0 -> palette -> pins
```

Each layer (`rtl/video/layer.v`, two copies) has a **line buffer**: 640 bytes per line, two lines (one being drawn into,
one being shown). While the beam shows a line, each layer works out the *next* line, pixel by pixel, as palette indices.
The picture side (`video.v`) only reads the two buffers and picks a pixel: three pipeline stages, simpler than the
Phase 5 text pipeline it replaced.

A layer works in groups of 8 pixels, in two stages, so that one group is fetched while the previous one is drawn:

- **Fetch:** ask video memory for the group's bytes, one request per clock. For tiles: the map entry (2 bytes), then
  the tile's bytes for this pixel row; for text: the cell (2 bytes), then the font's row (the font is inside the chip,
  read in parallel); for a bitmap: just the pixels.
- **Emit:** turn the group's bytes into 8 palette indices, one per clock, into the line buffer. Flips, palette offsets,
  the text cursor and fine scrolling (start in the middle of the first group) all happen here.

### The budget: 800 clocks per line, one byte per clock

Video memory has one port. The CPU's two ports go first, then the two layers take turns. A line lasts 800 clocks and must
be finished before the beam needs it. Per 8 pixels across the screen:

| Layer | bytes per 8 pixels (640 across) | at 320 across |
|---|---|---|
| text | 2 (+ the font, read separately) | 1 |
| tiles 8 wide | 2 + 1/2/4/8 (by bits per pixel) | half |
| tiles 16 wide | 1 + 1/2/4/8 | half |
| bitmap | 1/2/4/8 | half |

The two layers together need to stay under about **7 bytes per 8 pixels**. `make test-video` checks a busy line:
2-bit 8x8 tiles at full resolution under the 80-column text (4 + 2 bytes per 8 pixels). Full-resolution 4-bit tiles
under the text (6 + 2 = 8) don't fit: the right edge of the screen comes out wrong (the test tried; a layer missed by
~28 pixels). At 320 across, everything up to 8-bit tiles under text fits easily. VERA has the same kind of limit.

On the board, video memory will be the SDRAM: much faster than one byte per clock in bursts, but slow to start. The layer
only depends on "ask, and the byte comes later", so a faster memory can only help.

### Video memory: where things go

| | |
|---|---|
| `$00000-$1DFFF` (120 KB) | maps, tiles, bitmaps: anywhere (the text map: `$00000` at power-on) |
| `$1E000-$1EFFF` | the font: inside the chip. The CPU's ports reach the font here; the layers see video memory underneath, which only they read. Don't put graphics here |
| `$1F000-$1F1FF` | the palette (the same) |

A 320x240 bitmap with 16 colors is 38,400 bytes; with 256 colors 76,800, which also fits. A 640x480 bitmap fits only
with 2 colors (38,400) or 4 (76,800).

## 4. HILLS (`sw/examples/hills.s`)

```text
RUN "HILLS"       on (in front of it: BASIC, as usual)
RUN "HILLS"       off
```

Everything on the screen is made by the program as it starts. There are no picture files:

- **Its own tiles.** The mountains' and the hills' outlines are sums of sine waves, chosen so that they repeat exactly every
  512 pixels, the map's width, so the landscape wraps around without a seam. For every 8x8 piece of the landscape the
  program works out its 64 pixels: above the outline (transparent, or rock behind the hills), snow or grass on the edge,
  rock, hill or ground below. A piece of one color becomes one of four "solid" tiles; every other piece is a new tile. That
  comes to a few hundred tiles, about 10 KB, made in a fraction of a second. The clouds are a 16x8 outline.
- **One tile layer, three speeds.** Layer 0 is a 4-bit tile layer at 320x240. The sky with its clouds, the mountains and
  the hills are horizontal bands of the same map. **Raster interrupts** (lesson 10a) change layer 0's HSCROLL at the
  start of each band, so the clouds drift by at ¼ pixel per picture, the mountains at ⅝, the hills at 1½. That's
  "parallax", the trick that made side-scrolling games look deep. The same interrupts lighten the BACKDROP on the way down,
  so the sky behind the mountains gets lighter towards the horizon.
- **One line early.** A layer draws each line one line *ahead*, so a register change must come before the line *before*
  starts being drawn. HILLS asks for each interrupt one line early (lines 143 and 303 for bands that start at 144 and
  304). Colors (the palette, BACKDROP) are used at the moment a pixel is shown, so they don't need this.
- **The text in front.** HILLS makes every text cell's background color 0 (transparent) and white letters.

`make test-irq` checks it: as the first line of each band starts being drawn, layer 0's HSCROLL has three different
values (one per band).

## 5. Testing: `make test-video`

The video test's **reference renderer** (Phase 5) now knows layers: about 40 lines of C++ written from the rules above,
not from the Verilog. The test fills video memory with random tiles, maps and bitmaps (through the CPU's port, the way a
program would), sets a mode from BASIC, and compares all 307,200 pixels of the picture:

```text
Layers ($D030 layer 0, $D038 layer 1, $D020 backdrop):
  ok    text with a transparent background (layer 0 off: the backdrop, black) — picture = reference
  ok    layer 0: 4-bit tiles 8x8, 320x240, scrolled (13, 7), flips + palette offsets — picture = reference
  ok    layer 0: 2-bit tiles 16x16, 640x480, scrolled (300, 100) — picture = reference
  ok    layer 0: bitmap 320x240, 4 bits per pixel, palette offset 3 — picture = reference
  ok    layer 0: 8-bit tiles 8x16, map 64x64, 320x240, scrolled (5, 33) — picture = reference
  ok    layer 0: 2-bit tiles 8x8 at 640x480 under 80-column text (a busy line) — picture = reference
  ok    two graphics layers + the backdrop: tiles over a 1-bit bitmap — picture = reference
  ok    layer 1 back to text, layer 0 off — picture = reference
```

Two lessons from getting there:

- **A test can pass for the wrong reason.** The first version set the registers with long `POKE` lines, and BASIC's
  input line holds only ~70 characters: the end of the line was cut off, and some tests drew *other* modes than their
  names said. They passed, because the reference reads the registers as they are. Now every POKE is checked afterwards.
- **Random data finds corners.** With random 8-bit tiles, tile numbers reached addresses `$1E000-$1FFFF`, where the
  reference read the font and palette, and the hardware the memory underneath. The hardware was right. The rule "graphics
  belong below `$1E000`" came from that.

## 6. Costs

- **The FPGA.** Each layer's line buffer is one block RAM (2 KB). The text pipeline's cell buffer is gone.
- **Simulation speed: about 15-20% slower.** The layers do work on every clock, and Verilator keeps "shadow copies" of
  ~11 registers per layer per clock (lesson 9). This time the copies don't come from the order inside the layer's block:
  rewriting it "read first, write last" made it *worse*. They come from registers that feed wires (the memory request,
  its address) which other chips' blocks read on the same clock edge. Fixing that properly is a job for a speed pass
  after the sprites (10c), which will touch the same code.

## 7. Try it

```text
make run
RUN "HILLS"
LIST
RUN "HILLS"           (off)
```

**Tools > Video chip** shows the layers' settings live:

![Tools > Video chip: the layers](img/phase-10b-video-tab.png)

A tile layer by hand, from BASIC (4-bit tiles, 320x240, map at `$04000`, tiles at `$08000`):

```basic
POKE 53297,1:POKE 53298,32:POKE 53299,64:POKE 53296,58
POKE 53300,10 : REM scroll it 10 pixels sideways
POKE 53296,0  : REM off
```

**Next:** 10c, hardware sprites: 64 of them, in front of, between or behind the layers.

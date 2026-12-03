# Lesson 5 — The Video Chip: BASIC on the Screen

**Goal of this phase:** give the Mirage 64 its own screen. Design a video chip, put text on the VGA monitor, and send
everything BASIC prints there, like a C64 or an Apple II.

✅ **Milestone:** the machine powers on to the BASIC banner and `READY.` on the virtual VGA monitor, in 80×30 text with a
VGA-style font and 16 colors from a 4,096-color palette, with hardware scrolling and a 40-column mode. `make test-video`
checks every pixel of the picture against a reference.

![Boot screen](img/phase-05-boot.png)

---

## 1. The design discussion, in short

**Why only 39,935 bytes free on a 64K computer?** The 6502 has 16 address wires, so it *sees* 65,536 addresses at once.
ROMs and I/O registers sit in some of them and hide the RAM underneath. BASIC needs one unbroken stretch, `$0400–$9FFF`.
The C64 says 38,911 for the same reason.

**Must video memory be inside those 64K?** No. 1980s machines used three tricks:

| Trick | How | Machines |
|---|---|---|
| Bank switching | a register changes what a window of addresses shows | C64 (`$01`), C128 (MMU, two 64K banks), Apple IIe |
| **Video chip with private memory** | the CPU reaches video memory only through a few registers (ADDRESS + DATA) | TI-99/4A, MSX, **C128 80-column chip**, **Commander X16 (VERA)** |
| Video reads main RAM | the screen *is* part of the CPU's RAM | C64, Apple II, Atari 800 |

**Why the C64's odd color rules?** RAM was expensive, and above all the video chip had to read slow, shared memory in
step with the beam. 16 free colors at 320×200 would take 32 KB and more memory time than the CPU could give up. So colors
were rationed per 8×8 cell: about 9 KB, at the price of "color clash".

**Our situation:** FPGA block RAM is dual-ported (no bandwidth problem), but the Primer 25K has only 56 blocks. So,
decided with you: **a Commander X16 / VERA-style video chip with 128 KB of its own video memory**, which lives in the
SDRAM module on the real board. Text comes first (this phase); bitmaps, tiles and sprites come in Phase 10.

## 2. The chip from the 6502's side

Registers at `$D000` (`sw/include/mirage64.inc` has the names):

| Address | Register | |
|---|---|---|
| `$D000-$D002` | ADDR0 L/M/H | port 0: a 17-bit video-memory address + an auto-increment step (0, 1, 2, 4 … 640) |
| `$D003` | DATA0 | read/write the byte at ADDR0, then ADDR0 += step |
| `$D004-$D007` | ADDR1 + DATA1 | port 1, the same; **the kernel's** (see §6) |
| `$D008` | MODE | bit 0 = 40 columns, bit 7 = the Phase 1 test pattern |
| `$D009` | SCROLL | which map row is the top of the screen |
| `$D00A-$D00C` | CURSOR X, Y, flags | hardware cursor: on, blink, underline |
| `$D00D` | MAPBASE | where the text map is (×8 KB) |
| `$D00E-$D010` | FRAME, LINE | a 60 Hz counter; the beam's scanline |

Video memory (128 KB):

```text
$00000  text map: 32 rows x 256 bytes. Cell (row, col) = row*256 + col*2: character, then colors
        (colors = background*16 + foreground, each a palette entry 0..15)
$1E000  font: 256 characters x 16 bytes (inside the chip, block RAM)
$1F000  palette: 256 colors x 2 bytes: GGGGBBBB, 0000RRRR (inside the chip)
```

Writing "A" in yellow on blue at row 3, column 10 from assembly:

```asm
        lda #20         ; low byte: column 10 * 2
        sta VID_ADDR_L
        lda #3          ; middle byte: row 3 (* 256)
        sta VID_ADDR_M
        lda #VID_INCR_1 ; step 1, address bit 16 = 0
        sta VID_ADDR_H
        lda #'A'
        sta VID_DATA    ; the character ...
        lda #$67        ; ... background 6 (blue), foreground 7 (yellow)
        sta VID_DATA    ; ADDR stepped on by itself
```

**Why does DATA answer reads instantly?** Video memory (SDRAM) is slow to *start* a read. So each port keeps the byte
at its address **fetched ahead** (`data0`): set an address, and the chip fetches it in the background. A read returns
it at once, and the chip fetches the next one.

## 3. Inside the chip: how a pixel is made

`rtl/video/video.v`, one pixel per clock (25.175 MHz), in **4 pipeline stages**:

```text
beam (x, y) ─▶ [line buffer] ─▶ char + colors ─▶ [font] ─▶ 8 pixels ─▶ pick one ─▶ fg or bg
           ─▶ [palette] ─▶ 12-bit RGB ─▶ pins
```

Each stage is a memory read that takes one clock, so the picture comes out 4 clocks late. The hsync/vsync signals are
delayed by the same 4 clocks, so the monitor sees everything lined up. (The video test proves it: the picture matches to
the pixel.)

**The line buffer and the fetcher:** the pipeline never reads the slow video memory directly. During each scanline, a
small state machine (the fetcher) copies the *next* scanline's 80 cells (160 bytes) into a line buffer, waiting for each
read's `rvalid`. Video memory has one port, shared in priority order: port 1, port 0, the fetcher. The fetcher needs
~320 of the 800 clocks per line, so it always finishes in time.

**This is what makes it SDRAM-ready.** `rtl/video/vram.v` is today an idealized memory with SDRAM's interface: request,
then "data valid" some time later. In the hardware phase an SDRAM controller replaces it behind the same interface, and
the video chip doesn't change.

**40 columns:** the same 8-pixel font rows, each pixel drawn twice (16 screen pixels per character). One bit in MODE.

## 4. The font and the palette

- **Font:** 256 characters in the IBM PC's *code page 437* order: ASCII, plus box drawing (single **and double** lines),
  shades ░▒▓, blocks ▀▄▌▐█, card suits, arrows, Greek and accented letters. That's the classic toolkit for text-mode
  graphics. The glyphs are from **u_vga16** by Dmitry Bolkhovityanov (MIT-style license), a faithful re-creation of the
  VGA text font. A few missing ones are composed (å from ä, ì by mirroring í) or drawn by hand in
  `sw/tools/make_video_data.py`. The font is in RAM inside the chip, so programs can **redefine characters**, as C64 games
  did.
- **Palette:** 256 entries, each any of 4,096 colors (12-bit RGB, exactly what our VGA pins carry). The 16 text colors
  follow the C64's familiar order with our own softer values. Entries 16–31 are greys and 32–247 a 6×6×6 color cube, both
  for Phase 10 graphics.

![Colors and 40 columns](img/phase-05-colors-40col.png)

## 5. The kernel's screen driver

`sw/rom/screen.s`. `CHROUT` (the kernel's "print a character") now sends every character to **both** the serial port and
the screen, so everything that printed over serial (BASIC, the monitor, your typing) appears on the monitor too.

- **Control characters:** CR = column 0, LF = next line, BS = left, FF (`CHR$(12)`) = clear the screen. Everything else
  from 32 to 255 is a printable glyph.
- **Hardware scrolling:** the map has 32 rows and the screen shows 30. To scroll, the driver clears the hidden row just
  below the screen and adds 1 to SCROLL. Nothing is copied. Copying 2,400 characters through the port would cost ~25,000
  CPU cycles per line; this costs about 400.
- **Deferred wrap:** after a character in the last column, the cursor waits there. Only the *next* printable character
  wraps to a new line. Otherwise BASIC's CR LF after a full 80-character line would leave an empty line. (VT100
  terminals do the same.)
- **The text color** is at zero-page address 255 (`SCR_COLOR` = background×16 + foreground), so BASIC can change it:
  `POKE 255,30` gives light blue on white.

## 6. Three bugs the tests found

### 6.1 `TAB()` didn't work (a bug inherited from another port)

`PRINT "AB";TAB(10);"X"` printed `ABX`. BASIC counts the cursor column in `POSX` and resets it after each line end, but
in the 1980 code base that reset lives in the routine for the `NULL` statement (padding for teletypes), which only
exists with `CONFIG_NULL`. The W65C816SXB configuration we started from in Phase 4 doesn't enable it, so `POSX` only
grew. One line in `defines_mirage.s` fixed it. It also fixed the PRINT comma zones (14 columns), and the Phase 4 test
had unknowingly been written to match the wrong spacing.

### 6.2 The kernel moved the program's address

A BASIC program set ADDR, printed something, then read DATA, and got the wrong byte. The kernel's screen driver uses the
same ADDR register to draw every character. VERA's answer, now ours: **two ports**. Port 0 belongs to programs and port
1 to the kernel. Two ports are also handy for copying inside video memory (read one, write the other).

### 6.3 POKE wrote one byte too far: the 6502's "dummy read"

`POKE 53251,0` to DATA landed at ADDR + 1. The logic-analyzer-style bus log showed why:

```text
read  $D003 data $20   instruction at $B563: STA ($11),Y     <- ?!
WRITE $D003 data $07   instruction at $B563: STA ($11),Y
```

BASIC's POKE uses `STA ($11),Y`. The original NMOS 6502 **reads** the target address one cycle before an indexed store
writes it, a throw-away "dummy read". For RAM that's harmless. For a register where *reading changes something* (DATA
steps ADDR; the UART's DATA removes a byte) it's a real bug. Commodore's I/O chips lived with it; the later WDC 65C02 CPU
fixed it.

Our fix is on the motherboard (`system_top.v`): the **side effect** of reading such a register is *committed one CPU
cycle later* and cancelled if that next cycle writes the same address, which is exactly the dummy-read-then-write
pattern. The CPU still gets its data at once. For the UART this needed a "show-ahead" FIFO: its front byte is always
visible, and taking it happens a cycle later.

(Rule of thumb for machine code: write I/O registers with plain `STA $D003`. The kernel does.)

## 7. Testing: a reference renderer

`make test-video` (`sim/test/video_test.cpp`) drives everything from BASIC over the serial port: boot, read the font
through port 0, change the palette, redefine a character, scroll 40 lines, switch to 40 columns, change colors, show the
test pattern. After each step it compares **every pixel** the virtual monitor received with a 20-line C++ *reference
renderer* that applies the rules of §2 to the chip's memories:

```text
  ok    boot screen — picture = reference
  ok    the cursor blinks (row 6, column 0)
  ok    reading the font through the data port gives its bytes: 108  198
  ok    ADDR stepped on by 1 per read (now $1E416)
  ok    palette entry 6 (the background) is now dark red
  ok    '@' glyph rewritten through the port
  ok    after scrolling — picture = reference
  ok    40 columns (pixels doubled sideways) — picture = reference
  ok    MODE bit 7 shows the color-bar test pattern (white ... black)
PASS
```

The first run caught the two port bugs above, and one bug in the test itself: BASIC needs about half a second to print
40 numbered lines at 3 MHz, so the test now waits for `READY.` before comparing.

## 8. The lab bench

![The lab bench](img/phase-05-lab-bench.png)

The **VGA monitor** panel shows the Mirage 64's own screen (at 2x here), next to the serial terminal. A new **Tools >
Video chip** tab shows both ports, all registers, the palette, and the whole font as it is in the chip right now; a
redefined character shows up there immediately.

![Video chip tab](img/phase-05-video-tab.png)

## 9. Cost

- **FPGA:** about 2,200 LUTs in total now (~10% of the Primer 25K). Block RAM: 53 of 56 with an 8 KB stand-in for video
  memory. That's **49 of 56** once video memory moves to the SDRAM module (font 4 KB, line buffer, palette and FIFOs stay
  inside).
- **Simulation:** ~10.8 MHz master clock (was ~13). The 4-stage pipeline, fetcher and two ports run every clock. At 43%
  of real time, the 3 MHz 6502 still runs faster than a real C64.

## 10. Try it

```basic
PRINT CHR$(12)                              : REM clear the screen
POKE 255,30: PRINT "LIGHT BLUE ON WHITE"     : REM color = background*16 + foreground
POKE 255,110                                : REM back to normal
FOR I=176 TO 223: PRINT CHR$(I);: NEXT       : REM shades and box drawing
POKE 53256,1: PRINT CHR$(12);"40 COLUMNS"    : REM MODE: 40 columns (POKE 53256,0 = 80)
POKE 53256,128                              : REM the old test pattern (switches pick it); 0 = text
PRINT PEEK(53262)                           : REM FRAME: counts 1/60 s; a clock for games
```

Redefine the `@` character as a little smiley (port 0 at `$1E400`, step 1):

```basic
10 POKE 53248,0:POKE 53249,228:POKE 53250,17
20 FOR I=0 TO 15:READ B:POKE 53251,B:NEXT:PRINT "@@@"
30 DATA 0,0,126,129,165,129,129,189,153,129,129,126,0,0,0,0
RUN
```

Watch closely: **every** `@` on the screen turns into a smiley at the same moment, even the one in program line 20.
The screen only stores character *codes*; the font is looked up again on every frame. That's how C64 games animated
whole screens by changing a few bytes of font.

**Next, Phase 6:** a USB keyboard, so you can type straight into the Mirage 64 (and a screen editor to go with it).

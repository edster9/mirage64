# Lesson 10a — Interrupts: the hardware taps the CPU on the shoulder

**Goal of this phase:** let the chips interrupt the CPU. Until now every program had to keep *asking* ("has the timer
run out yet? has the beam reached line 200?"), which is called **polling**. With interrupts the chip *tells* the CPU, at
exactly the right moment, and the program in between doesn't have to know.

✅ **Milestone:** `RUN "BARS"`: three colored bars swing up and down behind the text, drawn line by line by interrupts,
while BASIC goes on as if nothing were happening. And C64 tunes that play from their own interrupt handler now play in
SIDPLAY.

![RUN "BARS": raster bars behind BASIC](img/phase-10a-bars.png)

---

## 1. Polling vs. interrupts

A doorbell is an interrupt: you read your book, and when someone comes, the bell rings. Polling would be getting up
every minute to look out of the door. Polling is simple and works (SIDPLAY in Phase 9 polled the timer), but:

- the program has to be *built around* the checks: it can't run BASIC at the same time;
- the reaction is as late as the next check. Too late for things that must happen at an exact moment, like changing a
  color just before a particular scanline is drawn.

## 2. The hardware

### One wire: the IRQ line (`rtl/glue/irq_line.v`)

The 6502 has one interrupt input, **IRQ**. Every chip that may interrupt is connected to it: today the **timer** and the
**video chip**. On the C64 this "chip" is just a wire and a pull-up resistor: each chip can only pull the line *low*
(its output is "open collector", a switch to ground), and any one of them doing so pulls the whole line low. A **wired
OR**, made of copper. An FPGA has no open-collector outputs inside, so ours is an OR gate:

```verilog
assign irq = timer | video;
```

![The IRQ line on the schematic](img/phase-10a-schematic.png)

The line is **level sensitive**: it stays active until the program tells the chip "done" (**acknowledges** it) and
the chip lets go. Forget to acknowledge, and the CPU is interrupted again the moment it returns, forever.

### The video chip's interrupts

Same addresses as on the C64's VIC-II chip, so C64 raster code works unchanged:

| Register | | |
|---|---|---|
| `$D012` RASTER | write | the line to interrupt on, bits 7..0 (lines 0..511) |
| | read | the scanline the beam is on |
| `$D011` | write | bit 7 = bit 8 of that line |
| `$D019` ISR | read | which interrupts happened: bit 0 RASTER, bit 3 VSYNC; bit 7 = an enabled one is waiting |
| | write | **1s acknowledge** (clear) those bits, 0s leave them alone |
| `$D01A` IEN | | which of them interrupt the CPU |

**When exactly?** RASTER *N* comes when the visible part of line *N*−1 ends (the beam at x = 640). Then come 160 clocks
of horizontal blanking, where nothing is drawn: a short handler can change a color before line *N* appears. VSYNC is
the same moment for line 480: the picture is complete, and 45 lines of blanking (~1.4 ms) follow, the classic moment to
change things without tearing.

**Write 1 to clear.** The timer (Phase 9) clears its flag when it's *read*, and we learned the hard way that a read can
clear an event that arrived during it. The video chip's flags are cleared by *writing* the bits you handled: you can only
clear what you have seen. And if a new event arrives on the very clock of the write, it wins.

### The timer's interrupt

It was there since Phase 9, only not connected: `POKE 56333,129` (`$DC0D`: bit 7 = set, bit 0 = timer A) lets the timer
interrupt each time it runs out. Reading `$DC0D` acknowledges it.

## 3. What the 6502 does

When IRQ is active and the **I flag** is clear, the CPU:

1. finishes the instruction it is in (up to 7 cycles);
2. pushes the return address and the flags (P) on the stack;
3. sets I, so it isn't interrupted inside the interrupt;
4. reads the address at `$FFFE/$FFFF` and continues there (7 cycles for steps 2-4).

`RTI` (return from interrupt) pulls P and the address back: the interrupted program continues exactly where it was,
with its flags. It never notices, as long as the handler leaves the registers as they were.

`make test-irq` measures it: the CPU enters the handler **12 cycles** after the request.

The **BRK** instruction does the same, through the same vector, with one difference: the **B** bit is set in the
pushed P. That's the only way to tell the two apart.

`SEI` sets I ("ignore requests"), `CLI` clears it. The request isn't lost while I is set: the line stays active, and
the CPU answers as soon as I is cleared.

## 4. The kernel's part (`sw/rom/main.s`)

At `$FFFE` the kernel does exactly what the C64's kernel does at `$FF48`:

```text
irq:    PHA, TXA, PHA, TYA, PHA     save A, X, Y
        look at the pushed P: B set?
        no:  JMP (CINV)             the interrupt handler ($0314)
        yes: JMP (CBINV)            the BRK handler      ($0316)
```

**`CINV` and `CBINV` are in RAM, at the C64's addresses.** A program installs its handler by writing its address
there. At power-on both point to `irq_default`. Nobody is listening yet, so it acknowledges every chip (so
`POKE 53274,1` with no handler doesn't hang the machine, as it would on a C64), then:

```text
IRQ_RETURN ($FFB0):  PLA, TAY, PLA, TAX, PLA, RTI     (the C64's $EA81)
```

The kernel now starts with interrupts enabled (`CLI`): every chip's interrupts are off after a reset, so nothing
happens until a program switches one on.

### Writing a handler: the rules

```asm
        sei                     ; change the vector with interrupts off:
        lda #<my_irq            ; half a vector = a jump into nowhere
        sta CINV
        lda #>my_irq
        sta CINV+1
        cli
        ...
my_irq: lda VID_ISR
        and #VI_RASTER          ; was it the video chip's RASTER?
        beq @not_mine
        sta VID_ISR             ; acknowledge: write the 1 back
        ...                     ; the work: short!
@not_mine:
        jmp (old_cinv)          ; chain to the previous handler (or JMP IRQ_RETURN)
```

1. **Acknowledge** your chip, or you are interrupted forever.
2. **Keep it short.** The interrupted program waits, and so do other interrupts.
3. **Leave shared hardware as you found it.** The kernel's screen output uses the video chip's port 1, so a handler
   must not touch port 1. BARS uses port 0, which then belongs to it.
4. **Chain** to the previous handler, so several programs can share the interrupt.

## 5. BARS: raster bars (`sw/examples/bars.s`)

The video chip knows nothing about bars. It draws each line in whatever color the palette holds at that moment. BARS
asks for an interrupt before each of 256 scanlines, and its handler writes that line's color into the palette entry of
the background (entry 6, the blue): a C64 trick as old as the machine.

- **RASTER**, before each line of the band: that line's color, then "the next interrupt: the next line".
- **VSYNC**, the picture is finished: move the bars on (a sine table), redraw the table of 256 colors.

**Timing is everything.** From the request to the color change takes ~115 CPU cycles (finish the instruction, the
interrupt itself, the kernel's entry, our checks); the whole handler ~200.

| CPU speed | pixels per cycle | the change lands at | |
|---|---|---|---|
| 25.2 MHz (`SPEED` 3) | 1 | ~115 pixels into the 160 of blanking | clean edges (BARS uses this) |
| 12.6 MHz (`POKE 54785,2`) | 2 | ~70 pixels into the next line | the edge visibly **shakes** |
| 3.15 MHz (power-on) | 8 | — | a line is 100 cycles: the handler can't keep up |

The shaking at 12.6 MHz is **interrupt latency**, made visible: the CPU first finishes the instruction it's in (2 to 7
cycles), so the change lands a few pixels earlier or later on every line. C64 demo coders spent years inventing tricks
for "stable rasters". We can just run the CPU faster.

**Reloading itself.** `RUN "BARS"` a second time switches the bars off. But first the DOS loads the file again,
over the running program, with its interrupts still coming. The code is rewritten with the same bytes, which is harmless.
Variables in the file, though, would be reset to 0: the "previous handler" would become `$0000`, and the next
interrupt would jump there. So BARS keeps its variables **outside** its file (`$CD00`).

![Tools > Video chip: RASTER and VSYNC on](img/phase-10a-video-tab.png)

## 6. SIDPLAY: tunes with their own interrupt handler

Many C64 tunes have no PLAY routine (the PSID header says 0). Their INIT starts the CIA timer, installs a handler at
`$0314` and returns; from then on the C64's interrupts play the music. The handler ends by jumping into the C64's
kernel: `JMP $EA31` (the C64's own interrupt work, ending at `$EA81`).

SIDPLAY **plays the part of the interrupt.** On every beat it does in software what the 6502 and the C64's kernel do:

```asm
fake_irq:
        lda #>irq_back          ; what the 6502 pushes: a return address ...
        pha
        lda #<irq_back
        pha
        php                     ; ... and the flags
        pha                     ; what the C64 kernel pushes: A, X, Y
        pha
        pha
        jmp (CINV)              ; the tune's handler; its RTI lands at irq_back
```

The C64 kernel's ending (`$EA31` → `$EA7E`: acknowledge the timer; `$EA81`: pull Y, X, A; `RTI`) is copied into
the RAM *under* our kernel ROM, which is switched off during the tune's calls. The test plays the demo tune built
both ways (`demo.sid` and `demo_irq.sid`): a bar takes exactly 1915 ms in both.

Two memory moves made room: SIDPLAY's copy of the kernel's zero page was at `$0300-$031F`, right where the C64 (and
now we) keep the vectors. It moved to **`ZP_SAVE`** (`$02E0`), a 32-byte area the kernel now offers for exactly this.
The lab bench updates SIDPLAY on its card automatically: the machine's own programs are replaced when they change.

## 7. In the lab bench

![The CPU panel: Interrupts](img/phase-10a-cpu-panel.png)

- **6502 CPU > Interrupts:** the IRQ line (quiet / REQUESTED, and by whom), the I flag, where CINV and CBINV point.
- **Tools > Video chip:** RASTER (on/off, its line, "WAITING" if not acknowledged), VSYNC.
- **Tools > Sound chip > Timer:** its interrupt, on or off.
- **Schematic:** the IRQ LINE chip, `timer_irq` and `video_irq` going in, `cpu_irq` to the CPU.

## 8. Testing: `make test-irq`

```text
Video interrupts (VIC-II registers: $D012 raster line, $D019 ISR, $D01A IEN)
  ok    RASTER 100: requested when line 99's picture ends (x 641, y 99)
  ok    the CPU enters the handler 12 cycles later (finish the instruction + 7)
  ok    once per picture: 10 requests, 10 handler entries in 10 frames
  ok    the power-on handler acknowledged it: the line is quiet (no endless interrupts)
  ok    RASTER 300 (bit 8 in $D011): line 299, x 641
  ok    VSYNC: when line 479 ends (y 479, x 641), 3 in 3 frames
Timer interrupt ($DC0D bit 7 = 1: mask on)
  ok    latch 9852: 10 interrupts in 100 ms (10)
  ok    BASIC works on while they come (PRINT 6*7: 42)
  ok    mask off: no more
Our own handlers
  ok    BRK -> $FFFE -> the kernel sees B set -> CBINV -> our handler, and back
  ok    CINV -> our handler: 61 RASTER interrupts in 1 s (60)
BARS.PRG (raster bars)
  ok    RUN "BARS": RASTER + VSYNC on (IEN 9); 25 colors in the band
  ok    25.2 MHz: every line one background color, clean edges (0 lines change mid-line)
  ok    above and below the band: the plain background
  ok    BASIC works on, bars and all
  ok    12.6 MHz: the color changes mid-line on 39 lines: the latency, visible
  ok    RUN "BARS" again: interrupts off, CINV and the background color back
PASS
```

(x 641, not 640: the flag is a register. The clock edge at x = 640 sets it, so it's visible one clock later.)

Simulation speed: unchanged (the new logic is a few gates and flip-flops).

## 9. Try it

```text
make run
RUN "BARS"
LIST                          (BASIC works as usual)
POKE 54785,2                  (12.6 MHz: watch the edges shake)
POKE 54785,3
RUN "BARS"                    (off)
```

From BASIC, without any handler (the power-on handler acknowledges):

```basic
POKE 53266,100:POKE 53274,1   : REM RASTER interrupt at line 100, every picture
POKE 53274,0                  : REM off
```

**Next:** 10b, the video chip's graphics layers: tiles and bitmaps, two layers, smooth scrolling.

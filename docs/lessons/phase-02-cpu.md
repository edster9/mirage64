# Lesson 2 — The 6502 Joins the Board (part 1)

**Goal of this part:** put a real 6502 CPU on the motherboard with RAM, ROM and a few hardware registers, build its
first program with cc65, and watch it run in a debugger.

✅ **Milestone:** the 6502 boots from ROM, copies "HELLO FROM THE MIRAGE 64!" into RAM, and counts in binary on 8 LEDs.
Flipping SW1/SW0 changes the CPU speed live.

*(Part 2: Klaus Dormann's CPU test suite, a disassembler, and breakpoints.)*

---

## 1. Deciding the CPU speed

| Factor | Effect |
|---|---|
| FPGA timing | Arlet's core easily runs at 25 MHz on a Gowin chip. No limit there. |
| Simulation cost | The CPU logic is evaluated on every master clock anyway, so the speed setting barely matters (measured below) |
| Software feel | Faster is nicer: a 1 MHz C64 runs BASIC and Zork slowly |
| **Video alignment** | A character is 8 pixels; a line is 800 clocks. Power-of-two dividers give a whole number of CPU cycles per character cell and per scanline (100/200/400/800). /6 (4.2 MHz) would give 133.33, which spoils raster effects and memory sharing with video. |

**Decision: a software-controlled SPEED register**, like the C128's 2 MHz mode or the Apple IIgs speed control:

| `$D601` | Divider | CPU clock | CPU cycles per scanline |
|---|---|---|---|
| **0** (power-on) | /8 | **3.15 MHz** | 100 |
| 1 | /4 | 6.29 MHz | 200 |
| 2 | /2 | 12.6 MHz | 400 |
| 3 | /1 | 25.2 MHz | 800 |

In hardware it's a 3-bit counter: the CPU is enabled when the low 3, 2, 1 or 0 bits of the count are zero.

## 2. The CPU core

`rtl/cpu/cpu.v` and `ALU.v` are **Arlet Ottens' 6502 core, byte-for-byte identical to his GitHub version** (checked by
checksum), with his copyright notice kept as the license requires. Its pins:

| Pin | Meaning |
|---|---|
| `AB[15:0]` | address bus: which byte the CPU wants |
| `DI[7:0]` / `DO[7:0]` | data in (reads) / data out (writes): separate buses, which is easier inside an FPGA |
| `WE` | 1 = this cycle is a write |
| `RDY` | 0 = freeze. **We use it as the clock enable.** |
| `IRQ`, `NMI` | interrupts (tied off for now) |

**Third-party code policy:** don't edit it. Its 2010-era Verilog style triggers 43 `-Wall` warnings, so
`rtl/mirage64.vlt` excuses those two files. Our own code stays strict.

## 3. One clock, many speeds: the clock enable

Everything runs on the single 25.175 MHz master clock. The CPU only moves on clocks where `cpu_ce = 1`:

```text
master clock  ▁▔▁▔▁▔▁▔▁▔▁▔▁▔▁▔▁▔▁▔▁▔▁▔▁▔▁▔▁▔▁▔▁▔
cpu_ce (/8)   ▔▔▁▁▁▁▁▁▁▁▁▁▁▁▁▁▔▔▁▁▁▁▁▁▁▁▁▁▁▁▁▁▔▔   CPU steps here ↑ and here ↑
```

Why not just make a slower clock? Because FPGAs strongly prefer **one clock + enables**. Separate clocks create "clock
domain crossings", a classic source of hard-to-find hardware bugs. The C64 also derived everything from one crystal.

## 4. The bug: memory must follow the CPU's clock enable

The first run failed: the CPU read its reset vector as `E0 FF` instead of `00 E0` and jumped to `$FFE0`. The bus trace
(`--trace`) showed every byte arriving **one CPU cycle early**:

- Arlet's core expects synchronous memory: put out an address in one CPU cycle, receive its data in the *next* one.
- The RAM and ROM were latching a new address on **every master clock**. With the CPU stepping only every 8th clock, the
  memory had already looked up the *new* address before the CPU's next step.

**Fix:** the memories' read registers and the read-data selector also take `en = cpu_ce`. *A clock enable must apply to
everything in that clock domain.* It worked at SPEED 3 (enable on every clock), which is why the bug only shows at slower
speeds, and why testing all speeds matters.

## 5. The address decoder and memory-mapped I/O

The 6502 has no I/O instructions; hardware registers are just addresses:

```text
$0000-$CFFF  RAM            (zero page $00xx, stack $01xx, then free RAM)
$D000-$DFFF  I/O page       $D600 LEDS · $D601 SPEED · $D602 SWITCHES · $D603 ID ($64)
$E000-$FFFF  ROM (8 KB)     writes here land in the RAM underneath (C64-style)
```

`system_top.v` decodes the top address bits (`sel_rom`, `sel_io`, `sel_sysctl`). Writes happen only on enabled clocks
(`bus_write = cpu_we & cpu_ce`).

**The delayed selector:** memories answer one CPU cycle *after* the address, so the read-data multiplexer must route
according to who was addressed *last* CPU cycle (`rd_src` is a register). Without it, the first read after the address
moves from ROM to RAM would route the answer from the wrong chip.

## 6. Building 6502 software with cc65

```text
sw/rom/main.s ──ca65──▶ main.o ──ld65 (rom.cfg)──▶ rom.bin (8192 bytes) ──xxd──▶ rom.hex ──$readmemh──▶ ROM
```

- **ca65** (assembler) turns mnemonics into bytes, but leaves addresses of labels as placeholders (`BD rr rr` in the
  listing `build/sw/main.lst`). The code is *relocatable*.
- **ld65** (linker) places each segment using `sw/rom/rom.cfg`: CODE and RODATA at `$E000`, VECTORS at `$FFFA`. Then it
  fills in the placeholders. `fill = yes` pads the output to exactly 8 KB.
- **xxd -p -c1** writes one hex byte per line, the format Verilog's `$readmemh` reads.
- `sw/include/mirage64.inc` names the hardware addresses (`LEDS = $D600` …).

**Reset vector:** on reset the 6502 reads `$FFFC/$FFFD` and jumps there. Our ROM holds `00 E0` = `$E000`, *low byte
first*. The 6502 is **little-endian**.

## 7. The first program (`sw/rom/main.s`)

1. `SEI`, `CLD`, `LDX #$FF / TXS`: no interrupts, binary arithmetic, stack at `$01FF`.
2. Copy the greeting from ROM to `$0200` (see it in the Memory panel).
3. Loop forever: `SPEED ← SWITCHES & 3`, `INC LEDS`, call a ~330,000-cycle delay.

The delay loop is the speed test: the same code finishes 2×, 4×, 8× sooner at higher SPEED settings.

## 8. Debug probes and the debugger

`rtl/mirage64.vlt` marks internal signals `public_flat_rd`, which means readable from C++ but never writable: CPU registers,
core state, address bus, RAM/ROM contents, and the CPU bus. **This is the only sanctioned exception to the pin boundary,
and it exists only in simulation**, like clipping a logic analyzer onto a board. (Measured: the probes cost no speed.)

The new panels:

- **6502 CPU:** PC, A, X, Y, SP, flags (capital = set), address bus, core state.
- **Board:** 8 green LEDs (`$D600`), switches, and stepping buttons: *Step clock* (1 master clock), *Step CPU cycle*
  (until the 6502 moves once), *Step instruction* (until the core reaches DECODE, state 12).
- **Memory:** 256-byte hex + ASCII view. Bytes that changed since the last frame are green.

**Detail:** at DECODE, Arlet's PC already points one past the opcode. The panel shows "opcode at $PC-1".

**Cycle-exact check:** stepping instruction by instruction gave TXS = 2, LDA abs,X = 4, STA abs,X = 5, BEQ not taken = 2,
BNE taken = 3 cycles. Those are exactly the official 6502 timings.

**Bus trace (`mirage64 --trace 40`):** a logic-analyzer listing, one line per CPU cycle: address, R/W, data, registers.
It found the bug in section 4 in seconds.

## 9. Measurements

| | Native | WebAssembly |
|---|---|---|
| Phase 1 (video only) | 22.9 MHz (91%) | 14.5 MHz (58%) |
| **Phase 2 (+ 6502, RAM, ROM)** | **~15–16 MHz (~60%)** | **10.7 MHz (42%)** |

- The CPU adds ~16 ns per master clock: its logic is re-evaluated on every clock, even when frozen.
- The SPEED setting changes simulation cost by under ±5%, as predicted.
- At SPEED 0 the simulated CPU runs ~1.9 MHz in real time natively. That's still faster than a C64.

**Synthesis (`make synth`):** about 1,300 LUTs and 36 block RAMs (32 for 64 KB RAM + 4 for the 8 KB ROM). A Tang Nano 20K
has 46 block RAMs, leaving 10 for video memory and fonts.

**FPGA porting lesson:** Arlet's `ALU` module has the same name as a Gowin primitive. The synth step renames it
(`rename` + `chtype`) without touching his code.

## 10. Try it yourself

```sh
make run                          # LEDs count; flip SW1/SW0 to change the CPU speed
./build/native/mirage64 --trace 40    # logic-analyzer view of the first 40 CPU cycles
make bench                        # benchmark at all 4 CPU speeds
```

1. Pause, then press **Step instruction** repeatedly. Follow the copy loop: watch X count up, and the greeting appear
   letter by letter in the Memory panel at `$0200` (green bytes).
2. Look at the **Stack** page (`$0100`) while the program is in `delay`: `JSR` pushed the return address at
   `$01FE-$01FF`. Find it, and remember it's stored high byte first, minus one: that's how `RTS` works.
3. Change the greeting in `sw/rom/main.s`, run `make run`. (The ROM rebuilds automatically.)
4. Change the program to count *down* on the LEDs, or to show the switches on the LEDs (`LDA SWITCHES / STA LEDS`).
5. Write `3` to SPEED at the start of `reset` and predict the LED rate.

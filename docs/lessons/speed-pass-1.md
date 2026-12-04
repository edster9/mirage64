# Speed pass 1 — measuring, then making the simulation faster

**Goal:** get back the simulation speed that Phase 10 cost (7.3 → ~5.5 MHz in the lab bench), and make speed something we
can **measure and control**: tools that say where the time goes, and build profiles that leave out chips a job
doesn't need.

✅ **Result:** the model alone (`make speed`), best runs, from the start of the pass to the end:

| | before | after | |
|---|---|---|---|
| BASIC idle (CPU at 25 MHz) | 4.19 MHz | 5.07 MHz | +21% |
| BASIC printing | 3.87 MHz | 4.89 MHz | +26% |
| MIRAGE PATROL playing | 4.10 MHz | 5.26 MHz | +28% |
| `PROFILE=lean`, BASIC idle / printing | — | 6.25 / 6.22 MHz | another +23% / +27% |

The lab bench (with PGO, its own `--bench`): 6.05 → 6.57 MHz at the power-on CPU speed, 5.39 → 6.08 MHz at 25 MHz.

---

## 1. First, measure

Two tools, both repeatable:

- **`make speed`**: the model without a window, three workloads: BASIC at READY, BASIC printing a loop, MIRAGE PATROL
  playing (`sim/test/bench_main.cpp`). Same compiler and flags as the lab bench, minus PGO: for comparing one change
  with the next.
- **`make prof`**: *where* the time goes. A small **sampling profiler** built into the benchmark: a timer interrupts the
  program ~1,000 times a second and notes which instruction was running. `sw/tools/prof_lines.py` looks each address up
  (`addr2line`) in Verilator's generated C++ and names the chip and the signal on that line:

```text
By chip (MIRAGE PATROL, before):      By chip (after):
 35.81%  video                         27.25%  video
 17.25%  (block entries: sys_reset)    18.38%  cpu
 11.86%  cpu                           14.17%  (block entries)
  8.53%  (Verilator's scheduler)       10.01%  (Verilator's scheduler)
  5.47%  sid                            5.79%  uart
  3.53%  gamepad                        4.64%  sid
  3.37%  uart                           0.72%  gamepad
```

**WSL is noisy:** the same program measured 4.30 and then 3.86 MHz a few minutes apart. Every number here is the best of
2-3 runs. Disturbances only ever make a run slower, so the best run is the truest.

Things that didn't work, measured and dropped:

| Tried | Result |
|---|---|
| gprof with Verilator's `--prof-cfuncs` | the model ran ~100x slower: useless (hence the sampler) |
| **Verilator threads** (`--threads 2`, `4`) | **slower**: 3.2 and 2.8 MHz against 4.0. A clock is ~40 ns of work in total; making threads wait for each other on every clock costs more than splitting the work saves. Threads pay off for much bigger designs. |
| `--compiler clang`, no function splitting, full LTO, `-fno-reorder` | within the noise (±3%) |
| "read first, write last" in the layers (lesson 10b) | worse, again |

## 2. The big one: `-fno-split` (+13-17%)

Verilator **splits each `always` block into pieces, roughly one per register**, so it can order them. In our design each
piece then re-checks its own conditions (`if (reset)`, `if (e_on)`, ...) on every clock. The profiler showed it as code
spread everywhere around `sys_reset` and the engines' state. `-fno-split` keeps a block in one piece: one check, then
the block's work. All tests pass with it, and it's now in `VERILATOR_OPTS` for every build.

It also made the next step possible.

## 3. Idle chips: skip the whole block

A chip that does nothing on most clocks still costs something on every clock if its block is entered. With whole
blocks (`-fno-split`) a guard at the top skips everything:

```verilog
// layer.v: only on clocks where something can change
wire active_now = v_pend | f_pend | vgrant | fgrant | e_on | f_on | start | reset;
always @(posedge clk) if (ENABLE && active_now) begin
```

**The rule that keeps it the same hardware:** skip only when no register in the block would change. A guard lists
every reason the block does anything; when none applies, every assignment would write the value already there. (The
`ENABLE` is the build profile's, below.) Done for the layers, the sprite engine, the UART's transmitter and receiver.

**Counting slower time.** The gamepad controller counted 25 MHz clocks to time a poll every 10 ms. Now it counts ticks of
the ~1 MHz C64 clock that already exists (`clock_gen`): 25x less work, the same pads (246 kHz bit clock). The
sound chip's pipeline register only shifts while a tick travels through it; a FIFO only reads its front byte when it has
one; the test pattern (two multipliers) is only worked out while it's shown.

**Our own UART.** The serial port used Russell Merrick's UART_TX/UART_RX (nandland.com), unchanged since Phase 3. They're
a model of clarity, but they do work on every clock, even with the line silent. `rtl/io/serial_tx.v` / `serial_rx.v`
are the same design clock for clock, plus the guard. The serial test's baud-rate sweep gives identical results (good
within ±5%, bad at ±8%). The originals stay in `rtl/uart/`, for reference and credit.

## 4. PGO trained on the game too

The lab bench's profile-guided optimization (the compiler lays out the code by how a training run used it) trained only
on BASIC at READY. Now the training run also plays MIRAGE PATROL's title screen (layers, raster splits, a sprite, the
music), so the game's hot paths are laid out straight too.

## 5. Build profiles: leave out what you don't need

Your idea: chips a job doesn't need can be left out of the simulation entirely.

```text
make run                          the whole machine
make run PROFILE=lean             no sound, no sprites, no layer 0, no gamepads
make run NO="sound pads"          any of: sound sprites layer0 pads
make speed PROFILE=lean           measure it
```

How it works:

- `system_top.v` has `HAS_SOUND`, `HAS_SPRITES`, `HAS_LAYER0`, `HAS_PADS` (all 1). Each chip gets an `ENABLE` parameter
  and wraps its work in `if (ENABLE ...)`. Built with 0, Verilator sees `if (0)` and **drops the logic entirely**: it
  isn't compiled into the simulator at all.
- The chip itself stays: its pins, its registers, the schematic and the debugger all work. It just does nothing
  (silent; no sprites; layer 0 off; no pad answers).
- Each combination builds into its own folder (`build/native-no-layer0-pads-sound-sprites`) with its own PGO data, so
  switching back and forth only costs the first build.
- **The lab bench says what's missing:** in the window title, on the board panel ("Build: left out: sound,
  sprites ..."), and on the schematic the left-out chips are drawn dashed, "not fitted in this build".
- The tests and the FPGA always use the whole machine.

**Measured** (`make speed PROFILE=lean`, best runs): BASIC idle 6.25 MHz, printing 6.22, against 5.07 and 4.89 for the
whole machine: +23% and +27%. (The game can't start in this profile: no pads to press START.)

## 6. What's left, and the next ideas

The profile now shows mostly real work: the CPU (18% when it runs at 25 MHz), the video chip drawing (27% in the game),
Verilator's own per-clock scheduling (10%), the C++ around the model (~12%). Ideas for a next pass:

- **Two pixels per clock** in the layers' and sprites' emitters (a wider line buffer): half the emitting work, the same
  picture. Hardware designers do this too.
- **Fewer, bigger blocks** in the video chip's picture path.
- **The C++ around the model:** the pins' virtual devices (serial, SD, pads) are polled on every clock; most could be
  told when their pins change.

## Numbers

| | Phase 10d | speed pass 1 |
|---|---|---|
| `make speed`: idle / basic / game | 4.19 / 3.87 / 4.10 MHz | 5.07 / 4.89 / 5.26 MHz |
| `make speed PROFILE=lean`: idle / basic | — | 6.25 / 6.22 MHz |
| lab bench `--bench` (PGO): CPU 3 MHz / 25 MHz / 25 MHz, analyzer off | 6.05 / 5.47 / 5.39 MHz | 6.57 / 6.17 / 6.08 MHz |
| browser (`make test-web`): threaded / single thread | ~2.8-3.0 / ~2.6 MHz | 4.17 / 2.99 MHz |

(The lab bench's own benchmark is BASIC at READY, where Phase 10's engines cost the least; the game gained the most.)
All 12 test suites pass; the FPGA build is unchanged in size (the guards are clock enables).

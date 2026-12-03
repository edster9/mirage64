# Notes — Where does simulation time go? (measured 2026-12-01, after Phase 1)

**Question:** On a fast PC, what stops the simulator from reaching the real 25.175 MHz? Is it WSL?

**Machine:** Intel Core Ultra 9 185H (laptop: P-cores up to ~5.1 GHz, plus slower E-cores and low-power cores), WSL2.

## 1. Breaking down one clock cycle (~42 ns)

| Part | Time per clock | Share |
|---|---|---|
| `eval()` on the falling edge: pure Verilator bookkeeping | ~17 ns | ~40% |
| `eval()` on the rising edge: bookkeeping (~17 ns) + **our actual logic (~5 ns)** | ~22 ns | ~53% |
| Virtual VGA monitor (`Sample()`) | ~3 ns | ~7% |

An `eval()` where *nothing changed* still costs ~17 ns (~90 CPU cycles). Each call follows the Verilog scheduling rules:
check every input for changes, run input-driven logic, detect clock edges, run `posedge` blocks, repeat until stable. For a
design this small, **that fixed bookkeeping is ~85% of the time and the circuit itself only ~12%**. As the design grows
(CPU, memory, sound), the circuit's share grows while the bookkeeping stays the same.

## 2. What was tried

| Experiment | Result | Kept? |
|---|---|---|
| `-O2` → `-O3` | ~+1% | ✅ |
| `-march=native` (use all of this CPU's instructions) | ~+2% | ✅ |
| `-flto` (link-time optimization across files) | **~+14%** (inlines Verilator's runtime into the model) | ✅ |
| Fix: Verilator's Makefile appended `-Os` *after* our `-O3` on our own files (last `-O` wins!) | **21.5 → 22.9 MHz** | ✅ |
| Profile-guided optimization (PGO) | no gain over LTO | ❌ |
| Clang 24 instead of GCC 13 | same speed (± noise) | ❌ |
| Verilator `--threads 2` | **2× slower** (82 ns/clock): syncing threads costs more than this tiny design | ❌ |
| Stable Verilator v5.054 vs bundled 5.055-devel | identical | — |
| `-flto` for WebAssembly | 14.3 → 14.5 MHz (noise) | ✅ (harmless) |

**Result:** native **21.5 → ~23 MHz (≈91% of real hardware)**. WebAssembly ≈ 14.5 MHz (≈58%).

## 3. Is WSL the bottleneck? No.

WSL2 runs Linux in a lightweight virtual machine using the CPU's hardware virtualization. Ordinary computation runs
*directly* on the processor at full speed. Virtualization only costs time when the program asks the OS for something
(files, memory mapping, timers). The simulation's hot loop makes no OS calls at all, so WSL costs ~0% here.

What *does* matter on a laptop:

- **Which core.** Windows decides whether WSL's thread runs on a P-core (fast) or an E-core (slower). Results were steady at
  ~23 MHz, which suggests a P-core.
- **Turbo and heat.** While a big compile ran in the background on 20 cores, the simulator dropped to **7–11 MHz**: the chip
  lowers its clock when all cores are busy, and our thread may get moved to a slower core. Close heavy programs while
  measuring.
- **Power mode.** Plugged in with Windows set to "Best performance" gives the highest turbo clocks. On battery, expect less.

## 4. What's left (and why we stop here)

- The remaining ~34 ns is the API's fixed cost: two `eval()` calls per clock. The only way around it is to poke
  Verilator's *internal* trigger variables and skip the falling-edge `eval()`. That's fragile (it breaks with Verilator
  updates), and it would make the simulation wrong if we ever use `negedge` logic. **Rejected.**
- Other simulators (e.g., the experimental Arcilator from the CIRCT project) claim speed-ups on some designs, but Verilator
  is the established fastest open-source option. Not worth switching now.
- **Does 91% matter?** At 91% the machine runs everything ~9% slow: video at ~54.6 fps instead of 59.94. BASIC and Zork
  won't notice. Sound is the one that cares, and the audio path will stretch/resample to real time (Phase 9).

**Expectation for Phase 2:** the CPU adds real logic per clock, so expect the speed to drop, perhaps into the 15–20 MHz range
natively. We'll measure it, and LTO and the `-O3` fix carry over.

## 5. Every flip-flop costs time (measured at Phase 3)

Verilator evaluates **every** `always @(posedge clk)` block on **every** clock, whether or not anything changes. An idle UART
still costs a little per clock: its bit counters, state machines, FIFO pointers and the input synchronizer.

Phase 3 measurement (best of 5 runs pinned to one core, `--bench`):

| Build | Master clock |
|---|---|
| Phase 2b hardware | 13.4–15.6 MHz |
| + UART | 12.8–13.4 MHz |
| + UART, serial adapter in `Tick()` disabled | 12.8–13.4 MHz (the C++ adapter costs ~nothing) |
| + UART, UART_TX async reset tied off | 13.1 MHz (async reset isn't the cause) |

Run-to-run noise on WSL is ±15%, so call it **5–10% for the UART**. The trend matters more than the number: each new block of
hardware (text video, keyboard, sound) will cost a few percent more.

**Why that's acceptable:** at 50% speed, the 3.15 MHz CPU still delivers ~1.6 MHz of real 6502 time, which is faster than a
C64 (1 MHz). For heavy work, the SPEED register can turn the CPU up (SPEED=1 → ~3 MHz real-time equivalent). The throttle
holds everything to real time when the host is fast enough.

## 6. Phase 5: the video chip

| Build | Master clock (pinned, best of 3) |
|---|---|
| Phase 3/4 (UART, BASIC ROM) | ~13 MHz |
| + video chip (4-stage pipeline, fetcher, 2 ports, 3 memory reads per clock) | **~10.8 MHz** (43% of real time) |

The ROMs cost nothing per clock; logic that does something on every clock does. The video chip has to: a pixel leaves
it on every clock. Still, at 43% the 3 MHz 6502 runs at ~1.35 MHz effective, faster than a C64. If it starts to hurt,
candidates are: skipping the test-pattern math when it isn't shown, and Verilator's `--output-split`/profile-guided
options.

## 7. Phase 6: the keyboard controller, and a trend to act on

Measured back to back on the same machine (its absolute speed drifts ±15% over a session):

| Build | Master clock |
|---|---|
| Phase 5 | ~8.7 MHz |
| Phase 6 hardware without the keyboard controller | ~8.1 MHz |
| Phase 6 | **~7.1 MHz** (~30% of real time) |

A small block, ~10%: Verilator evaluates every `always @(posedge clk)` block on every clock, busy or idle. Storing the
256 key-state bits as 32 bytes instead of one 256-bit register was tried (no measurable difference) and kept, as it
reads more naturally.

**What to do about the trend (a performance pass, planned before sound/sprites):**
- Profile which modules cost what (Verilator `--prof-cfuncs` + gprof, or `perf` once installed).
- Let rarely-active blocks run on a slower clock enable where the hardware allows it.
- Check Verilator options (`--x-assign`, `-O3` variants, `--threads` for the larger designs to come).

**Free today:** the CPU's logic is evaluated every clock regardless of its speed, so `POKE 54785,3` (CPU at 25 MHz) makes
the 6502 ~8x faster in the lab bench at almost no extra simulation cost.

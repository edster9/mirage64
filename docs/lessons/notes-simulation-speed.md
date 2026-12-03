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

## 8. The performance pass (2026-12-03): 7.3 → 11 MHz

Started from your question: *the CPU only advances on every 8th clock, so what does it cost on the others?*

**On the FPGA: nothing.** The 6502's logic just waits for its clock enable. **In the simulator: Verilator recomputes the
whole design on every master clock**, the frozen CPU included. `mirage64 --bench` now measures it on one running
machine, changing things only through its pins (typing `POKE 54785,3` over serial):

| What was measured | Before the pass |
|---|---|
| CPU advancing on 1 clock in 8 (3.15 MHz) | 137 ns per master clock |
| CPU advancing on every clock (25 MHz) | 142.5 ns (+4%): the CPU is evaluated either way |
| Logic analyzer recording | ~2–3% |
| **Verilator's two `eval()` calls** (falling + rising edge) | **~125 ns (92%)** |
| ...of which an `eval()` where nothing changes (fixed cost) | ~19 ns |
| Our lab bench code per clock (monitor, serial, keys, probes) | ~10 ns (8%) |

A profiling build (Verilator `--prof-cfuncs` + gprof: every generated function is named after its Verilog module and
line) shared out the hardware logic itself: video chip ~42%, CPU + ALU ~25%, keyboard ~13%, serial ~12%, glue ~8%.
So skipping the CPU on its frozen clocks could save at most ~7/8 of a quarter of the logic: roughly 10%.

**What was done (each measured back to back, ±5% noise on this PC):**

| Change | ns per clock (CPU at 3.15 MHz) | |
|---|---|---|
| start | ~133 | 7.5 MHz |
| **Profile-guided optimization** (gcc PGO): build instrumented, run `--bench --short`, rebuild with the profile. Automatic in `make sim` (re-recorded when `rtl/` or the machine code changes; `PGO=0` for a plain build) | ~110 (-18%) | |
| **Skip the falling-edge `eval()`**: nothing in the design uses that edge; Verilator only needed it to notice the next rising edge, so `Tick()` sets the "clk was 0" memory itself (two Verilator internals, detected at compile time with a fallback to two evals; waveform builds keep both edges) | **~91 (-17%)** | **11.0 MHz, 44% of real time** |

All test suites pass unchanged (they're cycle-exact: Dormann's CPU test, the pixel-for-pixel video test, serial bit
timing), so the hardware behaves exactly as before.

**Tried, no gain:** `--inline-mult -1` (inline every module): 113 vs 112 ns. `--threads` (earlier): slower.

**Results where it matters:**

| | Before | After |
|---|---|---|
| headless (`--bench`) | 7.3–7.5 MHz | **11.0 MHz** |
| the lab bench window (same layout, same morning) | 3.6–4.1 MHz | **6.5–6.7 MHz** |
| browser, threaded | 5.2–5.5 MHz | **6.65 MHz** |
| browser, single-threaded | ~3.9 MHz | **4.9 MHz** |

(The browser gets the falling-edge skip too: it's in the shared machine code. PGO is native only.)

**Not done, on purpose:** making Verilator skip the frozen CPU would need the CPU on a separate, gated clock in the
simulation only. Then the simulator would no longer run the exact Verilog that goes onto the FPGA, which is the whole
point of the project, for ~10%. Not worth it. A faster PC core still is: clang (not installed) and, later, a profile of
the video chip are the next things to try.

### 8b. Do the tools slow the simulation down? An A/B test

The logic analyzer, schematic, CPU panel and the rest: are they on their own thread? Partly. The **simulation thread**
does the per-clock recording (logic analyzer sample every clock, schematic activity counters, execution history) and
fills a snapshot for the panels 60 times a second. The **GUI thread** draws every panel. New developer switches
`--ui-la 0` (analyzer off) and `--ui-nodraw 1` (GUI thread draws nothing) made the A/B test possible (your layout,
CPU at power-on speed, 3 rounds of 6 s):

| Configuration | Master clock |
|---|---|
| simulation thread only, analyzer off | 10.7 MHz |
| simulation thread only, analyzer on | 10.2 MHz (-5%: all the recording + snapshots) |
| Computer view drawn | 8.2 MHz (-20%) |
| lab bench, all panels | 6.8 MHz (-17% more) |
| lab bench, analyzer off | 6.7 MHz (no difference) |

So the tools' own work was cheap. **What slowed the simulation was drawing**, on another thread, because WSL was drawing
the window **in software** (Mesa's `llvmpipe`): painting the window 60 times a second on several CPU cores took memory
bandwidth and turbo headroom from the simulation core.

**The fix:** this laptop has an NVIDIA RTX 4050, and WSLg can hand OpenGL to Windows' DirectX (Mesa's `d3d12` driver).
Mesa just didn't pick it by default. The lab bench now asks for it under WSL (`GALLIUM_DRIVER=d3d12`, unless you set
`GALLIUM_DRIVER` yourself, e.g. `=llvmpipe` for software) and prints what it draws with:

| | software drawing | **GPU drawing** |
|---|---|---|
| lab bench, all panels | 6.2 MHz | **10.1 MHz** (+63%) |
| Computer view | 8.3 MHz | **10.3 MHz** |

### 8c. clang vs gcc

With clang 18 installed (`sudo apt install clang lld llvm`), three builds raced back to back (ns per master clock):

| Build | CPU 3.15 MHz | CPU 25 MHz |
|---|---|---|
| gcc 13 + PGO | 90.5 | 100.0 |
| clang 18, no PGO | 108.2 | 115.8 |
| **clang 18 + PGO** | **86.2** | **93.3** (~5-7% faster than gcc + PGO) |

`make sim` now uses clang + PGO when clang, `lld` and `llvm-profdata` are installed (else gcc + PGO; `COMPILER=gcc`
to choose). The tests keep using gcc.

**Where the day ended:** headless 7.3 → **11.4 MHz** (45% of real time); the lab bench window ~4 → **10.8 MHz**.

### 8d. A native Windows build: is WSL holding it back?

A racing-game experiment once ran ten times faster as a native Windows program than under WSL. Would the Mirage 64?
`make win` now builds the lab bench as a real Windows program with MSYS2's MinGW-w64 gcc 15 + SDL2: Verilator
translates the Verilog to C++ on the WSL side, everything is copied to `C:\temp\mirage64-win`, and
`sim/windows/build.sh` compiles it there (`make win WIN_PGO=pgo`: with PGO). Raced back to back:

| | WSL (clang + PGO, Mesa d3d12) | Windows native (gcc 15 + PGO, Direct3D) |
|---|---|---|
| headless, ns per clock | **87** | 111 |
| lab bench window | **10.5 MHz** | 8.6 MHz |
| Computer view | **10.9 MHz** | 8.6 MHz |

**WSL wins by ~25%.** Two reasons:
- WSL 2 isn't emulation: Linux programs run directly on the processor (hardware virtualization), so pure computation,
  which is what a simulator is, loses almost nothing. The game was **GPU-bound**; we're **CPU-bound** now that the GPU
  draws the window (the window costs a few percent on both sides).
- MinGW's gcc reaches thread-local variables through `__emutls_get_address`, a function call (emulated TLS), and
  Verilator touches two of them on every `eval()`. The WSL build also has clang + PGO.

Possible next try: MSYS2's **CLANG64** environment (clang, real thread-local storage). Moving to a native Linux laptop
should be like WSL for computation, with the GPU direct.

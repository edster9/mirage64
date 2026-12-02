# Lesson 2b — A Debugger That Can See Everything

> **Note (since Phase 3):** the exercises here use the Phase 2 ROM (the LED counter with `delay`). The ROM is now the
> serial monitor. To replay them exactly, open the Phase 2 version alongside: `git worktree add ../mirage64-phase2 0da50ac`.

**Goal of this phase:** turn the lab bench into a real debugging workstation, before the harder phases (serial, BASIC,
video) need it.

✅ **Milestone:** breakpoints, watchpoints, step over/out, execution history, memory editing, an in-app logic analyzer,
full-design waveform capture for GTKWave, and schematic drawings of our modules, all working natively and in the browser.

---

## 1. "Freezing the universe"

When a breakpoint fires, the simulator simply stops calling `Tick()`. **Nothing in the machine advances**: not the 6502,
not the master clock, not the video beam, not one flip-flop. Every signal holds the value it had on that exact clock.

Real hardware can't do this. A real 6502 can be paused through its RDY pin, but the video chip, timers and everything else
keep running. In simulation we pause the whole board, look at anything, step one clock, and continue.

## 2. Where is an instruction boundary?

Arlet's core fetches an opcode and enters **DECODE**. During that DECODE cycle it *also* writes the previous instruction's
result into A/X/Y/S. So if we stop *at* DECODE, the registers are stale: after `LDX #$FF`, X still shows the old value.

**The definition we use:** an instruction boundary is the clock edge that **leaves** the DECODE cycle. At that moment the
previous instruction is completely finished and the new one is underway. Breakpoints stop there, stepping lands there,
history is recorded there. The CPU test confirms nothing broke: same 30,646,180 instructions, PASS.

## 3. The debugging toolbox

| Tool | Where | What it answers |
|---|---|---|
| **Breakpoints** (many) | click a line in the CPU panel's code view, or Tools → Breakpoints | "stop *before* this instruction runs" |
| **Watchpoints** | Tools → Breakpoints | "who reads/writes this address (range)?" |
| **Step:** Cycle · Instruction · Over · Out | CPU panel | one CPU cycle / one instruction / run a whole `JSR` subroutine / run until the current subroutine returns |
| **Step:** clock · line · frame | Board panel | 1 / 800 / 420,000 master clocks |
| **History** | Tools → History | the last 256 instructions with the registers at each start: "how did I get here?" |
| **Memory editor** | Tools → Memory: click a byte | change RAM, or patch the ROM chip, while paused or running |
| **I/O view** | Tools → Memory → "I/O $D600" | the registers' *current* values (blue), as the CPU would read them |
| **Frame in progress** | VGA monitor, when paused | the half-drawn frame and a crosshair at the beam |
| **Logic analyzer** | Tools → Logic analyzer | key signals on every clock, for the last ~2.5 frames |
| **Full waveforms** | `make wave` → GTKWave (FST) | *every* signal in the design |
| **Schematics** | `make schematic MODULE=…` | a module drawn as a circuit |
| **Bus trace** | `mirage64 --trace N` | text log, one line per CPU bus cycle |

**Watchpoints use complete bus cycles.** Right after the clock edge that ends a CPU cycle, the memory has just latched the
byte for that cycle's address, so the CPU's data-in bus already shows it. Each recorded bus cycle is complete: address,
read/write, and the byte.

**Memory editing is a deliberate back door.** The debug probes are otherwise read-only (the pin-boundary rule). A
hardware debugger can also write memory behind the CPU's back, so we allow the same thing here, clearly marked.

## 4. The in-app logic analyzer

![Logic analyzer at a breakpoint on INC LEDS](img/phase-02b-logic-analyzer.png)

A ring buffer records 8 bytes per master clock: address bus, data in/out, core state, cpu_ce, cpu_we, hsync, vsync,
reset, heartbeat LED, and the RGB color. That's 1,048,576 samples = 8 MB = the last ~42 ms (~2.5 video frames). Recording
costs almost nothing (writing 8 bytes is cheap next to evaluating the circuit), so it's on by default. After a breakpoint
you can scroll *back in time*, what real analyzers call "pre-trigger".

In the screenshot (stopped at `INC LEDS`), you can read:

- `cpu_ce` pulses every 8 clocks: SPEED 0 = 3.15 MHz, visible.
- `addr` steps through the copy loop's instruction fetches, with excursions to `$0019` and `$0219`.
- `cpu_we` goes high once, with `dout = 00`: the copy loop writing the greeting's 0 terminator to `$0219`.
- `rgb` shows yellow → cyan → green: the video beam crossing the color bars at the same instant. CPU and video, one
  timeline.

Hover the mouse over it for exact values at any clock.

## 5. Full waveforms: `make wave` + GTKWave

Verilator can record every signal, but tracing support slows the model by **~13% even when not recording** (measured:
55.9 → 63.3 ns per clock). So recording lives in a separate program, `mirage64-wave`, built with `--trace-fst`. The lab
bench stays fast.

It works because **the simulation is deterministic**: same switches + same number of clocks = exactly the same state. If
the GUI shows something interesting, the recorder can replay to exactly that point:

```sh
make wave                                          # reset + first 20,000 clocks
make wave WAVE_ARGS="--at-pc E01A --clocks 4000"   # 4000 clocks from the first INC LEDS
gtkwave build/wave/capture.fst sim/tools/mirage64.gtkw
```

The file holds **297 signals**: every wire and register of every module. `sim/tools/mirage64.gtkw` opens GTKWave with a
useful set already grouped (clock, CPU bus, address decoder, 6502 internals, system registers, video).

**Format:** the recorder writes **FST**, GTKWave's compressed format (Verilator's FST writer needs the LZ4 library:
`sudo apt install liblz4-dev`). The same 20,000 clocks take **2.8 MB as plain-text VCD but 111 KB as FST, ~25× smaller**,
so long captures (whole frames) stay manageable. `fst2vcd` converts back to text if you ever want to read one.

## 6. Schematics: `make schematic MODULE=sysctl`

![sysctl drawn by Yosys](img/phase-02b-schematic-sysctl.png)

Yosys reads the Verilog, turns it into a netlist (cells and wires), and Graphviz draws it. In `sysctl`:

- `$eq` / `$logic_not` cells: address comparators (is it register 0, 1, 2 or 3?).
- `$sdffe`: flip-flops with **s**ynchronous reset and **e**nable, the `leds` and `speed` registers. Their enables are
  `we` AND the address match (`$reduce_and`).
- `$pmux`: the read-back multiplexer. One input is the constant `8'01100100` = **$64**, the machine ID.
- `$dffe` on `dout` with `EN = en`: the CPU clock-enable fix from Lesson 2, as a circuit.

Small modules draw best: `sysctl`, `vga_timing`, `ram`, `rom`, `test_pattern`. (The CPU is thousands of cells.) The
future goal is an interactive schematic in the app, showing live signal values.

## 7. History

![History at the same breakpoint](img/phase-02b-history.png)

The last 64 of 256 recorded instructions. Here: the end of the copy loop. X counts up, A loads `21` ("!") and then `00`
(the terminator), P changes `34 → 36` as the Z flag sets, then `BEQ loop`, `LDA SWITCHES`, `AND #$03`, `STA SPEED`,
`INC LEDS`.

## 8. Plumbing changes (how it fits together)

- `Machine` gained: instruction-boundary tracking, `BusCycle` records, `RunWithStops()` (breakpoints + watchpoints),
  `StepOver()`, `StepOut()`, a history ring, `Peek()` with real I/O values, `Poke()`, and the logic analyzer.
- **Publishing:** the simulation thread now sends the GUI a snapshot at most ~60×/s, plus immediately after a stop or
  step, instead of after every 0.33 ms batch. The snapshot now carries disassembly, history and the analyzer window, too
  much to copy 3,000×/s for a screen that refreshes 60×/s.
- When the sim thread hits a stop, it pauses *itself* on the spot (setting `running = false` in the shared controls) and
  bumps a counter that tells the GUI.
- **Toward debugging the real FPGA:** the panels only ever see `UiControls` (requests) and `UiSnapshot` (state). That's
  the shape of a debug protocol. Later, an FPGA debug module (halt the CPU with RDY, read/write memory, compare the
  address bus for breakpoints) talking over serial could fill the same snapshot.
- Dev tool: `SDL_VIDEODRIVER=offscreen mirage64 --ui-shot out.ppm --ui-tab 2 --ui-break E01A` runs the real GUI
  off-screen and saves the window. That's how the screenshots in this lesson were made.

## 9. Try it yourself

1. **Who writes the LEDs?** Tools → Breakpoints → *Add watchpoint* (it defaults to writes to `$D600`). Press Running: it
   stops at `INC LEDS` and reports the value written.
2. **Step over vs. into:** set a breakpoint on `JSR delay` (click its line in the code view). When it stops, try
   *Instruction* (into `delay`), then *Out* (back), then *Over* (the whole 329,000-cycle delay in one click).
3. **Look back in time:** after any stop, open the Logic analyzer, drag *back* and *zoom*. Find the `cpu_we` pulse of
   the `INC` (a read-modify-write: one read, then one write).
4. **Patch the program while it runs:** in Memory → ROM `$E000`, find the `INC LEDS` bytes `EE 00 D6` at `$E01A` and
   change `EE` (INC) to `CE` (DEC). The LEDs count *down*. Pressing Reset doesn't undo it: you changed the ROM chip's
   contents. Restarting the simulator reloads the original ROM file.
5. **Pause mid-frame:** pause on the animated pattern (SW2 on) and use *Step line*: watch the crosshair move down, and
   the new frame replace the old one line by line.
6. **Waveforms:** `make wave WAVE_ARGS="--at-pc E01A --clocks 4000"`, then
   `gtkwave build/wave/capture.fst sim/tools/mirage64.gtkw`, and follow one `INC LEDS` through the
   address decoder (`sel_sysctl`, `bus_write`) into the `leds` register.
7. **Schematics:** `make schematic MODULE=vga_timing` and find the two counters and the sync comparators.

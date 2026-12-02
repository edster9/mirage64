# Lesson 0 — The Workbench

**Goal of this phase:** set up a lab bench where a piece of Verilog "hardware" runs inside a simulator program that has a
window. We prove it with the FPGA world's "hello world": a blinking LED.

✅ **Milestone:** `make run` opens the Mirage 64 lab bench, and the heartbeat LED blinks about 1.5 times per second.

---

## 1. The big picture: hardware vs. lab bench

```text
 ┌─────────── rtl/  (the HARDWARE: synthesizable Verilog) ───────────┐
 │  system_top.v:  24-bit counter ──bit 23──▶ led                     │
 └───────────────▲─────────────▲───────────────────┬────────────────┘
               clk           reset                led          ← the pins
 ┌───────────────┴─────────────┴───────────────────▼────────────────┐
 │  sim/  (the LAB BENCH: ordinary C++ program)                        │
 │   drives the clock + reset · reads the LED · draws the window      │
 └──────────────────────────────────────────────────────────────────┘
```

The two halves never mix:

- **`rtl/`** holds only things that could be put on an FPGA. If you can't build it in hardware, it doesn't go here.
- **`sim/`** holds the "lab equipment": the clock generator, the reset button, the LED you look at, and later the VGA monitor,
  keyboard, SD card and speaker. It talks to the hardware **only through its ports (pins)**.

This is why the same Verilog can later go onto a Tang Nano 20K: on the real board, a crystal oscillator replaces the
simulator's clock and a real LED replaces the drawn circle.

## 2. The folder layout

| Folder | What lives there |
|---|---|
| `rtl/` | The computer's hardware in Verilog (CPU, memory, video, sound…) |
| `sim/native/` | The desktop simulator program (SDL2 window + Dear ImGui panels) |
| `sim/common/` | Simulator parts shared by native and browser builds (later: VGA decoder, keyboard…) |
| `sw/` | 6502 software: ROM, BASIC, tests, apps (later) |
| `boards/` | Thin FPGA wrappers per board (Phase 12) |
| `docs/lessons/` | These lesson notes |
| `third_party/imgui` | Dear ImGui, as a *git submodule* pinned to v1.93.1 |
| `build/` | Everything generated. Safe to delete (`make clean`), never committed |

## 3. The hardware: `rtl/system_top.v`

```verilog
reg [23:0] counter;

always @(posedge clk) begin
    if (reset) counter <= 24'd0;
    else       counter <= counter + 24'd1;
end

assign led = counter[23];
```

- `reg [23:0] counter` holds 24 bits of state, which means 24 **flip-flops** in real hardware.
- `always @(posedge clk)` means "on every rising edge of the clock, do this". This is *sequential logic*: it only changes on
  clock edges.
- `<=` is a **non-blocking assignment**: every flip-flop in the design updates *at the same instant* at the clock edge, as
  real hardware does. Use `<=` inside clocked blocks.
- `assign led = counter[23]` is *combinational*: a wire, with no memory and no clock.

**Why bit 23?** Bit *n* of a counter flips every 2ⁿ clocks. 2²³ = 8,388,608 clocks; at 25.175 MHz that's 0.33 s. So the
LED is on 0.33 s, off 0.33 s, about 1.5 blinks per second.

**`default_nettype none`**: by default, Verilog silently invents a new 1-bit wire if you misspell a signal name. This line
turns that into an error. It's cheap insurance against a classic bug.

## 4. What Verilator does

Verilator **translates Verilog into C++**. Our module becomes a C++ class `Vsystem_top`, and its ports become plain
variables:

```cpp
top->clk     // input  — we write it
top->reset   // input  — we write it
top->led     // output — we read it
top->eval()  // "let the circuit react to whatever changed on the inputs"
```

The counter logic turned into this (from the generated code in `build/native/`):

```cpp
counter = reset ? 0 : (0x00ffffff & (1 + counter));   // & 0xffffff keeps it 24 bits
led     = 1 & (counter >> 23);                        // 0x17 = 23
```

It only runs when `eval()` sees `clk` rise from 0 to 1. One clock cycle in the simulator is therefore:

```cpp
top->clk = 0; top->eval();   // falling edge — nothing in our design reacts
top->clk = 1; top->eval();   // rising edge  — every posedge block fires
```

## 5. The lab bench: `sim/native/main.cpp`

The `Board` struct is our virtual circuit board:

- `tick()` drives one clock cycle (above).
- `reset()` holds `reset` high for 4 clocks, like pressing and releasing a reset button.

The main loop runs once per screen refresh (~60 times a second):

1. **Handle window events** (mouse, keyboard, close button).
2. **Simulate clock cycles.** With *throttle* on, it simulates as many cycles as real hardware would have done in the time
   since the last frame, about 25.175 M ÷ 60 ≈ 420,000 cycles per frame. With throttle off, it runs as many as fit in
   12 ms.
3. **Draw the panel** with Dear ImGui: the LED (reading `top->led`), run/pause, reset, single-step, and the speed meter.

**Dear ImGui** is an "immediate-mode" GUI. Every frame we simply *describe* the panel again (`ImGui::Checkbox(...)`,
`ImGui::Text(...)`), and it draws it. There are no widget objects to manage, which suits a simulator whose state changes
constantly.

**SDL2** gives us the window, the drawing surface and, later, audio and keyboard input. Under WSL, **WSLg** shows the Linux
window as a normal Windows window.

## 6. The build: `Makefile`

```text
rtl/system_top.v ──verilator──▶ build/native/Vsystem_top*.cpp ┐
sim/native/main.cpp ──────────────────────────────────────────┼──g++──▶ build/native/mirage64
third_party/imgui/*.cpp ──────────────────────────────────────┘           (+ links SDL2)
```

| Command | What it does |
|---|---|
| `make` / `make sim` | Verilate + compile everything into `build/native/mirage64` |
| `make run` | Build, then launch the window |
| `make lint` | Strict Verilog check (`verilator --lint-only -Wall`) |
| `make synth` | **Would this build on a real FPGA?** Yosys synthesizes for Gowin and prints what it would use |
| `make clean` | Delete `build/` |

Every new terminal first needs: `source ~/projects/electronics/env.sh`.

## 7. What `make synth` told us

```text
24   DFFR    ← 24 flip-flops with reset: one per counter bit
24   ALU     ← Gowin's carry-chain adder cells: the "+ 1"
 2   IBUF    ← input pin buffers: clk, reset
 1   OBUF    ← output pin buffer: led
```

This is the actual circuit an FPGA would contain. As Mirage 64 grows, these numbers tell us whether it still fits on a
Tang Nano 20K or Primer 25K.

## 8. First measurement: simulation speed

`./build/native/mirage64 --bench` simulates 3 seconds of hardware time with no window:

```text
Simulated 75525000 cycles in 3.26 s  ->  23.2 MHz  (92% of real hardware)
```

**Read this carefully.** This design is *tiny* (one counter), so almost all the time goes to the cost of calling `eval()`
twice per cycle. That makes 23 MHz roughly an **upper bound**. When the CPU, memory and video are added, each cycle does more
work and the number will drop. This was the main risk in the roadmap, and from now on we watch it at every phase.

## 9. Try it yourself

```sh
cd ~/projects/electronics/virtual_computer
source ~/projects/electronics/env.sh
make run
```

1. Watch the LED. Does it blink ~1.5×/s? Check the speed meter: % of real hardware.
2. Untick **Throttle**: the speed meter shows the maximum speed, and the LED blinks faster than real hardware would.
3. Untick **Clock running**, then press **Step 1 cycle**: the cycle counter goes up by exactly one. Single-stepping a clock
   is something you can't easily do on a real board.
4. Experiment: in `rtl/system_top.v`, change `counter[23]` to `counter[21]` and run `make run`. Predict the blink rate
   first (hint: 2²¹ clocks).

## Q&A from the first run

**What is "real hardware" in "% of real hardware"?** It means the Mirage 64 built on an FPGA, where the *system clock*
really ticks 25,175,000 times a second. The meter divides "clock ticks the simulator managed per second" by 25.175 M. At
75%, everything in the simulated machine runs at ¾ speed: the LED blinks slower, and later the video frame rate drops from
60 to 45 fps.

**Is 25 MHz the CPU speed?** No. It's the **master clock**. On the Mirage 64, every component runs on that one clock, and
each uses a "clock enable" to work only on the ticks it needs:

| Part | Speed | How |
|---|---|---|
| Video | 25.175 MHz | one pixel per tick (the VGA standard requires it) |
| CPU (6502) | our choice: ~1, 2, 4 or 8 MHz | acts on every Nth tick (e.g. N = 24 → ~1.05 MHz) |
| Sound chip | ~1 MHz | like the SID, which ran on the CPU clock |

The C64 did the same: one crystal (14.318 MHz on NTSC machines), with the pixel clock (8.18 MHz) and CPU clock (1.023 MHz)
divided down from it. The CPU and the VIC-II video chip took turns on the same memory: the CPU on one half of each 1 MHz
cycle, video on the other. That memory sharing is a big reason the C64's CPU ran at only 1 MHz.

**Key fact for the simulator:** its cost depends on the **master clock**, not the CPU speed. The simulator must tick 25.175 M
times per simulated second whether the CPU uses every 24th tick or every 3rd. So choosing a 4 MHz CPU instead of 1 MHz
costs almost nothing extra in simulation. We decide the CPU speed in Phase 2.

**Why does the Throttle checkbox do nothing?** Throttle is a *speed limit*. It only applies when the simulator could go
*faster* than real hardware. Ours is slower (~20 MHz < 25.175 MHz), so the limit is never reached. Both modes do the
same thing: simulate as much as fits in each frame's 12 ms time budget. Throttle will matter when a faster machine or an
optimized simulator exceeds 100%.

**Why does the window (~20 MHz) run slower than `--bench` (23 MHz)?** Each frame, the same CPU core also draws the panel,
and part of every frame is reserved for that. In Phase 1 we move the simulation onto its **own thread** (its own CPU core),
so the GUI no longer slows it down.

**Would enabling the GPU make it faster?** Not the simulation. Verilator's model is ordinary single-threaded C++ running on
one CPU core, and the GPU can't help with that. The GPU only draws the window, which so far is one small panel; later it's
one 640×480 image per frame. Software rendering on your 22 cores handles that easily. The GPU becomes worthwhile if we add
a CRT effect (scanlines, curvature, glow) to the virtual monitor. The browser version will use the Windows GPU through
WebGL anyway.

- `libEGL warning: failed to open /dev/dri/...: Permission denied` is harmless. Your user isn't in Linux's `video`/`render`
  groups, so graphics fall back to software rendering, which is fine for us. Optional fix (then restart WSL):
  `sudo usermod -aG video,render $USER`.

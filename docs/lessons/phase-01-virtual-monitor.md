# Lesson 1 — The Virtual Monitor

**Goal of this phase:** the Mirage 64 produces a real VGA signal (sync pulses + color levels on output pins), and a
*virtual monitor* on the lab bench turns that signal back into a picture, natively and in a browser tab.

✅ **Milestone:** color bars (and 7 other test patterns) on the virtual monitor: `make run` natively, `make web` + `make serve`
in the browser.

---

## 1. What a VGA signal actually is

A VGA cable carries 5 important signals:

| Wire | Kind | Meaning |
|---|---|---|
| **R, G, B** | analog, 0–0.7 V | brightness of red/green/blue *right now* |
| **HSYNC** | digital | "start a new line" pulse |
| **VSYNC** | digital | "start a new frame" pulse |

There is **no pixel clock and no pixel address on the cable**. The monitor only knows *where* a color belongs by timing:
"so many microseconds after the last HSYNC pulse" means a certain column. This comes straight from CRTs, where an electron
beam swept left-to-right, top-to-bottom, and the sync pulses told it when to fly back.

For **640×480 @ 60 Hz** at a 25.175 MHz pixel clock, one line is 800 clocks and one frame is 525 lines:

```text
 x: 0 ─────────────── 639 │640─655│656 ───── 751│752 ── 799│
    visible (640)          front    HSYNC (96,    back porch
                           porch    LOW)          (48)
```

```text
 y: 0 ─────────────── 479 │480─489│490─491│492 ───── 524│
    visible (480)          front    VSYNC   back porch
                           porch    (LOW)   (33)
```

- 25,175,000 ÷ 800 = **31,469 lines/s** (the famous "31.5 kHz")
- 31,469 ÷ 525 = **59.94 frames/s**
- The **porches** are dark time around each sync pulse. On a CRT it gave the beam time to fly back. Monitors still expect it.
- In this mode both sync pulses are **negative**: the wire is normally HIGH and drops LOW during the pulse.

## 2. Your old design vs. the Mirage 64 design

Your Nandland-based design (`../6502_fpga_20261201/projects/primer25k_test/src/`) chained three modules:

```text
VGA_Sync_Pulses ──▶ Test_Pattern_Gen ──▶ VGA_Sync_Porch ──▶ pins
 (counts x,y)       (rebuilds x,y from    (rebuilds x,y AGAIN,
                     the syncs, picks      carves porches, delays
                     a color)              colors 2 clocks to realign)
```

It works, and it taught you the concepts, but the counters are rebuilt from the sync signals twice. The Mirage 64 uses the
approach real video chips use (the C64's VIC-II included): **one beam counter that everyone reads**:

```text
            ┌──────────────┐  x, y, active ┌──────────────┐  r,g,b ┌──────────────┐
  clk ────▶ │ vga_timing   │──────────────▶│ test_pattern │───────▶│ output       │──▶ vga_r/g/b
            │ (beam counter)│  hsync_n,     └──────────────┘        │ registers    │──▶ vga_hsync
            └──────────────┘  vsync_n ─────────────────────────────▶│ (1 flip-flop)│──▶ vga_vsync
                                                                    └──────────────┘
```

Later, the real video chip replaces `test_pattern`: it will read characters from video memory using the same (x, y).

## 3. `rtl/video/vga_timing.v`: the beam counter

The heart of it is just two counters:

```verilog
if (x == H_LAST) begin            // end of line (799)?
    x <= 0;
    y <= (y == V_LAST) ? 0 : y+1; // next line, or back to the top (524)
end else
    x <= x + 1;
```

Everything else is a comparison on (x, y):

```verilog
assign active  = (x < 640) && (y < 480);
assign hsync_n = ~((x >= 656) && (x < 752));    // LOW during the pulse
assign vsync_n = ~((y >= 490) && (y < 492));
```

**Width-checking lesson:** I first wrote the constants as `localparam [9:0] H_LAST = H_VISIBLE + ... - 1`. Verilator
refused (`WIDTHTRUNC`): the math produces a 32-bit integer, and squeezing it into 10 bits silently is exactly how real bugs
happen. The fix is to compute as an integer, then take the low bits *explicitly*: `H_LAST_I[9:0]`.

## 4. `rtl/video/test_pattern.v`: two hardware tricks

**Dividing without a divider.** Eight color bars across 640 pixels needs `x / 80`. Dividing by a non-power-of-two costs a
lot of logic. The trick is to multiply by a scaled reciprocal and shift:

```text
x / 80  ==  (x × 205) >> 14        because 205 / 16384 = 1 / 79.92  (exact for x < 640)
```

Shifting right by 14 costs *nothing* in hardware: you just take bits [16:14] of the product. Yosys even placed the ×205 on
one of the FPGA's built-in **hardware multipliers** (`MULT18X18` in the synthesis report).

**The color-bar bit trick.** TV test bars run white, yellow, cyan, green, magenta, red, blue, black. Write the bar
number in binary `b2 b1 b0`:

| bar | b2 b1 b0 | R = ¬b1 | G = ¬b2 | B = ¬b0 | color |
|---|---|---|---|---|---|
| 0 | 000 | 1 | 1 | 1 | white |
| 1 | 001 | 1 | 1 | 0 | yellow |
| 2 | 010 | 0 | 1 | 1 | cyan |
| 4 | 100 | 1 | 0 | 1 | magenta |
| 7 | 111 | 0 | 0 | 0 | black |

Three NOT gates produce the whole sequence.

## 5. `rtl/system_top.v`: alignment and blanking

```verilog
always @(posedge clk) begin
    vga_hsync <= hsync_n;
    vga_vsync <= vsync_n;
    vga_r     <= beam_active ? pat_r : 4'd0;   // black outside the visible area
    ...
end
```

- **Alignment:** syncs and colors each pass through exactly one flip-flop, so they leave the chip on the same clock edge,
  both one clock "late". Late doesn't matter; *equally* late does. Your old design's 2-clock delay registers were solving
  this same problem.
- **Registered outputs** are glitch-free: the pins change only at clock edges, never while logic is still settling.
- **Blanking:** colors must be black during the porches and sync. Real monitors sample the "black level" there.

**Color depth:** 4 bits per channel = 16 levels each = 4096 colors. On a real board each channel is a 4-resistor DAC (the
common "VGA PMOD"). Your breadboard used 3 bits (512 colors).

## 6. The virtual monitor: `sim/common/vga_monitor.cpp`

The key rule: **it sees only the cable** (hsync, vsync, r, g, b), sampled once per pixel clock. It never reads `beam_x`. It
does what a real monitor's scaler chip does:

1. **Find the pulses.** For each sync wire it measures how long the wire stays HIGH and how long LOW. *The pulse is the
   shorter one.* That's how monitors detect polarity: it's measured, not assumed.
2. **Measure the timing:** clocks between HSYNC pulses (800) and HSYNC pulses between VSYNC pulses (525).
3. **Mode detection:** look up (800, 525, −/−) in its mode table and find "640×480 @ 60 Hz (VESA)". Unknown timing shows
   **OUT OF RANGE**. No sync edges for 100 ms shows **NO SIGNAL**. One odd frame (e.g. while Reset is held) is tolerated, as
   real monitors do.
4. **Place pixels:** count clocks from the *end* of the HSYNC pulse. After 48 clocks (the back porch), pixel 0 begins. Same
   vertically: 33 lines after VSYNC ends is line 0.
5. **The DAC:** a 4-bit level 0–15 becomes screen brightness 0–255 by ×17 (15 × 17 = 255).

**Lock-on time:** the monitor needs about 4 frames after power-on before it shows a picture: one to see the first pulse,
one partial measurement, one clean measurement to lock, then the first painted frame. My first screenshots were all black
because I only ran 3 frames. A real monitor also takes a moment to show a picture after you switch it on.

**Proof it's exact:** in the "border + cross" pattern, the 2-pixel border lands exactly on columns 0–1 and 638–639 and
rows 0–1 and 478–479. The background reads (0, 0, 51): Verilog sent blue = 3, and 3 × 17 = 51.

## 7. Two threads (native build)

```text
 SIM THREAD (owns the Machine)            GUI THREAD (owns the window)
 tick, tick, tick… in batches of 8192     60×/s: draw panels + picture
        └────────── Shared, protected by a mutex ──────────┘
          controls → sim   (run/pause, reset, switches, steps)
          snapshot → GUI   (cycles, LED, monitor status)
          frame    → GUI   (latest complete picture)
```

The simulation thread never waits for drawing, so it gets a CPU core to itself. Rules that keep it safe:

- Only the sim thread touches the Machine.
- Everything shared lives in one struct and is only touched while holding the mutex.
- The panels never see the Machine, only a `UiSnapshot`. That's why `ui.cpp` works unchanged in the browser.

**Throttle** now works by comparison: simulated time vs. wall-clock time since an anchor point. If the simulator gets ahead
it sleeps; if it falls behind by more than 0.1 s it re-anchors instead of sprinting to catch up.

## 8. The browser build (WebAssembly)

Same Verilog, same `Machine`, same panels; `sim/web/main.cpp` differs in one way. A browser tab must return control to
the browser every frame, so instead of a thread it runs ~12 ms of simulation per animation frame
(`emscripten_set_main_loop_arg`).

Build pipeline: `verilator --cc` (translate only) → `em++` compiles the generated C++, Verilator's runtime, our sim code
and ImGui → `index.html` + `index.js` + `index.wasm` (about 1.2 MB).

Three porting lessons from getting it to link:

- **Linux-only functions.** Verilator's runtime asks the OS "which CPU cores may this thread use?"
  (`pthread_getaffinity_np`; `_np` means *non-portable*). Emscripten's C library looks Linux-like enough that the call
  compiles in, but a browser has no such thing. `sim/web/wasm_stubs.cpp` answers "can't tell". Our model is
  single-threaded and never needs the answer.
- **PATH surprise.** `make` reported `node: Permission denied`. Emscripten puts its `emsdk/` folder on the PATH, and that
  folder contains a *directory* called `node`. Your shell skips directories when looking up commands; `make` doesn't. The
  fix is to use the full path, `$(EMSDK_NODE)`.
- **Graphics:** SDL's 2D renderer becomes WebGL on an HTML `<canvas>`, using your Windows GPU through the browser.

## 9. Measurements

| Build | Speed | % of real hardware |
|---|---|---|
| Phase 0: LED only, native | 23.2 MHz | 92% |
| **Phase 1: full VGA + monitor, native** | **20.7 MHz** | **82%** |
| **Phase 1: full VGA + monitor, WebAssembly (Node.js)** | **14.4 MHz** | **57%** |

The whole video system cost only ~11%. WebAssembly runs at about 70% of native speed. Both are fine so far. The big
unknown is still the CPU and memory (Phase 2).

Synthesis (`make synth`): 888 cells, including 62 flip-flops, 153 adder cells and 1 hardware multiplier. Tiny for a
Tang Nano 20K.

## 10. Try it yourself

```sh
cd ~/projects/electronics/virtual_computer
source ~/projects/electronics/env.sh
make run                 # native window
make web && make serve   # then open http://localhost:8064 in your Windows browser
make screenshots         # PNGs of all 8 patterns in build/shots/
make web-bench           # WebAssembly speed under Node.js
```

1. **Flip the switches** SW0–SW2 and watch the pattern change. Pattern 4 (animated) proves frames keep arriving.
2. **Untick Running, then press "Step 1 frame".** The animation advances exactly one frame (420,000 clocks).
3. **Press Reset** while watching pattern 4. The monitor holds its picture through the glitch.
4. **Break the timing on purpose.** In `system_top.v`, change the `vga_timing` instance to `vga_timing #(.H_BACK(60)) timing (...)`.
   Predict what the monitor will say, then run `make run`. (It's no longer an 800-clock line. Restore it afterwards.)
5. **Flip the polarity on purpose.** Output `~hsync_n` instead of `hsync_n`. The monitor *detects* the new polarity (+), and
   since its table says this mode uses −, what does it report?
6. Open `build/shots/pattern1.png` and count the gradient steps: 16 per band. That's 4 bits per channel.

## 11. Q&A: how does the software path become a picture?

**There is no "FPGA engine" in the software.** Verilator doesn't emulate an FPGA. It compiles the circuit's *behavior* into
C++ that computes the same results one step at a time on the PC's processor.

```text
 REAL HARDWARE                               SOFTWARE
 Crystal oscillator ── clk ──┐               Machine::Tick(): top->clk = 0/1, eval()
 FPGA fabric runs the circuit ▼               Vsystem_top (Verilator C++) computes it
 FPGA pins (.cst pin file)                   C++ variables top->vga_hsync, top->vga_r ...
 DAC + connector + cable                     monitor_.Sample(top->vga_hsync, ...)  <- the "cable"
 Monitor electronics (sync, mode, scaler)    VgaMonitor class (same steps)
 Frame memory -> LCD panel                   pixel array -> SDL texture -> ImGui -> window -> WSLg
```

| | FPGA | Software |
|---|---|---|
| What runs `system_top.v` | 888 cells working in parallel | C++ from Verilator, one step at a time |
| Clock | crystal + PLL | `Machine::Tick()` loop |
| Pins | package pins assigned in the `.cst` constraints file | `top->vga_*` variables (same names as the ports) |
| VGA cable | 14 wires | `monitor_.Sample(...)` in `machine.h` |
| Monitor | LCD electronics | `VgaMonitor` class |
| Screen | LCD panel | pixel array → `SDL_UpdateTexture` → ImGui panel → `SDL_RenderPresent` → WSLg |

- **Ports become variables:** `output reg [3:0] vga_r` becomes `VL_OUT8(&vga_r,3,0)` in `Vsystem_top.h`, an 8-bit C++
  variable holding the 4 bits.
- **`eval()` is the physics:** "an input changed, so work out every signal that depends on it." After the rising-edge
  `eval()`, the output variables hold exactly what the FPGA pins would show after that clock.
- **Cycle-accurate at the pins:** every clock, the pin values match the FPGA's. So a picture that locks on the virtual
  monitor will lock on a real one.
- **Not modelled:** analog voltages (the DAC is folded into ×17), gate delays (nextpnr checks those when building for a
  real FPGA), and electrical effects like wiring, noise and clock accuracy.

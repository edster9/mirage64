# Lesson 6b — The Schematic Tab

**Goal of this phase:** show *what we are building*. A live schematic of the Mirage 64 inside the lab bench: every chip,
the buses, the connectors at the edge of the board, drawn straight from the Verilog and lit up by the running machine.

✅ **Milestone:** the **Schematic** tab sits next to *Mirage 64 board* and *6502 CPU*. It is generated from
`rtl/system_top.v` at every build, so it can't fall behind the hardware, and `make test-schematic` proves it tells the truth.

![The Mirage 64 schematic, running](img/phase-06b-schematic.png)

---

## 1. Reading the drawing

It's drawn the way schematics of 8-bit computers usually are (Ben Eater's breadboard 6502, the C64 service manual):

- **The CPU on the left**, and from it the two **buses** across the whole board, in gold:
  - the **address bus** `A0-A15`: the CPU says *which* memory location;
  - the **data bus** `D0-D7`: the byte travelling to or from it.
- **Chips hang off the buses.** A short gold stub joins each one to the bus lines it uses, labelled with those lines:
  `A0-A12` for an 8 KB ROM, which only needs 13 address lines, and `A0` for the UART, which has just two registers.
- **Memory** below the buses: RAM, BASIC ROM, kernel ROM, the video chip and its own video RAM.
  **I/O chips** above: serial port, keyboard controller, system control.
- **Connectors** (rounded, brown) are the edge of the board: the serial adapter, the keyboard, the LEDs and switches, the
  monitor, and the oscillator and reset button.
- **Glue logic** on the left: the clock generator, the address decoder and the data selector (section 3).
- **Net labels.** Drawing every wire would make spaghetti, so, as on real schematics, a pin can end in a small **name tag**
  instead: *every pin with the same tag is connected*. Hover over one and all its partners light up.
- **IRQ and NMI** end in the ground symbol: tied to 0, unused until Phase 10.
- **Dashed boxes** are chips of later phases (SD card, sound, timers, gamepads, banked RAM), in their future places.
  Untick *Planned chips* to hide them.
- **The title block** (bottom right) says what the drawing is, that it's all built inside a Tang Primer 25K, and which
  revision of the source it was drawn from.

## 2. Live

| You see | It means |
|---|---|
| a **bright green** wire | that wire is 1 right now |
| a **dark green** wire | it's 0 |
| a **blue** wire | several bits (hover for the value) |
| the bus values (right end of each bus) | `ADDRESS BUS A0-A15 = $00E1`, `DATA BUS D0-D7 = $00 (CPU writes)` |
| a chip **glowing amber** (running) | how often the CPU uses it: the kernel ROM and RAM blaze; the keyboard controller glows faintly even when you don't type, because the kernel keeps asking it "any key?" |
| a **gold outline** (paused) | the chip the address decoder is selecting in this bus cycle |

The paused view is the best way to *see* a computer work. Set a breakpoint, press **Cycle** (in the 6502 CPU panel: one CPU cycle) again and again,
and watch the CPU fetch an opcode from the kernel ROM, read its operand, then write to RAM: the outline jumps from chip
to chip and the write strobe `ram_we` lights up.

![Paused: the CPU writes $00 to $00E1 (STX kbd_xsave); RAM is selected, ram_we is lit](img/phase-06b-schematic-paused.png)

**Hover** anything for details: a chip shows its module, source file, addresses and description, and how busy it is. A
pin shows its direction, width, net and value. **Click** a chip to open its tool: the memory viewer at its address, the
Video chip tab, or the Serial terminal. **Drag** to move around, **wheel** to zoom, **Fit** to see everything.

![The tab in the lab bench](img/phase-06b-schematic-tab.png)

In the small docked panel you get the overview. Drag the tab out (or enlarge the panel) to read the pins.

## 3. The hardware got tidier first

Until now, a few pieces of logic lived loose inside `system_top.v`: the CPU clock divider, the address decoder and the
read-data selector. A schematic can only draw *chips*, so each became a small module of its own, in `rtl/glue/`:

| Module | What it is | On a classic board |
|---|---|---|
| `clock_gen` | the CPU clock enable (3.15 / 6.29 / 12.6 / 25.2 MHz) + heartbeat LED | a crystal and a divider chip |
| `addr_decoder` | "who answers this address?": chip selects, write strobes, the dummy-read guard (Lesson 5) | a 74HC138 + gates; on the C64, the PLA chip |
| `data_mux` | which chip's data reaches the CPU on a read | nothing! (see below) |

Also, **video memory became its own chip.** On the real board it's the SDRAM module, a separate part, so the video chip
now has a memory bus coming *out* of it (`vram_req`, `vram_addr`, `vram_rdata` ...) to `vram` on the motherboard.

`system_top.v` is now pure wiring, like a real circuit board. The test suites passed unchanged (the hardware behaves
exactly as before), and synthesis gives the same size, ~3,200 LUTs.

### Why is there a "data selector"? (tri-state buses)

On a real 6502 board every chip is wired to **one** shared data bus. A chip only drives it while selected; the rest of the
time its outputs are **tri-stated**: electrically switched off, as if unplugged. That's how 8 wires serve a dozen chips.

FPGAs have no tri-state wires inside, so each chip has its own output, and a multiplexer picks the selected one. The
behaviour is identical. The schematic draws the classic shared bus, and the data selector sits on it with a note.

## 4. How the drawing is made (and why it can't go stale)

```text
 rtl/*.v ──yosys──▶ build/gen/netlist.json ─┐   (every chip, pin and net: 0.1 s)
                                            ├─ make_schematic.py ─▶ build/gen/schematic_data.h ─▶ the tab
 rtl/schematic.toml (where things go) ──────┘   (checks they agree!)
```

- **Yosys** reads the Verilog and lists every chip on the motherboard (the module instances in `system_top`), every pin
  (the modules' ports) and every net, with which bits of which net each pin is connected to.
- **`rtl/schematic.toml`** is the only hand-written part: where each chip sits, its title, address range, and description.
- **`sw/tools/make_schematic.py`** combines them. It works out pin positions, bus stubs, wires and labels, and writes C++
  tables, including a function that reads every net's value out of the running simulation.

**The rule that keeps it honest:** if a chip or port in the Verilog has no place in the layout, or the layout names a chip,
pin or port the Verilog doesn't have, **the build stops** and says exactly what to fix:

```text
make_schematic: the schematic doesn't match the hardware:
  - the chip "gamepad" (gamepad) isn't on the schematic yet: add a [chip.gamepad] section to rtl/schematic.toml
```

So from now on, **every phase that adds a chip adds it to the schematic**: a dashed box turns solid.

## 5. A subtle one: the address bus between CPU clocks

The first version of the test found something surprising. Paused right after a CPU step, the address bus showed things
like **`$D1D1`** when the CPU was really reading **`$D101`**.

At 3.15 MHz the 6502 advances on only one master clock in eight (`cpu_ce`). On the seven between, it's frozen. Arlet's
core computes its address output partly from its data input, and while frozen that input is a held copy. So the address
is still *forming*: here, the high byte twice. The hardware never minds, because every chip only acts on the `cpu_ce`
clock, when the address is final. (Real 6502s have the same idea: the address is only guaranteed valid at a certain
point in each clock cycle.)

The lab bench now **pauses on the clock where the bus cycle completes**. After a breakpoint or step it runs on through the
frozen clocks; the CPU doesn't move, but every wire shows its final value. *Step clock* still goes one master clock at a
time, if you want to watch the address form.

## 6. Testing: `make test-schematic`

```text
Schematic generator checks:
  ok    the real layout matches the Verilog
  ok    a chip missing from the layout stops the build ("the chip \"keyboard\" isn't on the schematic yet")
  ok    a layout chip that isn't in the Verilog stops the build
  ok    a board port on no connector stops the build
  ok    a pin name that the module doesn't have stops the build
PASS
Live values:
  ok    the leds net shows 165 after POKE 54784,165 (as the LEDs do)
  ok    the address bus value is the CPU's address output
Address ranges on the schematic vs. the address decoder:
  ok    1500000 CPU cycles: decoder's choice == chip holding that address on the schematic
  ok    every chip on the address bus was addressed during the run
Activity (glow):
  ok    printing makes the video chip glow (CPU cycles on $D0xx)
  ok    video memory is busy (the picture is fetched every line)
  ok    BASIC ROM and RAM are busy running the loop
PASS
```

The middle check matters most. The address ranges on the drawing were typed by a person, so the test runs BASIC for 1.5
million CPU cycles and confirms that on *every* cycle the chip the real address decoder picks is the chip whose box holds
that address. (It also caught a crash in the generator: a misspelled pin name gave a Python traceback instead of a
clear message.)

`make test` now runs all five suites.

## 7. Cost

- **Simulation:** nothing measurable (7.5–7.8 MHz headless, the same as before). Reading the nets happens 60 times a
  second, and the activity counters add one memory read per clock.
- **FPGA:** nothing. Moving logic into modules doesn't change the circuit.

## 8. Try it

1. `make run`, then click the **Schematic** tab (drag it out to a big window, or make its panel bigger).
2. Watch it run: the kernel ROM and RAM glow. Click the monitor and type `FOR I=1 TO 500:PRINT I:NEXT`: the video chip lights up.
3. Hover the data bus, then a `cpu_ce` label: every `cpu_ce` pin on the board lights up. That's the CPU clock enable reaching every chip.
4. Add a breakpoint at `E183` (`kbd_getc`, where the kernel checks the keyboard) in Tools > Breakpoints. When it stops,
   press **Cycle** in the 6502 CPU panel a few times and follow the gold outline: kernel ROM (fetching the code), RAM
   (`STX kbd_xsave`), keyboard controller (`BIT KBD_STATUS`).
5. Click the **BASIC ROM** box: the memory viewer jumps to `$A000`.

**Next:** Phase 7, the web version polished for local use (Computer view, the simulator on its own thread in the browser,
paste and drop files).

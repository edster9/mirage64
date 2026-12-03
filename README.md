# Mirage 64

A home-designed 6502 computer with 64K of memory, built as synthesizable Verilog and run in a software simulator: native
(Linux/WSL) and, later, in the browser via WebAssembly. Eventually it goes onto a Tang Nano 20K or Primer 25K FPGA.

- **Plan:** [ROADMAP.md](ROADMAP.md)
- **Lessons:** [docs/lessons/](docs/lessons/), one write-up per phase

## Quick start

```sh
source ~/projects/electronics/env.sh   # shared toolchains (Verilator, Yosys, cc65, Emscripten)
make run                               # build + open the lab bench: BASIC in the "Serial terminal" tab
./build/native/mirage64 --term         # or: BASIC right here in your Linux terminal (Ctrl+C quits)
make lint                              # strict Verilog check
make synth                             # would it fit/build on a Gowin FPGA?
make test                              # all PASS/FAIL tests: the five below
make test-cpu                          # Klaus Dormann's 6502 functional test
make test-video                        # the video chip: every pixel vs. a reference renderer
make test-keyboard                     # keyboard controller, kernel driver, screen editor
make test-serial                       # BASIC, monitor, serial port: FIFO, flow control, baud tolerance
make test-schematic                    # the Schematic tab matches the hardware
make wave                              # record every signal -> build/wave/capture.fst (gtkwave)
make schematic MODULE=sysctl           # draw a module's circuit -> build/schematics/*.svg
make web && make serve                 # browser version at http://localhost:8064
```

After cloning, fetch the GUI library: `git submodule update --init`.

## The lab bench window

- **Panels:** VGA monitor, Serial terminal, Mirage 64 board, 6502 CPU, Schematic, Tools. Drag a panel's tab to rearrange: dock it beside
  another, stack it as a tab, or let it float. Close one with its ×, bring it back from **View**.
- **Schematic:** the whole computer drawn from its Verilog, live: wires green for 1, bus values, chips glowing as the
  CPU uses them, the selected chip outlined when paused. Hover for details, click a chip to open its tool, drag/wheel
  to move and zoom ([lesson 6b](docs/lessons/phase-06b-schematic.md)).
- **Video scale:** 1x / 2x / 3x / Fit (in the monitor's toolbar or the **Video** menu). Whole-number scales keep every VGA pixel
  a crisp square; picking one resizes the monitor panel to fit the picture.
- **View > Interface size:** 100%–250% (text and widgets). On first start it's guessed from your screen height.
- **Everything is remembered:** layout, window size/position, scales, settings in `~/.config/mirage64/layout.ini`
  (the browser version: in the browser's localStorage). **View > Reset layout** brings back the default arrangement;
  deleting the file resets everything.

## It boots into Microsoft BASIC, on its own screen

The VGA monitor panel shows the Mirage 64's screen: 80×30 text from its VERA-style video chip (40 columns: `POKE 53256,1`).
**Click the screen to type on it:** your PC keyboard becomes the Mirage 64's keyboard, with a C64-style screen editor
(cursor up into a LIST, change a line, press Enter). The serial terminal still works too.

```
MIRAGE 64 BASIC V1.0
COPYRIGHT 1977 BY MICROSOFT CO.
 39935 BYTES FREE

READY.
10 PRINT "HELLO"
20 GOTO 10
RUN                          (Ctrl+C stops it)
```

## The machine-language monitor: `SYS 65522` (type `?` for help)

```
*0300: A9 41 20 E3 FF 60     store a program: LDA #'A'  JSR CHROUT  RTS
*0300R                       run it -> prints A
*D600: FF                    memory-mapped I/O: all 8 LEDs on
*A000.A01F                   show a range of memory (here: the start of the BASIC ROM)
*A003R                       back to BASIC, program kept
```

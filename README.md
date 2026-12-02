# Mirage 64

A home-designed 6502 computer with 64K of memory, built as synthesizable Verilog and run in a software simulator: native
(Linux/WSL) and, later, in the browser via WebAssembly. Eventually it goes onto a Tang Nano 20K or Primer 25K FPGA.

- **Plan:** [ROADMAP.md](ROADMAP.md)
- **Lessons:** [docs/lessons/](docs/lessons/), one write-up per phase

## Quick start

```sh
source ~/projects/electronics/env.sh   # shared toolchains (Verilator, Yosys, cc65, Emscripten)
make run                               # build + open the lab bench window (type in "Serial terminal")
./build/native/mirage64 --term         # or: talk to the 6502 right here in your Linux terminal
make lint                              # strict Verilog check
make synth                             # would it fit/build on a Gowin FPGA?
make test                              # all PASS/FAIL tests: the two below
make test-cpu                          # Klaus Dormann's 6502 functional test
make test-serial                       # serial port + monitor ROM, FIFO overrun, baud tolerance
make wave                              # record every signal -> build/wave/capture.fst (gtkwave)
make schematic MODULE=sysctl           # draw a module's circuit -> build/schematics/*.svg
make web && make serve                 # browser version at http://localhost:8064
```

After cloning, fetch the GUI library: `git submodule update --init`.

## Using the monitor (type `?` for help)

```
*0300: A9 41 20 E3 FF 60     store a program: LDA #'A'  JSR CHROUT  RTS
*0300R                       run it -> prints A
*D600: FF                    memory-mapped I/O: all 8 LEDs on
*E000.E01F                   show a range of memory
```

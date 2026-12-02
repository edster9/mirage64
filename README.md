# Mirage 64

A home-designed 6502 computer with 64K of memory, built as synthesizable Verilog and run in a software simulator: native
(Linux/WSL) and, later, in the browser via WebAssembly. Eventually it goes onto a Tang Nano 20K or Primer 25K FPGA.

- **Plan:** [ROADMAP.md](ROADMAP.md)
- **Lessons:** [docs/lessons/](docs/lessons/), one write-up per phase

## Quick start

```sh
source ~/projects/electronics/env.sh   # shared toolchains (Verilator, Yosys, cc65, Emscripten)
make run                               # build + open the lab bench window
make lint                              # strict Verilog check
make synth                             # would it fit/build on a Gowin FPGA?
make test-cpu                          # Klaus Dormann's 6502 functional test (PASS/FAIL)
make wave                              # record every signal -> build/wave/capture.vcd (gtkwave)
make schematic MODULE=sysctl           # draw a module's circuit -> build/schematics/*.svg
make web && make serve                 # browser version at http://localhost:8064
```

After cloning, fetch the GUI library: `git submodule update --init`.

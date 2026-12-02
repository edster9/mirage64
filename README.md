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
```

After cloning, fetch the GUI library: `git submodule update --init`.

Mirage 64 — browser version
===========================

A home-designed 6502 computer (in Verilog), simulated in your browser.

Run it on your own computer:

    python3 serve.py            then open http://localhost:8064

Any web server works: copy this folder there. With the two headers below the
simulator runs on its own thread (faster, smoother); without them the page
falls back to a single-threaded build by itself.

    Cross-Origin-Opener-Policy: same-origin
    Cross-Origin-Embedder-Policy: require-corp

(Opening index.html straight from disk does not work: browsers don't load
WebAssembly from file:// pages.)

Using it: click the screen and type. Drop a .bas (BASIC listing) or .prg
(machine code) file on the page, or use Open / Examples. "Lab bench" shows the
inside: CPU, memory, the live schematic, logic analyzer.

# Lesson 7 — The Computer View, Programs In and Out, and the Browser on Two Threads

**Goal of this phase:** make the Mirage 64 pleasant to *use*, not just to debug: a view that's just the computer, ways to
get programs in and out, a few example programs, and a browser version that runs as fast as it can and packs into one
folder. (Local only, for now: publishing waits until the project is further along.)

✅ **Milestone:** `make serve` and open `http://localhost:8064`. The Mirage 64 boots in the browser, full window. Drop a
`.bas` or `.prg` file on it and it loads. `make test-web` proves it all in a real browser, and `make dist` packs it into a
1.4 MB zip.

![The Computer view: colours.bas](img/phase-07-computer-view.png)

---

## 1. Two views of one machine

| | **Computer view** | **Lab bench** |
|---|---|---|
| what you see | the Mirage 64's screen, as big as fits | all the panels: monitor, terminal, CPU, schematic, tools |
| keyboard | always the Mirage 64's | the Mirage 64's while the monitor panel has focus |
| for | using it | looking inside it |

Switch with **View > Computer view** or the monitor panel's *Computer view* button, and back with *Lab bench* in the
Computer view's bar. The bar also has **Reset, Paste, Open, Examples, Save program, Full screen**, and a status line:
the CPU's speed and how fast the simulation is running. **F11** toggles full screen in the native version.

The browser version **opens in the Computer view**: someone who just wants to try the computer sees the computer.
(`?bench` in the address opens the lab bench; your last choice is remembered.)

**How big?** The picture is scaled to fit. A *whole-number* scale (2×, 3×) makes every Mirage pixel the same size, which
looks crisp. So the view uses one whenever it's at least 85% as big as the best fit. Otherwise it fills the space and
accepts slightly uneven pixels. (A 1080-line screen gets a crisp 2×.)

![The lab bench: File menu, status line, the Computer view button](img/phase-07-lab-bench.png)

## 2. Programs in and out

### In: drop a file, or File > Open

| File | What happens |
|---|---|
| `.bas`, `.txt` | a BASIC listing: **typed in** over the serial port after `NEW`, as if you pasted it. The UART's flow control paces it, and you watch it arrive line by line. Then `RUN`. |
| `.prg` | **machine code**, in the classic Commodore format: the first two bytes are the *load address* (low byte first), the rest is the program. It goes straight into memory, and the status line says how to start it (`SYS 49152`). |

A `.prg` is only loaded into free RAM (`$0000-$9FFF`, `$C000-$CFFF`). One aimed at the ROMs or the I/O page is refused
with a message, as are files that are neither.

- **Browser:** drop files anywhere on the page, or *Open* (the browser's own file chooser).
- **Native:** *File > Open* shows a small built-in file browser, because SDL has no file dialogs. (Dropping works from Linux
  file managers; Windows Explorer can't drop files into WSL programs.)

**Ctrl+V** pastes your PC's clipboard into the Mirage 64 (in both views, and in the browser too: it may ask permission
the first time).

**A bare `RUN` line at the end of a `.bas` file** is typed in too, so the program starts by itself. A neat trick for demos.

### Out: File > Save program

The Mirage 64 has no disk yet (that's Phase 8), so saving uses the serial port again. The lab bench types `LIST`, catches
the listing as it comes back, tidies it (BASIC lists lines as ` 10 PRINT`), and saves it as a `.bas` file. The browser
version downloads it. **Load a file, save it, and you get exactly the same bytes back**; the tests check that.

### Examples (File > Examples)

| | |
|---|---|
| `hello.bas` | the first program |
| `colours.bas` | the 16 text and background colours (address 255 = background × 16 + foreground) |
| `guess.bas` | guess the number: `INPUT`, `RND`, `IF` |
| `hello_mc.prg` | **machine code**, built from `sw/examples/hello_mc.s` |

That last one is the start of the *own apps* milestone: write 6502 assembly, `make examples` assembles it into a
`.prg` (the linker layout `sw/examples/prg.cfg` puts the 2-byte header first, then the code at `$C000`), drop it on the
Mirage 64, `SYS 49152`:

![hello_mc.prg, loaded and started](img/phase-07-prg.png)

```asm
.segment "LOADADDR"
        .word start             ; the .prg header: where the program goes
.segment "CODE"
start:  lda #<message
        ldx #>message
        jsr K_PUTS              ; the kernel prints it
        ...
        rts                     ; back to BASIC
```

## 3. The browser on two threads

The native lab bench has always run the simulation on its own thread, so drawing never steals time from the hardware.
The browser version had to do everything on one: simulate for 12 ms, draw, hand control back to the browser, repeat.

Now both use the same engine, **`SimHost`** (`sim/common/sim_host.cpp`):

```text
  THREADED                                       SINGLE-THREADED
  sim thread ──┐                                 every frame:
  (Web Worker) │ mailbox (controls, snapshot,      Pump(12 ms)  ── the same simulation loop
               │ picture, serial)                  Exchange()   ── the same mailbox
  page thread ─┘ Exchange() 60x/s, draw            draw
```

A browser **Web Worker** is a thread. But threads that share memory (`SharedArrayBuffer`) are only allowed on pages that
are *cross-origin isolated*. That's a security rule since the 2018 "Spectre" CPU attacks: the server must send two
headers (`Cross-Origin-Opener-Policy: same-origin`, `Cross-Origin-Embedder-Policy: require-corp`).

So there are **two builds** of the same code, and `index.html` picks one:

| Build | When | Measured |
|---|---|---|
| `mirage64-mt.js` (`-pthread`) | the page is isolated (`make serve` sends the headers) | **5.2–5.5 MHz** |
| `mirage64-st.js` | any other web server | 3.9–4.0 MHz |

**+37% from threading**, and the page stays smooth while BASIC is busy. (The WebAssembly simulator alone, with no page
and no drawing, does 6.2 MHz on this PC.)

## 4. `make dist`

```text
build/dist/                       (and build/mirage64-web.zip, 1.4 MB)
  index.html                      the page: picks a build, drag-and-drop, file chooser, clipboard
  mirage64-mt.js / .wasm          threaded build
  mirage64-st.js / .wasm          single-threaded build
  serve.py                        python3 serve.py -> http://localhost:8064 (sends the two headers)
  README.txt
```

That folder runs on any web server. When it's time to publish (GitHub Pages, itch.io), it's ready.

## 5. Two fixes found along the way

- **Ctrl+C at an `INPUT` prompt** didn't stop a program. The line editor ignored Ctrl+C entirely, on purpose: when Ctrl+C
  BREAKs a running program, the Ctrl+C character itself is still waiting in the input queue, and it must not cancel the
  next line. Now the editor tells the two apart with the hardware's "stop!" flag. A **fresh** Ctrl+C has set it, so it
  cancels the line (and `INPUT`'s empty answer stops the program, the Microsoft way). A **leftover** one arrives with
  the flag already cleared by the BREAK, and is ignored.
- **The save catcher** took the tail of a still-arriving program as part of the listing. It now starts after the echoed
  `LIST` command.

## 6. Testing

- **`make test-programs`** (no window): `hello.bas` typed in and run; *Save program*'s listing equals the file, byte for
  byte, for all three BASIC examples; `guess.bas` answers a guess and Ctrl+C stops it; `hello_mc.prg` loads and runs;
  a `.prg` aimed at a ROM or the I/O page, an empty `.prg` and a picture are all refused.
- **`make test-web`**: headless Chromium (via Playwright), on an isolated page and on a plain server. Right build loaded,
  Computer view up, typing on the keyboard, dropped `.bas` and `.prg`, *Save program* as a real download, Ctrl+V paste,
  no console errors, and the speed of each.

```text
Isolated page (make serve):
  ok    threaded build (simulator in a Web Worker) (crossOriginIsolated = True)
  ok    opens in the Computer view
  ok    typing on the keyboard: PRINT 6*7 -> 42
  ok    dropped hello.bas, RUN: 12 x HELLO, MIRAGE 64!
  ok    Save program downloads program.bas, identical to hello.bas
  ok    dropped hello_mc.prg, SYS 49152: it runs
  ok    Ctrl+V pastes the clipboard into BASIC
        speed: 5.55 MHz master clock (22% of real hardware)
  ...
Threaded 5.55 MHz vs single-threaded 3.88 MHz
PASS
```

![The browser version (headless Chromium, from the test)](img/phase-07-browser.png)

## 7. Try it

```sh
make web && make serve          # then http://localhost:8064 in your Windows browser
```

1. It boots in the Computer view. Click the screen, type `PRINT "HI"`.
2. *Examples > guess.bas*, then `RUN`. Ctrl+C at the prompt stops it.
3. Drag `build/examples/hello_mc.prg` from Windows Explorer (`\\wsl$\...`) onto the page, then `SYS 49152`.
4. Type a program, *Save program*: it downloads as `program.bas`. Reset, drop it back on.
5. *Lab bench* (top left): the same machine with all the panels.

Natively: `make run`, *View > Computer view*, F11 for full screen.

**Next:** the performance pass (planned before sound and sprites), then Phase 8, storage: an SD card and `LOAD`/`SAVE`.

# Lesson 3 — A Serial Console and a Machine-Language Monitor

> **Changed in Phase 4:** the machine now powers on into BASIC; type `SYS 65522` to reach the monitor (`A003R` goes
> back). STATUS gained bit 3 (INTR, Ctrl-C received) and became "write 1 to clear"; the UART gained an RTS flow-control
> pin, which replaced the terminal's "char delay" slider. The monitor's line input moved into the kernel (`K_RDLINE`).
> See [Lesson 4](phase-04-basic.md).

**Goal of this phase:** give the Mirage 64 a way to talk to a person. We add a serial port (UART) to the hardware, plug a
virtual USB-serial adapter and terminal into its pins, and write the first real system software: a console driver and a
monitor program that lets you look at memory, change it, and run code by typing hex.

✅ **Milestone:** you type into the terminal and the 6502 answers. A program typed in as hex bytes prints
`HELLO, WORLD!`, and `make test-serial` checks it all automatically.

![The lab bench with the serial terminal](img/phase-03-terminal.png)

---

## 1. What a UART does

A **UART** (universal asynchronous receiver/transmitter) sends bytes over a single wire, one bit after another. It's the
oldest and simplest way for a computer to talk to a terminal. Teletypes used it in the 1960s; today your FPGA board uses it
through a USB-serial chip.

One byte on the wire looks like this. Our logic analyzer caught the letter **A** (`$41` = `0100 0001`) arriving on
`uart_rx`:

![The letter A on the uart_rx pin](img/phase-03-serial-frame-A.png)

Reading the `uart_rx` row from left to right:

| Part | Level | Meaning |
|---|---|---|
| idle | high | nothing being sent; the line rests at 1 |
| start bit | low | "a byte begins NOW", which lets the receiver synchronize |
| bit 0 … bit 7 | 1 0 0 0 0 0 1 0 | the data, **least significant bit first**: read backwards, that's `0100 0001` = `$41` |
| stop bit | high | the frame is over; the line is back to idle |

That's **8N1**: 8 data bits, No parity bit, 1 stop bit. So 10 bits carry 8 bits of data. At **115200 baud** (bits per
second), one bit lasts 8.68 µs, which is 219 of our 25.175 MHz master clocks. That gives 11,520 bytes per second.

### Why "asynchronous"?

There's no clock wire. Both ends agree on the speed in advance, and the receiver re-synchronizes on **every start bit**. It
watches for the falling edge, waits half a bit to reach the middle of the start bit, then samples once per bit time. The
two ends' clocks don't need to match exactly, just closely enough that by the last bit the sampling point hasn't drifted
off the bit.

**How closely?** The last sample is 9.5 bit times after the start edge, and it must land within half a bit of the bit's
middle. So the speed may be off by about 0.5 / 9.5 ≈ **5%**. Our test sweeps the PC side's baud rate to prove it:

```text
  PC baud   off by   what came back
  105984     -8%    bad    [....]  framing errors 28
  109440     -5%    OK     [E000.E000: 78.*]
  ...
  120960     +5%    OK     [E000.E000: 78.*]
  124416     +8%    bad    []  framing errors 32
```

Our own UART counts 219 clocks per bit, which gives 114,954 baud. That's 0.2% slow, and it works perfectly. In the real
world both ends contribute error, so keep the total under 2–3%. That's the classic "wrong baud rate gives garbage" you
may have seen on a serial console: a **framing error** means the stop bit, sampled where it should be, wasn't 1.

## 2. The hardware

```text
                         ┌──────────────────────── uart.v  ($D100) ───────────────────────┐
 uart_rx pin ──▶ 2-FF ──▶│ UART_RX ──▶ RX FIFO (256) ──▶ DATA  (read: oldest byte, removes it)   │
                synchron.│                                                                 │──▶ 6502
 uart_tx pin ◀── tx_q ◀──│ UART_TX ◀── feeder FSM ◀── TX FIFO (256) ◀── DATA  (write: queue a byte) │◀── bus
                         │                         STATUS: RX_READY TX_READY TX_IDLE OVERRUN │
                         └─────────────────────────────────────────────────────────────────┘
```

**Reused, unmodified:** `rtl/uart/UART_TX.v` and `UART_RX.v` are Russell Merrick's (nandland.com) modules from your earlier
board projects. As with Arlet's 6502, we don't edit third-party code; we wrap it. Our wrapper `rtl/io/uart.v` adds four
things a computer needs.

### 2.1 An input synchronizer (two flip-flops)

The PC changes the `uart_rx` pin whenever it likes, not in step with our clock. If a flip-flop samples a signal right as it
changes, it can go **metastable**: for a moment its output is neither 0 nor 1. Logic reading that output may then
disagree with itself. Two flip-flops in a row give the first one a full clock period to settle before anything uses its
value.

**Rule for real hardware:** every input that comes from outside the clock domain (pins, other clocks) goes through a
synchronizer. Simulation never goes metastable, but we build it like the real thing because this Verilog is meant for the
FPGA.

### 2.2 FIFOs: a waiting line for bytes

Without a FIFO the UART can hold one received byte. If the 6502 is busy for longer than one character time (87 µs, about
270 CPU cycles at 3.15 MHz), the next byte overwrites it. With a **256-byte FIFO** (`rtl/mem/fifo.v`), bytes queue up.
You can paste a whole line while the CPU is busy printing.

The FIFO is a small RAM used as a ring, with a write pointer and a read pointer. Each pointer has **one extra bit**:
equal pointers mean *empty*; same RAM slot but a different extra bit means *full* (the writer has gone around the ring
once more than the reader). Reads are registered, like our RAM, so synthesis puts each FIFO into a block RAM.

On the transmit side, the CPU drops bytes into the TX FIFO in microseconds and goes on with its work. A tiny state
machine feeds them to UART_TX at wire speed. You can see this in the logic analyzer: the CPU writes `= HELP` long before
those characters appear on `uart_tx`.

**OVERRUN:** if bytes arrive while the RX FIFO is full, they're dropped and the sticky OVERRUN bit is set. The test proves
this: 300 bytes sent to a CPU that isn't reading leaves exactly 256 waiting, with OVERRUN = 1.

### 2.3 Registers designed for the 6502

```text
$D100  DATA    read:  oldest received byte (removes it from the FIFO)
               write: queue a byte for sending
$D101  STATUS  bit 7 RX_READY   a byte is waiting
               bit 6 TX_READY   room to queue a byte
               bit 5 TX_IDLE    everything sent
               bit 4 OVERRUN    bytes were lost (write STATUS to clear)
```

Why bits 7 and 6? The 6502's `BIT` instruction copies bit 7 of a memory byte into the **N** flag and bit 6 into the **V**
flag, **without touching A**. So the driver's wait loops are two instructions each, and CHROUT can wait while still
holding the character to send in A:

```asm
chrin:  bit UART_STATUS     ; N = RX_READY
        bpl chrin           ; not yet? ask again
        lda UART_DATA
        rts

chrout: bit UART_STATUS     ; V = TX_READY
        bvc chrout          ; FIFO full? wait
        sta UART_DATA       ; A was never disturbed
        rts
```

Designing hardware registers to fit the CPU's instruction set is an old trick. The MOS 6522 VIA and 6551 ACIA chips did
the same.

### 2.4 Reads with side effects

Until now, reading memory changed nothing: you could read `$E000` a thousand times. **Reading DATA removes a byte.** Two
consequences:

1. **The read must happen exactly once per CPU read.** The CPU only advances on clocks where `cpu_ce = 1`, but its address
   stays on the bus for all 8 clocks of a CPU cycle at 3.15 MHz. If the UART popped the FIFO on every clock the address is
   there, one `LDA $D100` would eat 8 bytes. So `system_top.v` has a strobe `bus_read = ~cpu_we & cpu_ce`. It's the same
   lesson as the Phase 2 bug: everything the CPU touches must follow `cpu_ce`.
2. **The debugger must not read through the bus.** The memory viewer showing `$D100` would steal your keystrokes! So
   `Machine::Peek` looks *inside* the UART through read-only debug probes (the FIFO's memory and pointers) instead. The test
   checks this: ten peeks at `$D100` leave all 256 bytes in place.

A real 6502 has a famous trap here: some addressing modes (like `LDA $D100,X` crossing a page) make an extra "dummy" read
of a wrong address first. On a C64, that can eat a byte from an I/O chip. Our drivers use plain absolute addressing, which
reads exactly once.

### 2.5 Small details that matter on real hardware

- **The UART runs on the master clock**, not the CPU's clock enable. Bit timing must stay exact whatever the SPEED
  register says.
- **A clean idle line.** UART_TX doesn't drive its output during reset, and its power-up value is undefined. Our `tx_q`
  flip-flop holds the pin high whenever no byte is being sent. A low line looks like a start bit (or a "break") to the PC.

**Cost:** about 120 LUTs and 2 block RAMs (38 of the Primer 25K's 56 in total now). In simulation, roughly 5–10% speed:
every flip-flop is evaluated every clock, even when idle (see [notes-simulation-speed.md](notes-simulation-speed.md) §5).

## 3. The PC side: a virtual USB-serial adapter

On a real board, a USB-serial chip connects the FPGA's two UART pins to your PC. `sim/common/serial_port.h` is that chip,
clipped onto the simulated pins. It follows the **pin boundary** rule:

- It drives `uart_rx` and watches `uart_tx` **one clock at a time**, bit by bit. It never reaches into the UART's
  registers.
- It has **its own baud clock** (218.53 master clocks per bit, using fixed point: 1 clock = 65536 units), separate from the
  FPGA's 219. Just like the real thing, the two disagree slightly, and it still works.
- It counts **framing errors**, so a wrong baud rate shows up as a number instead of silent garbage.

It costs almost nothing per clock: an idle check on each side. Measured: indistinguishable from not having it.

## 4. The terminal

The **Serial terminal** tab (top-left, next to the VGA monitor) is a "dumb terminal", like the screen and keyboard of a
1978 serial terminal, or PuTTY today:

- **Remote echo.** Keys you press go to the 6502 and are **not** shown directly. The 6502 echoes them back, and that's what
  you see. If the 6502 is stuck, your typing doesn't appear. That's a real debugging clue, not a bug.
- **CR and LF** are two different things, inherited from mechanical teletypes. CR (carriage return) moves to column 0 and
  LF (line feed) moves down a line. Our software sends both for a new line.
- **Backspace** moves the cursor left. To *erase* a character, the 6502 sends backspace, space, backspace.
- **Paste** (Ctrl+V or the button) turns line ends into CR, the way a terminal sends Enter. The *char delay* slider slows
  pasting down for programs that read slowly; real terminal programs have the same setting.

**`mirage64 --term`** does the same thing in your Linux terminal window, with no GUI. It's what `screen /dev/ttyUSB0 115200`
will be on the real board. With a script on stdin, it types one line at a time, waiting until the 6502 has been quiet for
20 ms, like a person waiting for the prompt:

```sh
printf 'e000.e00f\n' | ./build/native/mirage64 --term --fast
```

## 5. The software: a tiny kernel

The ROM is now built from three files, assembled separately and linked by ld65. `.export` and `.import` connect names
across files:

| File | Contents |
|---|---|
| `sw/rom/main.s` | reset code, the jump table, the CPU vectors |
| `sw/rom/serial.s` | the console driver: `chrin`, `chkin`, `chrout`, `crlf`, `prbyte`, `puts` |
| `sw/rom/monitor.s` | the monitor |

### 5.1 The jump table: addresses that never move

Every time we edit the ROM, routines move. If you typed in a program that calls `JSR $E18E` (chrout today), it would jump
into the middle of something else after the next ROM update. So every public routine gets a `JMP` at a **fixed address**
near the top of the ROM:

```text
$FFE0 K_CHRIN    wait for a byte -> A          $FFE9 K_CRLF     new line
$FFE3 K_CHROUT   send A                        $FFEC K_PRBYTE   print A in hex
$FFE6 K_CHKIN    byte waiting? (no wait)       $FFEF K_PUTS     print string at A/X
                                               $FFF2 K_MONITOR  back to the monitor
```

Programs call `JSR $FFE3`, and that works forever. The C64 did exactly this: `JSR $FFD2` prints a character on every C64
ever made. `.assert` lines in `main.s` make the build fail if the table and `mirage64.inc` ever disagree.

### 5.2 Memory the kernel uses

| Range | Used for |
|---|---|
| `$00E0–$00FF` | kernel and monitor variables (zero page) |
| `$0200–$027F` | the monitor's input line |
| `$0000–$00DF`, `$0280–$CFFF` | **free for your programs** |

### 5.3 A 6502 limit we ran into: branches reach only 127 bytes

The first build failed with `Range error (157 not in [-128..127])`. A 6502 branch (`BEQ`, `BNE`, …) stores its target
as a one-byte signed offset, so it can only reach about 127 bytes forward or 128 back. The fix is the standard one: branch
to a nearby `JMP`, or move the targets closer. You'll see `jmp nextitem` and `@eol: jmp prompt` in the monitor for this
reason.

## 6. The monitor

Its command language follows Steve Wozniak's famous 256-byte **Wozmon** from the Apple-1 (1976). The code is our own, with
some comforts added: backspace, lowercase, help, and RTS returns to the prompt.

| Type | Does |
|---|---|
| `0300` | show the byte at `$0300` |
| `0300.031F` | show a range, 8 bytes per line (any key stops it) |
| `.033F` | continue the range |
| `0300: A9 41` | store bytes at `$0300`, `$0301`, … (shows the old byte first) |
| `:8D 00 D6` | continue storing |
| `0300R` | run the program at `$0300` (its `RTS` returns to the prompt) |
| `?` | help |

**How it parses (Woz's idea):** walk the line left to right. A hex number means different things depending on the last
punctuation seen. With none, the number is an address to examine. After `.`, it's the end of a range to list. After `:`,
it's a byte to store. So one line can do several things: `0300: A9 41 0300.0301` stores two bytes and then lists them.

### Try it: Hello World by hand

This is how people programmed in 1976, typing hex from a paper listing:

```text
*0300: A2 00 BD 0E 03 F0 06 20 E3 FF E8 D0 F5 60
*:48 45 4C 4C 4F 2C 20 57 4F 52 4C 44 21 00
*0300R

HELLO, WORLD!
```

Disassembled:

```asm
0300  A2 00      ldx #0           ; X = index into the text
0302  BD 0E 03   lda $030E,x      ; next character
0305  F0 06      beq $030D        ; 0 = end of text (branch: +6 from $0307)
0307  20 E3 FF   jsr K_CHROUT     ; print it, through the jump table
030A  E8         inx
030B  D0 F5      bne $0302        ; again ($F5 = -11 from $030D)
030D  60         rts              ; back to the monitor
030E  48 45 4C ...                ; "HELLO, WORLD!", 0
```

More to try:

- `D600: FF` lights all 8 LEDs. Memory-mapped I/O: the LEDs *are* a memory address.
- `D601: 3` sets the CPU to 25 MHz (then `D601: 0` sets it back to 3 MHz).
- `D101` shows the UART status: `40` = TX_READY. Why isn't TX_IDLE (bit 5, `$20`) set too? At the moment the monitor
  reads the register, its own echo of what you typed is still going out on the wire.
- `D100: 41` answers `D100: 0DA`. The monitor first *reads* `$D100` to show the old value. The FIFO is empty, so DATA
  repeats the last byte received: `$0D`, the Enter key you just pressed. Then it stores `$41` into DATA, and the UART
  sends `A`.
- Set a breakpoint at `chrin` (click it in the CPU panel), type a key, and step through how the byte is read.
- In the logic analyzer, look at `uart_tx` while the monitor prints. Zoom to ~2,600 clocks to see one character.

## 7. Testing it: `make test-serial`

`sim/test/serial_test.cpp` runs the real hardware and ROM and works only through the pins (plus read-only probes):

```text
Monitor session:
  ok    boot banner and prompt
  ok    e000 / E000.E007 / 0300: ... / 0300R / D600: 5A / 12345 / G
  ok    D600: 5A lit the LEDs (memory-mapped I/O)
  ok    backspace and delete edit the line
  ok    escape cancels the line
Receive FIFO and OVERRUN:
  ok    300 bytes sent, CPU not reading: 256 kept (have 256)
  ok    OVERRUN = 1 (44 bytes were dropped)
  ok    debugger Peek($D100) doesn't remove bytes
Baud-rate tolerance: OK within ±5%, garbage at ±8%
PASS
```

`make test` runs this and the Dormann CPU test together.

## 8. Design choices, briefly

- **Why not copy a real chip like the 6551 ACIA?** Compatibility would only matter for running someone else's binary
  drivers, and we write our own. Two registers with BIT-friendly status bits make simpler and faster drivers. (The 6551
  also has a well-known transmit bug in its WDC version.)
- **Why 115200 baud?** It's the fastest common rate. On the real board, any USB-serial adapter handles it, and the error
  from our 25.175 MHz clock is only 0.2%.
- **Why FIFOs in block RAM?** We have block RAMs to spare (38 of 56 used), and 256 bytes is enough for a pasted line or a
  long listing. Smaller FIFOs in flip-flops would cost LUTs instead.
- **Why the monitor at all, before BASIC?** It's the tool that gets every later phase working: look at memory, poke
  hardware registers, run test code, all without rebuilding the ROM.

**Next, Phase 4:** Microsoft BASIC, talking through these same `chrin`/`chrout` routines.

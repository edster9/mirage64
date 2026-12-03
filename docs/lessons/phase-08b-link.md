# Lesson 8b — Mirage Link: the PC talks to a running Mirage 64

**Goal of this phase:** copy files onto the Mirage 64's SD card **without taking the card out**, run them, and reset a
hung machine, all from the PC over the serial cable the Mirage 64 already has. The same tool works on the lab bench
today and on the real board later.

✅ **Milestone:** `m64 put pacman.prg GAMES/`, `m64 run GAMES/PACMAN.PRG`, `m64 reset`. `make test-link` drives the
real ROM through the serial pins and checks every file on the card afterwards.

```text
$ m64 ls
  GUESS.BAS          335
1 entries, 63502 KB free
$ m64 put rand.bin GAME.BIN
rand.bin -> GAME.BIN (30000 bytes, 15.8 s, 1.9 KB/s)
$ m64 mkdir TOOLS
$ m64 put build/examples/hello_mc.prg TOOLS/
build/examples/hello_mc.prg -> TOOLS/HELLO_MC.PRG (60 bytes, 0.4 s, 0.1 KB/s)
$ m64 run TOOLS/HELLO_MC.PRG
RUN "TOOLS/HELLO_MC.PRG"
$ m64 peek D600 4
D600: 00 00 00 64                                      ...d
```

---

## 1. The idea: a tiny server, a smart PC

The kernel ROM had only ~500 bytes left. A "file server" in 6502 code (open, write, list, delete, rename...) would
not fit. So the Mirage 64 learns just **three** things:

| Packet | What the 6502 does |
|---|---|
| `R` addr n | **read** n bytes of memory and send them |
| `W` addr data | **write** the bytes into memory |
| `C` addr A X Y | **call** the routine at addr with those registers; send back A, X, Y and the flags |

Everything else is done by the **PC**, using those three. To list a directory, `m64` *calls the kernel's own DOS*,
through the same jump table a 6502 program uses:

```text
W  $0200 "GAMES",0         the path, into memory
C  K_DIROPEN  A/X=$0200    open the directory
C  K_DIRNEXT               the next entry -> DOS_NAME, DOS_SIZE, DOS_ATTR
R  $9BE7 18                read them
C  K_DIRNEXT ...           ... until it says "the end"
```

Debuggers have worked like this for decades. GDB's "remote stub" on a small board knows little more than *read
memory, write memory, continue*, and the PC does the thinking. The server costs **~300 bytes of ROM** and never has
to change when the PC tool learns new tricks.

## 2. The packets

```text
PC -> Mirage 64:   SOH  cmd  addr-lo addr-hi  len  data[len]  sum
Mirage 64 -> PC:   SOH  status  len  data[len]  sum
```

- **SOH** ($01, "start of heading", an ASCII control code from the teletype days) marks the start. The kernel's serial
  input routine (`ser_chkin`) sees it and handles the packet right there. So a packet is served **whenever the
  Mirage 64 asks for input**: at `READY.`, at `INPUT`, in a `GET` loop, in the monitor.
- **sum** adds up all the bytes (mod 256). A damaged packet is answered with status 1, and the PC sends it again. A
  `C` packet is only carried out once its checksum is right.
- If a packet stops halfway, the 6502 waits ~0.3 s and gives up.
- After each packet the PC waits for the answer ("stop and wait"), so at most one packet is ever on its way. It always
  fits in the UART's 256-byte receive FIFO, with or without flow control.

### A lesson in in-band signalling: Ctrl-C

The first version had a bug that took a moment to find. A BASIC program waiting in a `GET` loop stopped with `BREAK`
whenever a file was copied. The UART raises its **Ctrl-C flag** for every `$03` byte it receives (Phase 4). That's how
BASIC notices Ctrl-C without eating keys. But a file is full of `$03` bytes...

The fix is **byte stuffing**, the way PPP and HDLC handle their special bytes: the PC never sends a `$03`. `$03` and
the escape byte itself go as two bytes: **DLE** ($10, "data link escape") and the byte XOR $20. The 6502 undoes it as
the bytes arrive. Special bytes on a shared wire always need a rule like this.

## 3. Stubs: sending a 6502 program first

Copying a file byte by byte with `C K_WRITE` would cost one round trip per byte. Instead `m64` first **writes a small
6502 program into the Mirage 64's RAM** and calls that:

```text
C  K_OPEN  "GAMES/BIG.BIN", write      open the file (its path was written to $0200 first)
W  $0200  [the "put" stub, 118 bytes]   the path isn't needed any more: the stub goes there
C  $0200  X=200, then 200 data bytes    the stub reads them from the UART and calls K_WRITE for each
C  $0200  X=200, then 200 more ...      ... one round trip per 200 bytes
C  K_CLOSE
```

The stubs (`sw/link/put.s`, `get.s`) are assembled by `make` and built into `m64` as byte arrays. The trick is borrowed
from **esptool**, the program that flashes ESP32 chips: it uploads a "stub flasher" into the chip's RAM first, because
the code in the chip's ROM is small and slow.

The stub answers with how many bytes it wrote and their checksum, so the PC knows the data arrived intact. Measured in
`make test-link`, **~8.5 KB/s** up and **~7 KB/s** down: 75% of what 115200 baud can carry (11.25 KB/s).

`LINK_BUF` (`$0200`, 128 bytes) is the monitor's input line. It's free whenever the kernel waits for input, which is
exactly when packets are served.

## 4. Reset over the serial cable: BREAK

A program that never asks for input (`10 GOTO 10`, or a crashed one) can't answer packets. On the C64 you would
switch it off and on. Mirage Link needs a reset that **always** works, through the same two wires.

A **BREAK** is the serial line held at 0 for much longer than any byte (a byte has a 1, its stop bit, at least every
10 bits). Every terminal program and USB-serial adapter can send one. Sun workstations dropped into their firmware
monitor on a BREAK.

New hardware, `rtl/glue/reset_ctl.v`:

```verilog
always @(posedge clk) begin                     // how long has the line been 0?
    if (rx_sync[1])             low <= 0;
    else if (!low[BREAK_BITS])  low <= low + 1'b1;
end
assign reset = button | low[BREAK_BITS];        // > ~5 ms of 0: hold every chip in reset
```

One subtlety: this block must **not** be reset by the reset it makes, or it would release itself at once. So it has no
reset input; its counter clears itself whenever the line is 1.

It's on the schematic, between the board's reset button and every chip:

![reset_ctl on the schematic](img/phase-08b-schematic.png)

### The link window

What if the card holds a `BOOT.PRG` that hangs? Every reset would start it again, and you'd have to take the card out
after all. So after a reset the kernel **listens for ~60 ms** (`sw/rom/main.s`) before it looks for `BOOT.PRG`. `m64`
sends its first packet right behind the BREAK. If anything arrives in that window, the autostart is skipped.

## 5. Typing for you

`m64 run GAMES/PACMAN.PRG` resets the Mirage 64 and then **types** `RUN "GAMES/PACMAN.PRG"`. It writes the line to
`LINK_BUF` and sets `LINK_TYPE` (`$9BFB`) to `$80`, and the kernel's input routine takes characters from there before
the keyboard. This is the C64's famous keyboard-buffer trick (`POKE 198,...`), and a BASIC program can use it too:

```basic
10 A$="LIST"+CHR$(13)
20 FOR I=1 TO LEN(A$):POKE 511+I,ASC(MID$(A$,I,1)):NEXT
30 POKE 39931,128
```

## 6. The lab bench's serial port on the network

On a real PC the USB-serial adapter is a serial port (`/dev/ttyUSB0`, `COM3`) that **one** program at a time can
open. The lab bench offers its virtual adapter the same way, as a TCP port on this computer only: `localhost:6464`.

```text
m64 --TCP--> lab bench --> virtual adapter --> uart_rx pin   (bit by bit, at 115200 baud)
```

While `m64` is connected, the Serial terminal panel pauses and says so, like a real port in use. The byte stream uses
the telnet convention of serial-over-network servers (byte 255 = "command"; `IAC BRK` = send a BREAK), so even
`telnet localhost 6464` works as a terminal.

| | |
|---|---|
| `make run` | the lab bench, listening on 6464 (`--link-port N`, `--no-link`) |
| `mirage64 --serve --sd CARD.img` | no window: just a Mirage 64 for `m64` (scripts, tests) |
| `mirage64 --term` | the serial console in your terminal, also listening |
| `m64 --tty /dev/ttyUSB0 ...` | the real board (Phase 12); under WSL attach the adapter with `usbipd` first |

## 7. `m64`

```sh
make m64
build/tools/m64 ls [DIR]
build/tools/m64 put FILE [PATH]        # PATH: a name, or a directory ending in /
build/tools/m64 get PATH [FILE]
build/tools/m64 rm PATH | mkdir PATH | ren PATH NEWNAME | cd PATH
build/tools/m64 run FILE|PATH          # a PC file: reset, put, RUN. A card path: reset, RUN
build/tools/m64 type 'PRINT 2+2'
build/tools/m64 reset
build/tools/m64 peek C000 40 | poke C000 A9 01 | sys FFB6 04
```

`m64` refuses to touch the card while a 6502 program has a file open (`DOS_MODE`), the same rule the lab bench's SD
card panel follows.

## 8. Testing: `make test-link`

```text
Mirage Link: the three packets
  ok    hello: the ID register reads $64
  ok    W: 700 bytes into $C000 (4 packets), all there
  ok    C: a routine gets A, X, Y; its registers come back (Y = 42, carry set)
  ok    C: K_ERRMSG through the jump table: error 4 = "FILE NOT FOUND"
Packets that go wrong
  ok    a damaged packet: the answer is status 1
  ok    half a packet: abandoned after a timeout; the next one works
Files on the SD card
  ok    put: 20000 bytes to GAMES/BIG.BIN (2.3 s simulated, 8.5 KB/s)
  ok      the PC reads the card: byte for byte
  ok    get: it back again, byte for byte (2.8 s simulated, 7.1 KB/s)
  ...
Ctrl-C bytes on the wire
  ok    a file of $03/$10 bytes, while a program waits in GET: it arrives, no BREAK
  ok      the program was still running: it GETs a typed X
Typing, running, reset
  ok    a program that never asks for input: no answer
  ok    reset (a BREAK): listening again
  ok    reset button: BOOT.BAS starts by itself
  ok    reset over the link: BOOT.BAS does NOT start
  ok    the card is consistent afterwards
PASS
```

The client in the test is the same code `m64` uses (`sim/common/link_client.cpp`). Only the "wire" differs: in the
test, it feeds the virtual adapter directly.

## 9. Try it

```sh
make run                                   # the lab bench
build/tools/m64 ls                         # in a second terminal
build/tools/m64 put sw/examples/guess.bas
build/tools/m64 run GUESS.BAS
build/tools/m64 type 'PRINT "HELLO FROM THE PC"'
```

**Next:** Phase 9, the **sound chip**.

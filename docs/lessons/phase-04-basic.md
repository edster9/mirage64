# Lesson 4 — Microsoft BASIC Boots

> **Changed in Phase 6:** the kernel now uses `$0200–$02FF` (the screen editor's line links joined the monitor's
> input line), so `$0300–$03FF` is the free area for machine code called with `SYS`.

**Goal of this phase:** turn on the Mirage 64 and land in BASIC, like a C64 or an Apple II, talking over the serial
console for now. The screen comes in Phase 5 and the keyboard in Phase 6.

✅ **Milestone:** `10 PRINT "HELLO"` / `RUN` works. The machine powers on into `READY.`, Ctrl-C stops a running program,
whole programs can be pasted in, and `SYS 65522` drops into the monitor. `make test-serial` checks all of it.

![BASIC on the Mirage 64](img/phase-04-basic.png)

---

## 1. Which BASIC, and where it comes from

In 1976 Microsoft wrote a BASIC for the 6502 and licensed it to almost everyone: Commodore (PET, VIC-20, C64), Apple
(Applesoft), Ohio Scientific, the KIM-1, and others. Each company changed it a little. In 2025 Microsoft released the
original 6502 source code under the MIT license.

We build from **mist64/msbasic** (`third_party/msbasic`, a git submodule): a reconstruction of that source that assembles
with ca65 and produces ten of the historical versions byte for byte. One source tree, ten machines, selected by
configuration symbols. We add an eleventh machine.

We use the newest code base in the tree (`CONFIG_2C`, 1980, with all of Microsoft's bug fixes) and **not**
`CONFIG_SMALL`. That gives us 9-digit floating point (`SQR(2)` = 1.41421356, like the C64 and Apple II), full error
messages (`?SYNTAX ERROR` rather than `?SN ERROR`), and the `GET` statement.

## 2. What "porting" means

Microsoft's code doesn't know our hardware. A port supplies three things.

| What | Ours | File |
|---|---|---|
| **Configuration:** features, zero-page layout, memory | `CONFIG_2C`, 80 columns, programs start at `$0400` | `sw/basic/defines_mirage.s` |
| **I/O glue:** print a character, read a line, "was Ctrl-C pressed?", GET a key | calls into our kernel's jump table | `sw/basic/mirage_extra.s`, `mirage_iscntc.s` |
| **Entry points:** how the machine starts BASIC | `$A000` cold start, `$A003` warm start | patched `header.s` |

### Keeping upstream untouched: a patch file

The upstream sources select each machine's glue with `.ifdef` chains, like "`.ifdef KIM` include `kim_iscntc.s`". Adding
our machine means adding a few lines to seven of its files. Instead of editing `third_party/msbasic`, the build copies it
to `build/basic_src/` and applies **`sw/basic/mirage.patch`**: about 50 added lines, each guarded by `.ifdef MIRAGE`.
The patch file *is* the complete list of what we changed. Read it top to bottom:

1. `iscntc.s`, `extra.s`: include our glue files.
2. `header.s`: put `JMP COLD_START` / `JMP RESTART` at `$A000` / `$A003`.
3. `inline.s`: read lines with our kernel's line editor (§5).
4. `init.s`: skip the `MEMORY SIZE?` and `TERMINAL WIDTH?` questions; print our banner.
5. `message.s`: say `READY.` (Commodore style) instead of Microsoft's `OK`.
6. `token.s`: add the `SYS` statement (on Commodore machines it's a KERNAL routine, not part of BASIC).

## 3. A second ROM chip, and the C64's overflow trick

BASIC lives in its own **8 KB ROM at `$A000–$BFFF`**: a second `rom` instance in `system_top.v`, with one more line in
the address decoder (`sel_basic`) and one more input on the read-data selector. Writes to `$A000–$BFFF` go to the RAM
underneath, as they do under the kernel ROM. That RAM will matter in Phase 11, when we switch BASIC off to give Zork
the memory. Synthesis now uses 42 of the Primer 25K's 56 block RAMs.

**BASIC doesn't fit.** It's 8.3 KB, and the chip holds 8.0 KB. Commodore had the same problem: the C64's BASIC spills
about 1.2 KB into the KERNAL ROM at `$E000`. We do the same, and choose the part that runs only once: BASIC's cold-start
code (the `INIT` segment, 365 bytes) lives at `$E000` in the kernel ROM.

That's why kernel and BASIC are now linked **together**, by one ld65 run with one config (`sw/mirage64.cfg`) that writes
two files:

```text
BASROM  $A000: HEADER VECTORS KEYWORDS ERROR CODE CHRGET EXTRA   -> basic.bin (7948 bytes used)
KERNROM $E000: INIT (BASIC's cold start) KERNEL KDATA ... JUMPTABLE CPUVECTORS   -> rom.bin
```

The kernel's segments got new names (`KERNEL`, `KZP`, `CPUVECTORS`…), because BASIC already uses `CODE`, `ZEROPAGE`, and
even `VECTORS` (for its table of function addresses, not the CPU's vectors).

## 4. Zero page, and a bug the debugger caught

BASIC keeps about 220 bytes of variables in zero page, in four groups whose start addresses each port chooses. Ours end
at `$DF`; `$E0–$FF` belongs to the kernel.

**The bug.** I first copied the W65C816SXB port's numbers. Everything worked until `PRINT FRE(0)`, which hung forever.
This is how we found it:

1. **CPU panel:** the 6502 was looping inside `GARBAG`, BASIC's string garbage collector. That routine walks tables until
   it reaches an end pointer.
2. **The monitor, from BASIC:** `SYS 65522`, then `0060.009F` dumped BASIC's pointers. They were all sane except `TEMPPT`
   (`$65`), which should point into the temporary-string stack at `$68` but held `$FD`. The collector walked looking for
   `$FD` and never found it.
3. **The arithmetic:** the group starting at `ZP_START3 = $5B` holds 10 bytes in a 6-digit build. In a 9-digit build the
   variable `VALTYP` is 2 bytes, so the group is 11 bytes and its last variable sits at `$65`, the same address as
   `TEMPPT`. Two variables in one byte.

The W65C816SXB port copied OSI BASIC's layout (6-digit) into a 9-digit build, so that port has the same latent bug. Our
fix is `ZP_START4 = $66`, plus `.assert` lines in `mirage_extra.s` that make the build fail if any group overlaps the next
or reaches the kernel's `$E0`.

## 5. Typing: the kernel's line editor

Microsoft's line input comes from the teletype era. It doesn't echo (the terminal did), `_` erases a character, and `@`
kills the line. Instead, BASIC now calls **`K_RDLINE`** (`$FFDD`), a line editor in the kernel (`sw/rom/rdline.s`) that the
monitor uses too:

- It echoes, handles Backspace/Delete (sending BS, space, BS so the character disappears), and Escape cancels.
- It turns a–z into A–Z **except inside quotes**. BASIC keywords must be uppercase, but `PRINT "Hello"` keeps its
  lowercase.
- It beeps (BEL) when the line is full: 71 characters, Microsoft's own limit.

BASIC gets back a finished line. Unix terminals do the same in their "canonical mode": the editing happens before the
program sees the line.

The kernel's jump table gained `K_RDLINE` at `$FFDD`, **below** the old entries, so no existing address moved. The table
grows downward, like the C64's.

## 6. Ctrl-C, and a new UART flag

BASIC asks "was Ctrl-C pressed?" (`ISCNTC`) **before every statement**. The obvious way to answer is to read a byte from
the UART. But then a program waiting for a key with `GET` would have its keys eaten by those checks first.

So we added a little hardware. The UART watches incoming bytes, and when a `$03` (Ctrl-C) arrives it sets **INTR**,
bit 3 of STATUS. `ISCNTC` reads STATUS: one instruction, nothing removed from the FIFO. The flag is set even if the FIFO
is full, so Ctrl-C always gets through. It's the same special treatment a Unix terminal driver gives Ctrl-C.

Clearing it introduced a hardware convention: **write 1 to clear**. Writing STATUS with bit 3 set clears INTR, and bit 4
clears OVERRUN; 0 bits change nothing. Software can clear one flag without disturbing another. (In Phase 3, any write
cleared OVERRUN.)

`GET` works like the C64's: if a key is waiting it returns it, otherwise an empty string at once.

## 7. Pasting programs: hardware flow control

The first paste test failed badly: a 50-line program pasted at full speed came out as **0 of 50 lines**. The reason is
inside BASIC. After storing each line, BASIC re-links the **whole** program (it walks every line to find where the next
one starts). The longer the program, the longer each new line takes, until storing line 30 takes longer than receiving
line 31. The 256-byte FIFO fills, bytes are dropped (OVERRUN), and the program is garbage.

Every 1970s serial BASIC had this problem. The two classic fixes:

| | How | Problem |
|---|---|---|
| Line delay | the terminal pauses after each line | no fixed delay is enough once programs get long |
| **Hardware flow control (RTS/CTS)** | **one more wire: the computer says "pause"** | **none (it's what we did)** |

The UART got a third pin, **`uart_rts_n`**. When the receive FIFO is 3/4 full (192 bytes) it goes high, meaning "stop
sending". The virtual adapter checks it before starting each byte, as a real FTDI or CH340 adapter does with its CTS
input. The last quarter of the FIFO (64 bytes) catches anything already on the way. Result from `make test-serial`:

```text
Pasting a program (2.4 KB at full speed):
  ok    with RTS/CTS flow control: all 50 lines arrive (RUN printed 50), no overrun (adapter paused 313 ms)
  ok    without flow control: OVERRUN, the program is damaged (RUN printed 0 of 50)
```

The terminal tab has an **RTS/CTS flow control** checkbox (it replaces Phase 3's "char delay" slider). Untick it, paste
a long program, and watch OVERRUN appear. On the real board this needs a USB-serial adapter with RTS/CTS wired, which is
noted in the roadmap's Phase 12.

## 8. Power-on, and things that look odd but are authentic

At power-on the kernel resets the hardware and jumps to `$A000`. BASIC then **measures the memory**: from `$0400` upward
it writes `$55` to each byte, reads it back, writes `$AA`, and reads that back, until a byte doesn't answer like RAM. That
happens at `$A000`, where the ROM answers. So `$A000 − $0401` = **39935 BYTES FREE** (a C64 says 38911). It takes about
0.4 s at 3 MHz. Look at RAM in the monitor afterwards and you'll find `$AA` everywhere: the test's last pattern.

Some quirks are genuine 1977 Microsoft behavior, kept on purpose:

- **`PRINT FRE(0)` is negative.** FRE returns a signed 16-bit number, so anything above 32767 shows up negative. C64
  owners learned to type `PRINT FRE(0)+65536`.
- **`BREAK IN  10` has two spaces.** The message is `" IN "`, and numbers print with a leading space where a minus sign
  would go. (`PRINT 5` prints ` 5 `.)
- **`LIST` prints a blank line first**, and lines you type into a program get no `READY.`.

## 9. BASIC and the monitor together

- `SYS 65522` (`$FFF2`, `K_MONITOR`) enters the monitor from BASIC, banner included.
- In the monitor, `A003R` returns to BASIC's `READY.` with your program still there (warm start).
- `SYS` calls any machine code. A routine that ends with RTS returns to BASIC.
- `$0280–$03FF` is free RAM for such routines. BASIC programs start at `$0400`.

## 10. Testing it

`make test-serial` now starts with BASIC:

```text
BASIC:
  ok    boot banner: 39935 bytes free ($0400-$9FFF, measured)
  ok    arithmetic with 9-digit floating point
  ok    lowercase: uppercased, except inside quotes
  ok    LIST / RUN / error messages / strings, FRE()
  ok    RUN: the loop is running (BASIC is on line 10)
  ok    Ctrl-C: BREAK IN 10 / INTR flag cleared / the Ctrl-C byte itself is ignored
  ok    GET receives a key while the program runs
  ok    INPUT reads a line
  ok    SYS 65522 enters the monitor / A003R returns to BASIC / the program was kept
Pasting a program ...  (flow control on and off)
Monitor session ... Receive FIFO and OVERRUN ... Baud-rate tolerance ...
PASS
```

One bug was in the test tools, not the machine. `--term`'s scripted mode decided "the computer is ready" as soon as BASIC
sent its first blank line, which comes *before* the silent memory test. It typed the whole script ahead, including the
Ctrl-C, so the break hit the `RUN` command itself. Now it waits for real text.

## 11. Try it

```basic
PRINT "HELLO"
10 FOR I=1 TO 10
20 PRINT SPC(I);"MIRAGE 64"
30 NEXT I
RUN

POKE 54784,255         : REM $D600: all 8 LEDs on (memory-mapped I/O from BASIC)
PRINT PEEK(53505)      : REM $D101: the UART's STATUS register
POKE 54785,3           : REM $D601: CPU at 25 MHz. Run your program again. POKE 54785,0 for 3 MHz.

10 GET K$: IF K$="" THEN 10
20 PRINT "YOU PRESSED ";K$;" = CODE";ASC(K$)
30 GOTO 10
RUN                    (press keys; Ctrl-C stops it)

SYS 65522              (to the monitor; A003R comes back)
```

**Next, Phase 5:** the big video discussion (40 or 80 columns, colors, how video memory works), then this `READY.`
moves onto the VGA screen.

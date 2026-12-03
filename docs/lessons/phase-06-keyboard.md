# Lesson 6 — A Keyboard and a Screen Editor

**Goal of this phase:** type straight into the Mirage 64. Add a keyboard controller to the hardware, a keyboard driver to
the kernel, and a C64-style screen editor, so the serial terminal becomes optional.

✅ **Milestone:** click the VGA monitor panel and your PC keyboard is the Mirage 64's keyboard. You can cursor up into a
`LIST`ing, change a line in place, press Enter, and BASIC takes it, just like on a C64. `make test-keyboard` checks it all
through the keyboard pins.

![Typing on the Mirage 64](img/phase-06-keyboard.png)

---

## 1. The decision: key events, not USB wires

On the real board, a USB keyboard plugs into the Primer 25K dock's USB-A port. USB is a whole protocol stack (packets,
polling, CRCs, an exact 12 MHz clock). But all it delivers in the end is **key events**: "key 4 went down", "key 4 went
up". So we split the job in two:

```text
 simulator:  your PC keyboard --SDL--> key events ┐
                                                  ├─> key_valid, key_code, key_down ─> keyboard controller ($D200)
 Primer 25K: USB keyboard --USB host core-->     ┘        (system_top's pins)
             (board wrapper, hardware phase)
```

`system_top` gets three board-neutral pins. In the simulator the lab bench drives them; on the board a USB keyboard host
core will (open-source cores for Tang boards exist). This keeps the everyday simulator fast (no 12 MHz clock domain).
The USB part is proven third-party code whose real risks only show up on real hardware anyway.

**The key codes are USB's own:** *HID usage IDs*. 4 = A, 30 = 1, 40 = Enter, 82 = Up arrow, 224 = left Ctrl. A key code
says *which key*, not which character: the key next to Tab is 20 whether it's printed Q or A. **SDL numbers its keys the
same way**, so the lab bench passes your key straight through, and the 6502 sees exactly what a real USB keyboard would
send.

## 2. The keyboard controller (`rtl/io/keyboard.v`)

| Address | Register | |
|---|---|---|
| `$D200` | STATUS | bit 7 = an event is waiting, bit 4 = overrun, bit 3 = Ctrl+C seen (write 1s to clear) |
| `$D201` | CODE | the oldest event's key code |
| `$D202` | EVENT | bit 0 = pressed (else released), bit 1 = typematic repeat; **write = remove this event** |
| `$D203` | MODS | Ctrl/Shift/Alt/GUI held *now* |
| `$D204` | REPEAT | bit 0 = typematic on |
| `$D205` | EVMODS | Ctrl/Shift/Alt/GUI held *when the oldest event happened* |
| `$D210-$D22F` | KEYS | 256 bits: is key *n* held right now (for games) |

Three design points:

- **Reading never changes anything.** You read the front event, then *write* EVENT to remove it. The 6502's dummy reads
  (Lesson 5) can't eat a key, by design rather than by a workaround.
- **Typematic in the controller.** A USB keyboard doesn't repeat a held key; the computer does (on a PC, the operating
  system). Here the controller does it: after 0.5 s, 30 repeats per second, each marked "repeat" in EVENT.
- **Ctrl+C sets a flag**, like the UART's INTR. BASIC checks both before every statement (one read each), so `GET` and
  Ctrl+C never fight over the FIFO.

### A bug worth remembering: modifiers belong to the event

The first version translated "8 pressed" into a character by looking at *MODS*: is Shift held now? The test typed `*`
(Shift+8) and got `8`. The events wait in a FIFO, and by the time the 6502 processed "8 pressed", the "Shift released"
event had already arrived and changed MODS.

The fix: the controller **stores the modifiers with every event** (EVMODS). USB keyboards do exactly this: every report
they send carries the modifier byte. Lesson: when events are queued, the context must travel with the event, not be
looked up later.

## 3. The kernel

| File | Job |
|---|---|
| `keyboard.s` | key events -> characters: US layout, Shift, Caps Lock, Ctrl+letter (1-26), arrows, Home, Delete, number pad |
| `console.s` | `CHRIN`/`CHKIN` take a character from the keyboard *or* the serial port; `CHROUT` goes to the screen *and* serial |
| `screen.s` | now also moves the cursor: `CHR$(28/29/30/31)` = left/right/up/down, `CHR$(19)` = home |
| `rdline.s` | the line editor became a **screen editor** |

Because the screen driver understands cursor characters, BASIC programs can move the cursor with `PRINT` too:
`PRINT CHR$(19);"TOP LEFT"`.

## 4. The screen editor

The C64's best trick, now ours: **what you type goes onto the screen, and Enter reads the line back from the screen.**

```text
LIST

 10 PRINT "OLD"      <- cursor up twice, right to the O, type NEW, press Enter
READY.               <- cursor down past READY.
RUN
NEW
```

The details:

- **Which part of the row is the input?** If Enter is pressed on the row where input began (behind a prompt like
  `NAME? ` or the monitor's `*`), from that column on; on any other row, the whole row. Trailing spaces are dropped.
- **Long lines:** a line longer than the screen is wide wraps onto the next row. The screen driver keeps a **line link
  table** (the C64 has one too): one flag per row meaning "this row continues the one above". On Enter, the editor walks up
  to where the line starts and reads all its rows. The test found this one: a 52-character line typed in 40-column mode
  came back as just its tail. The flags are indexed by *map* row, so hardware scrolling doesn't disturb them.
- **Serial typing works the same way:** characters are echoed onto the screen and read back from there.

The kernel's variables grew to `$0200–$02FF`, so `$0300–$03FF` is the free spot for your machine code.

## 5. The lab bench

Click the **VGA monitor** panel: the toolbar says *KEYBOARD: your keys go to the Mirage 64* and a green frame appears.
Click anywhere else and your keys go back to the lab bench. Any key still held is released, so nothing gets stuck down.
The browser version works the same way.

For testing the real GUI path without a person, there's a developer option, `--ui-keys TEXT`. It focuses the monitor
panel and pushes genuine SDL key events, Shift presses included.

## 6. Testing: `make test-keyboard`

Everything typed through the key pins, results read off the screen:

```text
  ok    PRINT 6*7 typed on the keyboard -> 42 (lowercase became uppercase)
  ok    arrow keys + overtyping changed the listed line on the screen
  ok    Enter on the edited line stored it: RUN prints NEW
  ok    a 50-character line wraps onto 2 rows and is read back whole (line links)
  ok    Ctrl+C on the keyboard: BREAK IN 10
  ok    GET + the Up arrow key -> code 30 (CH_UP)
  ok    holding X for 0.9 s typed 14 X's (1 + repeats at 30/s after 0.5 s)
  ok    MODS shows left Shift held / KEYS: key 4 (A) is held
  ok    Caps Lock: letters inside quotes come out uppercase
PASS
```

The serial, BASIC, monitor and video suites also pass unchanged on the new screen editor, because every typed line now
goes through the screen and back.

## 7. Cost, and a speed warning

- **FPGA:** about 3,200 LUTs (the controller's 256 key-state flip-flops, its FIFO and its counters added ~900), ~14% of
  the chip.
- **Simulation:** measured back to back against Phase 5 on the same machine, the keyboard controller costs ~10% (every
  flip-flop block is evaluated on every clock, busy or not). The lab bench is now at ~30% of real time, so a 3 MHz 6502
  feels like ~0.9 MHz.
  - **Free speed-up today:** the CPU's logic is evaluated every clock anyway, so a faster CPU costs the simulator almost
    nothing. `POKE 54785,3` (25 MHz) makes BASIC feel like a ~7 MHz machine in the lab bench.
  - **A performance pass is planned** before sound and sprites add more hardware (see the roadmap).

## 8. Try it

Click the screen, then:

```basic
10 PRINT "HELLO"
LIST
```

Cursor up onto line 10, change `HELLO` to `GOODBYE`, press Enter, cursor down, `RUN`.

```basic
10 GET K$: IF K$="" THEN 10
20 PRINT ASC(K$);: GOTO 10
RUN
```

Press keys, arrows, Ctrl+letters and see their codes (Ctrl+C stops it).

```basic
PRINT CHR$(19);"TOP LEFT";CHR$(31);CHR$(31);"TWO ROWS DOWN"
```

Reading the keyboard like a game does (A is key 4 = bit 4 of `$D210`, which is 53776):

```basic
10 PRINT PEEK(53776) AND 16;: GOTO 10
RUN
```

Hold A: it prints 16s; let go: 0s. Ctrl+C stops it.

**Next:** the gamepad PMOD discussion, then Phase 7 (the complete web version).

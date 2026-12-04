# Lesson 11 — Zork: a computer inside the computer

**Goal of this phase:** Infocom's Zork I, II and III on the Mirage 64, on an interpreter we write ourselves, in 6502
assembly. For that the machine first needs more memory than a 6502 can address: **banked RAM**.

✅ **Milestone:** `RUN "ZORK"`, press 1: "West of House. You are standing in an open field west of a white house, with a
boarded front door." `make test-zork` plays all three games and compares every character with a reference
Z-machine written in C++.

![Zork I on the Mirage 64](img/phase-11-zork.png)

---

## 1. Infocom's trick: a virtual computer

In 1979 the people who wrote Zork had a problem. Their game was written for a big DEC mainframe. They wanted to sell it
for a dozen home computers (Apple II, Atari 800, C64, IBM PC, TRS-80...), each with a different CPU and different
disk drives and screens. Writing the game twelve times was out of the question.

So they invented a computer that doesn't exist: the **Z-machine** ("Zork machine"). They compiled the game once, for the
Z-machine, into a **story file**. For each real computer they wrote a small program, an **interpreter**, that pretends
to be a Z-machine. The game ran on every machine, and later games came "for free" to all of them.

That's exactly what our lab bench does with Verilator: a program pretending to be a computer. Here the Mirage 64 (a
simulated computer) runs a 6502 program that simulates another computer. Computers all the way down.

A version 3 Z-machine (Zork I-III, and most Infocom games until 1985) has:

| | |
|---|---|
| **Memory** | the story file itself, up to 128 KB. Its first part, the **dynamic memory**, can change: the game's variables, where every object is. The rest is read-only: the program and the text. |
| **Stack** | 16-bit words, for calculations and routine calls |
| **Variables** | 0 = the top of the stack, 1-15 = the current routine's **locals**, 16-255 = **globals** (a table in memory) |
| **Instructions** | ~100 of them: arithmetic, jumps, calls, and big ones like "print this text" or "move this object into that one" |
| **Objects** | up to 255 things (rooms, the lamp, you), each in a tree (*in* something), with 32 yes/no **attributes** and **properties** (numbers, text) |
| **I/O** | print text, read a line of typed input, a status line, save, restore |

Zork I's story file is 86,838 bytes; its dynamic memory is the first 11,282 of them. The header (the first 64 bytes) says
where everything is:

```text
$00  version 3          $06  first instruction $50D5     $0C  global variables $02B0
$08  dictionary $3899   $0A  object table $03E6          $0E  static memory from $2C12
$18  abbreviations $01F0   $1A  file length / 2         $1C  checksum
```

## 2. More memory than a 6502 can see (11a)

86 KB doesn't fit in 64 KB. A 6502 has 16 address wires: 65,536 addresses, no more. Infocom's C64 interpreter read the
story from the floppy disk a block at a time. We chose the other classic answer: **banked memory**. A
range of addresses becomes a **window**, and a register says what the window shows. The Commodore 128, the Atari 130XE,
the Commander X16 all work this way.

```text
               the 6502's 64 KB                       banked RAM (2 MB)
   $0000  +--------------------+               bank 1   +--------------+
          |   RAM              |                        |  8 KB        |
   $A000  +--------------------+  RAMBANK = 3  bank 2   +--------------+
          |   the window   ----|--------------> bank 3  |  8 KB  <---- |
   $C000  +--------------------+                        +--------------+
          |   RAM, I/O, kernel |                 ...    |  ...         |
   $FFFF  +--------------------+               bank 255 +--------------+
```

- The window is **`$A000-$BFFF`** (8 KB): under the BASIC ROM, which Zork doesn't need.
- **`RAMBANK` at `$D605`** picks the bank. 0 = the ordinary RAM under the BASIC ROM (as before); 1-255 = the new
  memory, `rtl/mem/banked_ram.v`. That's 255 × 8 KB, nearly 2 MB.
- Like everything under a ROM on the C64: **writes** always go to the RAM; **reads** see it only with the BASIC ROM
  switched off (`BANK` bit 0).

In the hardware this is a handful of gates in the address decoder (`rtl/glue/addr_decoder.v`):

```verilog
wire in_window  = (addr[15:13] == 3'b101);                 // $A000-$BFFF
wire bank_sel   = (ram_bank != 8'd0);                      // a bank of the new memory?
wire sel_banked = in_window & basic_off & bank_sel;       // reads: through the data mux (source 12)
assign ram_we    = bus_write & ~sel_io & ~(in_window & bank_sel);   // writes: not the main RAM ...
assign banked_we = bus_write & in_window & bank_sel;      // ... but the banked RAM
```

The memory itself takes the bank as the top 8 address bits: `{bank, addr[12:0]}`, a 21-bit address. The Schematic tab
shows the new chip next to the main RAM (it lights up when Zork runs).

On the real board the banked RAM will live in the SDRAM module, with the video memory: the FPGA's own memory blocks
are full. `make synth` builds with a 1 KB stand-in so the rest still fits.

Try it from BASIC (writes work even with the BASIC ROM on):

```basic
POKE 54789,1 : POKE 40960,42 : POKE 54789,0     : REM bank 1, $A000 = 42, back to bank 0
```

The test (`make test-sound`, banked RAM section) writes into all 255 banks from BASIC, checks they landed in the right
places and that bank 0 is still the main RAM, then has the CPU read bank 5 back through the window with the ROM off.

## 3. The interpreter (`sw/zmachine/zmachine.s`)

About 3,000 lines of assembly, 5.9 KB of code, loaded at `$1000` like a game. It starts by asking which story, then copies
`/ZORK/ZORKn.Z3` from the SD card into banks 1-16 and keeps a second copy of the dynamic memory in banks 17-18 (for
RESTART and VERIFY). The CPU runs at 25 MHz while it plays.

```text
$0002-$006B  its variables (BASIC's zero page: free while BASIC isn't running)
$0600-$07FF  word-wrap buffer, typed line, status line, file name
$1000-$26FF  the interpreter
$4000-$7FFF  the Z-machine's stack (8,192 words)
$A000-$BFFF  the window: the story, 8 KB at a time
```

### Z-addresses → the window

A Z-machine address goes from 0 to 128 K: 17 bits, three bytes (`za`). Turning one into "which bank, which address":

```text
bank    = 1 + za / 8192          (the top 4 bits)
address = $A000 + za mod 8192    (the low 13 bits)
```

`za_map` does that with shifts. Every byte the game reads goes through it. The program counter is kept "pre-mapped"
(a bank plus a pointer into the window), so fetching the next instruction byte is quick. Only when it runs off the end
of the window (`$C000`) does it move to the next bank.

### Decoding an instruction

The first byte says what kind of instruction it is (`step`):

```text
$00-$7F  long form:      2 operands; bits 6 and 5: each is a small constant or a variable
$80-$BF  short form:     bits 5-4: the operand's type (large, small, variable, or none = 0OP)
$C0-$FF  variable form:  the next byte has 4 two-bit types (00 large, 01 small, 10 variable, 11 none)
```

The operands are collected into `ops_lo/ops_hi[0..3]` (variables already read), and the opcode number picks a routine
from one of four jump tables (2OP, 1OP, 0OP, VAR), through the RTS trick: push the address minus 1, then `RTS`. Every
routine ends with `JMP step`, so the 6502's own stack never grows.

Many instructions then **store** a result (the next byte names the variable) or **branch** (the next one or two bytes:
jump if the test was true, or false; a jump of 0 or 1 means "return false/true").

### Calls

`call routine arg1 arg2...` saves where we were on the Z-stack as 4 words: the return address (17 bits), the variable
to store the result in, the caller's frame pointer, its number of locals. The routine begins with how many locals it
has and their starting values; the arguments replace the first ones. `ret` puts everything back.

### Text: three letters in two bytes

Text is about 70% of a story file, so Infocom packed it: each 16-bit word holds three 5-bit **Z-characters**, and the
top bit marks the last word.

```text
  "west" ->  w  e  s  t        ->  z-chars  28 10 24 | 25 5 5
            [ 0 11100 01010 11000 ] [ 1 11001 00101 00101 ]   (the 1: the end)
```

Z-characters 6-31 are `a`-`z`. 4 and 5 switch the next character to the capitals or to digits and punctuation;
0 is a space; 1-3 mean "abbreviation": the next Z-character picks one of 96 common words and pieces of words,
printed from a table. Anything else (rare) is a **ZSCII escape**: 10 bits in two Z-characters.

### Objects and the parser

Each object is 9 bytes: 32 attribute bits, then its parent, next sibling and first child (the tree of what's in what),
then a pointer to its properties (its name first). `insert_obj`, `remove_obj`, `get_child`... are pointer surgery
on that tree.

When you type a line, `sread` reads it with the kernel's line editor (`K_RDLINE`), then splits it into words and looks
each word up in the dictionary: encode its first 6 letters as Z-characters (4 bytes, as above), compare with each entry.
The game's own parser, written in Z-machine code, takes it from there. That's why "I don't know the word ..." comes from
Zork, not from us.

### On the screen

- **Word wrap.** The game prints a word at a time; a word that doesn't fit goes to the next line. The width is 79, not
  80: printing into the last column would make the kernel's screen driver wrap on its own.
- **The status line.** Row 0 of the screen, in reversed colors: the room on the left, score and moves on the right
  (`Time:` for games with a clock). Drawn through the video chip's **port 0** (the kernel uses port 1), and redrawn
  after every new line, because hardware scrolling moves rows up under it.
- **[MORE]** after 28 lines without input, so text doesn't fly past.
- **Lowercase input.** The kernel's line editor turns letters into capitals (BASIC wants them). A new flag,
  `RL_MODE` (`$9BFC`) bit 7, keeps them as typed. Zork sets it, and clears it when it quits.

### Save, restore, restart, verify

- **SAVE** asks for a file name (empty: `ZORK1.SAV`) and writes the machine's state to the SD card. That's the program
  counter, the stack and the dynamic memory: about 11 KB.
- **RESTORE** reads it back and carries on as if that SAVE had just succeeded.
- **RESTART** copies the pristine dynamic memory back from banks 17-18.
- **`$verify`** adds up every byte of the story (from the pristine copy) and compares the sum with the header's checksum.

### Randomness

The troll's sword swings need random numbers: a 16-bit **xorshift** (`x ^= x << 7; x ^= x >> 9; x ^= x << 8`),
11 instructions on the 6502. It's seeded from the frame counter and the timer, so each game is different. Tests poke
a fixed seed (`$07F0`), so each run is exactly the same.

## 4. Testing: two interpreters must agree

How do you test a Z-machine? Zork runs thousands of instructions for each command you type. A wrong flag in one of
them might show up 40 moves later, as "You can't see any lamp here!".

The answer is **differential testing**: write the same thing twice, in very different ways, and compare. The second
Z-machine is `sim/tools/zref.h`, about 550 lines of plain C++. It follows the same output rules: wrap at 79, echo what's
typed, then CR LF, the same random numbers, and SAVE's question. `make test-zork` then:

1. makes a card with `ZORK.PRG` and the three stories;
2. types `RUN "ZORK"`, then `1`, over the simulated serial port, and pokes the test seed;
3. types 30 commands (mailbox, leaflet, window, kitchen, lamp, rug, trap door, SAVE, down into the cellar,
   painting, RESTORE, `$verify`, xyzzy, score), waiting for each `>` prompt;
4. gives the same commands to the reference;
5. compares the two transcripts **character by character**. On a difference it shows both, from just before it;
6. checks the status line in video memory against the reference's, the `ZORK1.SAV` file on the card, and that QUIT
   gets back to `READY.` with the ROM, the bank and the speed as they were.

Then the same again, shorter, for Zork II and III. All three pass: 4,451 + 1,597 + 2,868 characters, identical.

The 6502 version matched the reference on its first run. That wasn't luck: a careful read-through before the first
run found six bugs, and having to explain every line to a reference is what made the read-through careful:

- the short form read its operand into the slot of the *previous* instruction's operand count;
- `output_stream` was in the VAR table at 13 instead of 19;
- the second Z-character of a word took the wrong bits;
- the random generator's three shifts were mixed up (the 11-instruction version is subtle);
- word wrap could call itself forever (a new line → print the waiting word → it doesn't fit → a new line...);
- VERIFY summed the *current* dynamic memory, which changes as you play, instead of the original.

The one failure in the first run was in the test itself: this release of Zork I spells the command `$verify`.

`build/tools/zref third_party/zork/zork1.z3` plays in the terminal (`make zref` builds it). `--script file`
types commands from a file, which is handy for a new test.

## 5. Playing

In the lab bench (Zork is on its card, old cards too):

```text
RUN "ZORK"
THE MIRAGE 64 Z-MACHINE
  1  ZORK I: THE GREAT UNDERGROUND EMPIRE
  2  ZORK II: THE WIZARD OF FROBOZZ
  3  ZORK III: THE DUNGEON MASTER
WHICH ONE (1-3, Q: QUIT)? 1
```

Loading takes ~1.4 s of Mirage time (87 KB through the SD card driver). After that a move takes well under 0.1 s of
Mirage time. The lab bench simulates ~6 million of the 25 million clocks a second, so that's under half a second
of real time per move.
`quit` (then `y`) goes back to BASIC; `save` and `restore` use the SD card.

Some things to try: `open mailbox`, `read leaflet`, `north`, `east`, `open window`, `enter`, `take lamp`... and don't
go into the dark without it.

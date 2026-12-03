# Lesson 8 — Storage: an SD Card, FAT32, and a DOS

**Goal of this phase:** give the Mirage 64 its "hard drive": an SD card that every program, game and tool will live on,
in a format every PC reads, so files move freely between the Mirage 64, the lab bench and your PC.

✅ **Milestone:** `SAVE "HI"`, reset, `LOAD "HI"`, `RUN`. Plus folders, text listings, machine code, autostart, an SD card
panel in the lab bench and the `m64` tool on the PC. `make test-sd` runs it all on two kinds of card and checks each card
afterwards.

![DIR on the Mirage 64](img/phase-08-dir.png)

---

## 1. Four layers

```text
 BASIC:     LOAD  SAVE  RUN "X"  DIR  CD  MKDIR  DEL  REN          sw/basic/mirage_dos.s
 kernel:    K_OPEN K_READ K_WRITE K_CLOSE K_LOAD K_SAVE K_DIROPEN    sw/rom/dos.s     the "DOS"
            K_DIRNEXT K_CHDIR K_MKDIR K_DELETE K_RENAME K_VLOAD        (FAT32)
 driver:    sd_init  sd_read  sd_write   (512-byte blocks)          sw/rom/sd.s
 hardware:  the SPI controller at $D500 -> 4 wires -> the SD card  rtl/io/spi.v
```

Each layer only knows the one below. The DOS asks for *block 4711*; the driver turns that into SD card commands; the SPI
chip turns bytes into pulses on wires. Any program can call the DOS through the kernel's **jump table** (fixed addresses
in `mirage64.inc`), exactly like C64 programs call the KERNAL. Your future tools, games and the Zork interpreter will all
use it.

## 2. The hardware: SPI

SPI is four wires: a clock (**SCK**) driven by the computer, data out (**MOSI**), data in (**MISO**) and a chip select
(**CS**). Every clock pulse moves one bit *each way at once*, so 8 pulses swap a byte. Almost every homebrew computer talks
to SD cards like this, because it's so simple:

| | |
|---|---|
| `$D500` DATA | write a byte: it's sent, and one comes back at the same time; read: the byte received |
| `$D501` CTRL | bit 0: select the card; bit 1: slow clock (~393 kHz, for starting a card up) |
| `$D501` STATUS | bit 7: busy; bit 6: **no card** (the socket's card-detect switch) |

At full speed (12.6 MHz) a byte takes 16 master clocks, 2 CPU cycles at power-on speed, so the 6502 barely ever waits.

On the schematic, the dashed "SD CARD" box from Phase 6b is now a real chip, wired to its socket:

![The SPI chip on the schematic](img/phase-08-schematic.png)

**A speed lesson along the way:** the first version of the SPI chip slowed the whole simulation down by ~15%. Its clock
divider counted on *every* clock, even when idle, and Verilator evaluates every flip-flop block on every clock. Making the
block do nothing unless a transfer is running brought it down to ~7%. Same hardware, but idle logic should stay idle.

## 3. The SD card protocol (the driver)

An SD card wakes up in its own native mode and must be talked into SPI mode, in a fixed ritual:

1. 74+ clock pulses with CS high (it wakes up), at under 400 kHz
2. **CMD0**: "go idle", which also selects SPI mode; the card answers `$01`
3. **CMD8**: "can you do 3.3 V?"; a modern card echoes the check pattern
4. **CMD55 + ACMD41**, again and again, until the card says `$00` "ready" (a real card can take up to a second)
5. **CMD58**: its CCS bit says **SDHC** (blocks are numbered) or old **SDSC** (byte addresses: block × 512)
6. full speed

Then **CMD17** reads a block (wait for the `$FE` token, 512 bytes, 2 CRC bytes) and **CMD24** writes one (the card
answers `$05` "accepted", then is busy while it programs its flash).

The lab bench's virtual card speaks exactly this protocol on the pins, so the same driver will work on a real card.

## 4. FAT32 (the DOS)

FAT32 is what every SD card from a shop is formatted with, and what Windows, macOS, Linux and our PC tools read:

- The card is cut into **clusters** (a few 512-byte blocks).
- The **FAT** is a table with one 32-bit entry per cluster: 0 = free, else *the next cluster of the same file*, or
  "last one". **A file is a chain of clusters**, followed through the FAT.
- A **directory** is a file of 32-byte entries: an 8.3 name, attributes, the first cluster, the size.
- The **boot block** says where everything is; the **FSInfo** block remembers how much is free.
- PC-formatted cards have a **partition table** (MBR) first; ours does too, and cards without one work as well.

Our DOS (`sw/rom/dos.s`, ~4 KB of 6502) does all of it: mounting, following and building chains, two copies of the FAT,
folders, `.`/`..`, paths like `GAMES/PACMAN.PRG`, 8.3 names, keeping FSInfo correct. It **mounts the card again before
every operation**, so swapping cards, or the PC changing the card, is always safe. Its RAM: two 512-byte buffers and its
variables at `$9B00-$9FFF`, which is why BASIC now says **38655 BYTES FREE** (the C64 said 38911).

### Bugs worth remembering

- **Shared scratch variables.** The FAT routine used the same temporary variable as its callers, which kept "the next
  cluster" in it. `DEL` then followed a FAT *block number* instead of a cluster and wandered off into the card. In
  assembly every routine's scratch space is a contract; the fix gave the FAT routine its own.
- **Error codes in X.** The error path saved the code in X and then called a helper that uses X. The rule: don't park
  data in a register across a call.

## 5. BASIC

| | |
|---|---|
| `LOAD "NAME"` | `NAME.PRG` (a BASIC program, tokenized), else `NAME.BAS` (a text listing: BASIC reads it line by line from the card, as if typed) |
| `LOAD "X.PRG"` | machine code goes to its own address: `LOADED $C000-$C03A`, start it with `SYS` |
| `LOAD "FILE",ADDR` | to ADDR: raw for data files, so assets from anywhere work |
| `RUN "NAME"` | load and start: `RUN` for BASIC, a jump for machine code |
| `SAVE "NAME"` | the program, tokenized: `NAME.PRG` |
| `SAVE "NAME.BAS"` | the program as a **text listing**, readable and editable on a PC |
| `SAVE "NAME",START,END` | memory as a `.PRG` (for machine code and data) |
| `DIR`, `CD "GAMES"`, `CD ".."`, `CD` (to `/`), `MKDIR`, `DEL`, `REN "OLD","NEW"` | |

Errors are real BASIC errors: `?FILE NOT FOUND ERROR IN  10`.

**How a `.BAS` file loads:** the kernel's line editor gets its input *from the file* instead of the keyboard (the C64 had
this as `OPEN`/`CMD`). BASIC can't tell the difference: it reads lines and stores them. `SAVE "X.BAS"` is the mirror
image: the output goes into the file while BASIC's own `LIST` runs. The trick to know when `LIST` is done: it ends by
printing `READY.` through a jump vector (`GOSTROUT`), which we briefly point at our "close the file" code.

**Autostart:** with a `BOOT.PRG` or `BOOT.BAS` on the card, the Mirage 64 "types" `RUN"BOOT"` at power-on, like a cartridge.

## 6. The lab bench and the PC

**Tools > SD card** shows the card from the PC side. Browse folders, **Add from PC**, **Save to PC**, **Run** (types
`RUN "PATH"` for you), **Delete**, **New folder**, **Eject/Insert**, **New card**. Its changes wait until the Mirage 64
isn't using the card (no file open, the SPI wires quiet for ~10 ms), so the two never write at the same time.

![Tools > SD card](img/phase-08-sd-panel.png)

The lab bench's card is `~/.local/share/mirage64/sdcard.img` (Windows: `%APPDATA%\mirage64`), made on the first run with
the examples in `/EXAMPLES`. `--sd FILE` uses another image, `--no-sd` leaves the socket empty. A 64 MB image takes ~1 MB
on disk (a *sparse* file: unwritten blocks cost nothing). In the browser, the card lives in the page's memory (keeping it
across visits comes later).

**`m64`**, the PC-side tool (`make m64` -> `build/tools/m64`), works on card images:

```sh
m64 img new   card.img [MB [CLUSTER_KB]]
m64 img ls    card.img [DIR]
m64 img put   card.img pacman.prg GAMES/
m64 img get   card.img GAMES/PACMAN.PRG
m64 img mkdir / rm / ren / check
```

In Phase 8b it learns to talk to a *running* Mirage 64 (simulated or real) over the serial cable: Mirage Link.

## 7. Testing: `make test-sd`

The real ROM, through the real SPI pins, on two cards, **64 MB with 512-byte clusters** (many clusters: chains cross FAT
blocks, a directory grows past its first block) and **2100 MB with 32 KB clusters** (like a PC-formatted card):

```text
  ok    DIR lists the PC's files, sizes, the directory, free space
  ok    LOAD "HELLO" (no .PRG: the .BAS listing) and RUN it
  ok    RUN "HELLO_MC.PRG": loaded at $C000 and started
  ok    SAVE "HI": HI.PRG, tokenized, loads at $0401
  ok    SAVE "HI.BAS": the listing == hello.bas, byte for byte
  ok    NEW, LOAD "HI" (the .PRG): LIST shows it back
  ok    SAVE "GAMES/BIG",4096,34816: 30 KB, read on the PC side byte for byte
  ok    LOAD it back into cleared memory: identical (LOADED $1000-$8800)
  ok    a PC-written data file, LOAD "GAMES/DATA.BIN",49152: raw, byte for byte
  ok    MKDIR, CD, 20 files saved in it (a directory longer than one block)
  ok    DEL of a full directory: ?DIRECTORY NOT EMPTY ERROR
  ok    DEL the 20 files, then the empty directory
  ok    REN "HI.BAS","HELLO2.BAS"
  ok    LOAD "NOPE": ?FILE NOT FOUND ERROR   (+ FILE EXISTS, BAD FILE NAME, ... IN 10)
  ok    eject the card: DIR -> ?NO CARD ERROR / insert it again: DIR works
  ok    BOOT.BAS on the card: power on -> RUN"BOOT" -> it runs
  ok    the card is consistent afterwards (FAT chains, FAT copies, FSInfo)
PASS
```

Every card is checked afterwards by the PC-side FAT32 code (like `fsck`): every chain matches its file's size, no cluster
is used twice, none is lost, both FAT copies agree, FSInfo's free count is right.

## 8. Try it

```basic
DIR
CD "EXAMPLES"
RUN "GUESS"
CD ".."
10 PRINT "MY FIRST SAVED PROGRAM"
SAVE "MINE"
NEW
LOAD "MINE"
RUN
SAVE "MINE.BAS"
```

Then in **Tools > SD card**: find `MINE.BAS`, **Save to PC**, open it in a text editor.

**Next:** Phase 8b, **Mirage Link**: `m64 put/get/run` to a running Mirage 64 over the serial cable, simulated or real.

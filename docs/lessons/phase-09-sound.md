# Lesson 9 — Sound: a SID-compatible chip, a timer, and C64 music

**Goal of this phase:** give the Mirage 64 a voice: a real sound chip in Verilog, compatible with the Commodore 64's
famous SID, so the C64's music players (and the High Voltage SID Collection's 50,000+ tunes) run on it unchanged.

✅ **Milestone:** `RUN "SIDPLAY"`, `MUSIC/DEMO`: an original tune plays, on three voices, at exactly the C64's pitch and
tempo. `make test-sound` measures it at the audio pins: 440.03 Hz for an A, envelope times within 0.1 ms of the real
chip's, a bar of the tune in exactly 1915 ms.

![SIDPLAY](img/phase-09-sidplay.png)

---

## 1. The chip (`rtl/audio/`)

Same registers as the SID, same address (`$D400` = 54272):

```text
 voice 1..3:  oscillator (24-bit) -> waveform -> x envelope (ADSR)      sid_voice.v, sid_env.v
 then:        filter (low / band / high-pass, resonance) -> volume         sid.v
 then:        the C64's output stage (16 kHz low-pass, 16 Hz high-pass)
 out:         16-bit samples, 48,000 per second, on the audio pins
```

**The oscillator** is a 24-bit counter. On every SID clock (~1 MHz) the FREQUENCY register is added to it, so it climbs
to `$FFFFFF` and wraps, once per period of the note:

```text
note = FREQ x 985,248 / 16,777,216       (FREQ 7493 -> 440 Hz, an A)
```

**Every waveform is read straight off that counter**, which is why the SID was so cheap to make:

| | |
|---|---|
| sawtooth | the top 12 bits, as they are |
| triangle | the same, folded: when the top bit is 1, the rest is inverted |
| pulse | all 1s while the top 12 bits are ≥ the PULSE WIDTH register |
| noise | a 23-bit shift register, stepped whenever bit 19 rises |

Ring modulation swaps the triangle's fold bit for "my top bit XOR the previous voice's" (bell sounds); hard sync
restarts a voice whenever the previous one wraps.

**The envelope** (ADSR: attack, decay, sustain, release) counts clocks between steps, with the real chip's table of
15-bit periods (9, 32, 63 ... 31,251) and its quirks: decay and release slow down at low levels (an approximate
exponential fade), the counter only checks for *equality* (the famous "ADSR bug" that sometimes delays a note), and the
level sticks at 0 until the next attack. Famous tunes depend on those quirks, so they're kept.

**The filter** is the one truly *analog* part of the SID: op-amps and capacitors, and every 6581 sounds a little
different. Ours is the classic digital "state variable" filter, two integrators feeding back:

```text
hp = bp / Q - lp - in;      bp = bp - w0 * hp;      lp = lp - w0 * bp
```

`w0` comes from the cutoff register: a straight line on the 8580, an S-shaped curve (220 Hz ... 16 kHz) on the 6581,
our approximation of a typical chip. `$D41D` (a Mirage 64 extra) picks the model; SIDPLAY sets it from the file.

**Samples from the volume register.** Many C64 tunes play drums and speech by rapidly rewriting the 4-bit VOLUME
register: on the 6581 the mixer has a large DC offset, so each write makes a click of that size. We have the offset too
(on the 8580 model it's tiny, so those samples are nearly silent, as on the real chips).

**Out:** the chip makes a value on every SID clock; a small "box filter" averages each ~20.5 of them into one of 48,000
samples per second, the rate HDMI audio uses. On the Primer 25K the board wrapper sends them over HDMI with the picture;
your monitor's audio jack (or an HDMI audio extractor) takes it from there.

### The C64 clock

A PAL C64 runs at **985,248 Hz**; 25.175 MHz isn't a whole multiple of it (25.552). Dividing by 25 would make every note
a third of a semitone sharp. So `clock_gen` counts periods of 25 or 26 master clocks, choosing by adding up the
fraction: on average exactly 985,248 ticks per second, each at most one master clock (40 ns) early or late.
`BANK` bit 7 switches to NTSC (1,022,727 Hz).

## 2. The timer (`$DC00`) and BANK (`$D604`)

C64 music needs a steady beat: a tune's PLAY routine runs 50 times a second. On the C64 that beat comes from **timer A
of the CIA at `$DC00`**, and ours has the same registers: tunes that set their own speed by programming it work
unchanged. (Its interrupt output reaches the CPU in Phase 10; until then programs poll its flag.)

**A lesson in clearing flags.** The first version lost two beats per bar of music. Reading the flag register (ICR)
clears it, but our motherboard commits that clear one CPU cycle *after* the read (Phase 4's protection against the
6502's dummy reads). If the timer ran out in between, the clear wiped out a beat the CPU had never seen. Now a read only
clears a flag it actually *returned*. (The real CIA has this bug, and C64 programmers learned to work around it.)

**BANK** (`$D604`, like the C64's `$01`) switches the BASIC ROM (bit 0) or the kernel ROM (bit 1) off, so RAM answers
there instead. Tunes that live at `$A000` or `$E000` need it, and so will Zork.

![The sound chip and the timer on the schematic](img/phase-09-schematic.png)

## 3. SIDPLAY (`sw/apps/sidplay.s`)

```basic
RUN "SIDPLAY"
SID FILE? MUSIC/DEMO
```

1. Reads the `.sid` header (title, author, load address, INIT, PLAY, songs, speed, clock, model).
2. Loads the tune's code where it belongs, through the DOS.
3. Programs the timer (50.12 beats a second: a PAL frame is 19,656 C64 clocks, or the CIA default, or what the tune
   sets), the chip's model and clock.
4. Calls INIT, then PLAY on every beat. **N/P** next/previous song, **Q** quits.

Two things make a C64 tune feel at home:

- **Zero page:** tunes use it freely, and so does our kernel (`$E0-$FF`). Around every call the kernel's part is
  swapped with the tune's own copy.
- **ROMs:** during its calls, the ROMs it lives under are switched off (BANK).

Expected to play: the large majority of PSID tunes. Not yet: RSID tunes (they need a whole C64: raster interrupts, the
rest of the CIA), tunes without a PLAY routine (they install an interrupt: they play since Phase 10a), tunes that overlap our DOS's memory
(`$9B00-$9FFF`) or the I/O page. Download the [High Voltage SID Collection](https://www.hvsc.c64.org/) yourself (it
isn't ours to include), then `m64 put Commando.sid MUSIC/` and play.

**The demo tune** (`sw/music/demo.s` -> `build/music/demo.sid`, on the lab bench's card as `MUSIC/DEMO.SID`) is an
original piece built straight into the `.sid` format: a pulse-wave lead with its width sweeping, a sawtooth bass through
the resonant low-pass filter (cutoff sweeping), drums on voice 3 (the kick is a triangle sliding down in pitch; snare and
hi-hat are noise).

## 4. Hearing it in the lab bench

The chip makes 48,000 samples per *simulated* second. The lab bench simulates at about a third of real speed, so per real
second only ~16,000 arrive. Played as they come, the music would sound like a slow tape, 1.5 octaves down. The lab
bench's speaker (`sim/common/audio_out.cpp`) does two better things:

| | |
|---|---|
| **Live** | the sound is cut into overlapping 21 ms pieces spread out over real time, each played at its true speed: **notes keep their pitch**, the music plays slower, as slow as the simulation. The next piece is taken where it best lines up with the last one (WSOLA, "waveform similarity overlap-add"), so the joins don't click. On a PC fast enough to simulate in real time, it plays the samples as they are. |
| **Exact** | **Tools > Sound chip > Record**, then **Play recording** (true speed) or **Save WAV**. Or headless: `mirage64 --wav out.wav --seconds 30 --type 'RUN"SIDPLAY"\nMUSIC/DEMO\n'`: as fast as the PC can, exactly what the FPGA will send to HDMI. |

![Tools > Sound chip](img/phase-09-sound-panel.png)

**Tools > Sound chip** shows each voice's note (with its name), frequency, waveform, pulse width, ADSR and envelope
level, the filter, the timer, and an oscilloscope of the audio pins.

## 5. A lesson in simulation speed

The first working version made the whole simulation **22% slower**. The SID only does something on its ~1 MHz ticks,
but Verilator runs every `always @(posedge clk)` block on every 25 MHz clock. Two things it does there cost time:

1. **Plain wires are recalculated on every clock.** Eight wide multipliers written as `assign` ran 25 million times a
   simulated second instead of one million. Fix: do the arithmetic inside the blocks that only act on a tick.
2. **Shadow copies.** If a block *reads* a register after a `<=` to it (in the order the code is written), Verilator
   keeps a copy of the old value, and copies it out and back on every clock. A `reset` branch written first counts as
   such a write. Fix: **read first, write last, reset at the end** (the last `<=` wins, so it's the same hardware). For
   the filter pipeline, a neat trick: write the stages last-first, so each reads its predecessor's result before it's
   overwritten.

Measured on the model alone: 22% -> 12% for all of Phase 9 (the sound chip ~8%, the timer ~3%). Every rule here changes
only how the Verilog is *written*, never what it builds: the tests passed unchanged through every step.

## 6. Testing: `make test-sound`

```text
Sound chip ($D400 = 54272)
  ok    48,000 samples per second (2400 in 50 ms)
  ok    FREQ 7493, sawtooth: 440.03 Hz (an A: 440)
  ok    triangle: 440.02 Hz, symmetric (0.50 above the middle)
  ok    pulse, width $400: 74% / 26% (25%)
  ok    noise through the low-pass: cutoff 64 -> RMS 675, cutoff 2047 -> 2993
Envelopes (voice 3, read back at ENV3 = 54300)
  ok    attack 8: 1 -> 255 in 101.0 ms (the SID: 254 x 392 clocks = 101.06)
  ok    release 6: 255 -> 0 in 204.6 ms (the SID: ~205; datasheet: 204)
Volume and samples
  ok    volume clicks: 6581 RMS 3556, 8580 RMS 164 (much quieter, like the real chips)
The C64 clock / Timer / ROMs off
  ok    NTSC (BANK bit 7): FREQ 7493 = 456.76 Hz (expected 456.77)
  ok    one-shot, latch 9852: ran out after 10.0 ms (10.0)
  ok    $A000 with BASIC off: 123 (the RAM under it)
SIDPLAY + build/music/demo.sid
  ok    RUN "SIDPLAY", MUSIC/DEMO: title, author, loaded at $1000
  ok    PLAY 50 times a second: a bar lasts 1915 ms (96 calls = 1915)
  ok    Q: silence, back to BASIC
PASS
```

## 7. Try it

```text
make run
RUN "SIDPLAY"
MUSIC/DEMO
```

Then **Tools > Sound chip**: watch the voices; **Record** a few seconds, **Play recording** to hear it at true speed.
Or from BASIC:

```basic
POKE 54296,15:POKE 54277,9:POKE 54278,0
POKE 54272,69:POKE 54273,29:POKE 54276,33
```

(volume 15, attack 0 / decay 9, an A at 440 Hz, sawtooth + GATE: a plucked note.)

**Next:** Phase 10: interrupts (the timer's IRQ, raster interrupts), sprites and tiles, gamepads, banked RAM.

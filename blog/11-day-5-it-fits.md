---
title: "Day 5, late morning: It fits"
series: "How I Used Claude to Build a Retro 64K Computer"
date: 2026-12-05
chapter: 11
phases: "11.5: making the whole machine fit"
summary: "From 'doesn't fit' to under half the chip in one morning: a multiplier written out by hand, sprites and colors moved into memory blocks, and tools that had to be talked out of making copies."
cover: images/11-making-it-fit.png
---

# Day 5, late morning: It fits

*With BASIC running on the real board, it was back to last night's problem: the complete Mirage 64, with its video
chip, 64 sprites and sound, didn't fit the FPGA. By 11:31 am it took 45% of the chip, and ran at 36.7 MHz where it
needs 25.2.*

![The logic used by the whole Mirage 64, step by step: 23,224, 18,881, 21,627, then 10,405 LUTs, against the chip's 23,040](images/11-making-it-fit.png)

*Each bar is the complete machine synthesized for the Tang Primer 25K. The third bar went up because the tools
can't use this chip's small built-in memories (LUT RAM), so those had to become ordinary logic.*

## One multiplier, 8,000 cells

Last night the sound chip had already been rewritten to use one shared multiplier instead of a dozen. It was still
the biggest chip on the board. So this morning Claude took it apart: it synthesized the sound chip on its own, then
again with the multiplier replaced by plain wires. The difference was the multiplier, and it was enormous: about
4,800 LUTs plus 3,400 multiplexers, for one 37 x 17-bit multiplication. A multiplier that size, done the school way,
should be a few hundred adders.

So Claude wrote it the school way. In binary, multiplying by a number means adding up shifted copies of the other
number, one for each 1-bit. That's 17 copies at most. The FPGA has fast "carry chains" built in for exactly that kind
of addition.

The first version was small but slow: 17 additions in a row took longer than one clock, and place and route measured
18.5 MHz where we need 25.2. The textbook fix is a tree (add in pairs, then the pairs, and so on), but the moment it
was written as a tree, the synthesis tool recognized it as "a multiplication" and rebuilt its own big version. The
version that worked: **three short chains side by side**, then their sums. 34.8 MHz, and a fraction of the size.

As yesterday, the rule was that the sound must not change at all. The test that proves it puts the original SID
(the one with a dozen multipliers) next to the new one, feeds both four seconds of random register writes, and
compares every sample: 192,000 out of 192,000 identical.

## Moving things into memory blocks

The rest was about memory. The FPGA has 56 blocks of RAM, and anything that doesn't go into one becomes logic.

- **The sprites.** Each of the 64 sprites has 8 bytes of settings: position, size, colors, which image. Those 4,096
  bits had been built as individual flip-flops, plus a huge selector to read any of them. Claude moved them into two
  memory blocks. The catch: a memory block has one read port, and both the CPU and the sprite renderer want to read.
  So they share it, and if the CPU reads in the same clock the renderer wanted to, the renderer simply waits one
  clock, which costs nothing anyone can see.
- **The palette.** The 256 colors were two memories (green and blue in one, red in the other), so two blocks. Merged
  into one, they still took two, and the reason was a nice detail: a memory block can write its data in two separate
  9-bit "lanes", and red was sitting across the border between them. Moving red up by one bit put each part in its
  own lane: one block.
- **Copies nobody needed.** The font took four blocks where two should do. In Verilog, if the CPU reads an address
  in the same clock it writes it, it must get the *old* value. These memory blocks can't do that, so the tools quietly
  built a second copy of the font just for that case. The CPU never uses the result of a read during its own write,
  so a one-word marker (`no_rw_check`) told the tools not to bother.

Every change went through the tests that touch it: the pixel-exact video test, the interrupt test with its bouncing
sprites, MIRAGE PATROL playing itself, the gamepads, the schematic. All passed.

## The number

```text
LUT4:    10,405 / 23,040   45%
BSRAM:       55 / 56       98%
Max frequency after routing: 36.7 MHz   (needs 25.2)
```

That's the whole computer: the 6502, the video chip with both layers and all 64 sprites, the SID, the keyboard
controller, the gamepads, the SD card, the timer, the serial port. More than half the chip is still free for what the
real board needs next: the SDRAM controller, the HDMI encoder, the USB keyboard. Memory blocks are the tight
resource now, but the video memory and banked RAM are about to move out to the SDRAM module anyway.

And to answer my own question from this morning: no, we don't need a bigger FPGA, or Gowin's IDE.

## Next time

The SDRAM controller: the video memory and the 2 MB of banked RAM move to the SDRAM module, tested against a
simulated copy of the exact chip that's on its way.

Deep dive: the multiplier at [`rtl/audio/sid.v`](../rtl/audio/sid.v) (`mul_sa`), the sprite attributes at
[`rtl/video/sprites.v`](../rtl/video/sprites.v), and the roadmap's [Phase 11.5](../ROADMAP.md).

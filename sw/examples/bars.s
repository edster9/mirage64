; ============================================================================
; Mirage 64 — raster bars: interrupts you can see (sw/examples/bars.s)
; ============================================================================
; Built by `make examples` into build/examples/bars.prg (at $C000). On the lab
; bench's SD card as BARS.PRG:
;
;     RUN "BARS"        three colored bars swing up and down behind the text,
;                       while BASIC goes on as usual: type, LIST, RUN programs
;     RUN "BARS"        again: off
;
; How: the video chip interrupts the CPU just before each scanline of a
; 256-line band, and the handler changes the background color (one entry of the
; palette) for that line. The video chip itself knows nothing about bars: it
; only draws the line in whatever color the palette holds at that moment. On
; the C64 this trick ("raster bars") is as old as the machine.
;
; Two interrupts, one handler (the CPU can't tell who asked: the handler looks
; at the video chip's ISR):
;   RASTER  before each line of the band: that line's color, then "next line"
;   VSYNC   the picture is finished: move the bars, redraw the color table
;
; Timing matters. The request comes as the line before ends; then 160 pixels
; of blanking. From the request to the color change takes ~115 CPU cycles (the
; CPU finishes its instruction, pushes, the kernel's entry, our checks), the
; whole handler ~200. At 25.2 MHz (SPEED 3: a CPU cycle per pixel) the change
; lands inside the blanking: clean edges. Try POKE 54785,2 (12.6 MHz, 2 pixels
; per cycle): it lands ~70 pixels into the line, and the edges shake by the
; length of the instruction the CPU was in the middle of. At 3.15 MHz a line is
; only 100 cycles: the handler can't keep up at all.
;
; Port 0 of the video chip belongs to the bars while they run (the kernel's
; screen output uses port 1, so printing is fine).
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"

BAND_TOP = 112                  ; the band: scanlines 112..367 (256 of them)
COL_LO   = $CE00                ; this frame's color for each line of the band:
COL_HI   = $CF00                ;   palette low byte (GGGGBBBB) and high byte (RRRR)

; Variables: OUTSIDE the program's file. RUN "BARS" (to switch off) loads the
; file again while the interrupts are still running: the code is rewritten with
; the same bytes (harmless), but variables in the file would be reset to 0.
old_cinv  = $CD00               ; (2) the handler before us: we chain to it
old_speed = $CD02
pal_addr  = $CD03               ; our palette entry x 2
bg_lo     = $CD04               ; the background color, as it was
bg_hi     = $CD05
cur       = $CD06               ; the band's line being colored next (0..255)
after     = $CD07               ; 1 = the next interrupt is for the line after the band
phase     = $CD08               ; the swing, one step per picture (64 = a whole swing)
tmp       = $CD09
count     = $CD0A
line      = $CD0B

.segment "LOADADDR"
        .word start

.segment "CODE"
start:  lda CINV                ; already on? then off
        cmp #<bars_irq
        bne on
        lda CINV+1
        cmp #>bars_irq
        beq off

on:     sei                     ; (no interrupt while the vector is half-written)
        lda CINV                ; remember the handler before us: we chain to it
        sta old_cinv
        lda CINV+1
        sta old_cinv+1
        lda #<bars_irq
        sta CINV
        lda #>bars_irq
        sta CINV+1
        lda SCR_COLOR           ; the background's palette entry: SCR_COLOR's high nibble
        lsr
        lsr
        lsr
        lsr
        asl                     ; x 2 bytes per entry
        sta pal_addr
        jsr pal_point
        lda VID_DATA            ; its color now (to put back, and between the bars)
        sta bg_lo
        lda VID_DATA
        sta bg_hi
        lda SPEED               ; full speed (see above)
        sta old_speed
        lda #3
        sta SPEED
        jsr draw                ; this frame's table
        lda #0
        sta cur
        sta after
        jsr set_line            ; the first interrupt: line BAND_TOP
        lda #VI_RASTER | VI_VSYNC
        sta VID_ISR             ; (forget old requests)
        sta VID_IEN             ; on
        cli
        rts

off:    sei
        lda #0
        sta VID_IEN
        lda old_cinv
        sta CINV
        lda old_cinv+1
        sta CINV+1
        lda old_speed
        sta SPEED
        jsr pal_point           ; the background color as it was
        lda bg_lo
        sta VID_DATA
        lda bg_hi
        sta VID_DATA
        cli
        rts

; ---- The interrupt handler ---------------------------------------------------
; The kernel has saved A, X, Y. We may use them freely.
bars_irq:
        lda VID_ISR
        and #VI_RASTER
        beq @vsync
        sta VID_ISR             ; acknowledge: write the 1 back (else: interrupted forever)
        jsr raster
@vsync: lda VID_ISR
        and #VI_VSYNC
        beq @done
        sta VID_ISR
        jsr frame
@done:  jmp (old_cinv)          ; let the handler before us look too (at power-on: IRQ_RETURN)

; Just before line BAND_TOP + cur: give it its color, then ask for the next line.
raster: jsr pal_point
        ldx cur
        lda after
        bne @below              ; the line after the band: the plain background again
        lda COL_LO,x
        sta VID_DATA
        lda COL_HI,x
        sta VID_DATA
        inc cur
        bne set_line
        inc after               ; (all 256 done)
        bne set_line
@below: lda bg_lo
        sta VID_DATA
        lda bg_hi
        sta VID_DATA
        lda #0                  ; next: the top of the band, in the next picture
        sta after               ; (cur is 0 again already)

; The raster line to interrupt on: BAND_TOP + cur (+ 256 after the band). 9 bits:
; bits 7..0 in VID_RASTER, bit 8 in bit 7 of VID_RASTER_HI (as on the C64).
set_line:
        lda cur
        clc
        adc #BAND_TOP
        sta VID_RASTER
        lda #0
        adc after               ; the carry, or "after the band": bit 8
        lsr                     ; -> C
        ror                     ; -> bit 7
        sta VID_RASTER_HI
        rts

; Point port 0 at our palette entry (video address $1F000 + 2 x index, step 1).
pal_point:
        lda pal_addr
        sta VID_ADDR_L
        lda #>(VRAM_PALETTE & $FFFF)
        sta VID_ADDR_M
        lda #VID_INCR_1 | ^VRAM_PALETTE
        sta VID_ADDR_H
        rts

; The picture is finished (45 lines of blanking follow): move the bars on.
frame:  inc phase
        ; fall through: draw

; The color table for the next picture: background, then three bars, each at
; its own point of the same swing (a sine), so they chase each other.
draw:   ldx #0
@bg:    lda bg_lo
        sta COL_LO,x
        lda bg_hi
        sta COL_HI,x
        inx
        bne @bg
        ldy #2                  ; bars 2, 1, 0 (0 is drawn last: in front)
@bar:   tya                     ; its place in the swing: phase + bar x 6
        asl
        sta tmp
        asl
        adc tmp
        adc phase
        and #63
        tax
        lda sine,x              ; its top line in the band (0..240)
        tax
        tya                     ; its colors: bar x 16
        asl
        asl
        asl
        asl
        sta tmp
        lda #16
        sta count
@line:  stx line
        ldx tmp
        lda bar_lo,x
        pha
        lda bar_hi,x
        ldx line
        sta COL_HI,x
        pla
        sta COL_LO,x
        inc tmp
        inx
        dec count
        bne @line
        dey
        bpl @bar
        rts

; ---- Data ------------------------------------------------------------------
; The swing: 120 + 120 x sin(i x 360 / 64), the top line of a bar in the band
sine:
        .byte $78, $84, $8F, $9B, $A6, $B0, $BA, $C4, $CC, $D4, $DB, $E1, $E6, $EA, $ED, $EF
        .byte $F0, $EF, $ED, $EA, $E6, $E1, $DB, $D4, $CC, $C4, $BA, $B0, $A6, $9B, $8F, $84
        .byte $78, $6C, $61, $55, $4A, $40, $36, $2C, $24, $1C, $15, $0F, $0A, $06, $03, $01
        .byte $00, $01, $03, $06, $0A, $0F, $15, $1C, $24, $2C, $36, $40, $4A, $55, $61, $6C

; The bars: orange, yellow, cyan; 16 lines each, dark -> bright -> dark
; (the palette's two bytes: GGGGBBBB, then 0000RRRR)
bar_lo:
        .byte $00, $10, $20, $21, $31, $41, $51, $52, $52, $51, $41, $31, $21, $20, $10, $00
        .byte $10, $30, $41, $61, $81, $A2, $C2, $E2, $E2, $C2, $A2, $81, $61, $41, $30, $10
        .byte $11, $33, $45, $67, $89, $9B, $BD, $DF, $DF, $BD, $9B, $89, $67, $45, $33, $11
bar_hi:
        .byte $01, $03, $05, $07, $09, $0B, $0D, $0F, $0F, $0D, $0B, $09, $07, $05, $03, $01
        .byte $01, $03, $05, $07, $09, $0B, $0D, $0F, $0F, $0D, $0B, $09, $07, $05, $03, $01
        .byte $00, $01, $01, $01, $02, $02, $03, $03, $03, $03, $02, $02, $01, $01, $01, $00

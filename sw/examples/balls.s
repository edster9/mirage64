; ============================================================================
; Mirage 64 — BALLS: hardware sprites (sw/examples/balls.s)
; ============================================================================
; Built by `make examples` into build/examples/balls.prg (at $C000). On the lab
; bench's SD card as BALLS.PRG:
;
;     RUN "BALLS"      32 balls bounce around the screen; half of them in front
;                      of the text, half BEHIND it (between the layers); when
;                      balls touch, the board's LEDs count it
;     RUN "BALLS"      again: off
;
; What it shows (lesson 10c):
;   - 32 SPRITES, 16x16, 4 bits per pixel, all showing the same image (one
;     shaded ball, 128 bytes in video memory), in four colors: the palette
;     offset picks a different set of 16 palette entries for each.
;   - Moving a sprite = writing its X and Y (4 bytes at $1F800 + 8 x n + 2).
;     Nothing is redrawn: the chip draws them where they are, every line.
;   - DEPTH: Z 3 in front of everything; Z 2 between layer 0 and layer 1. The
;     text's background is made transparent, so the Z 2 balls go behind the
;     letters (and in front of the BACKDROP color, the blue you see).
;   - COLLISIONS: every ball has collision mask 1. When two balls' pixels touch,
;     the chip raises SPRCOL ($D019 bit 2) as the picture ends; the handler adds
;     one to the LEDs.
;   - SPRITES bit 1: coordinates 320x240, every pixel doubled.
;
; One demo at a time: turn BARS / HILLS off first (they all live at $C000).
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"

NBALLS   = 32
IMAGE    = $12000               ; the ball's image in video memory (32-byte aligned)
MAXX     = 320 - 16
MAXY     = 240 - 16

; Variables: outside the file (RUN "BALLS" again reloads the file while it runs)
VARS     = $CC00
xs_lo    = VARS                 ; (32) X, low byte
xs_hi    = VARS+32              ; (32) X, high byte
ys       = VARS+64              ; (32) Y
dxs      = VARS+96              ; (32) speed across (-3..3)
dys      = VARS+128             ; (32) speed down
old_cinv = VARS+160             ; (2)
old_scr  = VARS+162
seed     = VARS+163
tmp      = VARS+164
pal_save = $CD00                ; (128) palette entries 48..111 as they were

.segment "LOADADDR"
        .word start

.segment "CODE"
start:  lda CINV                ; already on? then off
        cmp #<balls_irq
        bne on
        lda CINV+1
        cmp #>balls_irq
        bne on
        jmp off

; ---- On -----------------------------------------------------------------------------
on:     lda #$60                ; palette entries 48..111 ($1F060, 128 bytes): save, then ours
        jsr pal_point
        ldx #0
@save:  lda VID_DATA
        sta pal_save,x
        inx
        bpl @save
        lda #$60
        jsr pal_point
        ldx #0
@pal:   lda ramps,x
        sta VID_DATA
        inx
        bpl @pal

        lda #<IMAGE             ; the ball's image: 16 x 16 pixels, 4 bits each = 128 bytes
        ldx #>IMAGE
        ldy #VID_INCR_1 | ^IMAGE
        jsr port0
        ldx #0
@img:   lda ball,x
        sta VID_DATA
        inx
        bpl @img

        ; the balls: random places and speeds, colors in turn, every other one behind the text
        lda #$5A
        sta seed
        ldx #0
@init:  jsr random
        sta xs_lo,x
        lda #0
        sta xs_hi,x
        jsr random
        and #127
        clc
        adc #40
        sta ys,x
        jsr speed
        sta dxs,x
        jsr speed
        sta dys,x
        inx
        cpx #NBALLS
        bne @init

        ; their attributes ($1F800 + 8 x n): image, size, colors, depth; X and Y every picture
        lda #<VRAM_SPRITES
        ldx #>VRAM_SPRITES
        ldy #VID_INCR_1 | ^VRAM_SPRITES
        jsr port0
        ldx #0
@attr:  lda #<(IMAGE >> 5)      ; +0, +1: the image (4 bits per pixel)
        sta VID_DATA
        lda #>(IMAGE >> 5)
        sta VID_DATA
        lda #0                  ; +2..+5: X, Y (set below)
        sta VID_DATA
        sta VID_DATA
        sta VID_DATA
        sta VID_DATA
        txa                     ; +6: collision mask 1; Z 3 (front) or 2 (behind the text)
        and #1
        beq @front
        lda #$10 | SZ_MIDDLE
        bne @z
@front: lda #$10 | SZ_FRONT
@z:     sta VID_DATA
        txa                     ; +7: 16 x 16, palette offset 3..6 (our four colors)
        and #3
        clc
        adc #(SS_16 << 6) | (SS_16 << 4) | 3
        sta VID_DATA
        inx
        cpx #NBALLS
        bne @attr
        jsr place

        ; the text in front: white on transparent; behind it the backdrop, blue
        lda SCR_COLOR
        sta old_scr
        lda #$01
        jsr recolor
        lda #6
        sta VID_BACKDROP
        lda #3                  ; sprites on, 320x240
        sta VID_SPRITES

        sei
        lda CINV
        sta old_cinv
        lda CINV+1
        sta old_cinv+1
        lda #<balls_irq
        sta CINV
        lda #>balls_irq
        sta CINV+1
        lda #VI_VSYNC | VI_SPRCOL
        sta VID_ISR
        ora VID_IEN             ; (leave the others as they are)
        sta VID_IEN
        cli
        lda #<hello
        ldx #>hello
        jmp K_PUTS

; ---- Off --------------------------------------------------------------------------
off:    sei
        lda VID_IEN
        and #<~(VI_VSYNC | VI_SPRCOL)
        sta VID_IEN
        lda old_cinv
        sta CINV
        lda old_cinv+1
        sta CINV+1
        cli
        lda #0
        sta VID_SPRITES
        sta VID_BACKDROP
        sta LEDS
        lda #$60
        jsr pal_point
        ldx #0
@pal:   lda pal_save,x
        sta VID_DATA
        inx
        bpl @pal
        lda old_scr
        cmp #$10                ; (if it was transparent: the kernel's)
        bcs @col
        lda #SCR_COLOR_DEFAULT
@col:   jmp recolor

; ---- The interrupt handler: move the balls; count collisions --------------------
balls_irq:
        lda VID_ISR
        and #VI_SPRCOL
        beq @vsync
        sta VID_ISR             ; acknowledge
        inc LEDS                ; balls touched in the picture just finished
@vsync: lda VID_ISR
        and #VI_VSYNC
        beq @done
        sta VID_ISR
        jsr move
        jsr place
@done:  jmp (old_cinv)

; Every ball: one step; at an edge, turn around
move:   ldx #0
@ball:  lda dxs,x               ; X += dx (16 bits: dx is -3..3)
        bmi @left
        clc
        adc xs_lo,x
        sta xs_lo,x
        lda xs_hi,x
        adc #0
        sta xs_hi,x
        jmp @xchk
@left:  clc
        adc xs_lo,x
        sta xs_lo,x
        lda xs_hi,x
        adc #$FF
        sta xs_hi,x
@xchk:  lda xs_hi,x             ; past the left edge (negative)? past the right (> MAXX)?
        bmi @bouncex
        beq @y
        lda xs_lo,x
        cmp #<(MAXX + 1)
        bcc @y
@bouncex:
        lda dxs,x               ; turn around, and step back
        eor #$FF
        clc
        adc #1
        sta dxs,x
        clc
        adc xs_lo,x
        sta xs_lo,x
        lda dxs,x
        bmi @neg
        lda xs_hi,x
        adc #0
        sta xs_hi,x
        jmp @y
@neg:   lda xs_hi,x
        adc #$FF
        sta xs_hi,x
@y:     lda ys,x                ; Y += dy (0..MAXY)
        clc
        adc dys,x
        cmp #MAXY + 1
        bcc @ok                 ; (negative wraps to above MAXY: bounces too)
        lda dys,x
        eor #$FF
        clc
        adc #1
        sta dys,x
        lda ys,x
@ok:    sta ys,x
        inx
        cpx #NBALLS
        bne @ball
        rts

; Every ball's X and Y into its attributes (+2..+5)
place:  ldx #0
@ball:  txa                     ; $1F800 + 8 x n + 2
        asl
        asl
        asl
        ora #2
        sta VID_ADDR_L
        txa
        lsr
        lsr
        lsr
        lsr
        lsr
        ora #>VRAM_SPRITES
        sta VID_ADDR_M
        lda #VID_INCR_1 | ^VRAM_SPRITES
        sta VID_ADDR_H
        lda xs_lo,x
        sta VID_DATA
        lda xs_hi,x
        and #3
        sta VID_DATA
        lda ys,x
        sta VID_DATA
        lda #0
        sta VID_DATA
        inx
        cpx #NBALLS
        bne @ball
        rts

; ---- Little helpers ---------------------------------------------------------------
; Every text cell's colors = A (port 0, the color bytes: $00001, step 2), and SCR_COLOR
recolor:
        sta SCR_COLOR
        pha
        lda #$01
        ldx #$00
        ldy #VID_INCR_2
        jsr port0
        pla
        ldx #16
        ldy #0
@c:     sta VID_DATA
        iny
        bne @c
        dex
        bne @c
        rts

port0:  sta VID_ADDR_L
        stx VID_ADDR_M
        sty VID_ADDR_H
        rts

pal_point:                      ; port 0 to palette byte A ($1F000 + A), step 1
        ldx #>(VRAM_PALETTE & $FFFF)
        ldy #VID_INCR_1 | ^VRAM_PALETTE
        bne port0

random: lda seed                ; a tiny pseudo-random generator (x5 + 17)
        asl
        asl
        clc
        adc seed
        clc
        adc #17
        sta seed
        rts

speed:  jsr random              ; -3..-1 or 1..3
        and #3
        bne @nz
        lda #2
@nz:    sta tmp
        lda seed
        bpl @pos
        lda #0
        sec
        sbc tmp
        rts
@pos:   lda tmp
        rts

; ---- Data -----------------------------------------------------------------------
hello:  .byte "BALLS: 32 SPRITES. RUN ", '"', "BALLS", '"', " AGAIN: OFF", CR, LF, 0

; The ball: 16 x 16 pixels, 4 bits each (1 = the highlight .. 6 = the dark side)
ball:
        .byte $00, $00, $00, $03, $30, $00, $00, $00
        .byte $00, $00, $22, $23, $33, $34, $00, $00
        .byte $00, $02, $22, $22, $23, $34, $40, $00
        .byte $00, $22, $21, $22, $23, $33, $44, $00
        .byte $02, $22, $11, $12, $22, $33, $44, $50
        .byte $02, $21, $11, $11, $22, $33, $44, $50
        .byte $02, $22, $11, $12, $22, $33, $44, $50
        .byte $33, $22, $21, $22, $23, $33, $44, $55
        .byte $33, $22, $22, $22, $23, $34, $44, $55
        .byte $03, $33, $22, $23, $33, $34, $45, $50
        .byte $03, $33, $33, $33, $33, $44, $45, $50
        .byte $04, $43, $33, $33, $44, $44, $55, $50
        .byte $00, $44, $44, $44, $44, $45, $55, $00
        .byte $00, $04, $44, $44, $45, $55, $50, $00
        .byte $00, $00, $55, $55, $55, $55, $00, $00
        .byte $00, $00, $00, $05, $50, $00, $00, $00

; Four colors, 16 palette entries each (48..111): red, green, blue, yellow
ramps:
        .byte $00, $00, $99, $0F, $33, $0E, $22, $0C, $22, $09, $11, $07, $11, $04, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00
        .byte $00, $00, $EA, $09, $C4, $03, $A3, $02, $82, $02, $62, $01, $41, $01, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00
        .byte $00, $00, $BF, $0A, $7E, $04, $6C, $03, $49, $02, $37, $02, $24, $01, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00
        .byte $00, $00, $E8, $0F, $C2, $0E, $A2, $0C, $81, $09, $61, $07, $41, $04, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00

; Test driver for the blitter (sim/test/blit_test.cpp): at $C000, runs the jobs
; listed at $C100 (29 bytes each: the registers $D800-$D81C, but $D816 = GO is
; skipped), as many as $C0FE says, writing GO after each one at once (a GO while
; the last job still runs makes the CPU wait: that is tested too). Then waits
; until the blitter is idle and copies its 29 registers to $C0E0 (reading them back).
.setcpu "6502"
.include "mirage64.inc"
lp = $A0
.segment "LOADADDR"
        .word $C000
.segment "CODE"
        lda #<$C100
        sta lp
        lda #>$C100
        sta lp+1
        ldx $C0FE
@job:   ldy #0
@r:     cpy #22                 ; (not GO)
        beq @s
        lda (lp),y
        sta BLT_DST,y
@s:     iny
        cpy #29
        bne @r
        sta BLT_GO
        clc
        lda lp
        adc #29
        sta lp
        bcc @n
        inc lp+1
@n:     dex
        bne @job
@w:     bit BLT_STATUS
        bmi @w
        ldy #0
@b:     lda BLT_DST,y
        sta $C0E0,y
        iny
        cpy #29
        bne @b
        rts

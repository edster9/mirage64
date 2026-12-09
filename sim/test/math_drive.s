; Test driver for the math unit (sim/test/math_test.cpp): at $C000, runs the list at
; $C100 (7 bytes each: MODE (bit 7: don't write it), A lo/hi, AH lo/hi, B lo/hi;
; $FF ends) and writes
; each RESULT (4 bytes) and STATUS to $4000 + 5 x n. Reads the result right after
; starting: the CPU is made to wait.
.setcpu "6502"
.include "mirage64.inc"
lp = $A0
op = $A2
.segment "LOADADDR"
        .word $C000
.segment "CODE"
        lda #<$C100
        sta lp
        lda #>$C100
        sta lp+1
        lda #<$4000
        sta op
        lda #>$4000
        sta op+1
@next:  ldy #0
        lda (lp),y
        cmp #$FF
        beq @done
        bmi @keep               ; (bit 7: don't write MODE: keep adding to RESULT)
        sta MATH_MODE
@keep:
        iny
        lda (lp),y
        sta MATH_A_LO
        iny
        lda (lp),y
        sta MATH_A_HI
        iny
        lda (lp),y
        sta MATH_AH_LO
        iny
        lda (lp),y
        sta MATH_AH_HI
        iny
        lda (lp),y
        sta MATH_B_LO
        iny
        lda (lp),y
        sta MATH_B_HI           ; go
        lda MATH_R0             ; (too early: the CPU waits)
        ldy #0
        sta (op),y
        lda MATH_R1
        iny
        sta (op),y
        lda MATH_R2
        iny
        sta (op),y
        lda MATH_R3
        iny
        sta (op),y
        lda MATH_STATUS
        iny
        sta (op),y
        clc
        lda lp
        adc #7
        sta lp
        bcc @o
        inc lp+1
@o:     clc
        lda op
        adc #5
        sta op
        bcc @next
        inc op+1
        bne @next
@done:  rts

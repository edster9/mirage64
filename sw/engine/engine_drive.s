; ============================================================================
; Mirage 64 — a test driver for the core engine (sw/engine/engine_drive.s)
; ============================================================================
; At $C000 (SYS 49152): runs the list of engine calls at $C100, 13 bytes each:
;   entry number (0..15: $8000 + 3 x n; $FF ends the list), the value for A,
;   then the 11 bytes of the parameter block ($8030: X0 Y0 X1 Y1 C R).
; Used by sim/test/engine_test.cpp.
; ============================================================================
.setcpu "6502"
lp      = $A0                   ; (2) (zero page free while BASIC runs)

.segment "LOADADDR"
        .word $C000
.segment "CODE"
        lda #<$C100
        sta lp
        lda #>$C100
        sta lp+1
@next:  ldy #0
        lda (lp),y
        cmp #$FF
        beq @done
        sta @t                  ; entry x 3 -> the JSR's address
        asl
        clc
        adc @t
        sta @j+1
        lda #$80
        sta @j+2
        ldy #12
@p:     lda (lp),y
        sta $8030-2,y
        dey
        cpy #1
        bne @p
        lda (lp),y              ; A
@j:     jsr $8000
        clc
        lda lp
        adc #13
        sta lp
        bcc @next
        inc lp+1
        bne @next
@done:  rts
@t:     .byte 0

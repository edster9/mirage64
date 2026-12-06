; ============================================================================
; Mirage 64 — MEMTEST: test the 2 MB of banked RAM (sw/examples/memtest.s)
; ============================================================================
;   RUN "MEMTEST"   (or POKE it to $C000 and SYS 49152)
;
; Writes every byte of banks 1..255 (2 MB, the window $A000-$BFFF) with a value
; unique to its place (bank XOR address low XOR address high), then reads them
; all back. Then again with every value inverted, so each bit of each byte has
; held both a 0 and a 1. Prints "2 MB OK", or the first bank and address that's
; wrong and what it read. Made for the SDRAM module's first test on the real board
; (Phase 11.5): every byte goes through xmem.v and the SDRAM controller.
;
; Runs at 25 MHz; puts the speed, BANK, RAMBANK and the zero page it borrows
; ($02-$07) back as they were, so BASIC carries on afterwards.
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"

ptr  = $02                      ; (2) where in the window
bnk  = $04                      ; the bank
pass = $05                      ; 0 = writing, $80 = checking
want = $06                      ; the value that should be there
inv  = $07                      ; 0 = round 1, $FF = round 2 (values inverted)

.segment "LOADADDR"
        .word start
.segment "CODE"

start:  ldx #5                  ; borrow $02-$07: save them
@save:  lda ptr,x
        pha
        dex
        bpl @save
        lda SPEED
        pha
        lda BANK
        pha
        lda #3                  ; 25 MHz
        sta SPEED
        lda BANK                ; the BASIC ROM off: reads see the banked RAM
        ora #BANK_BASIC_OFF
        sta BANK
        lda #<t_writing
        ldx #>t_writing
        jsr K_PUTS

        lda #0
        sta inv
round_lp:
        lda #0
        sta pass
pass_lp:
        lda #1
        sta bnk
bank_lp:
        lda bnk
        sta RAMBANK
        lda #<BANK_WINDOW
        sta ptr
        lda #>BANK_WINDOW
        sta ptr+1
        ldy #0
byte_lp:
        tya                     ; the value for this place: bank ^ low ^ high
        eor bnk                 ; (ptr's low byte stays 0: Y is the address's low byte)
        eor ptr+1
        eor inv                 ; (round 2: inverted)
        bit pass
        bmi @check
        sta (ptr),y
        jmp @next
@check: sta want
        lda (ptr),y
        cmp want
        bne bad
@next:  iny
        bne byte_lp
        inc ptr+1
        lda ptr+1
        cmp #$C0
        bne byte_lp
        lda bnk                 ; a dot per 16 banks
        and #15
        bne @nodot
        lda #'.'
        jsr K_CHROUT
@nodot: inc bnk
        bne bank_lp
        bit pass
        bmi round_done
        lda #$80                ; now check
        sta pass
        lda #<t_checking
        ldx #>t_checking
        jsr K_PUTS
        jmp pass_lp

round_done:
        lda inv                 ; both rounds done?
        bne ok
        lda #$FF                ; round 2: every value inverted
        sta inv
        lda #<t_round2
        ldx #>t_round2
        jsr K_PUTS
        jmp round_lp

ok:     lda #<t_ok
        ldx #>t_ok
        jsr K_PUTS
        jmp done

bad:    pha                     ; what it read
        lda #<t_bad
        ldx #>t_bad
        jsr K_PUTS
        lda bnk
        jsr K_PRBYTE
        lda #<t_at
        ldx #>t_at
        jsr K_PUTS
        lda ptr+1
        jsr K_PRBYTE
        tya
        jsr K_PRBYTE
        lda #<t_read
        ldx #>t_read
        jsr K_PUTS
        pla
        jsr K_PRBYTE
        lda #<t_want
        ldx #>t_want
        jsr K_PUTS
        lda want
        jsr K_PRBYTE
        jsr K_CRLF

done:   lda #0
        sta RAMBANK
        pla
        sta BANK
        pla
        sta SPEED
        ldx #0
@rest:  pla
        sta ptr,x
        inx
        cpx #6
        bne @rest
        rts

t_writing:  .byte "MEMTEST: 2 MB OF BANKED RAM", CR, LF, "WRITING", 0
t_checking: .byte CR, LF, "CHECKING", 0
t_round2:   .byte CR, LF, "INVERTED: WRITING", 0
t_ok:       .byte CR, LF, "2 MB OK", CR, LF, 0
t_bad:      .byte CR, LF, "WRONG: BANK $", 0
t_at:       .byte " AT $", 0
t_read:     .byte " READ $", 0
t_want:     .byte " INSTEAD OF $", 0

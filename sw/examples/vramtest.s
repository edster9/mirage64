; ============================================================================
; Mirage 64 — VRAMTEST: test the video memory (sw/examples/vramtest.s)
; ============================================================================
;   RUN "VRAMTEST"   (or POKE it to $C000 and SYS 49152)
;
; Writes every byte of the video memory that lives OUTSIDE the video chip
; ($00000-$1DFFF: 120 KB; above it are the font, the palette and the sprite
; attributes, inside the chip) through data port 0, with a value unique to its
; place (address low XOR middle XOR high), then reads them all back. Then again
; with every value inverted. Prints "120 KB OK", or the first address that's
; wrong and what it read.
;
; Made for the board, where the video memory is on the SDRAM module (Phase
; 11.5): every byte goes through the video chip's port, the memory module's
; queues, the SDRAM controller and the chip, and every read makes the CPU wait
; for its byte (video.v's hold).
;
; The text screen lives in this memory too, so the test runs silently (printing
; would write into what it tests), then clears the screen and prints the result.
; Runs at 25 MHz; puts the speed and the zero page it borrows ($02-$07) back.
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"

lo   = $02                      ; the address being tested (bits 7..0)
mid  = $03                      ; ... 15..8
hi   = $04                      ; ... 16
pass = $05                      ; 0 = writing, $80 = checking
want = $06                      ; the value that should be there
inv  = $07                      ; 0 = round 1, $FF = round 2 (values inverted)

.segment "LOADADDR"
        .word start
.segment "CODE"

start:  ldx #5                  ; borrow $02-$07: save them
@save:  lda lo,x
        pha
        dex
        bpl @save
        lda SPEED
        pha
        lda #3                  ; 25 MHz
        sta SPEED
        lda #<t_title
        ldx #>t_title
        jsr K_PUTS

        lda #0
        sta inv
round:  lda #0
        sta pass
pass_lp:
        lda #0                  ; port 0 at address 0, step 1
        sta lo
        sta mid
        sta hi
        sta VID_ADDR_L
        sta VID_ADDR_M
        lda #VID_INCR_1
        sta VID_ADDR_H
byte_lp:
        lda lo                  ; the value for this place
        eor mid
        eor hi
        eor inv
        bit pass
        bmi @check
        sta VID_DATA
        jmp @next
@check: sta want
        lda VID_DATA
        cmp want
        bne bad
@next:  inc lo                  ; the next address ...
        bne byte_lp
        inc mid
        bne @end
        inc hi
@end:   lda hi                  ; ... up to $1E000
        beq byte_lp
        lda mid
        cmp #$E0
        bne byte_lp
        bit pass
        bmi round_done
        lda #$80                ; now check
        sta pass
        jmp pass_lp

round_done:
        lda inv                 ; both rounds done?
        bne ok
        lda #$FF                ; round 2: every value inverted
        sta inv
        jmp round

ok:     jsr clear
        lda #<t_ok
        ldx #>t_ok
        jsr K_PUTS
        jmp done

bad:    pha                     ; what it read
        jsr clear
        lda #<t_bad
        ldx #>t_bad
        jsr K_PUTS
        lda hi
        jsr K_PRBYTE
        lda mid
        jsr K_PRBYTE
        lda lo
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

done:   pla
        sta SPEED
        ldx #0
@rest:  pla
        sta lo,x
        inx
        cpx #6
        bne @rest
        rts

clear:  lda #FF                 ; clear the screen (the test scribbled over it)
        jmp K_CHROUT

t_title: .byte "VRAMTEST: 120 KB OF VIDEO MEMORY", CR, LF, 0
t_ok:    .byte "VRAMTEST: 120 KB OK", CR, LF, 0
t_bad:   .byte "VRAMTEST WRONG: AT $", 0
t_read:  .byte " READ $", 0
t_want:  .byte " INSTEAD OF $", 0

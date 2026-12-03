; ============================================================================
; Mirage Link stub "put": bytes from the serial port into the open file
; ============================================================================
; The PC writes this into RAM at LINK_BUF ($0200), once K_OPEN has used the path
; there, and calls it ('C' packet) with X = n; right behind the packet it sends
; n raw bytes (escaped like a packet: no $03 on the wire). Each one goes to
; K_WRITE. Streaming like this, a 200-byte piece costs ONE round trip, instead
; of a packet per byte. (esptool does the same with its "stub flasher".)
;
;   In:  X = n (1..255), the file is open for writing (K_OPEN, Y = 1)
;   Out: C = 0: all n written.  C = 1: A = the error (K_WRITE's, or $FF = the
;        bytes stopped coming). X = bytes written, Y = sum of the bytes received
;        (mod 256), so the PC can check that they arrived intact.
; After a failed K_WRITE the rest are still taken (and dropped), so nothing
; is left over in the UART to be mistaken for typing.
; ============================================================================
.include "mirage64.inc"

.segment "CODE"
put:    stx n
        lda #0
        sta sum
        sta wrote
        sta err
@loop:  jsr getb                ; the next byte
        bcs @gone
        tay
        clc
        adc sum
        sta sum
        lda err
        bne @skip               ; (failed already: just take the bytes)
        tya
        jsr K_WRITE
        bcc @ok
        sta err
        bcs @skip
@ok:    inc wrote
@skip:  dec n
        bne @loop
        lda err
@gone:  ldx wrote
        ldy sum
        cmp #1                  ; C = 1 if A <> 0: an error
        rts

; getb: the next byte, un-escaped (DLE, x = x XOR $20: see sw/rom/link.s)
; -> A, C = 0; or C = 1, A = $FF if nothing came for ~0.3 s (at 3.15 MHz).
getb:   jsr getr
        bcs @out
        cmp #DLE
        clc                     ; (CMP set the carry; Z still says "DLE?")
        bne @out
        jsr getr
        bcs @out
        eor #$20                ; (C stays 0)
@out:   rts
getr:   lda #0
        sta t
        sta t+1
@wait:  bit UART_STATUS
        bmi @got
        inc t
        bne @wait
        inc t+1
        bne @wait
        lda #$FF
        sec
        rts
@got:   lda UART_DATA
        clc
        rts

n:      .byte 0
sum:    .byte 0
wrote:  .byte 0
err:    .byte 0
t:      .word 0

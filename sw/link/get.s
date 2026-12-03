; ============================================================================
; Mirage Link stub "get": bytes from the open file out of the serial port
; ============================================================================
; The PC writes this into RAM at LINK_BUF ($0200), once K_OPEN has used the path
; there, and calls it ('C' packet) with X = n. It reads up to n bytes with
; K_READ and sends them raw; then the 'C' answer follows. Always exactly n
; bytes go out (zeros after the end), so the PC knows how many to expect; X
; says how many are real.
;
;   In:  X = n (1..255), the file is open for reading (K_OPEN, Y = 0)
;   Out: X = bytes read (fewer than n: the end of the file), Y = their sum
;        (mod 256). C = 1: A = an error code (0 = only "the end").
; ============================================================================
.include "mirage64.inc"

.segment "CODE"
get:    stx n
        lda #0
        sta sum
        sta got
        sta err
        sta eof
@loop:  lda eof
        bne @zero               ; (after the end: zeros)
        jsr K_READ
        bcc @have
        sta err                 ; 0 = the end of the file, else an error
        lda #$80
        sta eof
@zero:  lda #0
        beq @send
@have:  inc got
        tay
        clc
        adc sum
        sta sum
        tya
@send:  bit UART_STATUS         ; V = room in the UART's send FIFO
        bvc @send
        sta UART_DATA
        dec n
        bne @loop
        lda eof
        asl                     ; C = 1 if the end (or an error) came
        lda err
        ldx got
        ldy sum
        rts

n:      .byte 0
sum:    .byte 0
got:    .byte 0
err:    .byte 0
eof:    .byte 0

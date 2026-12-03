; ============================================================================
; Mirage 64 BASIC — "was Ctrl-C pressed?" (sw/basic/mirage_iscntc.s)
; ============================================================================
; BASIC calls ISCNTC before EVERY statement (and every line of a LIST), so a
; running program can be stopped. If this read a FIFO, it would eat the keys a
; program wants to GET. So the hardware watches for Ctrl-C by itself: the UART
; when a $03 byte arrives, the keyboard controller when Ctrl+C is pressed; each
; sets its INTR status bit (bit 3 in both). Checking costs two reads.
;
; If INTR is set: clear it (write 1 to that bit), and fall into BASIC's STOP
; code right after this file with Z = 1 and C = 1 — what it expects — which
; prints "BREAK IN <line>".
; ============================================================================

.include "mirage64.inc"

ISCNTC:
        lda     UART_STATUS
        ora     KBD_STATUS
        and     #UART_INTR          ; Ctrl-C from the serial port or the keyboard?
        bne     @stop
        rts
@stop:  sta     UART_STATUS         ; writing a 1 to INTR clears it (in both)
        sta     KBD_STATUS
        lda     #$00                ; Z = 1
        sec                         ; C = 1
;!!! runs into "STOP"

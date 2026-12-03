; ============================================================================
; Mirage 64 BASIC — "was Ctrl-C pressed?" (sw/basic/mirage_iscntc.s)
; ============================================================================
; BASIC calls ISCNTC before EVERY statement (and every line of a LIST), so a
; running program can be stopped. If this read the UART's FIFO, it would eat
; the keys a program wants to GET. So the UART hardware watches for Ctrl-C by
; itself: when a $03 byte arrives it sets the INTR status bit. Checking costs
; one read and takes nothing from the FIFO.
;
; If INTR is set: clear it (write 1 to that bit), and fall into BASIC's STOP
; code right after this file with Z = 1 and C = 1 — what it expects — which
; prints "BREAK IN <line>".
; ============================================================================

.include "mirage64.inc"

ISCNTC:
        lda     UART_STATUS
        and     #UART_INTR          ; Ctrl-C received?
        bne     @stop
        rts
@stop:  sta     UART_STATUS         ; writing a 1 to INTR clears it
        lda     #$00                ; Z = 1
        sec                         ; C = 1
;!!! runs into "STOP"

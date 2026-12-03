; ============================================================================
; Mirage 64 — serial console driver (sw/rom/serial.s)
; ============================================================================
; The lowest layer of the kernel: get a byte from the terminal, send a byte to
; it, and a few printing helpers built on top. Everything else (the monitor,
; and in Phase 4 BASIC) talks to the outside world only through these.
;
; The UART (rtl/io/uart.v) has two registers:
;   UART_DATA    read = take the oldest received byte; write = queue a byte to send
;   UART_STATUS  bit 7 = a byte is waiting, bit 6 = there's room to send
;
; The trick used below: BIT <address> copies bit 7 of that byte into the N flag
; and bit 6 into the V flag — and leaves A alone. So "wait until ready" is just
; two instructions, and CHROUT can wait without disturbing the byte in A.
; ============================================================================

.setcpu "6502"
.include "mirage64.inc"

.export chrin, chrout, chkin, crlf, prbyte, prhex, puts, ser_out
.import scr_out

.segment "KZP": zeropage
str_ptr: .res 2                 ; puts: where the string is

.segment "KERNEL"

; ----------------------------------------------------------------------------
; chrin: wait for a byte from the serial port; return it in A.   (X, Y kept)
; ----------------------------------------------------------------------------
chrin:  bit UART_STATUS         ; N = bit 7 = RX_READY
        bpl chrin               ; N = 0: nothing yet, ask again
        lda UART_DATA           ; take the byte (this removes it from the FIFO)
        rts

; ----------------------------------------------------------------------------
; chkin: is a byte waiting? If so C = 1 and A = the byte; if not C = 0.
; Never waits — for "press any key to stop" checks.               (X, Y kept)
; ----------------------------------------------------------------------------
chkin:  clc
        bit UART_STATUS
        bpl @none
        lda UART_DATA
        sec
@none:  rts

; ----------------------------------------------------------------------------
; chrout: print the byte in A on the console = the serial port AND the screen
; (Phase 5). Everything the kernel, the monitor and BASIC print comes here.
;                                                               (A, X, Y kept)
; ----------------------------------------------------------------------------
chrout: jsr ser_out
        jmp scr_out

; ----------------------------------------------------------------------------
; ser_out: send the byte in A to the serial port only.          (A, X, Y kept)
; Waits only if the 256-byte transmit FIFO is full.
; ----------------------------------------------------------------------------
ser_out:
        bit UART_STATUS         ; V = bit 6 = TX_READY
        bvc ser_out             ; V = 0: FIFO full, wait for the wire to catch up
        sta UART_DATA           ; queue it
        rts

; ----------------------------------------------------------------------------
; crlf: start a new line. Terminals want two characters for that:
; CR (carriage return: back to column 0) and LF (line feed: down one line).
; The names come from mechanical teletypes.                     (A, X, Y kept)
; ----------------------------------------------------------------------------
crlf:   pha
        lda #CR
        jsr chrout
        lda #LF
        jsr chrout
        pla
        rts

; ----------------------------------------------------------------------------
; prbyte: print A as two hex digits, e.g. $3F -> "3F".             (X, Y kept)
; prhex:  print the low 4 bits of A as one hex digit.              (X, Y kept)
; ----------------------------------------------------------------------------
prbyte: pha
        lsr                     ; move the high 4 bits down
        lsr
        lsr
        lsr
        jsr prhex
        pla                     ; then the low 4 bits
prhex:  and #$0F
        ora #'0'                ; 0..9 -> '0'..'9'
        cmp #'9' + 1
        bcc @out
        adc #'A' - '9' - 2      ; 10..15 -> 'A'..'F' (carry is set here: adds one more)
@out:   jmp chrout

; ----------------------------------------------------------------------------
; puts: print the 0-terminated string at A (low byte) / X (high byte).  (Y kept)
; ----------------------------------------------------------------------------
puts:   sta str_ptr
        stx str_ptr+1
        tya
        pha
        ldy #0
@loop:  lda (str_ptr),y         ; "indirect indexed": the byte at (str_ptr) + Y
        beq @done
        jsr chrout
        iny
        bne @loop
        inc str_ptr+1           ; past 255 characters: continue on the next page
        bne @loop
@done:  pla
        tay
        rts

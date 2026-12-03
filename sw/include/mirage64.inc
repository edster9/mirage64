; ============================================================================
; Mirage 64 — hardware addresses (include in every 6502 program)
; ============================================================================
; Keep in sync with rtl/system_top.v, rtl/io/uart.v and rtl/io/sysctl.v.

.ifndef MIRAGE64_INC            ; include once, even if several files ask
MIRAGE64_INC = 1

; ---- Serial port / UART ($D100) -------------------------------------------
UART_DATA   = $D100 ; R    oldest received byte (reading REMOVES it from the FIFO)
                    ; W    queue a byte to send
UART_STATUS = $D101 ; R    bit 7 RX_READY  6 TX_READY  5 TX_IDLE  4 OVERRUN  3 INTR
                    ; W    a 1 in bit 4 / bit 3 clears OVERRUN / INTR ("write 1 to clear")
UART_RX_READY = %10000000   ; a received byte is waiting   (BIT UART_STATUS -> N flag)
UART_TX_READY = %01000000   ; room to queue a byte to send (BIT UART_STATUS -> V flag)
UART_TX_IDLE  = %00100000   ; all queued bytes have been sent
UART_OVERRUN  = %00010000   ; received bytes were lost
UART_INTR     = %00001000   ; a Ctrl-C ($03) arrived (it is ALSO in the FIFO)

; ---- System control registers ($D600) ------------------------------------
LEDS      = $D600   ; R/W  8 LEDs, 1 = on
SPEED     = $D601   ; R/W  CPU speed: 0=3.15 MHz 1=6.29 MHz 2=12.6 MHz 3=25.2 MHz
SWITCHES  = $D602   ; R    board switches in bits 2..0
MACHINE_ID = $D603  ; R    always $64 on a Mirage 64

; ---- Kernel entry points (a jump table in ROM; these addresses never move) --
; Call them with JSR from any program, e.g. typed in with the monitor.
; New entries are added BELOW the old ones (the table grows downward from $FFF2).
K_RDLINE  = $FFDD   ; read a line with echo and editing: A/X = buffer, Y = max length
                    ;   -> X = length, C = 1 if Escape cancelled it          (Y lost)
K_CHRIN   = $FFE0   ; wait for a byte from the serial port -> A          (X, Y kept)
K_CHROUT  = $FFE3   ; send the byte in A                                (A, X, Y kept)
K_CHKIN   = $FFE6   ; byte waiting? C=1 and A = byte; else C=0 (no wait) (X, Y kept)
K_CRLF    = $FFE9   ; start a new line (sends CR, LF)                   (X, Y kept)
K_PRBYTE  = $FFEC   ; print A as two hex digits                         (X, Y kept)
K_PUTS    = $FFEF   ; print the 0-terminated string at A (low) X (high)  (Y kept)
K_MONITOR = $FFF2   ; enter the monitor (never returns). From BASIC: SYS 65522

; ---- BASIC ROM entry points ($A000) -------------------------------------
BASIC_COLD = $A000  ; start BASIC fresh (erases the program)
BASIC_WARM = $A003  ; back to BASIC's READY. (keeps the program). Monitor: A003R

; ---- Character codes ------------------------------------------------------
.ifndef CR          ; (Microsoft BASIC defines CR and LF itself)
CR  = $0D           ; carriage return: Enter key / start of line
.endif
.ifndef LF
LF  = $0A           ; line feed: next line
.endif
BEL = $07           ; bell
BS  = $08           ; backspace
ESC = $1B           ; escape
DEL = $7F           ; delete (what many terminals send for Backspace)
CTRL_C = $03        ; "stop!"

; ---- Memory map -------------------------------------------------------------
; $0000-$00DF  zero page: BASIC's variables (free for programs when BASIC isn't used)
; $00E0-$00FF  zero page: kernel and monitor
; $0100-$01FF  stack
; $0200-$027F  monitor input line
; $0280-$03FF  free for machine code (call it with SYS)
; $0400-$9FFF  BASIC program and variables
; $A000-$BFFF  BASIC ROM (writes go to the RAM underneath)
; $C000-$CFFF  RAM (video's job to be decided in Phase 5)
; $D000-$DFFF  I/O
; $E000-$FFFF  kernel ROM, with BASIC's start-up code (writes go to the RAM underneath)

.endif ; MIRAGE64_INC

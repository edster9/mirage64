; ============================================================================
; Mirage 64 — hardware addresses (include in every 6502 program)
; ============================================================================
; Keep in sync with rtl/system_top.v, rtl/io/uart.v and rtl/io/sysctl.v.

; ---- Serial port / UART ($D100) -------------------------------------------
UART_DATA   = $D100 ; R    oldest received byte (reading REMOVES it from the FIFO)
                    ; W    queue a byte to send
UART_STATUS = $D101 ; R    bit 7 RX_READY  bit 6 TX_READY  bit 5 TX_IDLE  bit 4 OVERRUN
                    ; W    any value clears OVERRUN
UART_RX_READY = %10000000   ; a received byte is waiting   (BIT UART_STATUS -> N flag)
UART_TX_READY = %01000000   ; room to queue a byte to send (BIT UART_STATUS -> V flag)
UART_TX_IDLE  = %00100000   ; all queued bytes have been sent
UART_OVERRUN  = %00010000   ; received bytes were lost

; ---- System control registers ($D600) ------------------------------------
LEDS      = $D600   ; R/W  8 LEDs, 1 = on
SPEED     = $D601   ; R/W  CPU speed: 0=3.15 MHz 1=6.29 MHz 2=12.6 MHz 3=25.2 MHz
SWITCHES  = $D602   ; R    board switches in bits 2..0
MACHINE_ID = $D603  ; R    always $64 on a Mirage 64

; ---- Kernel entry points (a jump table in ROM; these addresses never move) --
; Call them with JSR from any program, e.g. typed in with the monitor.
K_CHRIN   = $FFE0   ; wait for a byte from the serial port -> A          (X, Y kept)
K_CHROUT  = $FFE3   ; send the byte in A                                (A, X, Y kept)
K_CHKIN   = $FFE6   ; byte waiting? C=1 and A = byte; else C=0 (no wait) (X, Y kept)
K_CRLF    = $FFE9   ; start a new line (sends CR, LF)                   (X, Y kept)
K_PRBYTE  = $FFEC   ; print A as two hex digits                         (X, Y kept)
K_PUTS    = $FFEF   ; print the 0-terminated string at A (low) X (high)  (Y kept)
K_MONITOR = $FFF2   ; back to the monitor prompt (never returns)

; ---- Character codes ------------------------------------------------------
CR  = $0D           ; carriage return: Enter key / start of line
LF  = $0A           ; line feed: next line
BS  = $08           ; backspace
ESC = $1B           ; escape
DEL = $7F           ; delete (what many terminals send for Backspace)

; ---- Memory map -------------------------------------------------------------
; $0000-$00DF  zero page, free for programs
; $00E0-$00FF  zero page, used by the kernel/monitor
; $0100-$01FF  stack
; $0200-$027F  monitor input line
; $0280-$CFFF  RAM, free for programs
; $D000-$DFFF  I/O
; $E000-$FFFF  ROM (writes go to the RAM underneath)

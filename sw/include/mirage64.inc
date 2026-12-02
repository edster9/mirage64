; ============================================================================
; Mirage 64 — hardware addresses (include in every 6502 program)
; ============================================================================
; Keep in sync with rtl/system_top.v and rtl/io/sysctl.v.

; ---- System control registers ($D600) ------------------------------------
LEDS      = $D600   ; R/W  8 LEDs, 1 = on
SPEED     = $D601   ; R/W  CPU speed: 0=3.15 MHz 1=6.29 MHz 2=12.6 MHz 3=25.2 MHz
SWITCHES  = $D602   ; R    board switches in bits 2..0
MACHINE_ID = $D603  ; R    always $64 on a Mirage 64

; ---- Memory map -------------------------------------------------------------
; $0000-$00FF  zero page        $0100-$01FF  stack
; $0200-$CFFF  RAM              $D000-$DFFF  I/O
; $E000-$FFFF  ROM (writes go to the RAM underneath)

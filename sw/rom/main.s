; ============================================================================
; Mirage 64 — first ROM: "hello, hardware"
; ============================================================================
; 1. Copies a greeting from ROM into RAM at $0200   (look at it in the Memory panel)
; 2. Counts up in binary on the 8 LEDs                (watch the LEDs)
; 3. Sets the CPU speed from switches SW1..SW0        (flip them: the count speeds up!)
;
; How the 6502 starts: on reset it reads the 16-bit address stored at
; $FFFC/$FFFD (the "reset vector", see the VECTORS segment at the bottom)
; and starts executing there.
; ============================================================================

.setcpu "6502"
.include "mirage64.inc"

GREETING_RAM = $0200

.segment "CODE"

reset:
        sei                     ; no interrupts (we have none yet anyway)
        cld                     ; binary arithmetic, not decimal (BCD)
        ldx #$FF
        txs                     ; stack pointer = $01FF (top of the stack page)

        ; ---- 1. Copy the greeting (including its 0 terminator) into RAM ----
        ldx #0
@copy:  lda greeting,x          ; read from ROM
        sta GREETING_RAM,x      ; write to RAM
        beq @copied             ; just copied the 0? done.
        inx
        bne @copy
@copied:

        ; ---- 2 + 3. Forever: speed from switches, count on the LEDs ---------
loop:   lda SWITCHES
        and #%00000011          ; keep SW1..SW0
        sta SPEED               ; 0..3 -> 3.15 / 6.29 / 12.6 / 25.2 MHz
        inc LEDS                ; read LEDS, add 1, write back (read-modify-write)
        jsr delay
        jmp loop

; ----------------------------------------------------------------------------
; delay: about 330,000 CPU cycles (~0.1 s at 3.15 MHz)
;   inner loop: DEY (2 cycles) + BNE taken (3 cycles) = 5 cycles x 256 = 1280
;   outer loop: 256 x (1280 + a few)                       = ~330,000
; At a faster CPU speed the SAME code finishes sooner — that's the point.
; ----------------------------------------------------------------------------
delay:  ldx #0
@outer: ldy #0
@inner: dey
        bne @inner
        dex
        bne @outer
        rts

nmi:
irq:    rti                     ; not used yet

.segment "RODATA"
greeting:
        .byte "HELLO FROM THE MIRAGE 64!", 0

; The 6502's three vectors live in the last 6 bytes of memory:
;   $FFFA NMI, $FFFC RESET, $FFFE IRQ/BRK
.segment "VECTORS"
        .word nmi
        .word reset
        .word irq

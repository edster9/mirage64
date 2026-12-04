; ============================================================================
; Mirage 64 — "First Light", interrupt-driven (sw/music/demo_irq.s)
; ============================================================================
; The same tune as demo.s, built the way many C64 tunes are: no PLAY routine;
; INIT starts the CIA timer and installs its own interrupt handler at $0314.
; (make test-sound plays it: SIDPLAY then acts as the interrupt.)
; ============================================================================
IRQ_STYLE = 1
.include "demo.s"

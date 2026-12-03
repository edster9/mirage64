; ============================================================================
; Mirage 64 — the console: where input and output meet (sw/rom/console.s)
; ============================================================================
; A program (BASIC, the monitor) just wants "a character from the user" and
; "show this character". The console decides what that means:
;
;   input  = the keyboard OR the serial port, whichever has a character
;   output = the screen AND the serial port (so a serial terminal still works)
;
;   chrin    wait for a character -> A                          (X, Y kept)
;   chkin    a character waiting? C = 1 and A = it; else C = 0  (X, Y kept)
;   chrout   show the character in A                            (A, X, Y kept)
; ============================================================================

.setcpu "6502"
.include "mirage64.inc"

.import kbd_getc, ser_chkin, ser_out, scr_out
.export chrin, chkin, chrout

.segment "KERNEL"

chkin:  jsr kbd_getc            ; the keyboard first ...
        bcs @got
        jmp ser_chkin           ; ... then the serial port
@got:   rts

chrin:  jsr chkin
        bcc chrin
        rts

chrout: jsr ser_out
        jmp scr_out

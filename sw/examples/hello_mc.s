; ============================================================================
; Mirage 64 — a machine-code program (sw/examples/hello_mc.s)
; ============================================================================
; Built by `make examples` into build/examples/hello_mc.prg: the classic .prg
; format — two bytes of load address ($C000), then the program.
;
; Drop the .prg on the Mirage 64's screen (or File > Open program), then:
;
;     SYS 49152            (49152 = $C000)
;
; It prints a message through the kernel's PUTS and a row of characters
; through CHROUT, then returns to BASIC (RTS).
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"

.segment "LOADADDR"
        .word start             ; the .prg header: where the program goes

.segment "CODE"
start:  lda #<message
        ldx #>message
        jsr K_PUTS              ; print the 0-terminated string at X:A
        ldx #'A'
@loop:  txa
        jsr K_CHROUT            ; print A..Z
        inx
        cpx #'Z' + 1
        bne @loop
        jsr K_CRLF
        rts                     ; back to BASIC

message:
        .byte "HELLO FROM MACHINE CODE AT $C000!", CR, LF, 0

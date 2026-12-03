; ============================================================================
; Mirage 64 — keyboard driver (sw/rom/keyboard.s)
; ============================================================================
; The keyboard controller ($D200) delivers EVENTS: "key 4 went down", "key 4
; went up". The numbers are USB HID key codes: they say which key, not which
; character ("the key left of S" is 4 whether your keyboard says A or Q).
; Turning keys into characters is the computer's job, and this is where it
; happens (US layout):
;
;   letters, digits, punctuation   with Shift and Caps Lock
;   Ctrl + letter                  control codes 1..26 (Ctrl+C = 3, "stop")
;   Enter, Backspace, Tab, Esc     CR, BS, TAB, ESC
;   arrows, Home, Delete           CH_LEFT/RIGHT/UP/DOWN, CH_HOME (Shift: FF), DEL
;   the number pad                 its digits and signs
;
; Key repeat is done by the controller itself (typematic), so a held key just
; arrives here again and again.
;
;   kbd_getc   a character typed? C = 1 and A = it; else C = 0.  (X, Y kept)
; ============================================================================

.setcpu "6502"
.include "mirage64.inc"

.export kbd_getc

.segment "KZP": zeropage
kbd_caps:  .res 1               ; bit 7 = Caps Lock on
kbd_xsave: .res 1
kbd_mods:  .res 1               ; the modifiers held when this event happened

.segment "KERNEL"

kbd_getc:
        stx kbd_xsave
@next:  bit KBD_STATUS          ; N = bit 7 = an event is waiting
        bpl @none
        lda KBD_EVMODS          ; Shift/Ctrl as they were WHEN this key went down
        sta kbd_mods            ; (not now: they may have been let go since)
        lda KBD_EVENT           ; bit 0: pressed (1) or released (0)
        lsr                     ; -> C
        lda KBD_CODE            ; which key
        sta KBD_EVENT           ; done with this event: remove it (the value doesn't matter)
        bcc @next               ; a key let go: nothing to type
        jsr translate
        bcc @next               ; a key that doesn't type anything (Shift, F1 ...)
        ldx kbd_xsave
        rts                     ; C = 1, A = the character
@none:  ldx kbd_xsave
        clc
        rts

; A = key code -> C = 1 and A = character, or C = 0 (not a typing key).
translate:
        cmp #$39                ; Caps Lock: toggle
        bne @notcaps
        lda kbd_caps
        eor #$80
        sta kbd_caps
        clc
        rts
@notcaps:
        cmp #$04
        bcc @nothing
        cmp #$39
        bcs @special
        ; ---- The main block, codes $04-$38: two tables, plain and shifted ----
        sbc #$04 - 1            ; (carry is clear here: subtracts one more) -> index 0..52
        tax
        lda kbd_mods
        and #KMOD_SHIFT
        beq @plain
        lda shifted,x
        jmp @mods
@plain: lda unshifted,x
@mods:  tax                     ; keep the character
        lda kbd_mods
        and #KMOD_CTRL
        beq @caps
        txa
        cmp #'a'                ; Ctrl + letter -> 1..26
        bcc @ctrl
        and #%11011111
@ctrl:  and #%00011111
        sec
        rts
@caps:  txa
        bit kbd_caps            ; Caps Lock: a-z -> A-Z
        bpl @have
        cmp #'a'
        bcc @have
        cmp #'z' + 1
        bcs @have
        and #%11011111
@have:  sec
        rts

        ; ---- Other keys: look them up in a small list of (code, character) pairs ----
@special:
        ldx #0
@find:  cmp special_keys,x
        beq @found
        inx
        inx
        cpx #special_end - special_keys
        bcc @find
@nothing:
        clc
        rts
@found: lda special_keys+1,x
        cmp #CH_HOME            ; Shift+Home = clear the screen
        bne @have
        lda kbd_mods
        and #KMOD_SHIFT
        beq @home
        lda #FF
        sec
        rts
@home:  lda #CH_HOME
        sec
        rts

.segment "KDATA"
; Codes $04-$38 (USB HID usage IDs), US layout.
unshifted:
        .byte "abcdefghijklmnopqrstuvwxyz"          ; $04-$1D
        .byte "1234567890"                          ; $1E-$27
        .byte CR, ESC, BS, $09, ' '                 ; $28 Enter, Esc, Backspace, Tab, Space
        .byte "-=[]\#;'`,./"                        ; $2D-$38
shifted:
        .byte "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
        .byte "!@#$%^&*()"
        .byte CR, ESC, BS, $09, ' '
        .byte "_+{}|~:", $22, "~<>?"                ; ($22 = the double quote)
.assert shifted - unshifted = 53, error, "keyboard table must cover codes $04-$38"

special_keys:                   ; (code, character)
        .byte $4A, CH_HOME      ; Home
        .byte $4C, DEL          ; Delete
        .byte $4F, CH_RIGHT
        .byte $50, CH_LEFT
        .byte $51, CH_DOWN
        .byte $52, CH_UP
        .byte $54, '/', $55, '*', $56, '-', $57, '+', $58, CR    ; number pad
        .byte $59, '1', $5A, '2', $5B, '3', $5C, '4', $5D, '5'
        .byte $5E, '6', $5F, '7', $60, '8', $61, '9', $62, '0', $63, '.'
special_end:

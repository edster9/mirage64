; ============================================================================
; Mirage 64 — the kernel's line editor (sw/rom/rdline.s)
; ============================================================================
; Reads one line from the console while showing it, with simple editing:
;
;   Backspace / Delete   erase the last character (sends BS, space, BS)
;   Escape               cancel the line (shows "\")
;   Enter                done (NOT echoed: the caller starts the next line)
;   Ctrl-C               ignored here (and clears the UART's INTR flag:
;                        a Ctrl-C typed at a prompt mustn't stop the next RUN)
;   a-z                  turned into A-Z, except inside "quotes"
;
; Used by the monitor and by BASIC (for every line you type and for INPUT).
; Unix terminals do the same job in their "canonical mode": the program gets
; a finished line, the editing happens before it.
;
;   In:  A/X = buffer address (low/high), Y = maximum length
;   Out: X = length of the line (nothing is added after it)
;        C = 0, or C = 1 if Escape cancelled the line (then X = 0)
; ============================================================================

.setcpu "6502"
.include "mirage64.inc"

.import chrin, chrout
.export rdline

.segment "KZP": zeropage
rl_buf:   .res 2                ; where the line goes
rl_max:   .res 1                ; how long it may be
rl_quote: .res 1                ; $FF while inside "quotes", else $00

.segment "KERNEL"

rdline: sta rl_buf
        stx rl_buf+1
        sty rl_max
        ldy #0                  ; Y = characters in the line so far
        sty rl_quote
@key:   jsr chrin
        cmp #CR
        beq @done
        cmp #BS
        beq @rubout
        cmp #DEL
        beq @rubout
        cmp #ESC
        beq @cancel
        cmp #CTRL_C
        beq @ctrlc
        cmp #' '
        bcc @key                ; other control characters: ignore
        cmp #DEL
        bcs @key                ; $80-$FF: ignore
        cpy rl_max
        bcs @full
        cmp #'"'
        bne @case
        pha                     ; a quote: flip "inside quotes"
        lda rl_quote
        eor #$FF
        sta rl_quote
        pla
@case:  bit rl_quote            ; N = 1 inside quotes: keep lowercase
        bmi @store
        cmp #'a'
        bcc @store
        cmp #'z' + 1
        bcs @store
        and #%11011111          ; lowercase -> uppercase (they differ only in bit 5)
@store: sta (rl_buf),y
        iny
        jsr chrout              ; echo: the terminal shows what WE send
        jmp @key

@full:  lda #BEL                ; line full: beep instead
        jsr chrout
        jmp @key

@rubout:
        cpy #0
        beq @key                ; nothing to erase
        dey
        lda (rl_buf),y          ; erasing a quote? flip "inside quotes" back
        cmp #'"'
        bne @erase
        lda rl_quote
        eor #$FF
        sta rl_quote
@erase: lda #BS                 ; back up, overwrite with a space, back up again
        jsr chrout
        lda #' '
        jsr chrout
        lda #BS
        jsr chrout
        jmp @key

@ctrlc: lda #UART_INTR          ; write 1 to clear the INTR flag
        sta UART_STATUS
        jmp @key

@cancel:
        lda #'\'                ; Wozmon's sign for "line cancelled"
        jsr chrout
        ldx #0
        sec
        rts

@done:  tya
        tax
        clc
        rts

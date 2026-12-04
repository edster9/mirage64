; ============================================================================
; Mirage 64 — the line editor = a screen editor (sw/rom/rdline.s)
; ============================================================================
; Reads one line for the monitor and for BASIC (every line you type, INPUT).
;
; Since Phase 6 it works like the C64's screen editor: what you type goes
; onto the SCREEN, and when you press Enter, the line is read back FROM THE
; SCREEN. So you can move the cursor anywhere with the arrow keys — up to a
; line of a LIST, say — change it, press Enter, and that line is what BASIC
; gets. That's how C64 owners edited programs.
;
;   arrows, Home           move the cursor (Shift+Home clears the screen)
;   Backspace / Delete     erase the character left of the cursor
;   Escape                 cancel the line (shows "\")
;   Enter                  done: the line under the cursor is the input
;   Ctrl-C                 cancel the line, like Escape: at BASIC's INPUT the
;                          empty answer stops the program. Clears the "stop!"
;                          flags, so it doesn't also stop the next RUN. (A
;                          Ctrl-C left over from a BREAK is ignored.)
;   a-z                    turned into A-Z, except inside "quotes" (or when
;                          a program sets RL_MODE bit 7: then kept as typed)
;
; Which part of the screen is the input? The LOGICAL line under the cursor: a
; line longer than the screen width wraps onto the next row(s), and the
; screen driver links those rows (like the C64's line link table). If the
; line is the one where input began (behind a prompt like "NAME? "), from
; that column on; otherwise the whole line. Trailing spaces are dropped.
;
; Typing over the serial port works exactly the same: characters are echoed
; to the screen, and the line is read back from there.
;
;   In:  A/X = buffer address (low/high), Y = maximum length
;   Out: X = length of the line (nothing is added after it)
;        C = 0, or C = 1 if Escape or Ctrl-C cancelled the line (then X = 0)
; ============================================================================

.setcpu "6502"
.include "mirage64.inc"

.import chrin, chrout, scr_point
.importzp scr_row, scr_col, scr_cols, scr_scroll
.import scr_linked
.export rdline
.import dos_getline, redir_in, run_after, boot_pending

.segment "KZP": zeropage
rl_buf:   .res 2                ; where the line goes
rl_max:   .res 1                ; how long it may be
rl_quote: .res 1                ; $FF while inside "quotes", else $00
rl_maprow: .res 1               ; where the input began: map row (survives scrolling) ...
rl_col:   .res 1                ; ... and column
rl_line:  .res 1                ; Enter: the screen row being read
rl_count: .res 1                ; Enter: characters left on that row

.segment "KERNEL"

rdline: sta rl_buf
        stx rl_buf+1
        sty rl_max
        ; ---- Lines that don't come from the keyboard -----------------------------
        ldx #0
        stx RL_SOURCE
        bit boot_pending        ; power-on with BOOT.PRG / BOOT.BAS on the card
        bpl @nboot
        stx boot_pending
        ldx #canned_boot - canned
        ldy #canned_run - canned_boot
        jmp rl_canned
@nboot: bit redir_in            ; LOAD "X.BAS": the next line of the file
        bpl @keys
        lda rl_buf
        ldx rl_buf+1
        ldy rl_max
        jsr dos_getline
        bcs @ended
        lda #$80                ; (BASIC: don't echo a new line for it)
        sta RL_SOURCE
        rts
@ended: bit run_after           ; the file is done: RUN "X.BAS" wants it started
        bpl @keys
        lda #0
        sta run_after
        ldx #canned_run - canned
        ldy #canned_end - canned_run
        jmp rl_canned
@keys:
        lda #0
        sta rl_quote
        lda scr_row
        clc
        adc scr_scroll
        and #31
        sta rl_maprow
        lda scr_col
        sta rl_col

@key:   jsr chrin
        cmp #CR
        bne @notcr
        jmp @enter              ; (too far for a branch)
@notcr:
        cmp #ESC
        beq @cancel
        cmp #CTRL_C
        beq @ctrlc
        cmp #BS
        beq @rubout
        cmp #DEL
        beq @rubout
        cmp #FF                 ; Shift+Home: clear; the input now starts top left
        beq @clear
        cmp #CH_HOME
        beq @move
        cmp #CH_LEFT
        bcc @key                ; other control characters: ignore
        cmp #' '
        bcc @move               ; $1C-$1F: cursor keys
        cmp #DEL
        bcs @key                ; $80-$FF: ignore

        ; ---- A printable character: uppercase outside quotes, then show it ----
        cmp #'"'
        bne @case
        pha                     ; a quote: flip "inside quotes"
        lda rl_quote
        eor #$FF
        sta rl_quote
        pla
@case:  bit rl_quote            ; N = 1 inside quotes: keep lowercase
        bmi @show
        jsr rl_upper
@show:  jsr chrout              ; onto the screen (and the serial port): the echo
        jmp @key

@move:  jsr chrout              ; the screen driver moves the cursor
        jmp @key

@clear: jsr chrout
        lda #0                  ; (the screen is clear and scrolled back to map row 0)
        sta rl_maprow
        sta rl_col
        jmp @key

@rubout:
        lda scr_col
        beq @key                ; at the left edge: nothing to erase
        lda #BS                 ; back up, overwrite with a space, back up again
        jsr chrout
        lda #' '
        jsr chrout
        lda #BS
        jsr chrout
        jmp @key

        ; Ctrl-C. A fresh one has set the hardware "stop!" flag (INTR). But the
        ; Ctrl-C that BREAKs a running program stays in the input queue after
        ; BASIC has handled it (and cleared the flag): that one we skip.
@ctrlc: lda UART_STATUS
        ora KBD_STATUS
        and #UART_INTR          ; (= KBD_INTR: the same bit in both)
        bne @fresh
        jmp @key                ; a leftover: ignore it
@fresh: sta UART_STATUS         ; write 1 to clear the "stop!" flags
        sta KBD_STATUS
        ; (and cancel the line, below)

@cancel:
        lda #'\'                ; Wozmon's sign for "line cancelled"
        jsr chrout
        ldx #0
        sec
        rts

        ; ---- Enter: read the logical line back from the screen ---------------
        ; 1. Go up to the row where this line starts (past continuation rows).
@enter: lda scr_row
        sta rl_line
@up:    lda rl_line
        beq @first
        jsr scr_linked          ; does this row continue the one above?
        beq @first
        dec rl_line
        jmp @up
        ; 2. From which column? Where input began, if this is that line.
@first: ldx #0
        lda rl_line
        clc
        adc scr_scroll
        and #31
        cmp rl_maprow
        bne @from
        ldx rl_col
@from:  stx rl_col
        ldy #0                  ; Y = characters copied so far
        ; 3. Copy this row from rl_col on, then the next rows while they're linked.
@row:   lda rl_line
        ldx rl_col
        jsr scr_point           ; port 1 -> (row, column), characters only
        lda scr_cols
        sec
        sbc rl_col
        sta rl_count
@copy:  cpy rl_max
        bcs @trim               ; (at most the maximum length)
        lda rl_count
        beq @next
        lda VID_DATA1           ; the next character on the row
        sta (rl_buf),y
        iny
        dec rl_count
        jmp @copy
@next:  lda #0
        sta rl_col
        inc rl_line
        lda rl_line
        cmp #SCREEN_ROWS
        bcs @trim
        jsr scr_linked
        bne @row                ; the line continues on this row
@trim:  cpy #0                  ; drop trailing spaces
        beq @done
        dey
        lda (rl_buf),y
        cmp #' '
        beq @trim
        iny
@done:  tya
        tax
        clc
        rts

; a-z -> A-Z (they differ only in bit 5), unless a program set RL_MODE bit 7
rl_upper:
        bit RL_MODE
        bmi @r
        cmp #'a'
        bcc @r
        cmp #'z' + 1
        bcs @r
        and #%11011111
@r:     rts

; A line from ROM instead of the keyboard: X = where in `canned`, Y = length.
; Echoed, so you see what was "typed".
rl_canned:
        sty rl_count
        ldy #0
@c:     lda canned,x
        sta (rl_buf),y
        jsr chrout
        inx
        iny
        cpy rl_count
        bne @c
        tya
        tax                     ; X = the length
        lda #CR
        jsr chrout
        lda #LF
        jsr chrout
        lda #$80                ; (already echoed: BASIC needn't)
        sta RL_SOURCE
        clc
        rts

.segment "KDATA"
canned:
canned_boot:
        .byte "RUN", $22, "BOOT", $22
canned_run:
        .byte "RUN"
canned_end:

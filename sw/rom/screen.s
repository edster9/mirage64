; ============================================================================
; Mirage 64 — the screen driver (sw/rom/screen.s)
; ============================================================================
; Turns a stream of characters into text on the video chip's screen, the way a
; terminal would: printable characters appear at the cursor, which moves on;
; CR goes back to column 0, LF to the next line, BS one column left, FF clears.
;
; Everything goes through the video chip's port 1 (port 0 is left to programs):
; point ADDR1 at a cell, then write the character and its color into DATA1
; (ADDR1 steps on by itself).
;
; The text map has 32 rows of 256 bytes (cell = row*256 + col*2); the screen
; shows 30 of them, starting at the chip's SCROLL row. Scrolling up therefore
; never copies anything: clear the hidden row just below the screen, then add 1
; to SCROLL. (Copying 2,400 characters would cost the CPU ~25,000 cycles.)
;
;   scr_init   set up the chip and clear the screen (power-on)
;   scr_out    print the character in A                    (A, X, Y kept)
;   scr_clear  clear the screen, cursor home                (A, X, Y lost)
; ============================================================================

.setcpu "6502"
.include "mirage64.inc"

.export scr_init, scr_out, scr_clear

.segment "KZP": zeropage
scr_col:    .res 1              ; cursor column (= scr_cols: waiting to wrap)
scr_row:    .res 1              ; cursor row on the screen, 0..29
scr_scroll: .res 1              ; our copy of the chip's SCROLL register
scr_cols:   .res 1              ; 80 or 40 (follows the chip's MODE register)
scr_char:   .res 1              ; the character being printed

.segment "KERNEL"

; ----------------------------------------------------------------------------
; scr_init: 80 columns, blinking block cursor, default colors, clear screen.
; ----------------------------------------------------------------------------
scr_init:
        lda #0
        sta VID_MODE            ; 80 columns, text
        sta VID_MAPBASE         ; text map at video address $00000
        lda #SCR_COLOR_DEFAULT
        sta SCR_COLOR
        lda #VC_ON | VC_BLINK
        sta VID_CURSOR
        ; fall through into scr_clear

; ----------------------------------------------------------------------------
; scr_clear: blank all 32 map rows, scroll back to row 0, cursor home.
; ----------------------------------------------------------------------------
scr_clear:
        lda #0
        sta scr_scroll
        sta VID_SCROLL
        ldx #31
@row:   jsr clear_maprow
        dex
        bpl @row
        lda #0
        sta scr_row
        sta scr_col
        jmp set_cursor

; Fill map row X (0..31) with spaces in the current color.          (X kept)
clear_maprow:
        lda #0
        sta VID_ADDR1_L
        stx VID_ADDR1_M          ; row X: video address X*256
        lda #VID_INCR_1
        sta VID_ADDR1_H
        ldy #80                 ; always all 80 cells (also correct for 40 columns)
@cell:  lda #' '
        sta VID_DATA1           ; the character ...
        lda SCR_COLOR
        sta VID_DATA1           ; ... and its colors; ADDR steps on by itself
        dey
        bne @cell
        rts

; ----------------------------------------------------------------------------
; scr_out: print the character in A.                             (A, X, Y kept)
; ----------------------------------------------------------------------------
scr_out:
        sta scr_char
        pha
        txa
        pha
        tya
        pha
        jsr put
        pla
        tay
        pla
        tax
        pla
        rts

put:    lda VID_MODE            ; 80 or 40 columns? (a program may have switched)
        lsr                     ; C = the 40-column bit
        lda #80
        bcc @w
        lda #40
@w:     sta scr_cols

        lda scr_char
        cmp #CR
        beq @cr
        cmp #LF
        beq @lf
        cmp #BS
        beq @bs
        cmp #FF
        beq @ff
        cmp #' '
        bcc @done               ; other control characters: ignore
        cmp #DEL
        beq @done

        ; ---- A printable character (32-126 and 128-255: the whole font) ----
        lda scr_col
        cmp scr_cols
        bcc @here
        jsr newline             ; the previous character filled the line: wrap now
@here:  jsr point_at_cursor
        lda scr_char
        sta VID_DATA1
        lda SCR_COLOR
        sta VID_DATA1
        inc scr_col             ; may become = scr_cols: "wrap pending" (see below)
        jmp set_cursor

@cr:    lda #0
        sta scr_col
        jmp set_cursor
@lf:    jsr newline
        jmp set_cursor
@bs:    lda scr_col
        beq @done
        dec scr_col
        jmp set_cursor
@ff:    jmp scr_clear
@done:  rts

; Why "wrap pending"? After a character in the last column we DON'T move to
; the next line yet. If the next thing is CR LF (BASIC ends every line that
; way), moving early would leave an empty line on the screen. So the wrap
; happens only when another printable character actually arrives. (VT100
; terminals behave the same way.)

; ----------------------------------------------------------------------------
; newline: column 0 of the next row; at the bottom, scroll the screen up.
; ----------------------------------------------------------------------------
newline:
        lda #0
        sta scr_col
        lda scr_row
        cmp #SCREEN_ROWS - 1
        bcs @scroll
        inc scr_row
        rts
@scroll:                        ; first clear the map row just below the screen
        lda scr_scroll          ; (hidden: the map has 32 rows, the screen shows 30) ...
        clc
        adc #SCREEN_ROWS
        and #31
        tax
        jsr clear_maprow
        lda scr_scroll          ; ... then show everything one row further down.
        clc
        adc #1
        and #31
        sta scr_scroll
        sta VID_SCROLL
        rts

; ADDR = the cell under the cursor, stepping 1 byte at a time.
point_at_cursor:
        lda scr_row
        clc
        adc scr_scroll          ; screen row -> map row
        and #31
        sta VID_ADDR1_M          ; map row * 256 (the map starts at video address 0)
        lda scr_col
        asl                     ; 2 bytes per cell
        sta VID_ADDR1_L
        lda #VID_INCR_1
        sta VID_ADDR1_H
        rts

; Move the chip's hardware cursor to (scr_col, scr_row).
set_cursor:
        lda scr_col
        cmp scr_cols
        bcc @ok
        lda scr_cols            ; wrap pending: show it in the last column
        sbc #1                  ; (carry is set here)
@ok:    sta VID_CURSOR_X
        lda scr_row
        sta VID_CURSOR_Y
        rts

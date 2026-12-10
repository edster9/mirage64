; ============================================================================
; Mirage 64 — SIDPLAY: Commodore 64 music, chosen from a menu (sw/apps/sidplay.s, at $C000)
; ============================================================================
;   RUN "SIDPLAY"
;   up/down (or W/S, or the pad): choose     Enter (or CROSS): play     Q / Esc: BASIC
;   while a tune plays: N next song, P previous song, Q back to this menu
;
; The menu lists the .sid files in /MUSIC with each tune's title and composer
; (read from the files' headers). The player itself (sw/apps/sidcore.s) is
; carried in this file and copied to $0320-$07FF, the C64's tape buffer and
; screen memory, which C64 tunes leave alone. Choosing a tune, the menu does
; everything that needs the card and the kernel: it shows the title, loads the
; tune's code into banked RAM (banks 1, 2, ...), saves the DOS's memory
; ($9B00-$9FFF) and itself into bank 9, and starts the player, which copies the
; code into place and plays with the ROMs off. Quitting, the player copies the
; DOS's memory and the menu back (the menu remembers where you were).
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"

CORE      = $0320               ; where the player runs
TUNE_LEN  = CORE + 3            ; (the player's: how long the tune's code is)
LOAD_AT   = $0300               ; (the player's: where it goes)
STAGE     = 1                   ; the tune's code: banks 1, 2, ... from $A000
SAVED     = 9                   ; the DOS's memory at $A000, the menu at $B000
MAXTUNES  = 64
NAMES     = $1000               ; the tunes: file names (13 bytes each) ...
TITLES    = $1400               ; ... titles (32) ...
AUTHORS   = $1C00               ; ... composers (32): free RAM until a tune is loaded
KIND      = $2400               ; ... 'P' PSID, 'R' RSID, 'X' doesn't fit, '?' not a SID file
SIZEL     = $2440               ; ... and the file's size (from the directory)
SIZEH     = $2480
ROWS      = 24                  ; tunes on the screen at once
TOP_ROW   = 3                   ; the list's first screen row
C_NORM    = $6E                 ; light blue on blue (the screen's colors)
C_SEL     = $E6                 ; reversed: the chosen tune
C_HEAD    = $67                 ; yellow on blue
C_DIM     = $6B                 ; grey on blue (it doesn't fit: not playable)
MENU_SEL  = $0311               ; (shared with the player, sw/apps/sidcore.s)
MENU_FLAG = $0312
MENU_BACK = $A5

; zero page (BASIC's: free while we run)
ptr     = $02                   ; (2)
ptr2    = $04                   ; (2)
count   = $06                   ; tunes found
sel     = $07                   ; the chosen one
top     = $08                   ; the first one on the screen
row     = $09
col     = $0A
color   = $0B
idx     = $0C
padold  = $0D
tmp     = $0E
lo      = $0F                   ; (2) a tune's load address ...
hi      = $11                   ; (2) ... and its last byte

.segment "LOADADDR"
        .word start
.segment "CODE"

start:  cld
        ldx #0                  ; the player to $0320
@cp:    lda core,x
        sta CORE,x
        lda core+$100,x
        sta CORE+$100,x
        lda core+$200,x
        sta CORE+$200,x
        lda core+$300,x
        sta CORE+$300,x
        lda core+$400,x
        sta CORE+$400,x
        inx
        bne @cp
        lda #0
        sta sel
        sta top
        lda MENU_FLAG           ; back from a tune: where we were
        cmp #MENU_BACK
        bne @first
        lda MENU_SEL
        sta sel
@first: lda #0
        sta MENU_FLAG
        lda #$FF
        sta padold
        jsr scan
        lda sel
        cmp count
        bcc @ok
        lda #0
        sta sel
@ok:    jsr screen
        jsr to_serial

; ---- Choosing ------------------------------------------------------------------
keys:   jsr K_CHKIN
        bcs @key
        jsr pad                 ; (the pad's presses as keys: A = the key, or 0)
        beq keys
@key:   cmp #CH_UP
        beq up
        cmp #'W'
        beq up
        cmp #'w'
        beq up
        cmp #CH_DOWN
        beq down
        cmp #'S'
        beq down
        cmp #'s'
        beq down
        cmp #CR
        beq play
        cmp #'Q'
        beq quit
        cmp #'q'
        beq quit
        cmp #ESC
        beq quit
        jmp keys
up:     lda sel
        beq keys
        dec sel
        jmp moved
down:   ldx sel
        inx
        cpx count
        bcs keys
        stx sel
moved:  jsr list
        jmp keys
quit:   lda #FF
        jsr K_CHROUT
        lda #VC_ON | VC_BLINK   ; the cursor back on, as the kernel starts it
        sta VID_CURSOR
        jmp BASIC_COLD

; the pad: UP, DOWN, CROSS (play), SELECT (quit): on pressing, not holding.
; -> A = CH_UP, CH_DOWN, CR or ESC (0: nothing), Z set when 0
pad:    lda PAD1
        ora PAD2
        sta tmp
        lda PAD1H
        ora PAD2H
        and #%01000000          ; CROSS -> bit 2 of our own byte
        lsr
        lsr
        lsr
        lsr
        ora tmp
        tax
        eor padold
        stx padold
        and padold              ; bit 0 SELECT, 2 CROSS (or R3), 4 UP, 6 DOWN
        lsr
        bcs @esc
        lsr
        lsr
        bcs @cr
        lsr
        lsr
        bcs @up
        lsr
        lsr
        bcs @dn
        lda #0
        rts
@esc:   lda #ESC
        rts
@cr:    lda #CR
        rts
@up:    lda #CH_UP
        rts
@dn:    lda #CH_DOWN
        rts

; ---- Play the chosen tune: its path into LINK_BUF, then the player ----------------
play:   ldx sel
        lda KIND,x              ; PSID and RSID tunes that fit (not grey ones)
        cmp #'P'
        beq @any
        cmp #'R'
        beq @any
        jmp keys
@any:   lda sel
        sta MENU_SEL
        sta idx
        jsr header              ; (its header again, into LINK_BUF, where the player reads it;
        jsr info                ; lo/hi: where it goes)
        lda lo                  ; the player's: where, and how long (hi: the byte after the end)
        sta LOAD_AT
        lda lo+1
        sta LOAD_AT+1
        sec
        lda hi
        sbc lo
        sta TUNE_LEN
        lda hi+1
        sbc lo+1
        sta TUNE_LEN+1
        jsr stage
        bcc @save
        jsr K_CLOSE             ; (the card failed: back to the list)
        jsr screen
        jmp keys
@save:  lda #SAVED              ; the DOS's memory and this menu into bank 9
        sta RAMBANK             ; (writes to $A000-$BFFF go to that bank's RAM)
        lda #$9B
        ldx #$A0
        ldy #5
        jsr pcopy               ; $9B00-$9FFF -> $A000-$A4FF
        lda #$C0
        ldx #$B0
        ldy #16
        jsr pcopy               ; $C000-$CFFF -> $B000-$BFFF
        lda #0
        sta RAMBANK
        jmp CORE

; The tune's code (after the header, and its load address if that's in the data)
; into banked RAM: banks STAGE, STAGE+1, ... from $A000, TUNE_LEN bytes. C = 1: failed
stage:  lda #<pathbuf           ; (header made the path)
        ldx #>pathbuf
        ldy #0
        jsr K_OPEN
        bcs @r
        ldx LINK_BUF+7          ; the header's length ...
        lda LINK_BUF+8
        ora LINK_BUF+9
        bne @skip
        inx                     ; ... and the load address, in the data
        inx
@skip:  jsr K_READ              ; (X, Y kept)
        bcs @r
        dex
        bne @skip
        lda #STAGE
        sta col                 ; (the bank)
        lda #0
        sta ptr
        lda #$A0
        sta ptr+1
        lda TUNE_LEN
        sta ptr2
        lda TUNE_LEN+1
        sta ptr2+1
        ldy #0
@byte:  lda ptr2
        ora ptr2+1
        beq @done
        jsr K_READ
        bcs @done
        ldx col
        stx RAMBANK
        sta (ptr),y
        sty RAMBANK             ; (Y = 0)
        inc ptr
        bne @c
        inc ptr+1
        lda ptr+1
        cmp #$C0
        bne @c
        lda #$A0                ; the end of the window: the next bank
        sta ptr+1
        inc col
@c:     lda ptr2
        bne @d
        dec ptr2+1
@d:     dec ptr2
        jmp @byte
@done:  jsr K_CLOSE
        clc
@r:     rts

; Copy Y pages from A*256 to X*256 (writes to the window go to RAMBANK's RAM)
pcopy:  sta ptr+1
        stx ptr2+1
        lda #0
        sta ptr
        sta ptr2
        tya
        tax
        ldy #0
@l:     lda (ptr),y
        sta (ptr2),y
        iny
        bne @l
        inc ptr+1
        inc ptr2+1
        dex
        bne @l
        rts

; ---- The directory: every .SID in /MUSIC, with its header's title and composer ----
scan:   lda #0
        sta count
        lda #<dir_only
        ldx #>dir_only
        jsr K_DIROPEN
        bcs @r
@next:  jsr K_DIRNEXT
        bcs @r
        lda DOS_ATTR
        and #%00010000          ; (a directory)
        bne @next
        ldx #0                  ; ends in ".SID"?
@e:     lda DOS_NAME,x
        beq @end
        inx
        cpx #13
        bne @e
@end:   cpx #5
        bcc @next
        lda DOS_NAME-4,x
        cmp #'.'
        bne @next
        lda DOS_NAME-3,x
        cmp #'S'
        bne @next
        lda DOS_NAME-2,x
        cmp #'I'
        bne @next
        lda DOS_NAME-1,x
        cmp #'D'
        bne @next
        lda count
        jsr name_ptr
        ldy #0
@cn:    lda DOS_NAME,y
        sta (ptr),y
        iny
        cpy #13
        bne @cn
        ldx count               ; its size (64 KB or more: as good as "too big")
        lda DOS_SIZE
        sta SIZEL,x
        lda DOS_SIZE+1
        sta SIZEH,x
        lda DOS_SIZE+2
        ora DOS_SIZE+3
        beq @sz
        lda #$FF
        sta SIZEH,x
@sz:    inc count
        lda count
        cmp #MAXTUNES
        bcc @next
@r:     ; each tune's header: the title and the composer
        lda #0
        sta idx
@h:     lda idx
        cmp count
        bcs @done
        jsr header
        inc idx
        jmp @h
@done:  rts

; tune idx: read its header ($00-$7D) into LINK_BUF: the title, the composer, and
; whether it fits (where it loads, from the header, and how long it is, from its size)
header: ldx #0
@d:     lda dir,x
        beq @n
        sta pathbuf,x
        inx
        bne @d
@n:     lda idx
        jsr name_ptr
        ldy #0
@c:     lda (ptr),y
        sta pathbuf,x
        beq @open
        inx
        iny
        cpy #13
        bne @c
@open:  ldx idx
        lda #'?'
        sta KIND,x
        lda #<pathbuf
        ldx #>pathbuf
        ldy #0
        jsr K_OPEN
        bcs @r
        ldy #0
@rd:    jsr K_READ
        bcs @close
        sta LINK_BUF,y
        iny
        cpy #$7E                ; (a v2 header's $7C bytes, and a load address after it)
        bne @rd
        lda LINK_BUF+1          ; "PSID" / "RSID"
        cmp #'S'
        bne @close
        ldx idx
        lda LINK_BUF
        sta KIND,x
        lda idx                 ; the title ($16) and the composer ($36): 32 each
        jsr title_ptr
        ldy #0
@t:     lda LINK_BUF+$16,y
        sta (ptr),y
        lda LINK_BUF+$36,y
        sta (ptr2),y
        iny
        cpy #32
        bne @t
        jsr fits
@close: jsr K_CLOSE
@r:     rts

; Does tune idx fit? Its bytes go from `lo` to `hi`: not below $0800 (the player),
; not into $D000-$DFFF (I/O). If not: KIND = 'X'. (Bytes for the DOS's memory,
; $9B00-$9FFF, are fine: the player parks them in banked RAM.)
; (LINK_BUF: the header; +6/7 the data's offset, +8/9 the load address, big-endian)
fits:   ldx idx
        lda LINK_BUF+8
        sta lo+1
        lda LINK_BUF+9
        sta lo
        lda SIZEL,x             ; hi = the size - the offset
        sec
        sbc LINK_BUF+7
        sta hi
        lda SIZEH,x
        sbc LINK_BUF+6
        sta hi+1
        lda lo                  ; load address 0: the data's first 2 bytes are it
        ora lo+1
        bne @len
        ldy LINK_BUF+7
        cpy #$7C + 1
        bcs @no
        lda LINK_BUF,y
        sta lo
        lda LINK_BUF+1,y
        sta lo+1
        lda hi
        sec
        sbc #2
        sta hi
        bcs @len
        dec hi+1
@len:   lda hi                  ; hi = lo + the length - 1
        ora hi+1
        beq @no
        lda hi
        bne @dec
        dec hi+1
@dec:   dec hi
        clc
        lda hi
        adc lo
        sta hi
        lda hi+1
        adc lo+1
        sta hi+1
        bcs @no                 ; past $FFFF
        lda lo+1
        cmp #$08
        bcc @no
        lda hi+1                ; overlaps $D0-$DF: the last page >= $D0 and the first <= $DF
        cmp #$D0
        bcc @yes
        lda lo+1
        cmp #$E0
        bcc @no
@yes:   rts
@no:    lda #'X'
        sta KIND,x
        rts

; A = tune -> ptr = its name (NAMES + A x 13)   (X kept: the callers count a path in it)
name_ptr:
        sta tmp
        lda #<NAMES
        sta ptr
        lda #>NAMES
        sta ptr+1
@a:     lda tmp
        beq @r
        clc
        lda ptr
        adc #13
        sta ptr
        bcc @n
        inc ptr+1
@n:     dec tmp
        jmp @a
@r:     rts
; A = tune -> ptr = its title (TITLES + A x 32), ptr2 = its composer (AUTHORS + A x 32)
title_ptr:
        sta tmp
        lda #0
        sta ptr+1
        lda tmp
        asl
        asl
        asl
        rol ptr+1
        asl
        rol ptr+1
        asl
        rol ptr+1               ; x 32
        sta ptr
        sta ptr2
        lda ptr+1
        clc
        adc #>AUTHORS
        sta ptr2+1
        lda ptr+1
        clc
        adc #>TITLES
        sta ptr+1
        rts

; ---- The screen ------------------------------------------------------------------
screen: lda #FF                 ; clear (the kernel: all rows, scrolled back to row 0)
        jsr K_CHROUT
        lda #VC_ON - 1          ; (no cursor)
        sta VID_CURSOR
        lda #0
        sta row
        lda #1
        sta col
        lda #C_HEAD
        sta color
        lda #<t_head
        ldx #>t_head
        jsr text
        lda #1
        sta row
        lda #C_NORM
        sta color
        lda #<t_keys
        ldx #>t_keys
        jsr text
        lda count
        bne list
        lda #TOP_ROW
        sta row
        lda #<t_none
        ldx #>t_none
        jmp text
; the list: ROWS tunes from `top` (moved so that `sel` is on the screen)
list:   lda sel
        cmp top
        bcs @a
        sta top                 ; above the window: it starts there
@a:     lda top
        clc
        adc #ROWS
        cmp sel
        beq @b
        bcs @c
@b:     lda sel                 ; below it: the window ends there
        sec
        sbc #ROWS - 1
        sta top
@c:     lda #0
        sta idx
@row:   lda idx
        clc
        adc #TOP_ROW
        sta row
        lda idx
        clc
        adc top
        sta tmp
        cmp count
        bcs @blank
        tax
        lda #C_NORM
        ldy KIND,x
        cpy #'X'
        bne @col
        lda #C_DIM
@col:   cpx sel
        bne @set
        lda #C_SEL
@set:   sta color
        lda #1
        sta col
        lda tmp
        jsr entry
        jmp @nx
@blank: lda #C_NORM
        sta color
        lda #1
        sta col
        lda #<t_blank
        ldx #>t_blank
        jsr text
@nx:    inc idx
        lda idx
        cmp #ROWS
        bne @row
        rts

; tune A on the current row: " TITLE (32)  COMPOSER (32) " (or its file name)
entry:  sta tmp
        jsr at
        lda #' '
        jsr put
        ldx tmp
        lda KIND,x
        cmp #'?'
        beq @name
        lda tmp
        jsr title_ptr
        ldy #0
        jsr field
        lda #' '
        jsr put
        lda #' '
        jsr put
        lda ptr2
        sta ptr
        lda ptr2+1
        sta ptr+1
        ldy #0
        jsr field
        lda #' '
        jmp put
@name:  lda tmp
        jsr name_ptr
        ldy #0
        jsr field
        ldy #19
@sp:    lda #' '                ; (as wide as a title and a composer)
        jsr put
        dey
        bne @sp
        rts
; 32 characters from (ptr): the text, then spaces
field:  lda (ptr),y
        beq @sp
        cmp #$80
        bcc @a
        cmp #$C0                ; Latin-1 letters ("HÜLSBECK"): the plain ones
        bcc @dot
        and #$1F
        tax
        lda latin,x
        bne @q
@dot:   lda #'.'
        bne @q
@a:     cmp #$60                ; (lower case: show upper)
        bcc @p
        and #$DF
@p:     cmp #$20
        bcs @q
        lda #'.'
@q:     jsr put
        iny
        cpy #32
        bne field
        rts
@sp:    lda #' '
        jsr put
        iny
        cpy #32
        bne @sp
        rts

; a 0-terminated text (A/X) at row, col in color
text:   sta ptr
        stx ptr+1
        jsr at
        ldy #0
@l:     lda (ptr),y
        beq @r
        jsr put
        iny
        bne @l
@r:     rts
at:     lda col                 ; port 0 to (row, col) of the text map (2 bytes a cell)
        asl
        sta VID_ADDR_L
        lda row
        sta VID_ADDR_M
        lda #VID_INCR_1
        sta VID_ADDR_H
        rts
put:    sta VID_DATA
        lda color
        sta VID_DATA
        rts

; ---- What the player shows first: the tune's title, composer, release, where it goes
; (LINK_BUF: its header; lo/hi from `fits`)
info:   lda #<t_banner
        ldx #>t_banner
        jsr K_PUTS
        jsr K_CRLF
        ldx #$16                ; name, author, released: 32 characters each
        jsr hfield
        ldx #$36
        jsr hfield
        ldx #$56
        jsr hfield
        lda #<t_at
        ldx #>t_at
        jsr K_PUTS
        lda lo+1
        jsr K_PRBYTE
        lda lo
        jsr K_PRBYTE
        lda #'-'
        jsr K_CHROUT
        lda #'$'
        jsr K_CHROUT
        inc hi                  ; (the end: the byte after the last)
        bne @h
        inc hi+1
@h:     lda hi+1
        jsr K_PRBYTE
        lda hi
        jsr K_PRBYTE
        lda LINK_BUF+7          ; a v2 header's flags: the chip model (bits 4-5: 10 = 8580)
        cmp #$7C
        bcc @old
        lda LINK_BUF+$77
        and #$30
        cmp #$20
        bne @old
        lda #<t_8580
        ldx #>t_8580
        bne @m
@old:   lda #<t_6581
        ldx #>t_6581
@m:     jsr K_PUTS
        lda #<t_nkeys
        ldx #>t_nkeys
        jmp K_PUTS
hfield: ldy #32                 ; "  " and LINK_BUF+X: up to 32 characters or a 0
        lda #' '
        jsr K_CHROUT
        jsr K_CHROUT
@l:     lda LINK_BUF,x
        beq @e
        jsr K_CHROUT
        inx
        dey
        bne @l
@e:     jmp K_CRLF

; ---- The list on the serial port too (a terminal can't see the screen) ----------
to_serial:
        lda #0
        sta idx
@t:     lda idx
        cmp count
        bcs @r
        clc
        adc #'A'                ; (just a letter each, for reading along)
        jsr ser
        lda #' '
        jsr ser
        ldx idx
        lda KIND,x
        cmp #'?'
        beq @nm
        lda idx
        jsr title_ptr
        ldy #0
@c:     lda (ptr),y
        beq @nl
        jsr ser
        iny
        cpy #32
        bne @c
        beq @nl
@nm:    lda idx
        jsr name_ptr
        ldy #0
@c2:    lda (ptr),y
        beq @nl
        jsr ser
        iny
        bne @c2
@nl:    lda #CR
        jsr ser
        lda #LF
        jsr ser
        inc idx
        bne @t
@r:     rts
ser:    bit UART_STATUS
        bvc ser
        sta UART_DATA
        rts

dir:     .byte "/MUSIC/", 0
dir_only: .byte "/MUSIC", 0
t_head:  .byte "SIDPLAY: COMMODORE 64 MUSIC FROM /MUSIC", 0
t_keys:  .byte "UP/DOWN (W/S, PAD): CHOOSE   ENTER (X): PLAY   Q: BASIC   GREY: DOESN'T FIT", 0
t_banner: .byte FF, "SIDPLAY: C64 MUSIC", CR, LF, 0
t_at:    .byte "  AT $", 0
t_6581:  .byte ", 6581", CR, LF, 0
t_8580:  .byte ", 8580", CR, LF, 0
t_nkeys: .byte "  N/P: SONG  Q: QUIT  PAGE UP: STOP (ALWAYS)", CR, LF, 0
latin:   .byte "AAAAAAACEEEEIIIIDNOOOOOXOUUUUYPS"     ; $C0-$DF (and $E0-$FF)
pathbuf: .res 24
t_none:  .byte "NO .SID FILES IN /MUSIC", 0
t_blank: .res 70, ' '
         .byte 0

; ---- The player, copied to $0320 at the start ----------------------------------------
core:    .incbin "sidcore.prg", 2
.assert * - core <= $04E0, error, "the player doesn't fit in $0320-$07FF"
         .res $0500 - (* - core), 0

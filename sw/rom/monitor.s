; ============================================================================
; Mirage 64 — machine-language monitor (sw/rom/monitor.s)
; ============================================================================
; A monitor lets you look at memory, change it, and run code, by typing hex
; numbers. Its command language follows Steve Wozniak's famous 256-byte
; "Wozmon" from the Apple-1 (1976); this is our own implementation, with
; a few comforts added (backspace, lowercase, help, RTS returns to the prompt,
; stopping a long listing).
;
;   0300            show the byte at $0300            0300: A9
;   0300.0317       show a range, 8 bytes per line
;   .031F           continue the range to $031F
;   0300: A9 41     store bytes at $0300, $0301, ...
;   :20 E3 FF       continue storing after the last stored byte
;   0300R           run the program at $0300 (JSR: its RTS comes back here)
;   ?               help
;
; Several commands can share a line: "0300: A9 41 0300.0301"
;
; How it parses (Woz's idea): walk the line left to right. A hex number's
; meaning depends on the MODE set by the last punctuation seen:
;   no punctuation -> examine that address (it becomes the "open" address)
;   after '.'      -> show everything from the open address up to this one
;   after ':'      -> store this number as a byte at the next store address
; ============================================================================

.setcpu "6502"
.include "mirage64.inc"

.import chrin, chrout, chkin, crlf, prbyte, puts
.export monitor_cold, monitor_warm

IN_MAX     = 127                ; longest line (the buffer also holds the final CR)

MODE_XAM   = 0                  ; a number means: examine that address
MODE_BLOCK = 1                  ; after '.': show everything up to that address
MODE_STORE = 2                  ; after ':': store the number as a byte

.segment "ZEROPAGE"
xam:    .res 2                  ; the "open" address: last one examined
st:     .res 2                  ; where the next stored byte goes
hex:    .res 2                  ; the number being read
mode:   .res 1                  ; MODE_XAM / MODE_BLOCK / MODE_STORE
ysav:   .res 1                  ; where in the line the number started

.segment "BSS"
inbuf:  .res IN_MAX + 1         ; the line being typed ($0200)

.segment "CODE"

; ----------------------------------------------------------------------------
; Entry points
; ----------------------------------------------------------------------------
monitor_cold:                   ; after reset: say hello
        lda #<banner
        ldx #>banner
        jsr puts
monitor_warm:                   ; K_MONITOR, and after a program returns
        ldx #$FF                ; fresh stack: whatever ran before may have left a mess
        txs
        cld                     ; ... or switched on decimal mode

; ----------------------------------------------------------------------------
; Read one line into inbuf, with echo and simple editing.
; ----------------------------------------------------------------------------
prompt: jsr crlf
        lda #'*'
        jsr chrout
        ldy #0                  ; Y = how many characters are in the line
getch:  jsr chrin
        cmp #CR
        beq eol                 ; Enter: the line is complete
        cmp #BS
        beq rubout
        cmp #DEL                ; many terminals send DEL for the Backspace key
        beq rubout
        cmp #ESC
        beq cancel
        cmp #' '
        bcc getch               ; other control characters: ignore
        cmp #DEL
        bcs getch               ; $80-$FF: ignore
        cmp #'a'
        bcc @keep
        cmp #'z' + 1
        bcs @keep
        and #%11011111          ; lowercase -> uppercase (they differ only in bit 5)
@keep:  cpy #IN_MAX
        bcs getch               ; line full: ignore more characters
        sta inbuf,y
        iny
        jsr chrout              ; echo: the terminal shows what WE send, not what you type
        jmp getch

rubout: cpy #0
        beq getch               ; nothing to erase
        dey
        lda #BS                 ; back up, overwrite with a space, back up again
        jsr chrout
        lda #' '
        jsr chrout
        lda #BS
        jsr chrout
        jmp getch

cancel: lda #'\'                ; Wozmon's sign for "line cancelled"
        jsr chrout
        jmp prompt

eol:    sta inbuf,y             ; end the line with the CR (A = CR)

; ----------------------------------------------------------------------------
; Walk through the line, item by item.
; ----------------------------------------------------------------------------
        ldy #0
        lda #MODE_XAM
        sta mode
nextitem:
        lda inbuf,y
        cmp #CR
        beq @eol
        cmp #'.'
        beq setblock
        cmp #':'
        beq setstore
        cmp #'R'
        beq run
        cmp #'?'
        beq help
        cmp #' '
        beq skip
        jmp number              ; anything else should be a hex number
@eol:   jmp prompt              ; end of the line: next prompt
        ; (Branches only reach 127 bytes, so far-away targets need a JMP.)

setblock:
        lda #MODE_BLOCK
        sta mode
        iny
        jmp nextitem

setstore:
        lda #MODE_STORE
        sta mode
skip:   iny
        jmp nextitem

; ---- R: run the program at the open address ----------------------------------
; JSR to a JMP: when the program ends with RTS, it comes back here.
run:    jsr crlf                ; the program's output starts on a fresh line
        jsr @go
        jmp monitor_warm
@go:    jmp (xam)

help:   lda #<helptext
        ldx #>helptext
        jsr puts
        jmp prompt

error:  jsr crlf
        lda #'?'
        jsr chrout
        jmp prompt

        ; ---- A hex number: read its digits ------------------------------------
number: lda #0
        sta hex
        sta hex+1
        sty ysav
nexthex:
        lda inbuf,y
        jsr hexdigit            ; C = 0 and A = 0..15 if it's a hex digit
        bcs endhex
        asl                     ; move the digit to the top 4 bits of A ...
        asl
        asl
        asl
        ldx #4
@shift: asl                     ; ... then shift it into `hex` one bit at a time:
        rol hex                 ;     hex = hex * 16 + digit
        rol hex+1               ; (digits beyond 4 push the oldest ones out the top)
        dex
        bne @shift
        iny
        bne nexthex             ; (always taken: Y < 128)

endhex: cpy ysav
        beq error               ; not a single digit: we don't know this character
        lda mode
        cmp #MODE_STORE
        bne notstore

        ; ---- Store mode: put the byte at `st`, advance `st` -------------------
        lda hex
        ldx #0
        sta (st,x)              ; "indexed indirect" with X = 0: the byte AT address st
        inc st
        bne @next
        inc st+1
@next:  jmp nextitem

notstore:
        cmp #MODE_BLOCK
        beq xamnext             ; after '.': list from the open address up to `hex`

        ; ---- Examine mode: `hex` becomes the open AND the store address ---------
        lda hex
        sta xam
        sta st
        lda hex+1
        sta xam+1
        sta st+1
newline:                        ; start an output line: "AAAA:"
        jsr crlf
        lda xam+1
        jsr prbyte
        lda xam
        jsr prbyte
        lda #':'
        jsr chrout
prdata: lda #' '                ; then " DD" for the byte at xam
        jsr chrout
        ldx #0
        lda (xam,x)
        jsr prbyte
xamnext:
        lda #MODE_XAM           ; a range is done once; numbers mean "examine" again
        sta mode
        lda xam                 ; reached the end? (xam >= hex: 16-bit compare)
        cmp hex
        lda xam+1
        sbc hex+1
        bcs @done
        inc xam                 ; no: next address
        bne @mod8
        inc xam+1
@mod8:  lda xam
        and #%00000111          ; 8 bytes per line: a new line at every multiple of 8
        bne prdata
        jsr chkin               ; between lines: a key pressed? stop the listing
        bcc newline
        jmp prompt
@done:  jmp nextitem

; ----------------------------------------------------------------------------
; hexdigit: A = an ASCII character.
; If it's 0-9 or A-F: return C = 0 and A = its value 0..15. Otherwise C = 1.
; ----------------------------------------------------------------------------
hexdigit:
        cmp #'0'
        bcc @no
        cmp #'9' + 1
        bcc @digit              ; '0'..'9'
        cmp #'A'
        bcc @no
        cmp #'F' + 1
        bcs @no
        sbc #'A' - 10 - 1       ; 'A'..'F' -> 10..15 (carry is clear: subtracts one more)
        clc
        rts
@digit: sbc #'0' - 1            ; '0'..'9' -> 0..9 (carry is clear: subtracts one more)
        clc
        rts
@no:    sec
        rts

.segment "RODATA"
banner:
        .byte CR, LF, "MIRAGE 64 MONITOR", CR, LF
        .byte "? = HELP", 0
helptext:
        .byte CR, LF, "0300          SHOW ONE BYTE"
        .byte CR, LF, "0300.031F     SHOW A RANGE (ANY KEY STOPS)"
        .byte CR, LF, ".033F         CONTINUE THE RANGE"
        .byte CR, LF, "0300: A9 41   STORE BYTES"
        .byte CR, LF, ":8D 00 D6     CONTINUE STORING"
        .byte CR, LF, "0300R         RUN (RTS RETURNS HERE)"
        .byte CR, LF, "ESC CANCELS A LINE", 0

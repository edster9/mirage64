; ============================================================================
; Mirage 64 — BENCH: how fast can it draw? (sw/examples/bench.s)
; ============================================================================
;   RUN "BENCH"   (or POKE it to $C000 and SYS 49152)
;
; Five measurements at 25.2 MHz, each timed with the video chip's frame counter
; (60 per second), printed as the number of frames it took (in hex):
;
;   CPU   a counting loop: 64 x 256 x 256 turns of DEX/BNE (5 cycles each):
;         21 million cycles, to check the CPU's real speed
;   FILL  2 MB written into video memory through data port 0 (STA VID_DATA,
;         4 cycles each): how fast the CPU can clear or redraw a screen
;   READ  1 MB read back through the port: every read waits for its byte
;   PLOT  262,144 single pixels set at pseudo-random places in a 4-bit 320 x 240
;         bitmap: work out the byte's address, point the port at it, read it,
;         change one pixel, write it back (what any drawing game pays per pixel)
;   LINE  lines of every slope (Bresenham), pixel by pixel through PLOT's
;         routine: wireframe 3D (Elite's way of drawing)
;
; While it runs, layer 0 shows the bitmap ($08000, 4 bits per pixel, 320x240),
; so PLOT's dots and LINE's fan of lines appear on the screen. At the end layer 0
; goes off again and BASIC carries on. Turn the frame counts into rates with the
; work above (bytes, pixels) and 60 frames per second.
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"

ptr   = $02             ; (2)
cnt   = $04             ; (2) loop counters
cnt2  = $06
t0    = $07             ; the frame the test started on
px    = $08             ; (2) x 0..319
py    = $0A             ; y 0..239
pcol  = $0B             ; the color (0..15)
rnd   = $0C             ; (2) a 16-bit pseudo-random number
x0    = $0E             ; (2) line: start
y0    = $10
x1    = $11             ; (2) line: end
y1    = $13
dx    = $14             ; (2)
dy    = $16             ; (2)
err   = $18             ; (2)
sx    = $1A             ; +1 / -1 (as $01 / $FF)
sy    = $1B
ZPEND = $1C             ; ($02-$1B borrowed: saved and put back)

BITMAP = $8000          ; video address of the bitmap (TILEBASE $40)

.segment "LOADADDR"
        .word start
rowlo   = $CC00         ; the video address of each bitmap row (240 each; above the program)
rowhi   = $CD00
rowbank = $CE00
.segment "CODE"

start:  ldx #ZPEND-ptr-1        ; borrow $02-$1B: save them
@save:  lda ptr,x
        pha
        dex
        bpl @save
        lda SPEED
        pha
        lda #3                  ; 25.2 MHz
        sta SPEED
        lda #<t_title
        ldx #>t_title
        jsr K_PUTS
        jsr tables
        jsr layer_on

        ; ---- CPU ----------------------------------------------------------
        lda #<t_cpu
        ldx #>t_cpu
        jsr K_PUTS
        jsr sync
        lda #64
        sta cnt
@c1:    ldy #0
@c2:    ldx #0
@c3:    dex
        bne @c3
        dey
        bne @c2
        dec cnt
        bne @c1
        jsr report

        ; ---- FILL: 2 MB (32 x 64 KB) -------------------------------------
        lda #<t_fill
        ldx #>t_fill
        jsr K_PUTS
        jsr sync
        lda #32
        sta cnt2
@f0:    lda #0                  ; port 0 at $00000, step 1 (the whole first 64 KB)
        sta VID_ADDR_L
        sta VID_ADDR_M
        lda #VID_INCR_1
        sta VID_ADDR_H
        lda #0
        sta cnt                 ; 256 x 256 bytes
        ldy #0
        lda #$00                ; (writing 0s: the bitmap at $8000 becomes black)
@f1:    sta VID_DATA            ; 16 a turn
        sta VID_DATA
        sta VID_DATA
        sta VID_DATA
        sta VID_DATA
        sta VID_DATA
        sta VID_DATA
        sta VID_DATA
        sta VID_DATA
        sta VID_DATA
        sta VID_DATA
        sta VID_DATA
        sta VID_DATA
        sta VID_DATA
        sta VID_DATA
        sta VID_DATA
        dey
        bne @f1
        dec cnt
        lda cnt
        and #$0F                ; (256 turns of 16 = 4 KB; 16 of those = 64 KB)
        bne @f1b
        dec cnt2
        beq @fdone
        jmp @f0
@f1b:   lda #0
        jmp @f1
@fdone: jsr report

        ; ---- READ: 1 MB (16 x 64 KB) -------------------------------------
        lda #<t_read
        ldx #>t_read
        jsr K_PUTS
        jsr sync
        lda #16
        sta cnt2
@r0:    lda #0
        sta VID_ADDR_L
        sta VID_ADDR_M
        lda #VID_INCR_1
        sta VID_ADDR_H
        lda #0
        sta cnt
        ldy #0
@r1:    lda VID_DATA
        lda VID_DATA
        lda VID_DATA
        lda VID_DATA
        lda VID_DATA
        lda VID_DATA
        lda VID_DATA
        lda VID_DATA
        lda VID_DATA
        lda VID_DATA
        lda VID_DATA
        lda VID_DATA
        lda VID_DATA
        lda VID_DATA
        lda VID_DATA
        lda VID_DATA
        dey
        bne @r1
        dec cnt
        lda cnt
        and #$0F
        bne @r1
        dec cnt2
        bne @r0
        jsr report

        ; ---- PLOT: 4 x 65,536 pixels --------------------------------------
        lda #<t_plot
        ldx #>t_plot
        jsr K_PUTS
        jsr sync
        lda #$E1
        sta rnd
        lda #$AC
        sta rnd+1
        lda #4
        sta cnt2
@p0:    lda #0
        sta cnt
        sta cnt+1
@p1:    jsr random              ; x = 32 + 0..255, y = 56 + 0..127, color = 1..15
        lda rnd
        sta px
        lda #0
        sta px+1
        lda px
        clc
        adc #32
        sta px
        bcc @p2
        inc px+1
@p2:    lda rnd+1
        and #$7F
        clc
        adc #56
        sta py
        lda rnd+1
        lsr
        lsr
        lsr
        lsr
        ora #1
        sta pcol
        jsr plot
        inc cnt
        bne @p1
        inc cnt+1
        bne @p1
        dec cnt2
        bne @p0
        jsr report

        ; ---- LINE: a fan of lines from the middle, 4 times ----------------
        jsr clear_bitmap
        lda #<t_line
        ldx #>t_line
        jsr K_PUTS
        jsr sync
        lda #4
        sta cnt2
@l0:    lda #0
        sta cnt                 ; 0..255: around the edge of a 256 x 200 box
@l1:    lda #<160               ; from the middle
        sta x0
        lda #>160
        sta x0+1
        lda #120
        sta y0
        lda cnt                 ; to the edge: 4 sides of 64 points each
        jsr edge_point
        lda cnt2
        clc
        adc cnt
        and #$0F
        ora #1
        sta pcol
        jsr line
        inc cnt
        bne @l1
        dec cnt2
        bne @l0
        jsr report

        ; ---- Done ---------------------------------------------------------
        lda #LM_OFF             ; layer 0 off again
        sta VID_L0+LR_CONFIG
        lda #<t_done
        ldx #>t_done
        jsr K_PUTS
        pla
        sta SPEED
        ldx #0
@rest:  pla
        sta ptr,x
        inx
        cpx #ZPEND-ptr
        bne @rest
        rts

; ---- Wait for a new frame; remember it ----------------------------------------
sync:   lda VID_FRAME
@w:     cmp VID_FRAME
        beq @w
        lda VID_FRAME
        sta t0
        rts

; ---- Print the frames since sync (hex), and a new line ------------------------
report: lda VID_FRAME
        sec
        sbc t0
        jsr K_PRBYTE
        jmp K_CRLF

; ---- The row tables: BITMAP + y x 160 ------------------------------------------
tables: lda #<BITMAP
        sta ptr
        lda #>BITMAP
        sta ptr+1
        lda #0                  ; (bit 16 of the address)
        sta cnt
        ldy #0
@t:     lda ptr
        sta rowlo,y
        lda ptr+1
        sta rowhi,y
        lda cnt
        sta rowbank,y
        lda ptr
        clc
        adc #160
        sta ptr
        bcc @n
        inc ptr+1
        bne @n
        inc cnt
@n:     iny
        cpy #240
        bne @t
        rts

; ---- Layer 0: the bitmap, 4 bits, 320 x 240, behind the text --------------------
layer_on:
        jsr clear_bitmap
        lda #>BITMAP / 2        ; TILEBASE = $8000 / 512
        sta VID_L0+LR_TILEBASE
        lda #0
        sta VID_L0+LR_HSCROLL
        sta VID_L0+LR_HSCROLL+1
        lda #LM_BITMAP | LD_4BPP | LC_HSCALE | LC_VSCALE
        sta VID_L0+LR_CONFIG
        rts

; ---- Clear the bitmap (38,400 bytes) ---------------------------------------------
clear_bitmap:
        lda #<BITMAP
        sta VID_ADDR_L
        lda #>BITMAP
        sta VID_ADDR_M
        lda #VID_INCR_1
        sta VID_ADDR_H
        ldx #150                ; 150 x 256 = 38,400
        ldy #0
        lda #0
@c:     sta VID_DATA
        dey
        bne @c
        dex
        bne @c
        rts

; ---- A 16-bit pseudo-random number (rnd: x 75 + 74 mod 65537 would be nicer;
;      a Galois LFSR is enough here) -----------------------------------------------
random: lsr rnd+1
        ror rnd
        bcc @r
        lda rnd+1
        eor #$B4
        sta rnd+1
@r:     rts

; ---- PLOT: pixel (px, py) in color pcol --------------------------------------------
; The byte: BITMAP + py x 160 + px / 2; the left pixel is the high nibble.
plot:   lda px+1
        lsr
        lda px
        ror                     ; A = px / 2, C = px bit 0 (1 = the right pixel)
        php
        ldy py
        clc
        adc rowlo,y
        sta VID_ADDR_L
        lda rowhi,y
        adc #0
        sta VID_ADDR_M
        lda rowbank,y
        adc #0                  ; (step 0: read and write the same byte)
        sta VID_ADDR_H
        plp
        bcs @right
        lda VID_DATA            ; the left pixel: the high nibble
        and #$0F
        sta ptr
        lda pcol
        asl
        asl
        asl
        asl
        ora ptr
        sta VID_DATA
        rts
@right: lda VID_DATA            ; the right pixel: the low nibble
        and #$F0
        ora pcol
        sta VID_DATA
        rts

; ---- A point on the edge of a 256 x 200 box around the middle (A = 0..255) -----------
edge_point:
        tax
        and #$3F                ; position along the side: 0..63
        asl
        asl                     ; x 4: 0..252
        sta ptr
        txa
        and #$C0
        beq @top
        cmp #$40
        beq @right
        cmp #$80
        beq @bottom
@left:  lda #32                 ; x = 32, y = 20 + pos x 200/256 (about: pos x 3/4)
        sta x1
        lda #0
        sta x1+1
        jmp @yside
@right: lda #<288
        sta x1
        lda #>288
        sta x1+1
@yside: lda ptr
        lsr
        lsr
        sta ptr+1
        lda ptr
        sec
        sbc ptr+1               ; pos x 3/4
        clc
        adc #20
        sta y1
        rts
@top:   lda #20
        sta y1
        jmp @xside
@bottom:
        lda #219
        sta y1
@xside: lda ptr
        clc
        adc #32
        sta x1
        lda #0
        adc #0
        sta x1+1
        rts

; ---- LINE: from (x0, y0) to (x1, y1) in color pcol (Bresenham, any slope) -------------
; dx = |x1 - x0|, dy = -|y1 - y0|, err = dx + dy; each step: plot; e2 = 2 err;
; if e2 >= dy: err += dy, x += sx; if e2 <= dx: err += dx, y += sy.
line:   lda x1                  ; dx = |x1 - x0|, sx
        sec
        sbc x0
        sta dx
        lda x1+1
        sbc x0+1
        sta dx+1
        lda #1
        sta sx
        bit dx+1
        bpl @dxok
        lda #$FF
        sta sx
        lda #0
        sec
        sbc dx
        sta dx
        lda #0
        sbc dx+1
        sta dx+1
@dxok:  lda y1                  ; dy = -|y1 - y0|, sy
        sec
        sbc y0
        sta dy
        lda #0
        sbc #0
        sta dy+1
        lda #1
        sta sy
        bit dy+1
        bmi @dyneg
        lda #0                  ; dy = -dy
        sec
        sbc dy
        sta dy
        lda #0
        sbc dy+1
        sta dy+1
        jmp @dyok
@dyneg: lda #$FF
        sta sy
@dyok:  lda dx                  ; err = dx + dy
        clc
        adc dy
        sta err
        lda dx+1
        adc dy+1
        sta err+1
        lda x0
        sta px
        lda x0+1
        sta px+1
        lda y0
        sta py
@step:  jsr plot
        lda px                  ; at the end?
        cmp x1
        bne @go
        lda px+1
        cmp x1+1
        bne @go
        lda py
        cmp y1
        beq @end
@go:    lda err                 ; e2 = 2 err (in ptr)
        asl
        sta ptr
        lda err+1
        rol
        sta ptr+1
        ; if e2 >= dy (signed): err += dy, x += sx
        lda ptr
        cmp dy
        lda ptr+1
        sbc dy+1
        bvc @n1
        eor #$80
@n1:    bmi @noxs
        lda err
        clc
        adc dy
        sta err
        lda err+1
        adc dy+1
        sta err+1
        lda sx
        bmi @xdec
        inc px
        bne @noxs
        inc px+1
        jmp @noxs
@xdec:  lda px
        bne @xd2
        dec px+1
@xd2:   dec px
@noxs:  ; if e2 <= dx (signed): err += dx, y += sy
        lda dx
        cmp ptr
        lda dx+1
        sbc ptr+1
        bvc @n2
        eor #$80
@n2:    bmi @step
        lda err
        clc
        adc dx
        sta err
        lda err+1
        adc dx+1
        sta err+1
        lda py
        clc
        adc sy
        sta py
        jmp @step
@end:   rts

t_title: .byte "BENCH: FRAMES (1/60 S, HEX) AT 25.2 MHZ", CR, LF, 0
t_cpu:   .byte "CPU  (21M CYCLES)     ", 0
t_fill:  .byte "FILL (2 MB WRITTEN)   ", 0
t_read:  .byte "READ (1 MB READ)      ", 0
t_plot:  .byte "PLOT (262144 PIXELS)  ", 0
t_line:  .byte "LINE (1024 LINES)     ", 0
t_done:  .byte "DONE", CR, LF, 0

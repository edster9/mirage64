; ============================================================================
; Mirage 64 — ARENA, a top-down mini game for the blitter (sw/demos/arena.s)
; ============================================================================
;     RUN "DEMOS/ARENA"
;     pad or arrows (or W A S D): move     SPACE (CROSS): 8 more creatures
;     B (SQUARE): 8 fewer                  Q or ESC (SELECT): back to BASIC
;
; Phase 17, stage 3's proof: everything on the screen is drawn by the blitter
; ($D800), in a 4-bit picture (two pixels a byte), from images kept in video
; memory itself:
;   - the arena is built once from 16 x 16 tiles: copies inside video memory
;     (MODE COPY + SRCV), into a clean "background" picture
;   - every frame, in the picture not on the screen: where each object was
;     (two frames ago) is put back from the background (SRCV copies), then
;     every object is drawn from the image sheet with see-through pixels
;     (TRANS4: color 0 of a 4-bit image), mirrored when it faces left (SWAP4 +
;     a source walking backwards), and stretched or shrunk (the source's 16.8
;     steps) when a gem is taken or comes back
;   - far more objects than the 64 hardware sprites: these are "BOBs"
;     (blitter objects), as the Amiga called them
; Walk over the gems to collect them; the creatures just wander. The dashboard
; shows the objects, the pictures a second, and how much of each 60th of a
; second the work took (the 6502's part and the blitter's together). Every 5
; seconds it says so on the serial port too.
; It takes over the machine (loads at $1000) and leaves through BASIC's cold start.
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"

; ---- Video memory ------------------------------------------------------------
BUF0    = $02000                ; the two pictures: 4-bit, 320 x 176 (160 bytes a row)
BUF1    = $08E00
BACK    = $0FC00                ; the clean background (the same size)
SHEET   = $16C00                ; the images (16 x 16: 8 bytes x 16 rows, 128 bytes each)
VIEW_H  = 176
ROWB    = 160                   ; bytes a row
DASH    = 22                    ; the dashboard's first text row
C_DASH  = $6E
C_VAL   = $61
C_TITLE = $67
MAXOBJ  = 112                   ; objects at most (the player, the gems, creatures)
NGEMS   = 6
FIRSTC  = 1 + NGEMS             ; the first creature

; ---- Zero page (BASIC's: free while we run) -------------------------------------
tmp     = $10
tmp2    = $11
tmp3    = $12
tmp4    = $13
ptr     = $14                   ; (2)
back    = $16                   ; the picture being drawn: 0 or 1
padold  = $17
old_spd = $18
last_fr = $19
win_st  = $1A
secs    = $1B
nobj    = $1C                   ; objects in play
obj     = $1D
zi      = $1E                   ; an object's size (stretch table index)
mir     = $1F                   ; 1: mirrored
bx      = $20                   ; a box: x (bytes), y (rows), width (bytes), height
by      = $21
bw      = $22
bh      = $23
img     = $24
ta      = $25                   ; (3) a video address being built
mvx     = $28
mvy     = $29
rnd     = $2A                   ; (2)
score   = $2C                   ; (2)
stl     = $2E                   ; (2) a time stamp (scan lines)
t0      = $30                   ; (2)
lines   = $32                   ; (3) scan lines of work this second
frames  = $35                   ; pictures this second
pcolor  = $36
nw      = $37
num     = $38                   ; (2) a number to print
vx      = $3A                   ; (2) a move being tried (8.8)
vy      = $3C                   ; (2)
nx      = $3E                   ; (2) the new position (8.8)
ny      = $40                   ; (2)
busy    = $42                   ; last second's share (%)
fps     = $43

; ---- RAM ------------------------------------------------------------------------
OXF     = $3000                 ; objects: x (bytes, 8.8: fraction, whole), y (rows, 8.8)
OXB     = $3080
OYF     = $3100
OYB     = $3180
OVX     = $3200                 ;   velocity (signed: 64 = a pixel a frame)
OVY     = $3280
OKIND   = $3300                 ;   0 player, 1 gem, 2 creature
OZT     = $3380                 ;   gems: 0 there, 1..16 being taken, $80+: coming back
OFACE   = $3400                 ;   1: facing left (drawn mirrored)
OTURN   = $3480                 ;   creatures: frames until they turn
RX      = $3600                 ; boxes drawn in each picture: picture x 128 + n
RY      = $3700
RW      = $3800
RH      = $3900
RN      = $3A00                 ; (2) how many
pal_save = $3B00                ; (512) the palette, put back when we leave
decbuf  = $3D00                 ; (5)

.segment "LOADADDR"
        .word start
.segment "CODE"

start:  cld
        lda SPEED
        sta old_spd
        lda #3
        sta SPEED
        jsr save_palette
        jsr set_palette
        jsr text_setup
        lda #0
        sta VID_SPRITES
        sta VID_BACKDROP
        sta VID_L0+LR_HSCROLL
        sta VID_L0+LR_VSCROLL
        sta VID_L0+LR_VSCROLL+1
        sta RN
        sta RN+1
        sta score
        sta score+1
        sta padold
        lda #$20                ; palette offset 2: the bitmap's 16 colors are entries 32..47
        sta VID_L0+LR_HSCROLL+1
        lda #$A5
        sta rnd
        lda #$3C
        sta rnd+1
        jsr build                ; the sheet, the background, both pictures
        lda #<(BUF0 >> 9)
        sta VID_L0+LR_TILEBASE
        lda #LM_BITMAP | LD_4BPP | LC_HSCALE | LC_VSCALE
        sta VID_L0+LR_CONFIG
        jsr init_objects
        lda #1
        sta back
        lda VID_FRAME
        sta last_fr
        sta win_st
        lda #0
        sta lines
        sta lines+1
        sta lines+2
        sta frames
        sta secs
        lda #<t_banner
        ldx #>t_banner
        jsr ser_puts

frame:  jsr stamp
        lda stl
        sta t0
        lda stl+1
        sta t0+1
        jsr move_all
        jsr restore
        jsr draw_all
@w:     bit BLT_STATUS          ; the picture is done when the blitter is
        bmi @w
        jsr stamp
        ldx #t0
        ldy #stl
        jsr elapsed             ; A/X = scan lines this picture took
        clc
        adc lines
        sta lines
        txa
        adc lines+1
        sta lines+1
        bcc @nc
        inc lines+2
@nc:    inc frames
        jsr flip
        jsr keys
        lda VID_FRAME
        sec
        sbc win_st
        cmp #60
        bcc frame
        lda VID_FRAME
        sta win_st
        jsr second
        jmp frame

; ============================================================================
; The blitter's jobs
; ============================================================================
; ta (3 bytes) = video address A (17 bits, low/mid/high in Y, X; bit 16 in A) + row by x 160 + bx
at_box: ldx by
        clc
        lda ROWL,x
        adc bx
        sta ta
        lda ROWH,x
        adc #0
        sta ta+1
        rts                     ; (then the picture's base is added: see the callers)

; Put this picture's boxes back from the background (copies inside video memory)
restore:
        lda #1
        sta BLT_DSTEP
        lda #0
        sta BLT_DSTEP+1
        sta BLT_SSTEP           ; source: +1.00 a byte, +160.00 a row
        sta BLT_SSTEP+2
        sta BLT_SROW
        sta BLT_SROW+2
        sta BLT_DROW+1
        sta BLT_HEIGHT+1
        sta BLT_WIDTH+1
        sta BLT_VALUE
        sta BLT_SRC             ; (the fraction)
        sta BLT_SRFRAC          ; (whole rows only)
        lda #1
        sta BLT_SSTEP+1
        lda #ROWB
        sta BLT_SROW+1
        sta BLT_DROW
        lda #BM_COPY | BM_SRCV
        sta BLT_MODE
        ldx back
        lda RN,x
        beq @r
        sta tmp4
        lda #0
        sta RN,x
        txa
        lsr
        ror                     ; picture x 128: the first box
        sta tmp3
@b:     ldy tmp3
        lda RX,y
        sta bx
        lda RY,y
        sta by
        lda RW,y
        sta BLT_WIDTH
        lda RH,y
        sta BLT_HEIGHT
        jsr at_box
        ldx back                ; the destination: this picture + the box
        clc
        lda ta
        sta BLT_DST
        lda ta+1
        adc bufmid,x
        sta BLT_DST+1
        lda #0
        adc #0
        sta BLT_DST+2
        clc                     ; the source: the background + the same box
        lda ta
        adc #<BACK
        sta BLT_SRC+1
        lda ta+1
        adc #>(BACK & $FFFF)
        sta BLT_SRC+2
        lda #^BACK
        adc #0
        sta BLT_SRCB
        sta BLT_GO
        inc tmp3
        dec tmp4
        bne @b
@r:     rts
bufmid: .byte >(BUF0 & $FFFF), >(BUF1 & $FFFF)   ; (both below $10000)

; Draw every object, the last one first (the player, object 0, on top)
draw_all:
        lda #0
        sta BLT_DSTEP+1
        sta BLT_DROW+1
        sta BLT_HEIGHT+1
        sta BLT_WIDTH+1
        sta BLT_VALUE           ; color 0: see-through
        lda #1
        sta BLT_DSTEP
        lda #ROWB
        sta BLT_DROW
        lda #8                  ; an image's row: 8 bytes
        sta BLT_SRSTRIDE
        ldx nobj
@o:     dex
        stx obj
        jsr draw_obj
        ldx obj
        bne @o
        rts

; Object X: its image, size and box; one blitter job
draw_obj:
        lda OKIND,x
        bne @nplayer
        lda #IMG_PLAYER
        sta img
        lda #ZNORMAL
        sta zi
        jmp @go
@nplayer:
        cmp #1
        bne @crea
        lda #IMG_GEM            ; a gem: its size from its state
        sta img
        lda OZT,x
        bne @anim
        lda #ZNORMAL
        sta zi
        jmp @go
@anim:  bmi @back
        lsr                     ; being taken: grows (1..16 -> sizes 4..12)
        clc
        adc #ZNORMAL
        cmp #ZN
        bcc @z
        lda #ZN - 1
@z:     sta zi
        jmp @go
@back:  and #$7F                ; coming back: grows from nothing to its size
        lsr
        sta zi
        jmp @go
@crea:  lda VID_FRAME           ; a creature: two steps of its walk
        lsr
        lsr
        lsr
        eor obj
        and #1
        clc
        adc #IMG_CREA0
        sta img
        lda #ZNORMAL
        sta zi
@go:    ldx obj
        lda OFACE,x
        sta mir
        ; the box: centered on the object, inside the picture
        ldy zi
        lda ZW,y
        sta bw
        lda ZH,y
        sta bh
        lda bw
        lsr
        sta tmp
        lda OXB,x
        clc
        adc #4                  ; the object's middle (bytes)
        sec
        sbc tmp
        bcs @x1
        lda #0
@x1:    sta bx
        clc
        adc bw
        cmp #ROWB + 1
        bcc @x2
        lda #ROWB
        sec
        sbc bw
        sta bx
@x2:    lda bh
        lsr
        sta tmp
        lda OYB,x
        clc
        adc #8                  ; (rows)
        sec
        sbc tmp
        bcs @y1
        lda #0
@y1:    sta by
        clc
        adc bh
        cmp #VIEW_H + 1
        bcc @y2
        lda #VIEW_H
        sec
        sbc bh
        sta by
@y2:    ; remember the box (to put back two pictures later)
        ldx back
        lda RN,x
        cmp #MAXOBJ
        bcs @nobox
        inc RN,x
        sta tmp
        txa
        lsr
        ror
        ora tmp
        tay
        lda bx
        sta RX,y
        lda by
        sta RY,y
        lda bw
        sta RW,y
        lda bh
        sta RH,y
@nobox: lda bw
        sta BLT_WIDTH
        lda bh
        sta BLT_HEIGHT
        jsr at_box
        ldx back
        clc
        lda ta
        sta BLT_DST
        lda ta+1
        adc bufmid,x
        sta BLT_DST+1
        lda #0
        adc #0
        sta BLT_DST+2
        ; the source: the image (SHEET + img x 128), stepping by the size's 16.8 steps
        ldy zi
        lda img
        lsr
        sta tmp                 ; img x 128 = (img / 2) x 256 + (img & 1) x 128
        lda #0
        ror
        sta tmp2
        lda mir
        bne @mir
        lda #0
        sta BLT_SRC
        lda #<SHEET
        clc
        adc tmp2
        sta BLT_SRC+1
        lda #>(SHEET & $FFFF)
        adc tmp
        sta BLT_SRC+2
        lda ZSSL,y
        sta BLT_SSTEP
        lda ZSSH,y
        sta BLT_SSTEP+1
        lda #0
        sta BLT_SSTEP+2
        lda #BM_COPY | BM_SRCV | BM_TRANS4
        jmp @mode
@mir:   lda #$FF                ; mirrored: from the row's last byte backwards (x.FF), pixels swapped
        sta BLT_SRC
        lda #<(SHEET + 7)
        clc
        adc tmp2
        sta BLT_SRC+1
        lda #>((SHEET + 7) & $FFFF)
        adc tmp
        sta BLT_SRC+2
        sec
        lda #0
        sbc ZSSL,y
        sta BLT_SSTEP
        lda #0
        sbc ZSSH,y
        sta BLT_SSTEP+1
        lda #$FF
        sta BLT_SSTEP+2
        lda #BM_COPY | BM_SRCV | BM_TRANS4 | BM_SWAP4
@mode:  sta BLT_MODE
        lda #^SHEET
        sta BLT_SRCB
        lda #0                  ; the rows: whole ones (x 8 bytes) and the fraction
        sta BLT_SROW
        sta BLT_SROW+2
        lda ZSRM,y
        sta BLT_SROW+1
        lda ZRF,y
        sta BLT_SRFRAC
        sta BLT_GO
        rts

; ---- Setting up: the sheet into video memory, the background, both pictures ------
build:  ; the sheet: one copy from main RAM
        lda #<SHEET
        sta BLT_DST
        lda #>(SHEET & $FFFF)
        sta BLT_DST+1
        lda #^SHEET
        sta BLT_DST+2
        lda #0
        sta BLT_SRC
        sta BLT_SSTEP
        sta BLT_SSTEP+2
        sta BLT_DSTEP+1
        sta BLT_HEIGHT+1
        sta BLT_SRCB
        sta BLT_SRFRAC
        lda #<SHEETDATA
        sta BLT_SRC+1
        lda #>SHEETDATA
        sta BLT_SRC+2
        lda #1
        sta BLT_SSTEP+1
        sta BLT_DSTEP
        sta BLT_HEIGHT
        lda #<SHEETBYTES
        sta BLT_WIDTH
        lda #>SHEETBYTES
        sta BLT_WIDTH+1
        lda #BM_COPY
        sta BLT_MODE
        sta BLT_GO
        ; the background: a tile a job (copies inside video memory)
        lda #8
        sta BLT_WIDTH
        lda #0
        sta BLT_WIDTH+1
        sta BLT_DROW+1
        sta BLT_SROW
        sta BLT_SROW+2
        lda #16
        sta BLT_HEIGHT
        lda #ROWB
        sta BLT_DROW
        lda #8                  ; the source: 8 bytes a row
        sta BLT_SROW+1
        lda #BM_COPY | BM_SRCV
        sta BLT_MODE
        lda #^SHEET
        sta BLT_SRCB
        lda #0
        sta tmp3                ; the tile: row ...
@ty:    lda #0
        sta tmp4                ; ... column
@tx:    lda tmp3                ; the map's entry: row x 20 + column
        asl
        asl
        sta tmp
        asl
        asl
        clc
        adc tmp
        adc tmp4
        tay
        lda MAP,y
        lsr
        sta tmp
        lda #0
        ror
        clc
        adc #<SHEET
        sta BLT_SRC+1
        lda #>(SHEET & $FFFF)
        adc tmp
        sta BLT_SRC+2
        lda tmp3                ; where: BACK + row x 16 x 160 + column x 8
        asl
        asl
        asl
        asl
        sta by
        lda tmp4
        asl
        asl
        asl
        sta bx
        jsr at_box
        clc
        lda ta
        adc #<BACK
        sta BLT_DST
        lda ta+1
        adc #>(BACK & $FFFF)
        sta BLT_DST+1
        lda #^BACK
        adc #0
        sta BLT_DST+2
        sta BLT_GO
        inc tmp4
        lda tmp4
        cmp #20
        bne @tx
        inc tmp3
        lda tmp3
        cmp #11
        bne @ty
        ; both pictures: the background, whole
        ldx #0
@p:     stx tmp
        lda #0
        sta BLT_DST
        sta BLT_DST+2
        sta BLT_SRC
        sta BLT_SSTEP
        sta BLT_SSTEP+2
        sta BLT_HEIGHT+1
        lda bufmid,x
        sta BLT_DST+1
        lda #<BACK
        sta BLT_SRC+1
        lda #>(BACK & $FFFF)
        sta BLT_SRC+2
        lda #^BACK
        sta BLT_SRCB
        lda #1
        sta BLT_SSTEP+1
        sta BLT_HEIGHT
        lda #<(ROWB * VIEW_H)
        sta BLT_WIDTH
        lda #>(ROWB * VIEW_H)
        sta BLT_WIDTH+1
        sta BLT_GO
        ldx tmp
        inx
        cpx #2
        bne @p
@w:     bit BLT_STATUS
        bmi @w
        rts

; ============================================================================
; The objects
; ============================================================================
init_objects:
        lda #0                  ; the player: in the middle, below the center block
        sta OKIND
        sta OZT
        sta OFACE
        sta OXF
        sta OYF
        lda #76
        sta OXB
        lda #120
        sta OYB
        ldx #1
@g:     lda #1                  ; the gems
        sta OKIND,x
        jsr place
        lda #0
        sta OZT,x
        sta OFACE,x
        sta OVX,x
        sta OVY,x
        inx
        cpx #FIRSTC
        bne @g
        stx nobj
        lda #16                 ; and 16 creatures
        jmp add_creatures

; A free spot for object X: random, not in a wall, not too near the player
place:  jsr random
        and #127
        clc
        adc #8
        sta OXB,x               ; (8..135 bytes)
        jsr random
        and #127
        clc
        adc #16
        sta OYB,x               ; (16..143 rows)
        lda #0
        sta OXF,x
        sta OYF,x
        lda OXB,x
        sta nx+1
        lda OYB,x
        sta ny+1
        jsr wall_at
        bcs place
        rts

; Add A creatures (up to MAXOBJ objects)
add_creatures:
        sta tmp4
@a:     ldx nobj
        cpx #MAXOBJ
        bcs @r
        lda #2
        sta OKIND,x
        jsr place
        jsr new_dir
        inc nobj
        dec tmp4
        bne @a
@r:     rts

; Creature X: a new direction (and how long until the next one)
new_dir:
        jsr random
        and #15
        tay
        lda DIRX,y
        cmp #$80
        ror                     ; (half speed: a pixel every two frames ... and so on)
        sta OVX,x
        lda DIRY,y
        cmp #$80
        ror
        sta OVY,x
        lda #0
        sta OFACE,x
        lda OVX,x
        bpl @f
        inc OFACE,x             ; moving left: mirrored
@f:     jsr random
        and #63
        clc
        adc #30
        sta OTURN,x
        rts

move_all:
        jsr move_player
        ldx #1
@o:     stx obj
        lda OKIND,x
        cmp #1
        bne @c
        jsr gem_step
        jmp @n
@c:     jsr crea_step
@n:     ldx obj
        inx
        cpx nobj
        bne @o
        rts

; The player: the pad or the keys, 1.5 pixels a frame; walls stop it
KEY_RIGHT = 79
KEY_LEFT  = 80
KEY_DOWN  = 81
KEY_UP    = 82
KEY_W     = 26
KEY_A     = 4
KEY_S     = 22
KEY_D     = 7
.define KEYBIT(n) KBD_KEYS + (n) / 8
.define KEYMASK(n) 1 << ((n) & 7)
move_player:
        lda #0
        sta mvx
        sta mvy
        lda PAD1
        ora PAD2
        sta tmp
        and #%10000000          ; LEFT
        bne @l
        lda KEYBIT(KEY_LEFT)
        and #KEYMASK(KEY_LEFT)
        bne @l
        lda KEYBIT(KEY_A)
        and #KEYMASK(KEY_A)
        beq @nl
@l:     dec mvx
@nl:    lda tmp
        and #%00100000          ; RIGHT
        bne @r
        lda KEYBIT(KEY_RIGHT)
        and #KEYMASK(KEY_RIGHT)
        bne @r
        lda KEYBIT(KEY_D)
        and #KEYMASK(KEY_D)
        beq @nr
@r:     inc mvx
@nr:    lda tmp
        and #%00010000          ; UP
        bne @u
        lda KEYBIT(KEY_UP)
        and #KEYMASK(KEY_UP)
        bne @u
        lda KEYBIT(KEY_W)
        and #KEYMASK(KEY_W)
        beq @nu
@u:     dec mvy
@nu:    lda tmp
        and #%01000000          ; DOWN
        bne @dn
        lda KEYBIT(KEY_DOWN)
        and #KEYMASK(KEY_DOWN)
        bne @dn
        lda KEYBIT(KEY_S)
        and #KEYMASK(KEY_S)
        beq @nd
@dn:    inc mvy
@nd:    ldx #0
        lda mvx
        beq @nf
        bpl @fr
        lda #1
        sta OFACE
        lda #<-96               ; 1.5 pixels a frame (velocity 96)
        jmp @sx
@fr:    lda #0
        sta OFACE
        lda #96
        jmp @sx
@nf:    lda #0
@sx:    sta OVX
        lda mvy
        beq @ny
        bpl @dd
        lda #<-96
        jmp @sy
@dd:    lda #96
        jmp @sy
@ny:    lda #0
@sy:    sta OVY
        jsr step_x
        jmp step_y

; Velocity -> 8.8 deltas: x (bytes) = v x 2 / 256, y (rows) = v x 4 / 256
vel_x:  lda OVX,x
        sta vx
        lda #0
        bit vx
        bpl @p
        lda #$FF
@p:     sta vx+1
        asl vx
        rol vx+1
        rts
vel_y:  lda OVY,x
        sta vy
        lda #0
        bit vy
        bpl @p
        lda #$FF
@p:     sta vy+1
        asl vy
        rol vy+1
        asl vy
        rol vy+1
        rts

; Try moving object X along x / y; C = 1: blocked (a wall), not moved
step_x: jsr vel_x
        clc
        lda OXF,x
        adc vx
        sta nx
        lda OXB,x
        adc vx+1
        sta nx+1
        lda OYB,x
        sta ny+1
        jsr wall_at
        bcs @r
        lda nx
        sta OXF,x
        lda nx+1
        sta OXB,x
        clc
@r:     rts
step_y: jsr vel_y
        clc
        lda OYF,x
        adc vy
        sta ny
        lda OYB,x
        adc vy+1
        sta ny+1
        lda OXB,x
        sta nx+1
        jsr wall_at
        bcs @r
        lda ny
        sta OYF,x
        lda ny+1
        sta OYB,x
        clc
@r:     rts

; Is any corner of the 12 x 12 box at (nx+1 bytes, ny+1 rows) in a wall (or out)? C = 1: yes
wall_at:
        lda nx+1
        cmp #150                ; (off the picture, or wrapped round: a wall)
        bcs @yes
        lda ny+1
        cmp #162
        bcs @yes
        stx tmp2
        lda nx+1                ; columns: (x + 1) / 8, (x + 6) / 8
        clc
        adc #1
        lsr
        lsr
        lsr
        sta tmp
        lda ny+1                ; rows: (y + 2) / 16, (y + 13) / 16
        clc
        adc #2
        jsr @row
        bcs @y2
        lda ny+1
        clc
        adc #13
        jsr @row
@y2:    ldx tmp2
        rts
@yes:   sec
        rts
@row:   lsr                     ; A = a pixel row: its tiles at both columns
        lsr
        lsr
        lsr
        tax
        lda ROW20,x
        clc
        adc tmp                 ; the left column
        tay
        lda SOLID,y
        bne @hit
        lda nx+1
        clc
        adc #6
        lsr
        lsr
        lsr
        sec
        sbc tmp                 ; (the right column: the same or the next)
        beq @free
        lda SOLID+1,y
        bne @hit
@free:  clc
        rts
@hit:   sec
        rts
ROW20:  .byte 0, 20, 40, 60, 80, 100, 120, 140, 160, 180, 200

; A creature: walk; a wall: turn round on that axis; now and then a new direction
crea_step:
        jsr step_x
        bcc @y
        lda #0                  ; blocked: the other way (and face it)
        sec
        sbc OVX,x
        sta OVX,x
        lda OFACE,x
        eor #1
        sta OFACE,x
@y:     jsr step_y
        bcc @t
        lda #0
        sec
        sbc OVY,x
        sta OVY,x
@t:     dec OTURN,x
        bne @r
        jsr new_dir
@r:     rts

; A gem: taken when the player comes near; then it grows away, and comes back elsewhere
gem_step:
        lda OZT,x
        beq @there
        bmi @back
        inc OZT,x               ; being taken: 1..16
        lda OZT,x
        cmp #17
        bcc @r
        jsr place               ; gone: back somewhere else, growing
        lda #$80
        sta OZT,x
@r:     rts
@back:  inc OZT,x               ; coming back: $80 + 0 .. 2 x ZNORMAL
        lda OZT,x
        and #$7F
        cmp #ZNORMAL * 2
        bcc @r
        lda #0
        sta OZT,x
        rts
@there: lda OXB,x               ; near the player? (within 5 bytes and 10 rows)
        sec
        sbc OXB
        bcs @px
        eor #$FF
        adc #1
@px:    cmp #5
        bcs @r
        lda OYB,x
        sec
        sbc OYB
        bcs @py
        eor #$FF
        adc #1
@py:    cmp #10
        bcs @r
        lda #1                  ; taken
        sta OZT,x
        inc score
        bne @s
        inc score+1
@s:     rts

random: lda rnd                 ; 16-bit LFSR (taps 16, 14, 13, 11)
        lsr rnd+1
        ror rnd
        bcc @n
        lda rnd+1
        eor #$B4
        sta rnd+1
@n:     lda rnd
        rts

; ============================================================================
; Showing the picture, the keys, the clock
; ============================================================================
flip:   lda #VI_VSYNC
        sta VID_ISR
@w:     lda VID_ISR
        and #VI_VSYNC
        beq @w
        ldx back
        lda tbase,x
        sta VID_L0+LR_TILEBASE
        txa
        eor #1
        sta back
        rts
tbase:  .byte <(BUF0 >> 9), <(BUF1 >> 9)

keys:   jsr K_CHKIN
        bcc @pad
        cmp #' '
        beq @more
        cmp #'B'
        beq @less
        cmp #'b'
        beq @less
        cmp #'Q'
        beq @quit
        cmp #'q'
        beq @quit
        cmp #27
        beq @quit
        rts
@pad:   lda PAD1
        ora PAD2
        tax
        eor padold
        stx padold
        and padold
        lsr                     ; SELECT
        bcs @quit
        lda PAD1H
        ora PAD2H
        tax
        eor padold2
        stx padold2
        and padold2
        asl                     ; SQUARE (bit 7)
        bcs @less
        asl                     ; CROSS (bit 6)
        bcs @more
        rts
@more:  lda #8
        jmp add_creatures
@less:  lda nobj
        sec
        sbc #8
        cmp #FIRSTC
        bcs @l
        lda #FIRSTC
@l:     sta nobj
        rts
@quit:  jmp leave
padold2: .byte 0

; The time now, in scan lines: (frame mod 64) x 525 + line
stamp:  lda VID_FRAME
        sta tmp
        lda VID_LINE_HI
        sta tmp2
        lda VID_LINE
        sta tmp3
        lda VID_LINE_HI
        cmp tmp2
        bne stamp
        lda VID_FRAME
        cmp tmp
        bne stamp
        and #63
        tax
        clc
        lda tmp3
        adc F525L,x
        sta stl
        lda tmp2
        and #3
        adc F525H,x
        sta stl+1
        rts
; A/X = (zero page Y) - (zero page X), in scan lines (the clock wraps at 64 frames)
elapsed:
        sec
        lda 0,y
        sbc 0,x
        sta tmp
        lda 1,y
        sbc 1,x
        bcs @pos
        tax
        lda tmp
        clc
        adc #<(64 * 525)
        sta tmp
        txa
        adc #>(64 * 525)
@pos:   tax
        lda tmp
        rts

; A second is over: the dashboard (and every 5 seconds, the serial port)
second: lda frames
        sta fps
        lda #0                  ; busy % = lines / 315 (31,500 lines a second)
        sta busy
@d:     lda lines
        sec
        sbc #<315
        tax
        lda lines+1
        sbc #>315
        tay
        lda lines+2
        sbc #0
        bcc @dd
        sta lines+2
        sty lines+1
        stx lines
        inc busy
        jmp @d
@dd:    lda #0
        sta lines
        sta lines+1
        sta lines+2
        sta frames
        lda #C_VAL
        sta pcolor
        lda nobj
        sta num
        lda #0
        sta num+1
        lda #DASH+2
        ldx #9
        ldy #3
        jsr put_at
        lda fps
        sta num
        lda #DASH+2
        ldx #20
        ldy #2
        jsr put_at
        lda busy
        sta num
        lda #DASH+2
        ldx #32
        ldy #3
        jsr put_at
        lda score
        sta num
        lda score+1
        sta num+1
        lda #DASH+3
        ldx #9
        ldy #5
        jsr put_at
        inc secs
        lda secs
        cmp #5
        bcc @r
        lda #0
        sta secs
        lda #<t_sobj
        ldx #>t_sobj
        jsr ser_puts
        lda nobj
        jsr ser_num
        lda #<t_sfps
        ldx #>t_sfps
        jsr ser_puts
        lda fps
        jsr ser_num
        lda #<t_sbusy
        ldx #>t_sbusy
        jsr ser_puts
        lda busy
        jsr ser_num
        lda #<t_spct
        ldx #>t_spct
        jmp ser_puts
@r:     rts

; ---- Text: the dashboard on the text layer ---------------------------------------
text_setup:
        lda #VM_40COL
        sta VID_MODE
        lda #0
        sta VID_SCROLL
        sta VID_CURSOR
        sta VID_ADDR_L
        sta VID_ADDR_M
        lda #VID_INCR_1
        sta VID_ADDR_H
        ldx #0
@row:   ldy #128
        lda #$01                ; (above the dashboard: see-through, the picture shows)
        cpx #DASH
        bcc @c
        lda #C_DASH
@c:     sta tmp
@cell:  lda #' '
        sta VID_DATA
        lda tmp
        sta VID_DATA
        dey
        bne @cell
        inx
        cpx #32
        bne @row
        lda #C_TITLE
        sta pcolor
        lda #DASH
        ldx #1
        ldy #<t_title
        sty ptr
        ldy #>t_title
        sty ptr+1
        jsr print_at
        lda #C_DASH
        sta pcolor
        lda #DASH+2
        ldx #1
        ldy #<t_stat
        sty ptr
        ldy #>t_stat
        sty ptr+1
        jsr print_at
        lda #DASH+3
        ldx #1
        ldy #<t_score
        sty ptr
        ldy #>t_score
        sty ptr+1
        jsr print_at
        lda #DASH+5
        ldx #1
        ldy #<t_keys
        sty ptr
        ldy #>t_keys
        sty ptr+1
        jsr print_at
        lda #DASH+6
        ldx #1
        ldy #<t_keys2
        sty ptr
        ldy #>t_keys2
        sty ptr+1
        jmp print_at

; num (16 bits) at row A, column X, Y digits (right-aligned, leading spaces)
put_at: sty nw
        jsr text_pos
        jsr to_dec
        lda #5
        sec
        sbc nw
        tax
@l:     lda decbuf,x
        jsr put_ch
        inx
        cpx #5
        bne @l
        rts
; num -> decbuf: 5 characters, leading zeros as spaces
to_dec: ldy #0
@d:     ldx #'0'
@s:     lda num
        sec
        sbc p10l,y
        sta tmp
        lda num+1
        sbc p10h,y
        bcc @n
        sta num+1
        lda tmp
        sta num
        inx
        jmp @s
@n:     txa
        sta decbuf,y
        iny
        cpy #5
        bne @d
        ldy #0                  ; leading zeros -> spaces (not the last digit)
@z:     lda decbuf,y
        cmp #'0'
        bne @r
        lda #' '
        sta decbuf,y
        iny
        cpy #4
        bne @z
@r:     rts
p10l:   .byte <10000, <1000, <100, <10, <1
p10h:   .byte >10000, >1000, >100, >10, >1
print_at:
        jsr text_pos
        ldy #0
@l:     lda (ptr),y
        beq @r
        jsr put_ch
        iny
        bne @l
@r:     rts
put_ch: sta VID_DATA
        lda pcolor
        sta VID_DATA
        rts
text_pos:
        sta VID_ADDR_M
        txa
        asl
        sta VID_ADDR_L
        lda #VID_INCR_1
        sta VID_ADDR_H
        rts

; ---- The serial port, directly (the kernel's CHROUT would print on our screen too) --
ser_putc:
        bit UART_STATUS
        bvc ser_putc
        sta UART_DATA
        rts
ser_puts:
        sta ptr
        stx ptr+1
        ldy #0
@l:     lda (ptr),y
        beq @r
        jsr ser_putc
        iny
        bne @l
@r:     rts
ser_num:                        ; A, without leading spaces
        sta num
        lda #0
        sta num+1
        jsr to_dec
        ldx #0
@sk:    lda decbuf,x
        cmp #' '
        bne @p
        inx
        bne @sk
@p:     lda decbuf,x
        jsr ser_putc
        inx
        cpx #5
        bne @p
        rts

; ============================================================================
; Setting up, and leaving
; ============================================================================
pal_point:
        sta VID_ADDR_L
        lda #>(VRAM_PALETTE & $FFFF)
        adc #0
        sta VID_ADDR_M
        lda #VID_INCR_1 | ^VRAM_PALETTE
        sta VID_ADDR_H
        rts
save_palette:
        lda #0
        clc
        jsr pal_point
        ldx #0
@a:     lda VID_DATA
        sta pal_save,x
        inx
        bne @a
@b:     lda VID_DATA
        sta pal_save+256,x
        inx
        bne @b
        rts
restore_palette:
        lda #0
        clc
        jsr pal_point
        ldx #0
@a:     lda pal_save,x
        sta VID_DATA
        inx
        bne @a
@b:     lda pal_save+256,x
        sta VID_DATA
        inx
        bne @b
        rts
set_palette:                    ; entries 32..47
        lda #64
        clc
        jsr pal_point
        ldx #0
@p:     lda PALDATA,x
        sta VID_DATA
        inx
        cpx #PALBYTES
        bne @p
        rts

leave:
@w:     bit BLT_STATUS
        bmi @w
        lda #0
        sta VID_L0+LR_CONFIG
        sta VID_L0+LR_HSCROLL+1
        sta VID_BACKDROP
        sta VID_MODE
        sta VID_SCROLL
        jsr restore_palette
        lda #SCR_COLOR_DEFAULT
        sta SCR_COLOR
        lda #1
        sta VID_ADDR_L
        lda #0
        sta VID_ADDR_M
        lda #VID_INCR_2
        sta VID_ADDR_H
        ldx #16
        ldy #0
        lda SCR_COLOR
@c:     sta VID_DATA
        iny
        bne @c
        dex
        bne @c
        lda #VC_ON | VC_BLINK
        sta VID_CURSOR
        lda old_spd
        sta SPEED
        lda #<t_bye
        ldx #>t_bye
        jsr ser_puts
        lda #FF
        jsr K_CHROUT
        jmp BASIC_COLD

; ============================================================================
; Text and data
; ============================================================================
t_banner: .byte 13, 10, "ARENA: THE BLITTER DRAWS EVERYTHING (4-BIT, SEE-THROUGH, MIRRORED,", 13, 10
          .byte "STRETCHED). EVERY 5 SECONDS: OBJECTS, PICTURES A SECOND, AND THE", 13, 10
          .byte "SHARE OF A 60TH OF A SECOND THE WORK TOOK.", 13, 10, 0
t_sobj:   .byte "ARENA  OBJECTS ", 0
t_sfps:   .byte "  FPS ", 0
t_sbusy:  .byte "  BUSY ", 0
t_spct:   .byte "%", 13, 10, 0
t_bye:    .byte "ARENA DONE", 13, 10, 0
t_title:  .byte "MIRAGE 64 ARENA: THE BLITTER DRAWS", 0
t_stat:   .byte "OBJECTS        FPS        BUSY    %", 0
t_score:  .byte "GEMS", 0
t_keys:   .byte "PAD/ARROWS MOVE  SPACE +8  B -8", 0
t_keys2:  .byte "Q QUIT", 0

.include "arena_data.inc"
